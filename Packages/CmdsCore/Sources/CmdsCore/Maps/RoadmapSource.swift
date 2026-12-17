import Foundation

/// One GitHub issue for `cmds roadmap`: what `gh issue list --json` gives, with dates from a GitHub Project.
public struct IssueRecord: Equatable, Sendable {
    public var number: Int
    public var title: String
    public var closed: Bool
    public var milestone: String?
    public var labels: [String]
    public var start: DayNumber?
    public var target: DayNumber?

    public init(number: Int, title: String, closed: Bool = false, milestone: String? = nil, labels: [String] = [],
                start: DayNumber? = nil, target: DayNumber? = nil) {
        self.number = number
        self.title = title
        self.closed = closed
        self.milestone = milestone
        self.labels = labels
        self.start = start
        self.target = target
    }
}

/// Issues as a Mermaid `gantt` block (#852, maps-detail.md Phase 2 "RoadmapSource"). Titles go through `MermaidText`;
/// the result is read back with the preview's gantt reader before it is returned.
public enum RoadmapSource {
    public struct Failure: Error, Equatable, CustomStringConvertible, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    public struct Output: Equatable, Sendable {
        public var lines: [String]
        /// Bars drawn.
        public var items: Int
        /// Issues left out for having no dates.
        public var undated: [Int]
        public var tooLargeToPreview: Bool { items > MermaidMap.maxItemsPerDocument }
    }

    /// Undated issues named in the closing comment; the rest are counted.
    static let undatedShown = 50

    // MARK: Reading gh's answers

