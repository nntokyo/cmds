import Foundation

/// Cuts what a mail server sends into answers (#1443): lines, and for IMAP the counted bytes (literals) inside them. A server
/// that never ends a line, or announces more than there may be, is an error and not a full memory.
struct MailStream {
    enum Problem: Error, Equatable {
        case lineTooLong
        case tooLarge
    }

    /// A line, with the literals where they stood.
    struct Answer: Equatable {
        enum Piece: Equatable {
            case text(Data)
            case literal(Data)
        }

        var pieces: [Piece]

        /// The line without its literals.
        var line: String {
            String(decoding: pieces.reduce(into: Data()) { if case .text(let data) = $1 { $0.append(data) } }, as: UTF8.self)
        }
    }

    /// The numbers of all mails of a folder come in one line: this is a million.
    var maxLine = 8 * 1024 * 1024
    var maxAnswer = 60 * 1024 * 1024
    let hasLiterals: Bool

    /// Nothing is left of an answer that has begun.
    var isEmpty: Bool { buffer.isEmpty && pieces.isEmpty }

    private var buffer = Data()
    /// How far `buffer` was searched for a line end.
    private var searched = 0
    private var pieces: [Answer.Piece] = []
    private var size = 0
    private var literal: Int?

    init(hasLiterals: Bool) { self.hasLiterals = hasLiterals }

    /// The answers that are complete with these bytes. After an error the connection is of no more use.
    mutating func add(_ data: Data) throws -> [Answer] {
        buffer.append(data)
        var answers: [Answer] = []
        var start = 0
        defer { if start > 0 { buffer = Data(buffer.dropFirst(start)); searched = max(0, searched - start) } }
        let base = buffer.startIndex
        while true {
            if let count = literal {
                guard buffer.count - start >= count else { return answers }
                pieces.append(.literal(Data(buffer[(base + start)..<(base + start + count)])))
                start += count
                searched = start
                literal = nil
                continue
            }
            guard let newline = buffer[(base + max(start, searched))...].firstIndex(of: 0x0A) else {
                searched = buffer.count
                if buffer.count - start > maxLine { throw Problem.lineTooLong }
                return answers
            }
            var line = Data(buffer[(base + start)..<newline])
            start = newline - base + 1
            searched = start
            if line.last == 0x0D { line.removeLast() }
            size += line.count
            guard line.count <= maxLine else { throw Problem.lineTooLong }
            guard size <= maxAnswer else { throw Problem.tooLarge }
            pieces.append(.text(line))
            if hasLiterals, let count = Self.literal(atEndOf: line) {
                size = size > maxAnswer - min(count, maxAnswer) ? maxAnswer + 1 : size + count
                guard size <= maxAnswer else { throw Problem.tooLarge }
                literal = count
                continue
            }
            answers.append(Answer(pieces: pieces))
            pieces = []
            size = 0
        }
    }

    /// `… {123}`, `~{123}` or `{123+}` at the end of a line.
    private static func literal(atEndOf line: Data) -> Int? {
        guard line.last == 0x7D, let open = line.suffix(40).lastIndex(of: 0x7B) else { return nil }
        var digits = line[line.index(after: open)..<line.index(before: line.endIndex)]
        if digits.last == 0x2B { digits = digits.dropLast() }
        guard !digits.isEmpty, digits.allSatisfy({ (0x30...0x39).contains($0) }) else { return nil }
        return Int(String(decoding: digits, as: UTF8.self)) ?? Int.max
    }
}
