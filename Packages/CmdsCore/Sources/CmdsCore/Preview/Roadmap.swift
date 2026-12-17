import Foundation

/// A Mermaid `gantt` chart (maps-detail.md 4.2), read by Mermaid's rules: task data by position, end dates exclusive
/// unless `inclusiveEndDates`, durations in days and weeks that skip `excludes`. Anything that would move dates or
/// bars and that cmds does not follow is refused with its line, never ignored.
struct Roadmap: Equatable {
    struct Task: Equatable {
        var id: String?
        var label: String
        var section: String?
        var start: DayNumber
        var end: DayNumber  // exclusive
        var done = false
        var active = false
        var critical = false
        var milestone = false
        var issue: Int?
        /// The line it was read from (`cmds map done`, #852 phase 3).
        var line = 0
        /// Its index in the page's actions when its label names a pane (`MapAction`, #852 phase 4).
        var action: Int?
    }

    var title: String?
    var accTitle: String?
    var accDescr: String?
    var showsToday = true
    var tasks: [Task] = []

    static let maxSpanDays = 20 * 366
    static let maxDurationDays = 3_650

    private static let ignored: Set<String> = ["axisformat", "tickinterval", "topaxis", "displaymode"]
    private static let tags: Set<String> = ["done", "active", "crit", "milestone"]
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// `limit`: the items the document has left; parsing stops past it.
    static func parse(_ lines: [MermaidMap.Line], limit: Int = MermaidMap.maxItemsPerDocument)
        -> Result<Roadmap, MermaidMap.Failure> {
        var map = Roadmap()
        var section: String?
        var inclusive = false
        var excludes: [String] = []
        var includes: [String] = []
        var weekendStartsFriday = false
        var ids: [String: DayNumber] = [:]
        var previousEnd: DayNumber?
        var pending: [(line: Int, label: String, tags: Set<String>, values: [String], issue: Int?)] = []
        var description: (line: Int, lines: [String])?
        for line in lines {
            if description != nil {
                let raw = line.text.trimmingCharacters(in: .whitespaces)
                // Appended in place: a copy per line would make a long open description quadratic.
                if let close = raw.firstIndex(of: "}") {
                    description!.lines.append(String(raw[..<close]))
                    map.accDescr = MermaidMap.cleanLabel(description!.lines.joined(separator: " ").trimmingCharacters(in: .whitespaces))
                    description = nil
                } else {
                    description!.lines.append(raw)
                }
                continue
            }
            let trimmedRaw = line.text.trimmingCharacters(in: .whitespaces)
            if let accessibility = MermaidMap.accessibilityLine(trimmedRaw) {
                switch accessibility {
                case .title(let text): map.accTitle = text
                case .description(let text): map.accDescr = text
                case .openDescription(let first): description = (line.number, [first])
                }
                continue
            }
            let text = Self.uncommented(line.text).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            let lower = text.lowercased()
            let word = lower.split(separator: " ").first.map(String.init) ?? ""
            if word == "title" {
                map.title = MermaidMap.cleanLabel(String(text.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            } else if word == "dateformat" {
                guard text.dropFirst(10).trimmingCharacters(in: .whitespaces) == "YYYY-MM-DD" else {
                    return .failure(.unsupported(line: line.number, "a dateFormat other than YYYY-MM-DD"))
                }
            } else if Self.ignored.contains(word) {
                continue
            } else if word == "todaymarker" {
                if lower.split(separator: " ").dropFirst().first == "off" { map.showsToday = false }
            } else if lower == "inclusiveenddates" {
                inclusive = true
            } else if word == "excludes" || word == "includes" {
                let items = Self.list(String(lower.dropFirst(8)))
                // Checked here, so a bad item names its own line.
                if case .failure(let problem) = Self.exclusion(word == "excludes" ? items : [], includes: word == "includes" ? items : [],
                                                                weekendStartsFriday: false) {
                    return .failure(.unsupported(line: line.number, problem.what))
                }
                if word == "excludes" { excludes += items } else { includes += items }
            } else if word == "weekend" {
                let day = lower.dropFirst(7).trimmingCharacters(in: .whitespaces)
                guard day == "friday" || day == "saturday" else {
                    return .failure(.unsupported(line: line.number, "a weekend other than friday or saturday"))
                }
                weekendStartsFriday = day == "friday"
            } else if Self.isInteraction(lower) {
                continue
            } else if word == "section" {
                section = MermaidMap.cleanLabel(String(text.dropFirst(7)).trimmingCharacters(in: .whitespaces))
            } else if let colon = text.firstIndex(of: ":") {
                let rawLabel = String(text[..<colon]).trimmingCharacters(in: .whitespaces)
                let label = MermaidMap.cleanLabel(rawLabel)
                var data = String(text[text.index(after: colon)...])
                if let stop = data.firstIndex(where: { $0 == ";" || $0 == "#" }) { data = String(data[..<stop]) }
                var values = data.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                var tags = Set<String>()
                // Tags are matched as written, as Mermaid matches them: `Done` is an id, not a tag.
                while let first = values.first, Self.tags.contains(first) {
                    tags.insert(first)
                    values.removeFirst()
                }
                if let unknown = values.first(where: { ["vert"].contains($0.lowercased()) || $0.lowercased().hasPrefix("until ") }) {
                    return .failure(.unsupported(line: line.number, "“\(MermaidMap.cut(unknown, 30))” in a task"))
                }
                // An issue is a `#123` written as such; `#35;123` is a coded `#` and links nowhere.
                pending.append((line.number, label, tags, values, MermaidMap.issue(in: rawLabel)))
                guard pending.count <= limit else { return .failure(.tooLarge) }
                // Resolved below, once every keyword (excludes, inclusiveEndDates) is known.
                map.tasks.append(Task(id: nil, label: label, section: section, start: DayNumber(0), end: DayNumber(0)))
            } else {
                return .failure(.unsupported(line: line.number, "“\(MermaidMap.cut(word, 30))”"))
            }
        }
        if let open = description { return .failure(.unsupported(line: open.line, "an accDescr { without its }")) }
        guard !pending.isEmpty else { return .failure(.noContent(line: lines.first?.number ?? 1)) }

        guard case .success(let excluded) = Self.exclusion(excludes, includes: includes, weekendStartsFriday: weekendStartsFriday)
        else { return .failure(.noContent(line: lines.first?.number ?? 1)) }  // each line was checked above

        for (index, task) in pending.enumerated() {
            let fail = { (what: String) -> Result<Roadmap, MermaidMap.Failure> in .failure(.badDate(line: task.line, what)) }
            var id: String?
            var startText: String?
            let endText: String
            switch task.values.count {
            case 1: endText = task.values[0]
            case 2: (startText, endText) = (task.values[0], task.values[1])
            case 3: (id, startText, endText) = (task.values[0], task.values[1], task.values[2])
            default: return .failure(.unsupported(line: task.line, "a task with \(task.values.count) values"))
            }
            let start: DayNumber
            if let startText {
                if startText.lowercased().hasPrefix("after ") {
                    let names = startText.dropFirst(6).split(separator: " ").map(String.init)
                    var latest: DayNumber?
                    for name in names {
                        guard let end = ids[name] else { return fail("no task with the id “\(MermaidMap.cut(name, 30))” before it") }
                        latest = max(latest ?? end, end)
                    }
                    guard let latest else { return fail("“after” without an id") }
                    start = latest
                } else if let date = DayNumber(iso: startText) {
                    start = date
                } else {
                    return .failure(.unsupported(line: task.line, "“\(MermaidMap.cut(startText, 30))” is not a start date"))
                }
            } else {
                guard let previousEnd else { return fail("the first task needs a start") }
                start = previousEnd
            }
            let end: DayNumber
            if let date = DayNumber(iso: endText) {
                end = inclusive ? date + 1 : date
            } else if let days = Self.duration(endText) {
                guard let e = excluded.end(from: start, workingDays: days, maxSpan: maxSpanDays) else {
                    return .failure(.spanTooLong(line: task.line))
                }
                end = e
            } else {
                return .failure(.unsupported(line: task.line, "“\(MermaidMap.cut(endText, 30))” as an end (dates and whole d or w only)"))
            }
            guard end >= start else { return fail("it ends before it starts") }
            if let id { ids[id] = end }
            previousEnd = end
            map.tasks[index].id = id
            map.tasks[index].start = start
            map.tasks[index].end = end
            map.tasks[index].done = task.tags.contains("done")
            map.tasks[index].active = task.tags.contains("active")
            map.tasks[index].critical = task.tags.contains("crit")
            map.tasks[index].milestone = task.tags.contains("milestone")
            map.tasks[index].issue = task.issue
            map.tasks[index].line = task.line
        }
        let first = map.tasks.map(\.start).min()!, last = map.tasks.map(\.end).max()!
        guard last.value - first.value <= maxSpanDays else { return .failure(.spanTooLong(line: pending[0].line)) }
        return .success(map)
    }

    /// Mermaid's comment rule for gantt lines: a `%` after any character but `}` ends the line from that character.
    static func uncommented(_ line: String) -> String {
        let characters = Array(line)
        guard characters.count > 1 else { return line }
        for i in 1..<characters.count where characters[i] == "%" && characters[i - 1] != "}" {
            return String(characters[..<(i - 1)])
        }
        return line
    }

    /// `Nd` or `Nw`, N whole, as days (0 to 3,650; `0d` for milestones); nil for anything else.
    static func duration(_ text: String) -> Int? {
        guard let unit = text.last, unit == "d" || unit == "w" else { return nil }
        let number = text.dropLast()
        guard !number.isEmpty, number.count <= 5, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber),
              let n = Int(number) else { return nil }
        let days = unit == "w" ? n * 7 : n
        return (0...maxDurationDays).contains(days) ? days : nil
    }

    private static func list(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init).filter { !$0.isEmpty }
    }

