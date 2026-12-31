import Foundation

/// The header of a mail or of one of its parts: names and unfolded values, as they came (#1443).
public struct MailHeaders: Equatable, Sendable {
    /// More is not a mail's header: what follows is left out.
    static let maxBytes = 512 * 1024
    static let maxFields = 2000

    public private(set) var fields: [(name: String, value: String)] = []

    public static func == (left: Self, right: Self) -> Bool {
        left.fields.elementsEqual(right.fields) { $0.name == $1.name && $0.value == $1.value }
    }

    /// The first field of that name, whatever its case.
    public subscript(name: String) -> String? {
        fields.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The same for people: encoded words decoded, without control characters.
    public func text(_ name: String) -> String? {
        self[name].map { MailText.decodeWords($0).mailWithoutControls }
    }

    public init() {}

    /// Reads the header at the start of `data`; `end` is where the body begins (after the empty line, or the end).
    init(_ data: Data, end: inout Data.Index) {
        var lines: [Data] = []
        var index = data.startIndex
        let limit = data.index(index, offsetBy: Self.maxBytes, limitedBy: data.endIndex) ?? data.endIndex
        end = data.endIndex
        while index < data.endIndex {
            let newline = data[index...].firstIndex(of: 0x0A) ?? data.endIndex
            let next = newline < data.endIndex ? data.index(after: newline) : newline
            var line = data[index..<newline]
            if line.last == 0x0D { line = line.dropLast() }
            if line.isEmpty { end = next; break }
            index = next
            guard index <= limit else { continue }
            if let first = line.first, first == 0x20 || first == 0x09, !lines.isEmpty {
                lines[lines.count - 1].append(line)
            } else if lines.count < Self.maxFields {
                lines.append(Data(line))
            }
        }
        for line in lines {
            guard let colon = line.firstIndex(of: 0x3A) else { continue }
            let name = String(decoding: line[..<colon], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { continue }
            fields.append((name, MailText.string(Data(line[line.index(after: colon)...]), charset: nil).trimmingCharacters(in: .whitespacesAndNewlines)))
        }
    }

    public init(_ data: Data) {
        var end = data.endIndex
        self.init(data, end: &end)
    }
}

/// A header's value with parameters: `text/plain; charset=utf-8`, `attachment; filename*=UTF-8''a%20b.txt` (RFC 2045, 2231).
struct MailParameters: Equatable {
    var value: String
    var parameters: [String: String]

    init(_ text: String) {
        let pieces = Self.pieces(text)
        value = (pieces.first ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        parameters = [:]
        // `name*0*`, `name*1`: a long value in numbered parts, each percent-encoded or not.
        var parts: [String: [Int: (text: String, encoded: Bool)]] = [:]
        for piece in pieces.dropFirst().prefix(200) {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            let name = piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            let content = Self.unquoted(piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces))
            let names = name.split(separator: "*", omittingEmptySubsequences: false)
            if names.count == 1 {
                if parameters[name] == nil { parameters[name] = content }
            } else if names.count == 2, names[1].isEmpty {
                parts[String(names[0]), default: [:]][0] = (content, true)
            } else if let number = Int(names[1]), (0..<200).contains(number) {
                parts[String(names[0]), default: [:]][number] = (content, names.count > 2)
            }
        }
        for (name, numbered) in parts {
            var charset: String?
            var bytes = Data()
            for number in 0..<numbered.count {
                guard let part = numbered[number] else { break }
                var text = part.text
                let encoded = part.encoded
                if number == 0, encoded {
                    let marks = text.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                    if marks.count == 3 { charset = String(marks[0]); text = String(marks[2]) }
                }
                bytes.append(encoded ? Self.percentDecoded(text) : Data(text.utf8))
            }
            // The newer form wins over a plain one beside it.
            if !bytes.isEmpty { parameters[name] = MailText.string(bytes, charset: charset) }
        }
    }

    /// Cut at `;`, not inside quotes.
    private static func pieces(_ text: String) -> [Substring] {
        var out: [Substring] = []
        var start = text.startIndex
        var quoted = false
        var escaped = false
        for index in text.indices {
            let character = text[index]
            if escaped { escaped = false; continue }
            switch character {
            case "\\" where quoted: escaped = true
            case "\"": quoted.toggle()
            case ";" where !quoted:
                out.append(text[start..<index])
                start = text.index(after: index)
            default: break
            }
        }
        out.append(text[start...])
        return out
    }

    static func unquoted(_ text: String) -> String {
        guard text.first == "\"" else { return text }
        var out = ""
        var escaped = false
        for character in text.dropFirst() {
            if escaped { out.append(character); escaped = false; continue }
            if character == "\\" { escaped = true; continue }
            if character == "\"" { break }
            out.append(character)
        }
        return out
    }

    private static func percentDecoded(_ text: String) -> Data {
        // `%41` is the quoted-printable `=41`.
        var out = Data()
        var rest = Array(text.utf8)[...]
        while let byte = rest.first {
            if byte == 0x25, rest.count > 2, let value = UInt8(String(decoding: rest.dropFirst().prefix(2), as: UTF8.self), radix: 16) {
                out.append(value)
                rest = rest.dropFirst(3)
            } else {
                out.append(byte)
                rest = rest.dropFirst()
            }
        }
        return out
    }
}

/// A person or list in From, To, Cc.
public struct MailAddress: Equatable, Hashable, Codable, Sendable {
    /// As the sender wrote it, decoded; nil when only the address was given.
    public var name: String?
    public var address: String

    /// For a list: the name, else the address.
    public var label: String { shownName ?? address }

    /// The name as it may stand on the screen. It is whatever the sender wrote: one that looks like an address is none (`bank@bank.example` before
    /// the real one), and a long or widely spaced one must not push the address out of sight.
    public var shownName: String? {
        guard let name, name.rangeOfCharacter(from: Self.atSigns) == nil else { return nil }
        let words = name.split { $0.isWhitespace || Self.isBlank($0) }.joined(separator: " ")
        return words.isEmpty ? nil : words.count > 80 ? words.prefix(80) + "…" : words
    }

    private static let atSigns = CharacterSet(charactersIn: "@\u{FF20}\u{FE6B}")
    /// Letters that show nothing: Hangul fillers, the blank Braille pattern, joiners and soft hyphens alone.
    private static func isBlank(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { [0x115F, 0x1160, 0x3164, 0xFFA0, 0x2800].contains($0.value) || $0.properties.isDefaultIgnorableCodePoint }
    }

    public init(name: String? = nil, address: String) {
        self.name = name
        self.address = address
    }

    /// The addresses of a header's value; comments are left out, groups (`team: a@b, c@d;`) opened.
    public static func list(_ value: String) -> [MailAddress] {
        var out: [MailAddress] = []
        var text = ""        // outside < >
        var address: String? // inside < >
        var quoted = false, escaped = false, angled = false
        var previous: Character = " "
        var marks = 0 // question marks of the encoded word it is in, `=?utf-8?Q?Doe,_John?=`: its commas are text
        var comment = 0
        func finish() {
            let plain = text.trimmingCharacters(in: .whitespaces)
            if let address, !address.isEmpty {
                let shown = MailText.decodeWords(plain).mailWithoutControls
                out.append(.init(name: shown.isEmpty ? nil : shown, address: address.trimmingCharacters(in: .whitespaces).mailWithoutControls))
            } else if plain.contains("@") {
                out.append(.init(address: plain.mailWithoutControls))
            }
            text = ""
            address = nil
            angled = false
        }
        for character in value {
            guard out.count < 5000 else { return out }
            defer { previous = character }
            if escaped {
                escaped = false
                if comment == 0 { text.append(character) }
                continue
            }
            if comment > 0 {
                switch character {
                case "\\": escaped = true
                case "(": comment += 1
                case ")": comment -= 1
                default: break
                }
                continue
            }
            if quoted {
                switch character {
                case "\\": escaped = true
                case "\"": quoted = false
                default: text.append(character)
                }
                continue
            }
            if angled {
                if character == ">" { angled = false } else { address?.append(character) }
                continue
            }
            if marks > 0 {
                if character == " " || (character == "=" && previous == "?" && marks > 3) { marks = 0 } else if character == "?" { marks += 1 }
                if marks > 0 { text.append(character); continue }
            } else if character == "?", previous == "=" { marks = 1 }
            switch character {
            case "\"" where marks == 0: quoted = true
            case "(": comment = 1
            case "<": angled = true; address = ""
            case ",", ";": finish()
            case ":": text = "" // the group's name
            default: text.append(character)
            }
        }
        finish()
        return out
    }
}

extension String {
    /// Without control characters and the marks that turn the direction of text around: a sender must not make an address or a
    /// file name look like another.
    var mailWithoutControls: String {
        var out = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            switch scalar.value {
            // A folded line may begin with a tab.
            case 0x09, 0x0A, 0x0D: out.append(" ")
            case 0..<0x20, 0x7F..<0xA0, 0x061C, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069, 0xFEFF: break
            default: out.append(scalar)
            }
        }
        return String(out)
    }
}
