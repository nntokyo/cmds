import CoreText
import Foundation

/// Mermaid `mindmap`, `gantt` and `erDiagram` blocks drawn by cmds as static SVG in the Markdown preview (#852, #853;
/// docs/internals/maps-detail.md). cmds draws the subset it can draw exactly as Mermaid does; anything else stays a
/// code block with a note that names the line. No JavaScript, no element ids, every label escaped, and links only to
/// http(s) and to the repository's issues. Each figure has a hidden text twin (VoiceOver, copy, find, print).
public enum MermaidMap {
    /// What a page knows beyond the text: the repository's issue URL prefix and today's date.
    public struct Context: Equatable, Sendable {
        public var issueBase: URL?
        public var today: DayNumber
        /// Boxes moved by hand in the file's ER diagrams: diagram ordinal → entity name → top-left (#878).
        public var arrangements: [Int: [String: ERPoint]]
        /// This render's random part of `cmds-map-action` links (#852 phase 4); empty: labels naming a pane are not
        /// links (pages other than the preview's).
        public var actionNonce = ""

        public init(issueBase: URL? = nil, today: DayNumber = .today(), arrangements: [Int: [String: ERPoint]] = [:]) {
            self.issueBase = issueBase
            self.today = today
            self.arrangements = arrangements
        }
    }

    public enum Failure: Error, Equatable {
        case tooLarge
        case unsupported(line: Int, String)
        case noContent(line: Int)
        case badDate(line: Int, String)
        case spanTooLong(line: Int)

        /// The note under the code block (plain text, controls and bidi overrides removed; escaped by the caller).
        public var note: String {
            String(String.UnicodeScalarView(rawNote.unicodeScalars.filter { !MermaidMap.removed($0) && $0 != "\n" }))
        }

        private var rawNote: String {
            switch self {
            case .tooLarge: return "Not drawn: too large to draw (cmds draws up to \(MermaidMap.maxItemsPerDocument) items per file)"
            case .unsupported(let line, let what): return "Not drawn: \(what) (line \(line))"
            case .noContent(let line): return "Not drawn: nothing to draw (line \(line))"
            case .badDate(let line, let what): return "Not drawn: \(what) (line \(line))"
            case .spanTooLong(let line): return "Not drawn: the chart spans more than 20 years (line \(line))"
            }
        }
    }

    /// Limits for a whole document, across its blocks.
    public struct Budget: Sendable {
        public var items = 0
        public var bytes = 0
        /// ER diagram blocks seen so far: the next one's ordinal (`ERDrawing.figure`).
        public var erBlocks = 0
        /// Labels that name a pane, in the order they were drawn: `cmds-map-action:N` links index this (#852 phase 4).
        public var actions: [MapAction] = []
        /// Team map order ids, in the order they were drawn: `cmds-map-action:NONCE-oN` links index this.
        public var orderLinks: [String] = []
        public init() {}
    }

    public static let maxItemsPerDocument = 2_000
    public static let maxSVGBytes = 4 << 20
    /// Drawn labels are cut here; the text twin keeps them whole.
    public static let labelLimit = 120

    /// A line of a block with its line number in the file.
    struct Line {
        var text: String
        var number: Int
    }

    enum Kind: String { case mindmap, gantt, erDiagram }

