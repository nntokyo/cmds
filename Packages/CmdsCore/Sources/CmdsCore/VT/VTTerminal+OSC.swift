import Foundation

/// OSC handling (#1047, stage 2 PR 5): fields are split exactly, lengths capped, and nothing private is answered
/// without the host.
extension VTTerminal {
    /// Longest title kept (scalars).
    public static let maxTitleLength = 1024
    /// Longest notification title and body kept (scalars).
    public static let maxNotificationTitle = 256
    public static let maxNotificationBody = 4096
    /// Longest OSC 8 URI accepted (bytes); longer links are not linked.
    public static let maxLinkLength = 8192
    /// Most links kept at once; when full, links no cell uses any more are dropped first.
    public static let maxLinks = 1024

    mutating func osc(_ bytes: [UInt8], _ events: inout [VTEvent]) {
        // The command number, then the rest as sent.
        guard let semicolon = bytes.firstIndex(of: UInt8(ascii: ";")) ?? (bytes.isEmpty ? nil : bytes.endIndex),
              let command = Int(String(decoding: bytes[..<semicolon], as: UTF8.self)) else { return }
        let rest = semicolon < bytes.endIndex ? Array(bytes[(semicolon + 1)...]) : []
        let text = String(decoding: rest, as: UTF8.self)
        switch command {
        case 0, 2:
            title = Self.capped(text, Self.maxTitleLength)
            events.append(.title(title))
        case 7:
            if let path = localPath(text) {
                workingDirectory = path
                events.append(.workingDirectory(path))
            }
        case 8: hyperlink(rest)
        case 9: conEmuOrNotification(text, &events)
        case 52: clipboard(text, &events)
        case 133: promptMark(text, &events)
        case 777:
            let fields = text.split(separator: ";", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            if fields.first == "notify", fields.count >= 2 {
                events.append(.notification(title: Self.capped(fields[1], Self.maxNotificationTitle),
                                            body: Self.capped(fields.count > 2 ? fields[2] : "", Self.maxNotificationBody)))
            }
        default: break
        }
    }

    static func capped(_ text: String, _ limit: Int) -> String {
        guard text.unicodeScalars.count > limit else { return text }
        var out = ""
        out.unicodeScalars.append(contentsOf: text.unicodeScalars.prefix(limit))
        return out
    }

    /// `file://host/path` with a local host: the percent-decoded path.
    private func localPath(_ text: String) -> String? {
        guard text.hasPrefix("file://") else { return nil }
        let afterScheme = text.dropFirst("file://".count)
        guard let slash = afterScheme.firstIndex(of: "/") else { return nil }
        let host = afterScheme[..<slash].lowercased()
        guard localHostNames.contains(host) || localHostNames.contains(String(afterScheme[..<slash])) else { return nil }
        return String(afterScheme[slash...]).removingPercentEncoding
    }

    /// OSC 9: ConEmu commands (`9;N;…`, only 4 progress is used) or a notification body.
    private mutating func conEmuOrNotification(_ text: String, _ events: inout [VTEvent]) {
        let fields = text.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        if let first = fields.first, !first.isEmpty, first.allSatisfy({ ("0"..."9").contains($0) }), fields.count > 1 {
            guard first == "4" else { return }
            // 9;4;state[;percent]
            guard fields.count >= 2, let state = Int(fields[1]), (0...4).contains(state) else { return }
            var percent: Int?
            if fields.count >= 3, let p = Int(fields[2]) { percent = min(max(p, 0), 100) }
            events.append(.progress(state: state, percent: state == 0 ? nil : percent))
            return
        }
        events.append(.notification(title: "", body: Self.capped(text, Self.maxNotificationBody)))
    }

    /// OSC 52 `target;data`: base64 data to write, `?` to read.
    private func clipboard(_ text: String, _ events: inout [VTEvent]) {
        guard let semicolon = text.firstIndex(of: ";") else { return }
        var target = String(text[..<semicolon].prefix(16))
        if target.isEmpty { target = "s0" } // xterm's default
        let data = text[text.index(after: semicolon)...]
        if data == "?" {
            events.append(.clipboardRead(target: target))
            return
        }
        guard let decoded = Data(base64Encoded: String(data), options: .ignoreUnknownCharacters),
              let string = String(data: decoded, encoding: .utf8) else { return }
        events.append(.clipboardWrite(target: target, text: string))
    }

    /// OSC 133;A|B|C|D[;exit code][;key=value…]: the mark is the whole first field.
    private func promptMark(_ text: String, _ events: inout [VTEvent]) {
        let fields = text.split(separator: ";", omittingEmptySubsequences: false)
        guard let first = fields.first, first.count == 1, let mark = first.first, "ABCD".contains(mark) else { return }
        var exitCode: Int?
        if mark == "D", fields.count > 1, !fields[1].contains("=") { exitCode = Int(fields[1]) }
        events.append(.promptMark(mark, exitCode: exitCode))
    }

    // MARK: Links

    /// OSC 8 `params;uri`: an empty URI ends the link.
    private mutating func hyperlink(_ rest: [UInt8]) {
        guard let semicolon = rest.firstIndex(of: UInt8(ascii: ";")) else { return }
        let uri = rest[(semicolon + 1)...]
        guard !uri.isEmpty, uri.count <= Self.maxLinkLength,
              !uri.contains(where: { $0 < 0x20 || $0 == 0x7F }) else {
            screen.link = 0
            return
        }
        screen.link = linkID(for: String(decoding: uri, as: UTF8.self))
    }

    /// The id of `uri`, added to the table when new; 0 (no link) when the table is full of links still in use.
    mutating func linkID(for uri: String) -> Int32 {
        if let existing = links.first(where: { $0.value == uri }) { return existing.key }
        if links.count >= Self.maxLinks { dropUnusedLinks() }
        guard links.count < Self.maxLinks else { return 0 }
        while links[nextLinkID] != nil || nextLinkID <= 0 {
            nextLinkID = nextLinkID >= Int32.max - 1 ? 1 : nextLinkID + 1
        }
        let id = nextLinkID
        links[id] = uri
        nextLinkID = id >= Int32.max - 1 ? 1 : id + 1
        return id
    }

    /// Drops links no cell on either screen or in the scrollback uses (and not the one being printed).
    private mutating func dropUnusedLinks() {
        var used: Set<Int32> = [screen.link]
        for rows in [screen.grid, screen.inactive.grid, screen.scrollback] {
            for row in rows { for cell in row.cells where cell.link != 0 { used.insert(cell.link) } }
        }
        links = links.filter { used.contains($0.key) }
    }
}
