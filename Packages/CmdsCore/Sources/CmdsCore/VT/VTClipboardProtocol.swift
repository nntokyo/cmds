import Foundation

/// The status a program is told of its request for the clipboard (OSC 5522).
public enum VTClipboardStatus: String, Error, Sendable {
    case done = "DONE"
    case notAllowed = "EPERM"
    case notSupported = "ENOSYS"
    case invalid = "EINVAL"
    case tooLarge = "EFBIG"
    case failed = "EIO"
}

/// The clipboard in one form: its MIME type and the data.
public struct VTClipboardContent: Equatable, Sendable {
    public var type: String
    public var data: Data

    public init(type: String, data: Data) { (self.type, self.data) = (type, data) }

    /// Names programs give plain text; the host has it under the first.
    static let textTypes = ["text/plain", "text/plain;charset=utf-8", "UTF8_STRING", "TEXT", "STRING"]

    public static func isText(_ type: String) -> Bool { textTypes.contains(type) }
}

/// A paste a program was told of: the clipboard as it was then, and the program (the terminal's foreground process group).
public struct VTClipboardPaste: Equatable, Sendable {
    var changeCount: Int
    var program: pid_t?

    public init(changeCount: Int, program: pid_t?) { (self.changeCount, self.program) = (changeCount, program) }
}

/// A program asks for the clipboard, or for what types it has. It waits for an answer: `reply` or `refusal`.
public struct VTClipboardRead: Equatable, Sendable {
    /// The types it wants. Without any, nothing of the clipboard is told but which types there are.
    public var types: [String]
    /// It wants to know which types there are.
    public var lists: Bool
    /// The paste the program asks for: while the clipboard and the program are the same, no question is needed.
    public var paste: VTClipboardPaste?
    var id = ""
    var bell = false

    /// Whether the person is to be asked before the program gets `contents`; `now`: a paste at this moment.
    public func needsConsent(_ contents: [VTClipboardContent], now: VTClipboardPaste) -> Bool {
        !contents.isEmpty && paste != now
    }

    /// The answer with those of `contents` it asked for, in its order, and the types there are.
    public func reply(_ contents: [VTClipboardContent], available: [String]) -> [UInt8] {
        let served = types.compactMap { type in
            contents.first { $0.type == type || VTClipboardContent.isText($0.type) && VTClipboardContent.isText(type) }
                .map { VTClipboardContent(type: type, data: $0.data) }
        }
        return VTClipboardAnswer.contents(served, available: lists ? available : nil, id: id, bell: bell)
    }

    public func refusal(_ status: VTClipboardStatus) -> [UInt8] {
        VTClipboardAnswer.packet("read", status.rawValue, id: id, bell: bell)
    }
}

/// A program puts something on the clipboard, in one or several forms; none: it empties it. It waits for a `reply`.
public struct VTClipboardWrite: Equatable, Sendable {
    public var contents: [VTClipboardContent]
    var id = ""
    var bell = false

    public func reply(_ status: VTClipboardStatus) -> [UInt8] { VTClipboardAnswer.packet("write", status.rawValue, id: id, bell: bell) }
}

/// What the terminal sends in Kitty's clipboard protocol.
enum VTClipboardAnswer {
    /// The most bytes of data in one packet, before they are encoded.
    static let chunk = 4096
    /// The most types in a paste event.
    static let maxListed = 16

    static func packet(_ operation: String, _ status: String, id: String, type: String? = nil, password: String? = nil,
                       payload: Data = Data(), bell: Bool) -> [UInt8] {
        var text = "\u{1B}]5522;type=\(operation):status=\(status)"
        if !id.isEmpty { text += ":id=\(id)" }
        if let type { text += ":mime=" + Data(type.utf8).base64EncodedString() }
        if let password { text += ":pw=" + Data(password.utf8).base64EncodedString() }
        if !payload.isEmpty { text += ";" + payload.base64EncodedString() }
        return Array((text + (bell ? "\u{07}" : "\u{1B}\\")).utf8)
    }