    /// `click ID href …` / `click ID call …` / `call …` (links and callbacks cmds does not follow). A task whose
    /// name starts with "click" has a different shape and is drawn (or refused) as a task.
    static func isInteraction(_ lower: String) -> Bool {
        let words = lower.split(separator: " ", omittingEmptySubsequences: true)
        guard words.first == "click" else { return false }
        return words.count >= 3 && (words[2] == "href" || words[2].hasPrefix("call"))
    }

    struct ExcludeFailure: Error {
        var what: String
    }

    /// The days durations skip: `excludes` (weekday names, `weekends`, dates), less `includes`.
    struct Exclusion {
        var weekdays: Set<Int>
        var dates: Set<DayNumber>
        var included: Set<DayNumber>
        /// Excluded dates and included dates, sorted: the only days where a week differs from the weekday rule.
        var exceptions: [Int]

        func callAsFunction(_ day: DayNumber) -> Bool {
            !included.contains(day) && (dates.contains(day) || weekdays.contains(day.weekday))
        }

        /// The exclusive end after `workingDays` days that are not excluded, counted from `start`; nil past `maxSpan`.
        /// Whole weeks with no dated exception are skipped at once, so a long duration costs little.
        func end(from start: DayNumber, workingDays: Int, maxSpan: Int) -> DayNumber? {
            let perWeek = 7 - weekdays.count
            var day = start
            var remaining = workingDays
            var next = exceptions.firstIndex { $0 >= day.value } ?? exceptions.count
            while remaining > 0 {
                if day.value - start.value > maxSpan { return nil }
                while next < exceptions.count, exceptions[next] < day.value { next += 1 }
                let clearDays = next < exceptions.count ? exceptions[next] - day.value : Int.max
                if perWeek == 0, clearDays > 0 {
                    // Every weekday excluded: only an included date counts; jump to the next exception, if any.
                    guard clearDays != Int.max, day.value - start.value + clearDays <= maxSpan else { return nil }
                    day = day + clearDays
                    continue
                }
                if perWeek > 0, remaining > perWeek, clearDays >= 7 {
                    let weeks = min((remaining - 1) / perWeek, clearDays / 7, maxSpan / 7 + 1)
                    day = day + weeks * 7
                    remaining -= weeks * perWeek
                    continue
                }
                if !self(day) { remaining -= 1 }
                day = day + 1
            }
            return day.value - start.value > maxSpan ? nil : day
        }
    }

