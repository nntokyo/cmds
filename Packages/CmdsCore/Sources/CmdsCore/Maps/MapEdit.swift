import Foundation

/// Small edits to the maps in a Markdown file (#852 phase 3, maps-detail.md "Phase 3: small edits"):
/// `cmds map add FILE --under LABEL TEXT` adds a node to a ```mermaid mindmap, `cmds map done FILE ID` marks a gantt
/// task done. Matches are exact and must be unique; every edit is read back with the preview's own readers before it
/// is written.
public enum MapEdit {
    public struct Failure: Error, Equatable, CustomStringConvertible, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    /// A ```mermaid (or ~~~mermaid) block: its inner lines' indices in the file (0-based).
    struct Block {
        var inner: Range<Int>
    }

    /// The Mermaid blocks of `lines`, as CommonMark fences: up to 3 spaces, 3 or more ` or ~, the info string's first
    /// word `mermaid`; closed by the same character, at least as many, and nothing else.
    static func mermaidBlocks(_ lines: [String]) -> [Block] {
        var blocks: [Block] = []
        var open: (character: Character, count: Int, start: Int, mermaid: Bool)?
        for (i, raw) in lines.enumerated() {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let indent = line.prefix { $0 == " " }.count
            guard indent <= 3 else { continue }
            let rest = line.dropFirst(indent)
            if let fence = open {
                let run = rest.prefix { $0 == fence.character }.count
                if run >= fence.count, rest.dropFirst(run).allSatisfy({ $0 == " " || $0 == "\t" }) {
                    if fence.mermaid { blocks.append(Block(inner: (fence.start + 1)..<i)) }
                    open = nil
                }
                continue
            }
            guard let first = rest.first, first == "`" || first == "~" else { continue }
            let run = rest.prefix { $0 == first }.count
            let info = rest.dropFirst(run).trimmingCharacters(in: .whitespaces)
            guard run >= 3, first == "~" || !info.contains("`") else { continue }
            let word = info.split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init) ?? ""
            open = (first, run, i, word.lowercased() == "mermaid")
        }
        return blocks
    }

    private static func strip(_ line: String) -> String { line.hasSuffix("\r") ? String(line.dropLast()) : line }

    /// `text` with a node `label` added as the last child of the mindmap node whose label is exactly `under`
    /// (decoded as the preview shows it), indented 2 more (a tab more where the map uses tabs).
    public static func addNode(in text: String, under: String, label: String) -> Result<String, Failure> {
        var lines = text.components(separatedBy: "\n")
        let eol = text.contains("\r\n") ? "\r" : ""
        var matches: [(node: MindMap.Node, map: MindMap)] = []
        var maps = 0
        for block in mermaidBlocks(lines) {
            let raw = lines[block.inner].map(strip)
            guard let prepared = MermaidMap.prepare(raw, firstLine: block.inner.lowerBound + 1), prepared.kind == .mindmap else { continue }
            maps += 1
            switch MindMap.parse(prepared.lines, limit: Int.max) {
            case .failure(let failure):
                return .failure(Failure("the mindmap at line \(block.inner.lowerBound) cannot be read: \(failure)"))
            case .success(let map):
                matches += map.nodes.filter { $0.label == under }.map { ($0, map) }
            }
        }
        guard maps > 0 else { return .failure(Failure("no ```mermaid mindmap in the file")) }
        guard let match = matches.first else { return .failure(Failure("no node labelled “\(under)”")) }
        guard matches.count == 1 else {
            return .failure(Failure("“\(under)” is the label of several nodes (lines \(matches.map { String($0.node.line) }.joined(separator: ", "))); rename one first"))
        }
        // After the node's last descendant.
        var last = match.node.line
        var pending = match.node.children
        while let child = pending.popLast() {
            last = max(last, match.map.nodes[child].line)
            pending += match.map.nodes[child].children
        }
        let parentLine = strip(lines[match.node.line - 1])
        let leading = String(parentLine.prefix { $0.isWhitespace && !$0.isNewline })
        let indent = leading + (leading.contains("\t") ? "\t" : "  ")
        let written = MermaidText.label(label, limit: 200, keywords: MermaidText.mindmapKeywords)
        lines.insert(indent + written + eol, at: last)
        let result = lines.joined(separator: "\n")
        // Read back: one node more, under the same parent label.
        guard case .success(let after) = readMindmap(result, containing: last + 1),
              let added = after.nodes.first(where: { $0.line == last + 1 }), let parent = added.parent,
              after.nodes[parent].label == under else {
            return .failure(Failure("the edited mindmap did not read back; nothing was written"))
        }
        return .success(result)
    }

    private static func readMindmap(_ text: String, containing line: Int) -> Result<MindMap, Failure> {
        let lines = text.components(separatedBy: "\n")
        for block in mermaidBlocks(lines) where block.inner.contains(line - 1) {
            guard let prepared = MermaidMap.prepare(lines[block.inner].map(strip), firstLine: block.inner.lowerBound + 1),
                  prepared.kind == .mindmap, case .success(let map) = MindMap.parse(prepared.lines, limit: Int.max) else { break }
            return .success(map)
        }
        return .failure(Failure("not read"))
    }

    /// `text` with the gantt task whose id is `id` tagged `done`; nil when it already is.
    public static func markDone(in text: String, id: String) -> Result<String?, Failure> {
        var lines = text.components(separatedBy: "\n")
        var matches: [Roadmap.Task] = []
        var charts = 0
        for block in mermaidBlocks(lines) {
            guard let prepared = MermaidMap.prepare(lines[block.inner].map(strip), firstLine: block.inner.lowerBound + 1),
                  prepared.kind == .gantt else { continue }
            charts += 1
            switch Roadmap.parse(prepared.lines, limit: Int.max) {
            case .failure(let failure):
                return .failure(Failure("the gantt chart at line \(block.inner.lowerBound) cannot be read: \(failure)"))
            case .success(let map):
                matches += map.tasks.filter { $0.id == id }
            }
        }
        guard charts > 0 else { return .failure(Failure("no ```mermaid gantt chart in the file")) }
        guard let task = matches.first else { return .failure(Failure("no task with the id “\(id)” (ids are the value before the start date)")) }
        guard matches.count == 1 else {
            return .failure(Failure("several tasks have the id “\(id)” (lines \(matches.map { String($0.line) }.joined(separator: ", ")))"))
        }
        if task.done { return .success(nil) }
        let line = lines[task.line - 1]
        guard let colon = line.firstIndex(of: ":") else { return .failure(Failure("line \(task.line) has no “:”")) }
        let after = line[line.index(after: colon)...]
        let spaces = after.prefix { $0 == " " || $0 == "\t" }
        lines[task.line - 1] = String(line[...colon]) + (spaces.isEmpty ? "" : String(spaces)) + "done, " + after.dropFirst(spaces.count)
        let result = lines.joined(separator: "\n")
        // Read back: the same task, now done, every date as before.
        let check = result.components(separatedBy: "\n")
        for block in mermaidBlocks(check) where block.inner.contains(task.line - 1) {
            if let prepared = MermaidMap.prepare(check[block.inner].map(strip), firstLine: block.inner.lowerBound + 1),
               case .success(let map) = Roadmap.parse(prepared.lines, limit: Int.max),
               let edited = map.tasks.first(where: { $0.line == task.line }),
               edited.done, edited.id == id, edited.start == task.start, edited.end == task.end {
                return .success(result)
            }
        }
        return .failure(Failure("the edited chart did not read back; nothing was written"))
    }
}