    /// `available`: the types there are, when they are to be told.
    static func contents(_ contents: [VTClipboardContent], available: [String]?, id: String = "", password: String? = nil,
                         bell: Bool = false) -> [UInt8] {
        func read(_ status: String, _ type: String? = nil, _ payload: Data = Data()) -> [UInt8] {
            packet("read", status, id: id, type: type, password: password, payload: payload, bell: bell)
        }
        var bytes = read("OK")
        if let available {
            var list = ""
            for type in available {
                let next = list.isEmpty ? type : list + " " + type
                guard next.utf8.count < chunk else { break }
                list = next
            }
            bytes += read("DATA", ".", Data((list.isEmpty ? "" : list + "\n").utf8))
        }
        for content in contents {
            var rest = content.data[...]
            while !rest.isEmpty {
                bytes += read("DATA", content.type, Data(rest.prefix(chunk)))
                rest = rest.dropFirst(chunk)
            }
        }
        return bytes + read("DONE")
    }
}

/// Kitty's clipboard protocol, OSC 5522 (https://sw.kovidgoyal.net/kitty/clipboard/), after libghostty's
/// `terminal/kitty/clipboard*.zig`: programs read and write the clipboard in any type, in parts; and with mode 5522 they are told of
/// a paste, and then ask for the type they want. Only the standard clipboard exists on macOS.
struct VTClipboardProtocol: Sendable {
    /// The most bytes one write has, also with those of other names counted for each.
    var maxWrite = 64 << 20
    /// The most types one write has, and the most other names.
    static let maxWrittenTypes = 64
    /// The most types one read gets.
    static let maxReadTypes = 4
    static let maxID = 512, maxType = 256, maxPassword = 128, maxName = 256
    static let maxPasswords = 32
    /// The most bytes of a packet before its payload, and the most words in one: far more than make sense.
    static let maxFields = 8192, maxWords = 1024

    /// Mode 5522. Off, nothing is left of the pastes.
    var reportsPastes = false { didSet { if !reportsPastes { passwords = [] } } }
    private var write: Write?
    /// Those the program was told with a paste: each lets it read the clipboard once without a question.
    private(set) var passwords: [(text: String, paste: VTClipboardPaste)] = []

    // MARK: Packets

    /// `metadata;payload`. An event for the host, or an answer.
    mutating func packet(_ bytes: ArraySlice<UInt8>, isCut: Bool, bell: Bool) -> VTEvent? {
        let semicolon = bytes.firstIndex(of: UInt8(ascii: ";")) ?? bytes.endIndex
        guard semicolon - bytes.startIndex <= Self.maxFields, let fields = Self.fields(bytes[..<semicolon]),
              let operation = fields["type"].map({ String(decoding: $0, as: UTF8.self) }) else { return nil }
        let payload = bytes[min(semicolon + 1, bytes.endIndex)...]
        // What makes no sense in a part of a write ends that; else nobody is told.
        guard let command = Command(fields) else {
            return operation == "wdata" || operation == "walias" ? end(.invalid, bell) : nil
        }
        switch operation {
        case "read": return read(command, payload, bell)
        case "write":
            // One that was not finished is forgotten.
            write = Write(id: command.id, isPrimary: command.isPrimary, password: command.password, limit: maxWrite)
        case "wdata":
            guard write != nil else { return nil }
            if command.type.isEmpty { return commit(bell) }
            if isCut { return end(.tooLarge, bell) }
            do { try write!.add(payload, type: command.type) } catch { return end(error, bell) }
        case "walias":
            guard write != nil else { return nil }
            if isCut { return end(.tooLarge, bell) }
            guard !command.type.isEmpty, let names = Self.words(payload) else { return end(.invalid, bell) }
            write!.alias(names, of: command.type)
        default: break
        }
        return nil
    }