    static func exclusion(_ excludes: [String], includes: [String], weekendStartsFriday: Bool)
        -> Result<Exclusion, ExcludeFailure> {
        var days = Set<Int>()
        var dates = Set<DayNumber>()
        for item in excludes {
            if item == "weekends" {
                days.formUnion(weekendStartsFriday ? [5, 6] : [6, 0])
            } else if let index = weekdays.firstIndex(of: item) {
                days.insert(index)
            } else if let date = DayNumber(iso: item) {
                dates.insert(date)
            } else {
                return .failure(ExcludeFailure(what: "“\(MermaidMap.cut(item, 30))” in excludes"))
            }
        }
        var included = Set<DayNumber>()
        for item in includes {
            guard let date = DayNumber(iso: item) else { return .failure(ExcludeFailure(what: "“\(MermaidMap.cut(item, 30))” in includes")) }
            included.insert(date)
        }
        let exceptions = Set(dates.map(\.value)).union(included.map(\.value)).sorted()
        return .success(Exclusion(weekdays: days, dates: dates, included: included, exceptions: exceptions))
    }
}

/// The roadmap drawn as a timeline: labels on the left, a day scale, one bar per task under its section.
enum RoadmapDrawing {
    static let rowHeight = 26.0
    static let sectionHeight = 24.0
    static let axisHeight = 26.0