    /// The block's lines after Mermaid's own cleaning (front matter, `%%{…}%%` directives and `%%` comment lines
    /// removed), its kind, the front matter's title, and the line of a front-matter `config:` or a directive (settings
    /// that can change Mermaid's drawing). nil: not a diagram cmds draws (the block stays code, no note).
    static func prepare(_ raw: [String], firstLine: Int) -> (kind: Kind, lines: [Line], title: String?, configLine: Int?)? {
        var lines = raw.enumerated().map { Line(text: $0.element, number: firstLine + $0.offset) }
        var title: String?
        var configLine: Int?
        if let first = lines.firstIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[first].text.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines[(first + 1)...].firstIndex(where: { $0.text.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[(first + 1)..<end] {
                let text = line.text.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("config:"), configLine == nil { configLine = line.number }
                if text.hasPrefix("title:") {
                    title = cleanLabel(String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\"'"))))
                        .replacingOccurrences(of: "\n", with: " ")
                }
            }
            lines.removeSubrange(first...end)
        }
        var cleaned: [Line] = []
        var inDirective = false
        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            if inDirective {
                if text.contains("}%%") { inDirective = false }
                continue
            }
            if text.hasPrefix("%%{") {
                if configLine == nil { configLine = line.number }
                inDirective = !text.contains("}%%")
                continue
            }
            if text.hasPrefix("%%") { continue }
            cleaned.append(line)
        }
        guard let head = cleaned.firstIndex(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        let word = cleaned[head].text.trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? ""
        guard let kind = Kind(rawValue: word) else { return nil }
        return (kind, Array(cleaned[(head + 1)...]), title, configLine)
    }

    /// The SVG figure and its text twin for a block, or why it is not drawn; nil when the block is not a diagram
    /// cmds draws. `firstLine`: the block's first line in the file.
    public static func render(_ raw: [String], firstLine: Int, context: Context, budget: inout Budget)
        -> Result<String, Failure>? {
        // A render whose result is no longer wanted (the file changed again) leaves the rest of the blocks as code.
        guard !Task.isCancelled, let (kind, lines, title, configLine) = prepare(raw, firstLine: firstLine) else { return nil }
        // Parsing stops as soon as the document's item budget is spent, so blocks over it cost no more than their lines.
        let room = maxItemsPerDocument - budget.items
        // Actions of a block that is not drawn after all leave the list, so no index points at them.
        let actionsBefore = budget.actions.count, ordersBefore = budget.orderLinks.count
        guard room > 0 else { return .failure(.tooLarge) }
        let measure = TextMeasure()
        let html: String
        switch kind {
        case .mindmap:
            switch MindMap.parse(lines, limit: room) {
            case .failure(let failure): return .failure(failure)
            case .success(var map):
                guard budget.items + map.nodes.count <= maxItemsPerDocument else { return .failure(.tooLarge) }
                budget.items += map.nodes.count
                for index in map.nodes.indices where !context.actionNonce.isEmpty {
                    if let action = MapAction.make(label: map.nodes[index].label, line: map.nodes[index].line) {
                        map.nodes[index].action = budget.actions.count
                        budget.actions.append(action)
                    } else if let order = MapAction.orderID(in: map.nodes[index].label) {
                        map.nodes[index].orderLink = budget.orderLinks.count
                        budget.orderLinks.append(order)
                    }
                }
                html = MindMapDrawing.figure(map, title: title, context: context, measure: measure)
            }
        case .gantt:
            switch Roadmap.parse(lines, limit: room) {
            case .failure(let failure): return .failure(failure)
            case .success(var roadmap):
                guard budget.items + roadmap.tasks.count <= maxItemsPerDocument else { return .failure(.tooLarge) }
                budget.items += roadmap.tasks.count
                for index in roadmap.tasks.indices where !context.actionNonce.isEmpty {
                    guard let action = MapAction.make(label: roadmap.tasks[index].label, line: roadmap.tasks[index].line) else { continue }
                    roadmap.tasks[index].action = budget.actions.count
                    budget.actions.append(action)
                }
                html = RoadmapDrawing.figure(roadmap, title: title, context: context, measure: measure)
            }
        case .erDiagram:
            let ordinal = budget.erBlocks
            budget.erBlocks += 1
            // Mermaid 11 settings (layout, direction, themes) can change an ER diagram's drawing on GitHub.
            if let configLine { return .failure(.unsupported(line: configLine, "Mermaid settings (config or %%{init}%%)")) }
            switch ERDiagram.parse(lines, limit: room) {
            case .failure(let failure): return .failure(failure)
            case .success(let diagram):
                let count = diagram.entities.count + diagram.relationships.count + diagram.entities.reduce(0) { $0 + $1.attributes.count }
                guard budget.items + count <= maxItemsPerDocument else { return .failure(.tooLarge) }
                budget.items += count
                html = ERDrawing.figure(diagram, title: title, context: context, measure: measure, ordinal: ordinal,
                                        lines: (firstLine, raw.count, ERTextEdit.fingerprint(raw)))
            }
        }
        guard budget.bytes + html.utf8.count <= maxSVGBytes else {
            budget.actions.removeSubrange(actionsBefore...)
            budget.orderLinks.removeSubrange(ordersBefore...)
            return .failure(.tooLarge)
        }
        budget.bytes += html.utf8.count
        return .success(html)
    }

    enum Accessibility {
        case title(String)
        case description(String)
        /// `accDescr {` opens a description that runs to the line with `}`; the text after `{` on this line.
        case openDescription(String)
    }

    /// `accTitle: …`, `accDescr: …` or `accDescr { … }` (Mermaid's keywords for every diagram); nil for other lines.
    static func accessibilityLine(_ trimmed: String) -> Accessibility? {
        let lower = trimmed.lowercased()
        if lower.hasPrefix("acctitle"), let colon = trimmed.firstIndex(of: ":"),
           trimmed[trimmed.index(trimmed.startIndex, offsetBy: 8)..<colon].allSatisfy(\.isWhitespace) {
            return .title(cleanLabel(String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
        }
        guard lower.hasPrefix("accdescr") else { return nil }
        let rest = trimmed.dropFirst(8).drop { $0.isWhitespace }
        if rest.hasPrefix(":") {
            return .description(cleanLabel(String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)))
        }
        guard rest.hasPrefix("{") else { return nil }
        let body = rest.dropFirst()
        if let close = body.firstIndex(of: "}") {
            return .description(cleanLabel(String(body[..<close]).trimmingCharacters(in: .whitespaces)))
        }
        return .openDescription(String(body).trimmingCharacters(in: .whitespaces))
    }

    // MARK: Text rules (maps-detail.md section 3)

    /// Mermaid's entity codes (`#58;`, `#quot;`) decoded, control and bidi-override characters removed, `<br>` as a
    /// line break.
    static func cleanLabel(_ text: String) -> String {
        var decoded = ""
        var rest = Substring(text)
        while let hash = rest.firstIndex(of: "#") {
            decoded += rest[..<hash]
            let after = rest[rest.index(after: hash)...]
            if let semicolon = after.prefix(12).firstIndex(of: ";") {
                let code = after[..<semicolon]
                if let character = entity(String(code)) {
                    decoded.append(character)
                    rest = after[after.index(after: semicolon)...]
                    continue
                }
            }
            decoded.append("#")
            rest = after
        }
        decoded += rest
        let breaks = decoded.replacingOccurrences(of: #"<br\s*/?>"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        return String(String.UnicodeScalarView(breaks.unicodeScalars.filter { !removed($0) }))
    }

    private static func entity(_ code: String) -> Character? {
        switch code {
        case "quot": return "\""
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "nbsp": return "\u{00A0}"
        default:
            guard !code.isEmpty, code.count <= 7, code.allSatisfy(\.isASCII), let value = UInt32(code),
                  let scalar = Unicode.Scalar(value) else { return nil }
            return Character(scalar)
        }
    }

    /// C0/C1 controls (not the line break), DEL, line/paragraph separators, bidi overrides and the two noncharacters
    /// XML forbids (U+FFFE, U+FFFF).
    static func removed(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        if v == 0x0A { return false }
        return v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x2028 || v == 0x2029 || v == 0xFFFE || v == 0xFFFF
            || (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v)
    }

    /// The first issue number written as `#123` (a whole word; not `#123;`, which is an entity code).
    static func issue(in text: String) -> Int? {
        guard let match = text.range(of: #"(?<![\w#&])#[0-9]{1,7}(?![\w;])"#, options: .regularExpression) else { return nil }
        return Int(text[match].dropFirst())
    }

    /// The issue's URL, when the repository is known.
    static func issueURL(_ issue: Int?, context: Context) -> String? {
        guard let issue, let base = context.issueBase else { return nil }
        return base.absoluteString + String(issue)
    }

    /// Text cut to `limit` characters with `…`.
    static func cut(_ text: String, _ limit: Int = labelLimit) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)) + "…"
    }

    static func escape(_ text: String) -> String { PreviewHTML.escape(text) }

    /// A number for SVG attributes (no exponent, at most one decimal).
    static func n(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}

