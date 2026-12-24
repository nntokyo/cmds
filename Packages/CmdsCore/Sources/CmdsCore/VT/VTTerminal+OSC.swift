import Foundation

/// OSC handling (#1047, stage 2 PR 5): fields are split exactly and only as far as needed, lengths are capped,
/// controls are kept out of what the host shows or echoes, and nothing private is answered without the host.
extension VTTerminal {
    /// Longest title kept (scalars).
    public static let maxTitleLength = 1024
    /// Longest notification title and body kept (scalars).
    public static let maxNotificationTitle = 256
    public static let maxNotificationBody = 4096
    /// Longest OSC 8 URI accepted (bytes); longer links are not linked.
    public static let maxLinkLength = 8192
    /// Longest OSC 8 parameters (bytes).
    public static let maxLinkParameters = 256
    /// Most links kept at once; when full, links no cell uses any more are dropped first.
    public static let maxLinks = 1024
    /// Longest OSC 7 path (bytes, decoded).
    public static let maxPathLength = 4096

    mutating func osc(_ bytes: [UInt8], bell: Bool, _ events: inout [VTEvent]) {
        // The command: ASCII digits only, then `;` (only a colour's reset does something without one).
        let semicolon = bytes.firstIndex(of: UInt8(ascii: ";")) ?? bytes.endIndex
        guard (1...4).contains(semicolon), bytes[..<semicolon].allSatisfy({ (0x30...0x39).contains($0) }) else { return }
        guard semicolon == 1 || bytes[0] != UInt8(ascii: "0") else { return } // 010 is no command
        let command = bytes[..<semicolon].reduce(0) { $0 * 10 + Int($1 - 0x30) }
        let rest = bytes[min(semicolon + 1, bytes.endIndex)...]
        guard semicolon < bytes.endIndex || command >= 104 && command <= 112 else { return }
        switch command {
        case 0, 2:
            title = Self.shown(Self.text(rest), Self.maxTitleLength)
            events.append(.title(title))
        case 4, 10...12, 104, 110...112: colors(command, rest, bell: bell, &events)
        case 7: workingDirectory(rest, &events)
        case 8: hyperlink(rest)
        case 9: conEmuOrNotification(rest, &events)
        case 21: kittyColors(rest, bell: bell, &events)
        case 22:
            // Without a name, what it is without the program's; one nobody knows changes nothing.
            if rest.isEmpty { pointerShape = mouseTracking == nil ? .text : .default }
            else if let shape = VTPointerShape(name: Self.text(rest)) { pointerShape = shape }
        case 52: clipboard(rest, &events)
        case 5522:
            let isCut = bytes.count >= VTParser.maxStringLength
            if let event = clipboard.packet(rest, isCut: isCut, bell: bell) { events.append(event) }
        case 133: promptMark(rest, &events)
        case 777:
            let fields = rest.split(separator: UInt8(ascii: ";"), maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, fields[0].elementsEqual("notify".utf8) else { return }
            notify(title: Self.text(fields[1]), body: Self.text(fields[2]), &events)
        default: break
        }
    }

    private static func text<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        String(decoding: bytes, as: UTF8.self)
    }

    /// Text for the host to show: DEL and C1 controls removed (C0 never reaches an OSC), capped at `limit` scalars.
    static func shown(_ text: String, _ limit: Int) -> String {
        var out = ""
        for scalar in text.unicodeScalars where !(0x7F...0x9F).contains(scalar.value) {
            if out.unicodeScalars.count >= limit { break }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    /// Kept for callers that cap without filtering.
    static func capped(_ text: String, _ limit: Int) -> String { shown(text, limit) }

    private func notify(title: String, body: String, _ events: inout [VTEvent]) {
        let title = Self.shown(title, Self.maxNotificationTitle), body = Self.shown(body, Self.maxNotificationBody)
        guard !(title.isEmpty && body.isEmpty) else { return }
        events.append(.notification(title: title, body: body))
    }

    // MARK: OSC 7

    /// `file://host/path` with this Mac as the host (scheme and host compared without case): the percent-decoded
    /// path, refused when it is too long or decodes to a control character. An empty payload clears it.
    private mutating func workingDirectory(_ rest: ArraySlice<UInt8>, _ events: inout [VTEvent]) {
        if rest.isEmpty {
            workingDirectory = nil
            return
        }
        let text = Self.text(rest)
        guard text.count > 7, text.prefix(7).lowercased() == "file://" else { return }
        let afterScheme = text.dropFirst(7)
        guard let slash = afterScheme.firstIndex(of: "/") else { return }
        let host = afterScheme[..<slash].lowercased()
        guard localHostNames.contains(where: { $0.lowercased() == host }),
              let path = String(afterScheme[slash...]).removingPercentEncoding,
              path.utf8.count <= Self.maxPathLength,
              !path.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }) else { return }
        workingDirectory = path
        events.append(.workingDirectory(path))
    }