    /// `gh issue list --json number,title,state,milestone,labels`.
    public static func issues(fromIssueList data: Data) -> Result<[IssueRecord], Failure> {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return .failure(Failure("gh issue list did not answer with a list"))
        }
        var records: [IssueRecord] = []
        for item in array {
            guard let number = item["number"] as? Int, let title = item["title"] as? String else { continue }
            let state = (item["state"] as? String)?.uppercased()
            let milestone = (item["milestone"] as? [String: Any])?["title"] as? String
            let labels = (item["labels"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            records.append(IssueRecord(number: number, title: title, closed: state == "CLOSED",
                                       milestone: milestone?.isEmpty == true ? nil : milestone, labels: labels))
        }
        return .success(records)
    }

    /// Dates by issue number from `gh project item-list N --format json`, for issues of `repository` (`owner/name`).
    /// gh names a field's value by the field's name in lower case (`"start date"`); `startFields` and `targetFields`
    /// are the names to try, in order.
    public static func projectDates(fromItemList data: Data, repository: String, startFields: [String], targetFields: [String])
        -> Result<[Int: (start: DayNumber?, target: DayNumber?)], Failure> {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let items = object["items"] as? [[String: Any]] else {
            return .failure(Failure("gh project item-list did not answer with items"))
        }
        func date(_ item: [String: Any], _ names: [String]) -> DayNumber? {
            for name in names {
                if let text = item[name.lowercased()] as? String, let day = DayNumber(iso: String(text.prefix(10))) { return day }
            }
            return nil
        }
        var dates: [Int: (start: DayNumber?, target: DayNumber?)] = [:]
        for item in items {
            guard let content = item["content"] as? [String: Any], (content["type"] as? String) == "Issue",
                  let number = content["number"] as? Int,
                  (content["repository"] as? String)?.lowercased() == repository.lowercased() else { continue }
            let start = date(item, startFields), target = date(item, targetFields)
            if start != nil || target != nil { dates[number] = (start, target) }
        }
        return .success(dates)
    }

    // MARK: Writing

    /// `labels`: with labels, one section per first matching label (in this order), then "Other"; without, one
    /// section per milestone when any issue has one. `today` decides `active` (an open issue whose start has passed).
    public static func write(_ issues: [IssueRecord], labels requested: [String] = [], title: String? = nil, today: DayNumber)
        -> Result<Output, Failure> {
        // Each label once (without case); "Other" is the catch-all section anyway.
        var labels: [String] = []
        for label in requested where label.caseInsensitiveCompare("Other") != .orderedSame
            && !labels.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) { labels.append(label) }
        let labelsGiven = !requested.isEmpty
        var dated: [(issue: IssueRecord, start: DayNumber, end: DayNumber)] = []
        var undated: [Int] = []
        for issue in issues {
            // One date is a one-day bar; a target before the start is read as the start's day.
            guard let first = issue.start ?? issue.target else { undated.append(issue.number); continue }
            let last = max(issue.target ?? first, first)
            dated.append((issue, first, last + 1))
        }
        guard !dated.isEmpty else {
            return .failure(Failure(issues.isEmpty ? "no issues" : "none of the \(issues.count) issues has a start or target date"))
        }
        dated.sort { ($0.start, $0.issue.number) < ($1.start, $1.issue.number) }

        let useMilestones = !labelsGiven && dated.contains { $0.issue.milestone != nil }
        func section(_ issue: IssueRecord) -> String? {
            if labelsGiven {
                return labels.first { label in issue.labels.contains { $0.caseInsensitiveCompare(label) == .orderedSame } } ?? "Other"
            }
            return useMilestones ? issue.milestone ?? "Other" : nil
        }
        // Sections in the order of their first bar ("Other" last; with labels, the labels' order).
        var order: [String?] = []
        if labelsGiven {
            order = labels.map { Optional($0) } + ["Other"]
        } else {
            for entry in dated where !order.contains(section(entry.issue)) { order.append(section(entry.issue)) }
            if let other = order.firstIndex(of: "Other") { order.append(order.remove(at: other)) }
        }

        var lines = ["```mermaid", "gantt"]
        if let title, !title.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.append("  title " + MermaidText.label(title, limit: 120))
        }
        lines.append("  dateFormat YYYY-MM-DD")
        for name in order {
            let entries = dated.filter { section($0.issue) == name }
            guard !entries.isEmpty else { continue }
            if let name { lines.append("  section " + MermaidText.label(name, limit: 80, fallback: "Other")) }
            for entry in entries {
                var tags: [String] = []
                if entry.issue.closed { tags.append("done") } else if entry.start <= today { tags.append("active") }
                let label = MermaidText.label(entry.issue.title, keywords: MermaidText.ganttKeywords) + " #\(entry.issue.number)"
                lines.append("    \(label) :" + (tags + [entry.start.iso, entry.end.iso]).joined(separator: ", "))
            }
        }
        if !undated.isEmpty {
            var listed = undated.sorted().prefix(undatedShown).map { "#\($0)" }.joined(separator: ", ")
            if undated.count > undatedShown { listed += " and \(undated.count - undatedShown) more" }
            // Mermaid reads `#` in a comment as text; the preview skips `%%` lines.
            lines.append("  %% no dates: " + listed)
        }
        lines.append("```")

        // What was written must read back as written.
        let inner = Array(lines.dropFirst().dropLast())
        guard let prepared = MermaidMap.prepare(inner, firstLine: 2), prepared.kind == .gantt else {
            return .failure(Failure("the roadmap did not read back (no gantt)"))
        }
        switch Roadmap.parse(prepared.lines, limit: Int.max) {
        case .failure(let failure):
            return .failure(Failure("the roadmap did not read back: \(failure)"))
        case .success(let map):
            var expected: [Int: (DayNumber, DayNumber)] = [:]
            for entry in dated { expected[entry.issue.number] = (entry.start, entry.end) }
            guard map.tasks.count == dated.count, map.tasks.allSatisfy({ task in
                guard let issue = task.issue, let dates = expected[issue] else { return false }
                return dates.0 == task.start && dates.1 == task.end
            }) else {
                return .failure(Failure("the roadmap did not read back with every issue and date"))
            }
        }
        return .success(Output(lines: lines, items: dated.count, undated: undated.sorted()))
    }
}