// MARK: - Days

/// Days since 1970-01-01 in the proleptic Gregorian calendar: no time zone, no daylight saving time, and never
/// `Calendar.current` (a Mac set to the Japanese calendar would read 2026 as a Reiwa year).
public struct DayNumber: Comparable, Hashable, Sendable {
    public var value: Int

    public init(_ value: Int) { self.value = value }

    public static func < (a: DayNumber, b: DayNumber) -> Bool { a.value < b.value }
    public static func + (a: DayNumber, days: Int) -> DayNumber { DayNumber(a.value + days) }

    /// `YYYY-MM-DD`, years 1900 to 2200; nil for anything else or a date that does not exist.
    public init?(iso text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              (1900...2200).contains(y), (1...12).contains(m), d >= 1, d <= DayNumber.days(inMonth: m, year: y) else { return nil }
        self.init(DayNumber.fromCivil(y, m, d))
    }

    public init(year: Int, month: Int, day: Int) { self.init(DayNumber.fromCivil(year, month, day)) }

    /// Today in the Mac's time zone (Gregorian, whatever calendar the Mac is set to).
    public static func today(now: Date = Date(), timeZone: TimeZone = .current) -> DayNumber {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        return DayNumber(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    /// (year, month, day).
    public var civil: (year: Int, month: Int, day: Int) {
        let z = value + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    /// 0 = Sunday … 6 = Saturday.
    public var weekday: Int { ((value % 7) + 7 + 4) % 7 }

    public var iso: String {
        let c = civil
        return String(format: "%04d-%02d-%02d", c.year, c.month, c.day)
    }

    static func fromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = month > 2 ? month - 3 : month + 9
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func days(inMonth month: Int, year: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }
}

// MARK: - Measuring text

/// Text widths in the page's font, measured with CoreText (not estimated), cached per render.
final class TextMeasure {
    private var cache: [String: Double] = [:]
    private let fonts: [Bool: CTFont]

    init(size: Double = 13) {
        let regular = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let bold = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitBold, .traitBold) ?? regular
        fonts = [false: regular, true: bold]
    }

    func width(_ text: String, bold: Bool = false) -> Double {
        let key = (bold ? "b|" : "r|") + text
        if let known = cache[key] { return known }
        let attributes = [kCTFontAttributeName as NSAttributedString.Key: fonts[bold] as Any]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let width = Double(CTLineGetTypographicBounds(line, nil, nil, nil))
        cache[key] = width
        return width
    }

    /// `text` broken into lines no wider than `maxWidth` (at spaces, else between characters), at most `maxLines`;
    /// the last kept line ends with `…` when text was left out.
    func wrap(_ text: String, maxWidth: Double, maxLines: Int, bold: Bool = false) -> [String] {
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var current = ""
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
                let candidate = current.isEmpty ? word : current + " " + word
                if width(candidate, bold: bold) <= maxWidth {
                    current = candidate
                    continue
                }
                if !current.isEmpty { lines.append(current) }
                current = ""
                for character in word {
                    let next = current + String(character)
                    if width(next, bold: bold) > maxWidth, !current.isEmpty {
                        lines.append(current)
                        current = String(character)
                    } else {
                        current = next
                    }
                }
            }
            lines.append(current)
        }
        guard lines.count > maxLines else { return lines }
        var kept = Array(lines.prefix(maxLines))
        var last = kept[maxLines - 1]
        while !last.isEmpty, width(last + "…", bold: bold) > maxWidth { last.removeLast() }
        kept[maxLines - 1] = last + "…"
        return kept
    }
}