    // MARK: OSC 9

    /// OSC 9: ConEmu commands (`9;N…` with a known N; only 4, progress, is used) or a notification body.
    private func conEmuOrNotification(_ rest: ArraySlice<UInt8>, _ events: inout [VTEvent]) {
        let fields = rest.split(separator: UInt8(ascii: ";"), maxSplits: 3, omittingEmptySubsequences: false)
        if let first = fields.first, let code = Self.unsigned(first), (1...12).contains(code) {
            guard code == 4 else { return }
            // 9;4;state or 9;4;state;percent, exactly.
            guard (2...3).contains(fields.count), let state = Self.unsigned(fields[1]), (0...4).contains(state) else { return }
            var percent: Int?
            if fields.count == 3 {
                guard let p = Self.unsigned(fields[2]) else { return }
                percent = min(p, 100)
            }
            events.append(.progress(state: state, percent: state == 0 || state == 3 ? nil : percent))
            return
        }
        notify(title: "", body: Self.text(rest.prefix(4 * Self.maxNotificationBody)), &events)
    }

    /// Unsigned ASCII digits, saturating (nil when empty or anything else).
    private static func unsigned<C: Collection>(_ bytes: C) -> Int? where C.Element == UInt8 {
        guard !bytes.isEmpty, bytes.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return bytes.reduce(0) { min($0 * 10 + Int($1 - 0x30), 1_000_000) }
    }

    // MARK: OSC 52