    static func figure(_ map: Roadmap, title: String?, context: MermaidMap.Context, measure: TextMeasure) -> String {
        let n = MermaidMap.n
        let first = map.tasks.map(\.start).min()! + -1
        let last = map.tasks.map(\.end).max()! + 1
        let span = last.value - first.value
        let perDay = span <= 60 ? 24.0 : span <= 366 ? 6.0 : 1.5
        let labels = map.tasks.map { ($0.done ? "✓ " : "") + MermaidMap.cut($0.label.replacingOccurrences(of: "\n", with: " ")) }
        let labelWidth = min(320, (labels.map { measure.width($0) }.max() ?? 0) + 20)
        let shownLabels = labels.map { label -> String in
            var cut = label
            while measure.width(cut) > labelWidth - 12, cut.count > 1 { cut = String(cut.dropLast(2)) + "…" }
            return cut
        }
        let heading = title ?? map.title
        let top = heading == nil ? 0.0 : 28.0
        let chartX = labelWidth
        let chartWidth = Double(span) * perDay
        var rows: [(kind: String, index: Int, y: Double)] = []
        var y = top + axisHeight
        var currentSection: String?? = .none
        for (index, task) in map.tasks.enumerated() {
            if currentSection == nil || currentSection! != task.section {
                currentSection = .some(task.section)
                if task.section != nil {
                    rows.append(("section", index, y))
                    y += sectionHeight
                }
            }
            rows.append(("task", index, y))
            y += rowHeight
        }
        let width = chartX + chartWidth + 16
        let height = y + 8
        let x = { (day: DayNumber) in chartX + Double(day.value - first.value) * perDay }
        var svg = ""
        if let heading { svg += "<text class=\"title\" x=\"0\" y=\"18\">\(MermaidMap.escape(MermaidMap.cut(heading)))</text>" }
        // Ticks.
        var ticks: [DayNumber] = []
        var day = first
        while day < last {
            let c = day.civil
            let isTick = perDay == 24 ? day.weekday == 1 : perDay == 6 ? c.day == 1 : (c.day == 1 && (c.month - 1) % 3 == 0)
            if isTick { ticks.append(day) }
            day = day + 1
        }
        if ticks.count > 120 { ticks = stride(from: 0, to: ticks.count, by: ticks.count / 120 + 1).map { ticks[$0] } }
        for tick in ticks {
            let c = tick.civil
            let label = perDay == 24 ? String(format: "%02d-%02d", c.month, c.day) : String(format: "%04d-%02d", c.year, c.month)
            svg += "<path class=\"tick\" d=\"M\(n(x(tick))) \(n(top + axisHeight - 6))V\(n(height - 8))\"/>"
            svg += "<text class=\"axis\" x=\"\(n(x(tick) + 3))\" y=\"\(n(top + 16))\">\(label)</text>"
        }
        for row in rows {
            let task = map.tasks[row.index]
            if row.kind == "section" {
                let section = (task.section ?? "").replacingOccurrences(of: "\n", with: " ")
                let shown = MermaidMap.cut(section)
                let tip = shown == section ? "" : "<title>\(MermaidMap.escape(section))</title>"
                svg += "<text class=\"section\" x=\"0\" y=\"\(n(row.y + 17))\">\(tip)\(MermaidMap.escape(shown))</text>"
                continue
            }
            let barY = row.y + 5, barH = rowHeight - 10
            var status = task.done ? "done" : task.active ? "active" : "planned"
            if task.critical { status += " crit" }
            var shape: String
            if task.milestone {
                let mid = Double(task.start.value + task.end.value) / 2
                let cx = chartX + (mid - Double(first.value)) * perDay, cy = barY + barH / 2, r = barH / 2 + 1
                shape = "<path d=\"M\(n(cx)) \(n(cy - r))L\(n(cx + r)) \(n(cy))L\(n(cx)) \(n(cy + r))L\(n(cx - r)) \(n(cy))Z\"/>"
            } else {
                let bx = x(task.start), bw = max(2, x(task.end) - bx)
                shape = "<rect x=\"\(n(bx))\" y=\"\(n(barY))\" width=\"\(n(bw))\" height=\"\(n(barH))\" rx=\"3\"/>"
                if task.critical { shape += "<rect class=\"edge\" x=\"\(n(bx))\" y=\"\(n(barY))\" width=\"3\" height=\"\(n(barH))\"/>" }
            }
            let dates = task.start.iso + " – " + (task.end + -1).iso
            let tip = "<title>\(MermaidMap.escape(task.label + " · " + dates))</title>"
            let text = "<text class=\"label\" x=\"8\" y=\"\(n(row.y + 17))\">\(MermaidMap.escape(shownLabels[row.index]))</text>"
            let group = "<g class=\"task \(status)\(task.milestone ? " milestone" : "")\">\(tip)\(text)\(shape)</g>"
            if let href = task.action.map({ MapAction.href($0, nonce: context.actionNonce) }) ?? MermaidMap.issueURL(task.issue, context: context) {
                svg += "<a href=\"\(MermaidMap.escape(href))\">\(group)</a>"
            } else {
                svg += group
            }
        }
        if map.showsToday, context.today >= first, context.today < last {
            svg += "<path class=\"today\" d=\"M\(n(x(context.today))) \(n(top + axisHeight - 6))V\(n(height - 8))\"/>"
        }
        let name = map.accTitle ?? heading ?? "Roadmap"
        let description = map.accDescr.map { "<desc>\(MermaidMap.escape($0))</desc>" } ?? ""
        return "<figure class=\"cmds-map gantt\">"
            + "<svg xmlns=\"http://www.w3.org/2000/svg\" role=\"img\" viewBox=\"0 0 \(n(width)) \(n(height))\" width=\"\(n(width))\" height=\"\(n(height))\">"
            + "<title>\(MermaidMap.escape(name))</title>\(description)\(svg)</svg>"
            + "<div class=\"cmds-map-text\">\(twin(map, context: context))</div></figure>\n"
    }

    /// The hidden text twin: one table row per task with its full label, section, dates and status.
    static func twin(_ map: Roadmap, context: MermaidMap.Context) -> String {
        var html = "<table><thead><tr><th>Task</th><th>Section</th><th>Start</th><th>End</th><th>Status</th></tr></thead><tbody>"
        for task in map.tasks {
            var status = [String]()
            if task.done { status.append("done") }
            if task.active { status.append("active") }
            if task.critical { status.append("critical") }
            if task.milestone { status.append("milestone") }
            let label = MermaidMap.escape(task.label.replacingOccurrences(of: "\n", with: " "))
            let cell = (task.action.map({ MapAction.href($0, nonce: context.actionNonce) }) ?? MermaidMap.issueURL(task.issue, context: context)).map { "<a href=\"\(MermaidMap.escape($0))\">\(label)</a>" } ?? label
            html += "<tr><td>\(cell)</td><td>\(MermaidMap.escape(task.section ?? ""))</td><td>\(task.start.iso)</td>"
                + "<td>\((task.end + -1).iso)</td><td>\(status.isEmpty ? "planned" : status.joined(separator: ", "))</td></tr>"
        }
        return html + "</tbody></table>"
    }
}
