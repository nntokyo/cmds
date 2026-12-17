import Foundation

/// The team board as a Mermaid `mindmap` block (#852, maps-detail.md Phase 2 "TeamMapSource"): team → group → pane →
/// its open orders. Nothing read from pane text is used (members are taken `withoutPaneText`, and only ids, tags,
/// kinds, states and minutes are written). Workspace and group names only when `names` is true (the user's setting
/// "Show agents the panes' last lines"); otherwise workspaces are their ids and groups are numbered.
public enum TeamMapSource {
    public struct Failure: Error, Equatable, CustomStringConvertible, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var description: String { message }
    }

    public struct Output: Equatable, Sendable {
        public var lines: [String]
        /// Nodes written.
        public var items: Int
        public var tooLargeToPreview: Bool { items > MermaidMap.maxItemsPerDocument }
    }

    /// `12m`, `3h 05m`; `0m` under a minute.
    static func minutes(from since: Date, to now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(since) / 60))
        return total < 60 ? "\(total)m" : String(format: "%dh %02dm", total / 60, total % 60)
    }

    public static func write(_ board: TeamBoardInfo, orders: [TeamOrder], names: Bool) -> Result<Output, Failure> {
        let members = board.members.map(\.withoutPaneText)
        guard !members.isEmpty else { return .failure(Failure("no panes on the team board")) }
        // Groups in the order of their first member; members without a group last.
        var groups: [String?] = []
        for member in members where !groups.contains(member.group) { groups.append(member.group) }
        if let none = groups.firstIndex(of: nil) { groups.append(groups.remove(at: none)) }
        let open = Dictionary(grouping: orders.filter { $0.outcome == .waiting || $0.checkOpen }, by: \.toPane)

        var lines = ["```mermaid", "mindmap", "  team"]
        var items = 1
        var numbered = 0
        for group in groups {
            let groupLabel: String
            if let group {
                numbered += 1
                groupLabel = names ? MermaidText.label(group, limit: 60, fallback: "group \(numbered)", keywords: MermaidText.mindmapKeywords)
                    : "group \(numbered)"
            } else {
                groupLabel = "no group"
            }
            lines.append("    " + groupLabel)
            items += 1
            for member in members where member.group == group {
                var parts = [MermaidText.label(member.pane, limit: 20, fallback: "pane")]
                if let tag = member.tag, !tag.isEmpty { parts.append(MermaidText.label(tag, limit: 40)) }
                parts.append(MermaidText.label(names ? member.workspaceTitle : member.workspace, limit: 40, fallback: "workspace"))
                parts.append(MermaidText.label(member.kind.rawValue, limit: 20))
                let state = MermaidText.label(member.stateLabel, limit: 40)
                parts.append(member.isSelf ? state : state + " " + minutes(from: member.since, to: board.at))
                lines.append("      " + parts.joined(separator: " · "))
                items += 1
                // Simulators and emulators it uses (#861): their names only with `names`.
                for (index, device) in (member.devices ?? []).enumerated() {
                    let label = names ? MermaidText.label(device, limit: 40, fallback: "device \(index + 1)", keywords: MermaidText.mindmapKeywords)
                        : "device \(index + 1)"
                    lines.append("        device · " + label)
                    items += 1
                }
                for order in (open[member.pane] ?? []).sorted(by: { $0.queuedAt < $1.queuedAt }) {
                    var text = MermaidText.label(order.id, limit: 20, fallback: "order") + " · " + order.outcome.rawValue
                    if order.checkOpen, let at = order.checkAt { text += at > board.at ? " · check in " + minutes(from: board.at, to: at) : " · check due" }
                    lines.append("        " + text)
                    items += 1
                }
            }
        }
        lines.append("```")

        // What was written must read back as written.
        let inner = Array(lines.dropFirst().dropLast())
        guard let prepared = MermaidMap.prepare(inner, firstLine: 2), prepared.kind == .mindmap else {
            return .failure(Failure("the team map did not read back (no mindmap)"))
        }
        switch MindMap.parse(prepared.lines, limit: Int.max) {
        case .failure(let failure):
            return .failure(Failure("the team map did not read back: \(failure)"))
        case .success(let map):
            guard map.nodes.count == items else { return .failure(Failure("the team map did not read back with every node")) }
        }
        return .success(Output(lines: lines, items: items))
    }
}
