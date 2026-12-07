import Foundation

/// Automatic issue management (#545): with the `issue-tracking` skill on, agents in cmds keep the GitHub issues of the
/// repository they work in: each request becomes an issue (or a comment on the open one), and the `track_issue` tool
/// sets the fields of the GitHub Project linked to the repository (Status, a start and a target date). Everything here
/// is pure (no network, no `gh`): the MCP server runs `gh` and uses these to read and build its arguments.
public enum IssueTracking {
    /// A new issue's target date: this many days after its start (a week, as the cmds project plans its issues).
    public static let defaultDays = 7
    public static let maxTitleLength = 256
    public static let maxBodyBytes = 60_000

    /// What the tool does.
    public enum Action: String, CaseIterable, Sendable {
        /// A new issue (title, body), put on the linked project with Status In progress and the dates.
        case create
        /// A comment, a new status or target date on an existing issue.
        case update
        /// Close it (with an optional comment) and set its Status to Done.
        case close
        /// The open issues (number and title), to find the one a request belongs to.
        case list
    }

    /// A project Status the tool sets.
    public enum Status: String, CaseIterable, Sendable {
        case todo, inProgress = "in_progress", done

        /// Option names that mean it, compared folded (case and spaces ignored), in order of preference.
        var optionNames: [String] {
            switch self {
            case .todo: return ["todo", "to do", "backlog", "new"]
            case .inProgress: return ["in progress", "doing", "in development", "started", "active"]
            case .done: return ["done", "complete", "completed", "closed", "finished"]
            }
        }
    }

    /// `owner/name` of a GitHub remote URL (https, ssh or scp-like `git@github.com:owner/name.git`); nil for other hosts.
    public static func repository(fromRemote url: String) -> (owner: String, name: String)? {
        var rest = url.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "http://github.com/", "ssh://git@github.com/", "git://github.com/", "git@github.com:"]
        where rest.lowercased().hasPrefix(prefix) {
            rest = String(rest.dropFirst(prefix.count))
            if rest.hasSuffix("/") { rest.removeLast() }
            if rest.hasSuffix(".git") { rest.removeLast(4) }
            let parts = rest.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, parts.allSatisfy(isNamePart) else { return nil }
            return (parts[0], parts[1])
        }
        return nil
    }

    /// GitHub owner and repository names: letters, digits, `-`, `_`, `.` (never `..`).
    static func isNamePart(_ part: String) -> Bool {
        !part.isEmpty && part.count <= 100 && part != "." && part != ".." && !part.hasPrefix("-") && part.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || "-_.".contains(character))
        }
    }

    /// A project field as the GraphQL API lists it.
    public struct Field: Equatable, Sendable {
        public var id: String
        public var name: String
        /// `DATE`, `SINGLE_SELECT`, `TEXT`, …
        public var dataType: String
        /// A single select's options (id, name).
        public var options: [(id: String, name: String)]

        public init(id: String, name: String, dataType: String, options: [(id: String, name: String)] = []) {
            self.id = id
            self.name = name
            self.dataType = dataType
            self.options = options
        }

        public static func == (lhs: Field, rhs: Field) -> Bool {
            lhs.id == rhs.id && lhs.name == rhs.name && lhs.dataType == rhs.dataType
                && lhs.options.map(\.id) == rhs.options.map(\.id) && lhs.options.map(\.name) == rhs.options.map(\.name)
        }
    }

    /// The fields the tool sets on a project, found by name; nil where the project has none.
    public struct ProjectFields: Equatable, Sendable {
        public var status: Field?
        public var start: Field?
        public var target: Field?

        public init(_ fields: [Field]) {
            func date(_ names: [String]) -> Field? {
                for name in names {
                    if let field = fields.first(where: { $0.dataType == "DATE" && fold($0.name) == fold(name) }) { return field }
                }
                return nil
            }
            status = fields.first { $0.dataType == "SINGLE_SELECT" && fold($0.name) == "status" }
            start = date(["Start date", "Start", "Started", "Start on"])
            target = date(["Target date", "Target", "Due date", "Due", "End date", "End", "Deadline"])
        }

        /// The id of the Status option that means `status`, if the project has one.
        public func option(_ status: Status) -> String? {
            guard let field = self.status else { return nil }
            for name in status.optionNames {
                if let option = field.options.first(where: { fold($0.name) == fold(name) }) { return option.id }
            }
            return nil
        }
    }

    /// Case, width and spaces folded.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }

    /// `YYYY-MM-DD` in `timeZone`.
    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// `YYYY-MM-DD` `days` after `date`.
    public static func day(_ date: Date, plus days: Int, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return day(calendar.date(byAdding: .day, value: days, to: date) ?? date, timeZone: timeZone)
    }

    /// A date argument as given (`YYYY-MM-DD`, a real day), else nil.
    public static func validDay(_ text: String) -> String? {
        let parts = text.split(separator: "-").map(String.init)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (2000...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)),
              calendar.component(.day, from: date) == day else { return nil }
        return text
    }

    /// What is wrong with an issue title (nil: fine): one line, 1 to `maxTitleLength` characters.
    public static func titleProblem(_ title: String) -> String? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "the title is empty" }
        if trimmed.count > maxTitleLength { return "the title has more than \(maxTitleLength) characters" }
        if trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
            return "the title must be one line without control characters"
        }
        return nil
    }

    /// What is wrong with an issue body or comment (nil: fine): at most `maxBodyBytes`, no control characters but
    /// line breaks and tabs.
    public static func bodyProblem(_ body: String) -> String? {
        if body.utf8.count > maxBodyBytes { return "the text is longer than \(maxBodyBytes / 1000) KB" }
        let allowed = CharacterSet(charactersIn: "\n\t\r")
        if body.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !allowed.contains($0) }) {
            return "the text contains control characters"
        }
        return nil
    }

    /// The issue number in `gh issue create`'s output (its URL), or nil.
    public static func createdNumber(_ output: String, owner: String, name: String) -> Int? {
        let prefix = "https://github.com/\(owner)/\(name)/issues/"
        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix(prefix.lowercased()), let number = Int(trimmed.dropFirst(prefix.count)) { return number }
        }
        return nil
    }

    /// The reminder added to each prompt while the skill is on (Claude Code's UserPromptSubmit hook, #545).
    public static let promptReminder = """
        cmds issue tracking is on (Settings › Skills › Manage GitHub issues): if this message asks for new work, \
        changes the scope or reports a bug, record it with the track_issue tool before or while you work (create an \
        issue, or update the open one it belongs to; list shows them), and close it when the work is done. Don't ask \
        the user about issue bookkeeping. Read the skill issue-tracking once if you have not.
        """
}