    /// `target;data`: the target is the selection letters xterm knows (`cpqs0-7`, at most 16); the data is base64
    /// (padding optional) to write, or exactly `?` to read. Anything else is ignored.
    private func clipboard(_ rest: ArraySlice<UInt8>, _ events: inout [VTEvent]) {
        let fields = rest.split(separator: UInt8(ascii: ";"), maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2, fields[0].count <= 16,
              fields[0].allSatisfy({ "cpqs01234567".utf8.contains($0) }) else { return }
        let target = fields[0].isEmpty ? "s0" : Self.text(fields[0])
        let data = fields[1]
        if data.elementsEqual("?".utf8) {
            events.append(.clipboardRead(target: target))
            return
        }
        let alphabet = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=".utf8)
        guard data.allSatisfy({ alphabet.contains($0) }) else { return }
        var base64 = Self.text(data)
        switch base64.count % 4 {
        case 1: return
        case 2: base64 += "=="
        case 3: base64 += "="
        default: break
        }
        guard let decoded = Data(base64Encoded: base64), let string = String(data: decoded, encoding: .utf8) else { return }
        events.append(.clipboardWrite(target: target, text: string))
    }

    // MARK: OSC 133

    /// OSC 133 as libghostty parses it (`osc/parsers/semantic_prompt.zig`): A, N and P start a prompt (`k=c` or `k=s`
    /// a continuation prompt), B the command line, I a command line that ends at the end of the line, C the output,
    /// D the end of the command (with its exit code), L a fresh line. A letter is followed by nothing or by `;` and
    /// options. A to D are also reported to the host (`promptMark`).
    private mutating func promptMark(_ rest: ArraySlice<UInt8>, _ events: inout [VTEvent]) {
        guard let byte = rest.first else { return }
        let options = rest.dropFirst(2)
        if rest.count > 1, rest[rest.startIndex + 1] != UInt8(ascii: ";") { return }
        switch byte {
        case UInt8(ascii: "A"), UInt8(ascii: "N"):
            screen.freshLine()
            screen.setSemantic(.prompt, continuation: Self.continuationPrompt(options))
            if byte == UInt8(ascii: "A"), let redraw = Self.promptRedraw(options) { screen.shellRedrawsPrompt = redraw }
            if let clicks = Self.promptClicks(options), !screen.onAlternateScreen { screen.promptClicks = clicks }
        case UInt8(ascii: "P"): screen.setSemantic(.prompt, continuation: Self.continuationPrompt(options))
        case UInt8(ascii: "B"): screen.setSemantic(.input)
        case UInt8(ascii: "I"): screen.setSemantic(.input, endsAtEOL: true)
        case UInt8(ascii: "C"): screen.startOutput()
        case UInt8(ascii: "D"): screen.setSemantic(.output)
        case UInt8(ascii: "L"):
            guard rest.count == 1 else { return }
            screen.freshLine()
        default: return
        }
        guard "ABCD".utf8.contains(byte) else { return }
        var exitCode: Int?
        if byte == UInt8(ascii: "D") {
            let fields = rest.split(separator: UInt8(ascii: ";"), maxSplits: 2, omittingEmptySubsequences: false)
            if fields.count > 1 { exitCode = Self.unsigned(fields[1]) }
        }
        events.append(.promptMark(Character(Unicode.Scalar(byte)), exitCode: exitCode))
    }

    /// The `k=` option names a continuation (`c`) or secondary (`s`) prompt; anything else is a primary one. The
    /// first `k=` counts, as libghostty's `readOption` reads it.
    private static func continuationPrompt(_ options: ArraySlice<UInt8>) -> Bool {
        for option in options.split(separator: UInt8(ascii: ";")) where option.starts(with: "k=".utf8) {
            let value = option.dropFirst(2)
            return value.count == 1 && (value.first == UInt8(ascii: "c") || value.first == UInt8(ascii: "s"))
        }
        return false
    }

    /// The first `redraw=` option: 0, 1 or last (nil: none, or another value).
    private static func promptRedraw(_ options: ArraySlice<UInt8>) -> VTScreen.PromptRedraw? {
        for option in options.split(separator: UInt8(ascii: ";")) where option.starts(with: "redraw=".utf8) {
            return ["0": VTScreen.PromptRedraw.none, "1": .all, "last": .last][String(decoding: option.dropFirst(7), as: UTF8.self)]
        }
        return nil
    }

    /// The first `click_events=`, or without a valid one the first `cl=`. All that `cl` can be is the same here, as in libghostty.
    private static func promptClicks(_ options: ArraySlice<UInt8>) -> VTScreen.PromptClicks? {
        func value(_ name: String) -> String? {
            options.split(separator: UInt8(ascii: ";")).first { $0.starts(with: name.utf8) }
                .map { String(decoding: $0.dropFirst(name.utf8.count), as: UTF8.self) }
        }
        switch value("click_events=") {
        case "1": return .absolute
        case "2": return .relative
        default: return value("cl=").flatMap { ["line", "m", "v", "w"].contains($0) ? .arrows : nil }
        }
    }

    // MARK: OSC 8 links

    /// OSC 8 `params;uri`: an empty URI ends the link. The URI must be printable ASCII (as the OSC 8 spec asks).
    /// Links with the same explicit `id=` and URI share one link; every other OSC 8 opens a new one.
    private mutating func hyperlink(_ rest: ArraySlice<UInt8>) {
        screen.link = 0 // the link being replaced is not in use any more
        let fields = rest.split(separator: UInt8(ascii: ";"), maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2, fields[0].count <= Self.maxLinkParameters else { return }
        let uri = fields[1]
        guard !uri.isEmpty, uri.count <= Self.maxLinkLength, uri.allSatisfy({ (0x20...0x7E).contains($0) }) else { return }
        let uriText = Self.text(uri)
        var id: String?
        for parameter in fields[0].split(separator: UInt8(ascii: ":")) where parameter.starts(with: "id=".utf8) {
            id = Self.text(parameter.dropFirst(3))
        }
        if let id, let existing = namedLinks[id + ";" + uriText], links[existing] == uriText {
            screen.link = existing
            return
        }
        let newID = newLinkID(for: uriText)
        if let id, newID != 0 { namedLinks[id + ";" + uriText] = newID }
        screen.link = newID
    }

    /// A new link id for `uri`; 0 (no link) when the table is full of links still in use.
    mutating func newLinkID(for uri: String) -> Int32 {
        if links.count >= Self.maxLinks {
            guard refusedLinks == 0 || refusedLinks >= Self.maxLinks else {
                refusedLinks += 1
                return 0
            }
            dropUnusedLinks()
            if links.count >= Self.maxLinks {
                refusedLinks = 1
                return 0
            }
        }
        refusedLinks = 0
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
        for row in screen.grid + screen.inactive.grid {
            for cell in row.cells where cell.link != 0 { used.insert(cell.link) }
        }
        screen.scrollback.forEachLink { used.insert($0) }
        links = links.filter { used.contains($0.key) }
        namedLinks = namedLinks.filter { links[$0.value] != nil }
    }
}
