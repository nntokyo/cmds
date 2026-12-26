import Foundation

/// Feedback from inside the app that becomes an issue of cmds' own repository (#1352; docs/guide/feedback.md): what is sent and
/// what is marked before. The text is made of what the person typed and `Facts`, nothing else: there is no way in for a pane's
/// text, a path or an account. `FeedbackSender` sends it.
public enum Feedback {
    /// cmds' own repository; its issues are public.
    public static let repository = "nntokyo/cmds"

    public enum Kind: String, Codable, CaseIterable, Sendable {
        case broken, hardToUse, wish

        /// In the issue, in English whatever the app's language, so issues can be found by it.
        public var heading: String {
            switch self {
            case .broken: "Something is broken"
            case .hardToUse: "Hard to use"
            case .wish: "I would like…"
            }
        }
    }

    /// What goes with the text; each can be left out.
    public enum Fact: String, Codable, CaseIterable, Sendable {
        case cmdsVersion, macOSVersion, macModel, memory, memoryPressure, language

        public var label: String {
            switch self {
            case .cmdsVersion: "cmds"
            case .macOSVersion: "macOS"
            case .macModel: "Mac"
            case .memory: "Memory"
            case .memoryPressure: "Memory pressure"
            case .language: "Language"
            }
        }
    }

    /// The facts of this Mac. Values are cut to a short line of plain characters, so nothing else can ride along.
    public struct Facts: Equatable, Sendable {
        public private(set) var values: [Fact: String] = [:]

        public init(cmdsVersion: String, macOSVersion: String, macModel: String, memoryBytes: UInt64, pressure: MemoryPressure,
                    language: String) {
            set(.cmdsVersion, cmdsVersion)
            set(.macOSVersion, macOSVersion)
            set(.macModel, macModel)
            set(.memory, "\(Int((Double(memoryBytes) / 1_073_741_824).rounded())) GB")
            set(.memoryPressure, pressure.name)
            set(.language, language)
        }

        private mutating func set(_ fact: Fact, _ value: String) {
            guard value.count <= 40, value.range(of: #"^[A-Za-z0-9][A-Za-z0-9 .,()_-]*$"#, options: .regularExpression) != nil else { return }
            values[fact] = value
        }
    }

    // MARK: - The text

    public static let maxTitleLength = 100
    /// GitHub takes 65,536 characters.
    public static let maxTextLength = 20_000

    /// The title made from the first line that says something.
    public static func title(from text: String) -> String {
        let line = text.prefix(maxTextLength).split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return shortTitle(line)
    }

    /// One line of at most `maxTitleLength` characters.
    public static func shortTitle(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= maxTitleLength ? line : line.prefix(maxTitleLength - 1) + "…"
    }

    /// The complete body, as it is shown before it is sent. `reference` tells whether this very feedback arrived already.
    public static func body(kind: Kind, text: String, facts: Facts, leftOut: Set<Fact>, reference: String) -> String {
        "### \(kind.heading)\n\n" + tail(text: text, facts: facts, leftOut: leftOut, reference: reference)
    }

    /// The complete text of a comment on an issue that is there already.
    public static func comment(kind: Kind, text: String, facts: Facts, leftOut: Set<Fact>, reference: String) -> String {
        "**\(kind.heading)**\n\n" + tail(text: text, facts: facts, leftOut: leftOut, reference: reference)
    }