    private mutating func read(_ command: Command, _ payload: ArraySlice<UInt8>, _ bell: Bool) -> VTEvent? {
        guard let words = Self.words(payload) else { return nil }
        var request = VTClipboardRead(types: Array(words.filter { $0 != "." }.prefix(Self.maxReadTypes)), lists: words.contains("."),
                                      id: command.id, bell: bell)
        // To be told the types does not use the password up.
        if !request.types.isEmpty { request.paste = use(command.password) }
        return command.isPrimary ? .reply(request.refusal(.notSupported)) : .clipboardDataRead(request)
    }

    private mutating func commit(_ bell: Bool) -> VTEvent? {
        guard let done = write else { return nil }
        let contents: [VTClipboardContent]
        do { contents = try done.contents() } catch { return end(error, bell) }
        write = nil
        _ = use(done.password)
        let request = VTClipboardWrite(contents: contents, id: done.id, bell: bell)
        return done.isPrimary ? .reply(request.reply(.notSupported)) : .clipboardDataWrite(request)
    }

    /// Ends the write that is on its way.
    private mutating func end(_ status: VTClipboardStatus, _ bell: Bool) -> VTEvent? {
        guard let ended = write else { return nil }
        write = nil
        return .reply(VTClipboardWrite(contents: [], id: ended.id, bell: bell).reply(status))
    }

    // MARK: Pastes

    /// What a program with mode 5522 on is told of a paste: the types there are, and a password to read them with.
    mutating func pasteEvent(_ available: [String], _ paste: VTClipboardPaste) -> [UInt8] {
        // From the system's secure numbers. No characters that look alike, as Kitty's.
        let letters = Array("23456789abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ")
        let password = String((0..<22).map { _ in letters.randomElement()! })
        passwords = passwords.suffix(Self.maxPasswords - 1) + [(password, paste)]
        return VTClipboardAnswer.contents([], available: Array(available.prefix(VTClipboardAnswer.maxListed)), password: password)
    }

    private mutating func use(_ password: String) -> VTClipboardPaste? {
        passwords.firstIndex { $0.text == password }.map { passwords.remove(at: $0).paste }
    }

    // MARK: Decoding

    private struct Command {
        var isPrimary: Bool
        var id: String
        var type: String
        /// Only with a name: without one it counts for nothing.
        var password: String

        /// nil: a value that is no text in base64, or too long.
        init?(_ fields: [String: ArraySlice<UInt8>]) {
            func text(_ key: String, _ limit: Int) -> String? {
                let value = fields[key] ?? []
                guard value.count <= (limit + 2) / 3 * 4, let data = VTClipboardProtocol.decoded(value), data.count <= limit else { return nil }
                return String(data: data, encoding: .utf8)
            }
            isPrimary = fields["loc"]?.elementsEqual("primary".utf8) ?? false
            let isValid = { (byte: UInt8) in
                switch byte {
                case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: true
                default: "-_+.".utf8.contains(byte)
                }
            }
            id = String(decoding: (fields["id"] ?? []).filter(isValid).prefix(VTClipboardProtocol.maxID), as: UTF8.self)
            guard let type = text("mime", VTClipboardProtocol.maxType), let name = text("name", VTClipboardProtocol.maxName) else { return nil }
            self.type = type
            // One that is too long can be none of ours: as if there was none. Whole groups of four have up to two bytes more.
            let limit = VTClipboardProtocol.maxPassword + 2, isLong = (fields["pw"]?.count ?? 0) > limit / 3 * 4
            guard let password = isLong ? "" : text("pw", limit) else { return nil }
            self.password = name.isEmpty ? "" : password
        }
    }

