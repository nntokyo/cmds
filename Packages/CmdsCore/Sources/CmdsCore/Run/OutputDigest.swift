import Foundation

/// What `cmds run` shows of a long output (#1434): its last lines and the lines that look like a failure or match a
/// pattern. The output is read in chunks and never held whole: it can be larger than the memory.
public struct OutputDigest {
    public struct Line: Equatable, Sendable {
        /// From 1, as `sed -n` counts.
        public var number: Int
        public var text: String

        public init(number: Int, text: String) {
            self.number = number
            self.text = text
        }
    }

    /// The most of one line that is shown, in bytes; minified code and JSON are one line of megabytes.
    static let maxLineBytes = 300
    /// The most of one line that is searched for a match.
    public static let maxSearchedLineBytes = 65536

    public private(set) var byteCount = 0
    public private(set) var lineCount = 0
    /// The last lines, after `finish()`.
    public private(set) var tail: [Line] = []
    /// The first `matchLimit` matching lines.
    public private(set) var matches: [Line] = []
    public private(set) var matchCount = 0

    private let tailLimit: Int
    private let matchLimit: Int
    private let isMatch: ((String) -> Bool)?
    private var current: [UInt8] = []
    private var hasOpenLine = false
    private var endsWithReturn = false
    /// The last lines as they came: made to text only at the end, most of them are never shown.
    private var lastLines: [(number: Int, bytes: [UInt8])] = []

    /// `isMatch` nil: no line is looked at, for a command that succeeded.
    public init(tailLimit: Int, matchLimit: Int, isMatch: ((String) -> Bool)? = OutputDigest.looksLikeFailure) {
        self.tailLimit = tailLimit
        self.matchLimit = matchLimit
        self.isMatch = isMatch
    }

    public mutating func append(_ chunk: Data) {
        byteCount += chunk.count
        chunk.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var start = 0
            while start < bytes.count, let base = bytes.baseAddress {
                guard let newline = memchr(base + start, 0x0A, bytes.count - start) else { break }
                let end = base.distance(to: UnsafeRawPointer(newline))
                add(UnsafeRawBufferPointer(rebasing: bytes[start..<end]))
                endLine()
                start = end + 1
            }
            if start < bytes.count { add(UnsafeRawBufferPointer(rebasing: bytes[start...])) }
        }
    }

    /// Call once after the last chunk: the last line may have no newline.
    public mutating func finish() {
        if hasOpenLine { endLine() }
        tail = lastLines.map { Line(number: $0.number, text: Self.text(of: $0.bytes)) }
    }

    /// More bytes of the current line. A progress bar draws its line again after each \r: only the last state counts.
    private mutating func add(_ bytes: UnsafeRawBufferPointer) {
        guard !bytes.isEmpty else { return }
        hasOpenLine = true
        var rest = bytes[...]
        // \r\n ends a line, and the \n can come with the next chunk: a \r at the end is only remembered.
        let returnedBefore = endsWithReturn
        if rest.last == 0x0D {
            endsWithReturn = true
            while rest.last == 0x0D { rest = rest.dropLast() }
            if rest.isEmpty { return }
        } else {
            endsWithReturn = false
        }
        if returnedBefore { current.removeAll(keepingCapacity: true) }
        if let restart = rest.lastIndex(of: 0x0D) {
            current.removeAll(keepingCapacity: true)
            rest = rest[(restart + 1)...]
        }
        current.append(contentsOf: rest.prefix(max(0, Self.maxSearchedLineBytes - current.count)))
    }

    private mutating func endLine() {
        lineCount += 1
        if tailLimit > 0 {
            let line = (number: lineCount, bytes: current)
            if lastLines.count < tailLimit { lastLines.append(line) } else {
                lastLines.removeFirst()
                lastLines.append(line)
            }
        }
        if let isMatch {
            // The whole line decides, not only the part that is shown.
            let text = Self.plain(String(decoding: current, as: UTF8.self))
            if isMatch(text) {
                matchCount += 1
                if matches.count < matchLimit { matches.append(Line(number: lineCount, text: Self.shortened(text))) }
            }
        }
        current.removeAll(keepingCapacity: true)
        hasOpenLine = false
        endsWithReturn = false
    }

    private static func text(of bytes: [UInt8]) -> String { shortened(plain(String(decoding: bytes, as: UTF8.self))) }

    /// Without escape sequences (colours, titles) and other control characters.
    static func plain(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return text }
        let stripped = text.replacingOccurrences(of: "\u{1B}(?:\\[[0-?]*[ -/]*[@-~]|\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)?|[@-Z\\\\-_])",
                                                 with: "", options: .regularExpression)
        return String(String.UnicodeScalarView(stripped.unicodeScalars.filter { $0 == "\t" || ($0.value >= 0x20 && $0.value != 0x7F) }))
    }

    private static func shortened(_ text: String) -> String {
        guard text.utf8.count > maxLineBytes else { return text }
        var end = text.utf8.index(text.startIndex, offsetBy: maxLineBytes)
        while end.samePosition(in: text) == nil { end = text.utf8.index(before: end) }
        return text[..<end] + "…"
    }

    private static let mayFail = ["error", "fail", "fatal", "panic", "exception", "traceback", "not ok", "undefined symbol", "✗", "✘", "×", "✕"].map { Array($0.utf8) }

    /// Words of compilers and test runners for a failure; "0 errors" and "0 failed" are none.
    public static func looksLikeFailure(_ line: String) -> Bool {
        // Most lines have none of the words: this is much faster than the expressions below.
        let bytes = line.utf8.map { (0x41...0x5A).contains($0) ? $0 | 0x20 : $0 }
        guard mayFail.contains(where: { memmem(bytes, bytes.count, $0, $0.count) != nil }) else { return false }
        let text = line.replacingOccurrences(of: #"(?i)\b(?:0|no) (?:unexpected )?(?:errors?|failures?|failed|failing)\b"#, with: "",
                                             options: .regularExpression)
        return text.range(of: #"(?i)\b(?:error|errors|fatal|failed|failure|failures|failing|panic|panicked|exception|traceback|not ok|undefined symbols?)\b|\w(?:Error|Exception)\b|^\s*(?:(?:--- )?FAIL|✗|✘|×|✕)"#,
                          options: .regularExpression) != nil
    }
}