    private static func tail(text: String, facts: Facts, leftOut: Set<Fact>, reference: String) -> String {
        let lines = Fact.allCases.compactMap { fact in
            leftOut.contains(fact) ? nil : facts.values[fact].map { "- \(fact.label): \($0)" }
        }
        return String(text.prefix(maxTextLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n---\n"
            + (lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n\n") + "Sent with Help › Send Feedback (\(reference))\n"
    }

    /// Eight letters and digits; found again in the issues sent, so nothing is sent twice.
    public static func newReference() -> String { "fb-" + UUID().uuidString.lowercased().prefix(8) }

    // MARK: - What the person should look at again

    public enum Suspicion: String, Sendable, CaseIterable { case secret, email, homeFolder, mention }

    public struct Finding: Equatable, Sendable {
        public var range: Range<String.Index>
        public var kind: Suspicion
    }

    /// Parts of `text` that look like a key or password, an e-mail address, a path in a home folder or an `@name`, whose account GitHub
    /// would notify: marked in the preview, and sending asks once more. Slow for a long log: not on the main thread.
    public static func findings(in text: String) -> [Finding] {
        var found: [Finding] = []
        func add(_ pattern: String, _ kind: Suspicion) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range, in: text) { found.append(Finding(range: range, kind: kind)) }
            }
        }
        // The part before "@" has at most 64 characters; without that limit a long run of letters takes seconds.
        add(#"[A-Za-z0-9._%+\-]{1,64}@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}"#, .email)
        add(#"(?<![A-Za-z0-9_`])@[A-Za-z0-9][A-Za-z0-9\-]{0,38}"#, .mention)
        add(#"(?:/Users/|/home/|~/)[^\s"'<>]*"#, .homeFolder)
        add(#"(?:パスワード|暗証番号|合言葉)\s*(?:は|が|[:：=＝])\s*\S+"#, .secret)
        add(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|$)"#, .secret)
        // Line by line, by the rules that mask text before it goes to an agent.
        var start = text.startIndex
        while start < text.endIndex, !Task.isCancelled {
            let end = text[start...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = String(text[start..<end])
            if !line.isEmpty, ClaudeHarness.redact(line) != line { found.append(Finding(range: start..<end, kind: .secret)) }
            start = end < text.endIndex ? text.index(after: end) : end
        }
        return found.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    // MARK: - The browser's way

    /// GitHub refuses longer addresses (HTTP 414).
    public static let maxURLLength = 7_500

    /// The page for a new issue with the text filled in; `complete` false: the body did not fit and has to be pasted.
    public static func newIssueURL(title: String, body: String) -> (url: URL, complete: Bool) {
        func url(_ body: String?) -> URL {
            // By hand: URLComponents leaves "+" as it is, which GitHub reads as a space.
            let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
            let pairs = [("title", title)] + (body.map { [("body", $0)] } ?? [])
            let query = pairs.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
            return URL(string: "https://github.com/\(repository)/issues/new?\(query)")!
        }
        let whole = url(body)
        // Who is not signed in goes through a page that holds this address encoded once more: "%" becomes "%25".
        let length = whole.absoluteString.utf8.reduce(0) { $0 + ($1 == UInt8(ascii: "%") ? 3 : 1) }
        return length <= maxURLLength ? (whole, true) : (url(nil), false)
    }

    // MARK: - Similar issues

    /// Open issues about something similar, best first. Compared on this Mac: the words typed are sent to nobody for it.
    public static func similar(to text: String, in issues: [GitHubIssue], limit: Int = 5) -> [GitHubIssue] {
        let wanted = terms(text)
        guard !wanted.isEmpty else { return [] }
        let titles = issues.map { terms($0.title) }
        // A word many issues have says little.
        var frequency: [String: Int] = [:]
        for title in titles { for term in title { frequency[term, default: 0] += 1 } }
        let scored = zip(issues, titles).compactMap { issue, title -> (GitHubIssue, Double)? in
            let common = title.intersection(wanted)
            let score = common.reduce(0.0) { $0 + 1 / Double(frequency[$1] ?? 1).squareRoot() }
            return common.count >= min(2, title.count) && score > 0 ? (issue, score) : nil
        }
        return scored.sorted { ($0.1, $0.0.number) > ($1.1, $1.0.number) }.prefix(limit).map(\.0)
    }

    private static let common: Set<String> = ["the", "and", "for", "with", "that", "this", "not", "are", "was", "when", "from", "into",
                                              "cmds", "can", "does", "has", "have", "you", "would", "like", "want", "but", "its"]

    /// Words of three letters or more; Japanese, which has no spaces, in pairs of kanji and katakana.
    static func terms(_ text: String) -> Set<String> {
        var terms = Set<String>(), latin = "", japanese: Character?
        func end() {
            if latin.count >= 3, !common.contains(latin) { terms.insert(latin.count > 4 && latin.hasSuffix("s") ? String(latin.dropLast()) : latin) }
            latin = ""
        }
        for character in text.lowercased() {
            guard let scalar = character.unicodeScalars.first else { continue }
            let isJapanese = (0x4E00...0x9FFF).contains(scalar.value) || (0x30A1...0x30FC).contains(scalar.value)
            if isJapanese {
                end()
                if let before = japanese { terms.insert(String([before, character])) }
                japanese = character
            } else {
                japanese = nil
                if scalar.isASCII, character.isLetter || character.isNumber { latin.append(character) } else { end() }
            }
        }
        end()
        return terms
    }
}