    /// `key=value` between colons, the last one of a key; nil when a part is none.
    private static func fields(_ bytes: ArraySlice<UInt8>) -> [String: ArraySlice<UInt8>]? {
        var fields: [String: ArraySlice<UInt8>] = [:]
        for part in bytes.split(separator: UInt8(ascii: ":"), omittingEmptySubsequences: false) {
            guard let equals = part.firstIndex(of: UInt8(ascii: "=")) else { return nil }
            fields[String(decoding: part[..<equals], as: UTF8.self)] = part[(equals + 1)...]
        }
        return fields
    }

    /// Strictly: nothing but base64, with its padding.
    private static func decoded(_ bytes: ArraySlice<UInt8>) -> Data? { bytes.isEmpty ? Data() : Data(base64Encoded: Data(bytes)) }

    /// The words of a payload; nil: it is no text.
    private static func words(_ payload: ArraySlice<UInt8>) -> [String]? {
        guard let data = decoded(payload), let text = String(data: data, encoding: .utf8) else { return nil }
        return text.unicodeScalars.split(maxSplits: maxWords) { $0 == " " || (0x09...0x0D).contains($0.value) }.prefix(maxWords)
            .map { String($0) }
    }

    // MARK: Writing

    private struct Write: Sendable {
        var id: String
        var isPrimary: Bool
        var password: String
        private var entries: [VTClipboardContent] = []
        private var aliases: [(name: String, type: String)] = []
        private var aliasIndex: [String: Int] = [:]
        private let limit: Int
        /// The entry that gets data.
        private var current: Int?
        /// Characters of a group of four that is not whole yet: the parts of one type are one text in base64.
        private var pending: [UInt8] = []
        /// All bytes that came, also those of a type begun again.
        private var bytes = 0

        init(id: String, isPrimary: Bool, password: String, limit: Int) {
            (self.id, self.isPrimary, self.password, self.limit) = (id, isPrimary, password, limit)
        }

        mutating func add(_ payload: ArraySlice<UInt8>, type: String) throws(VTClipboardStatus) {
            if current.map({ entries[$0].type != type }) ?? true {
                guard pending.isEmpty else { throw .invalid }
                current = entries.firstIndex { $0.type == type }
                if let current {
                    entries[current].data = Data()
                } else {
                    // More types are left out.
                    guard entries.count < VTClipboardProtocol.maxWrittenTypes else { return }
                    current = entries.count
                    entries.append(.init(type: type, data: Data()))
                }
            }
            pending += payload
            let whole = pending.count / 4 * 4
            guard let data = VTClipboardProtocol.decoded(pending[..<whole]) else { throw .invalid }
            // Padding ends the text; another may follow, in another part.
            if whole > 0, pending[whole - 1] == UInt8(ascii: "="), whole < pending.count { throw .invalid }
            bytes += data.count
            guard bytes <= limit else { throw .tooLarge }
            entries[current!].data += data
            pending.removeFirst(whole)
        }

        mutating func alias(_ names: [String], of type: String) {
            for name in names where name.utf8.count <= VTClipboardProtocol.maxType {
                if let index = aliasIndex[name] {
                    aliases[index].type = type
                } else if aliases.count < VTClipboardProtocol.maxWrittenTypes {
                    aliasIndex[name] = aliases.count
                    aliases.append((name, type))
                }
            }
        }

        func contents() throws(VTClipboardStatus) -> [VTClipboardContent] {
            // The last text is not whole.
            guard pending.isEmpty else { throw .invalid }
            var contents = entries
            // In turn, so a name can stand for another one before it. One for a type that is not there is left out.
            for alias in aliases {
                guard let data = contents.first(where: { $0.type == alias.type })?.data else { continue }
                if let index = contents.firstIndex(where: { $0.type == alias.name }) {
                    contents[index].data = data
                } else {
                    contents.append(.init(type: alias.name, data: data))
                }
            }
            // The host makes a copy for each name.
            guard contents.reduce(0, { $0 + $1.data.count }) <= limit else { throw .tooLarge }
            return contents
        }
    }
}
