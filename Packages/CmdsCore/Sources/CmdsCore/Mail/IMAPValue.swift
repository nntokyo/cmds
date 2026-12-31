import Foundation

/// A value in an IMAP answer (RFC 3501, 9051).
enum IMAPValue: Equatable {
    /// `FLAGS`, `\Seen`, `123`, `BODY[HEADER.FIELDS (DATE)]`.
    case atom(String)
    /// Quoted, or a literal.
    case string(Data)
    case list([IMAPValue])
    case none

    /// More lists inside lists were made to end the app.
    static let maxDepth = 50

    var text: String? {
        switch self {
        case .atom(let text): text
        case .string(let data): MailText.string(data, charset: nil)
        default: nil
        }
    }

    var data: Data? {
        switch self {
        case .atom(let text): Data(text.utf8)
        case .string(let data): data
        default: nil
        }
    }

    var number: UInt32? { if case .atom(let text) = self { UInt32(text) } else { nil } }

    var items: [IMAPValue]? {
        switch self {
        case .list(let items): items
        case .none: []
        default: nil
        }
    }

    func isAtom(_ name: String) -> Bool {
        if case .atom(let text) = self { text.caseInsensitiveCompare(name) == .orderedSame } else { false }
    }

    /// Reads the values of an answer. What does not fit the grammar ends the reading there: nothing after it is taken.
    static func values(_ answer: MailStream.Answer) -> [IMAPValue] {
        // The lists that are open; the first is the line itself.
        var open: [[IMAPValue]] = [[]]
        func close() {
            let inner = open.removeLast()
            open[open.count - 1].append(.list(inner))
        }
        reading: for piece in answer.pieces {
            guard case .text(let text) = piece else {
                if case .literal(let data) = piece { open[open.count - 1].append(.string(data)) }
                continue
            }
            let bytes = [UInt8](text)
            var index = 0
            while index < bytes.count {
                switch bytes[index] {
                case 0x20, 0x09: index += 1
                case 0x28: // (
                    guard open.count <= maxDepth else { break reading }
                    open.append([])
                    index += 1
                case 0x29: // )
                    guard open.count > 1 else { break reading }
                    close()
                    index += 1
                case 0x22: // "
                    var content = Data()
                    index += 1
                    var ended = false
                    while index < bytes.count {
                        if bytes[index] == 0x5C, index + 1 < bytes.count { content.append(bytes[index + 1]); index += 2; continue }
                        if bytes[index] == 0x22 { ended = true; index += 1; break }
                        content.append(bytes[index])
                        index += 1
                    }
                    guard ended else { break reading }
                    open[open.count - 1].append(.string(content))
                case 0x7B where isLiteral(bytes[index...]), 0x7E where isLiteral(bytes[(index + 1)...]): // {12} or ~{12}: the next piece
                    index = bytes.count
                default:
                    let start = index
                    var bracket = 0
                    while index < bytes.count {
                        let byte = bytes[index]
                        if byte == 0x5B { bracket += 1 } else if byte == 0x5D { bracket = max(0, bracket - 1) }
                        if bracket == 0, byte == 0x20 || byte == 0x28 || byte == 0x29 || byte == 0x22 { break }
                        index += 1
                    }
                    let atom = String(decoding: bytes[start..<index], as: UTF8.self)
                    open[open.count - 1].append(atom.caseInsensitiveCompare("NIL") == .orderedSame ? .none : .atom(atom))
                }
            }
        }
        while open.count > 1 { close() }
        return open[0]
    }

    private static func isLiteral(_ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.first == 0x7B && bytes.last == 0x7D && bytes.count <= 40
    }
}
