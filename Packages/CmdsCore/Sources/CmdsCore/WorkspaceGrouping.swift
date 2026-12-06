import Foundation

/// Named workspace groups in the sidebar (#525): each workspace has at most one group (by name) and a group can be
/// collapsed. Members of a group stay contiguous in the workspace order, so everything that uses that order
/// (⌘1…9, next/previous, `cmds select N`, tiling, the phone) agrees with what the sidebar shows. Groups have no
/// existence of their own: a group is its members, in the place of its first one; one left empty is gone.
///
/// Pure functions over workspace ids, so the app's sidebar and API share them and tests need no app.
public enum WorkspaceGrouping {
    public static let maxNameLength = 60

    public struct InvalidName: Error, CustomStringConvertible {
        public let description: String
    }

    /// A group name as given: trimmed, not empty, at most `maxNameLength` characters, no control characters.
    public static func validatedName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw InvalidName(description: "a group needs a name") }
        guard name.count <= maxNameLength else {
            throw InvalidName(description: "a group name has at most \(maxNameLength) characters")
        }
        // Characters can hold any number of combining marks: the scalars are capped too.
        guard name.unicodeScalars.count <= maxNameLength * 4 else {
            throw InvalidName(description: "a group name has at most \(maxNameLength) characters")
        }
        // Control and format characters (also bidi overrides and zero-width ones) and line or paragraph separators.
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\u{2028}\u{2029}"))
        guard !name.unicodeScalars.contains(where: { forbidden.contains($0) }) else {
            throw InvalidName(description: "a group name cannot contain control characters")
        }
        return name
    }

    /// `order` with each group's members gathered at the place of its first member (their order kept); workspaces
    /// without a group stay where they are.
    public static func normalized(_ order: [String], groupOf: [String: String]) -> [String] {
        var members: [String: [String]] = [:]
        for id in order { if let group = groupOf[id] { members[group, default: []].append(id) } }
        var result: [String] = []
        var placed = Set<String>()
        for id in order {
            guard let group = groupOf[id] else { result.append(id); continue }
            guard placed.insert(group).inserted else { continue }
            result += members[group] ?? []
        }
        return result
    }

    /// The groups in sidebar order, each with its members.
    public static func groups(_ order: [String], groupOf: [String: String]) -> [(name: String, members: [String])] {
        var result: [(name: String, members: [String])] = []
        for id in normalized(order, groupOf: groupOf) {
            guard let group = groupOf[id] else { continue }
            if result.last?.name == group { result[result.count - 1].members.append(id) } else { result.append((group, [id])) }
        }
        return result
    }

    /// A sidebar row: a group's header or a workspace.
    public enum Entry: Equatable, Sendable {
        case header(String)
        case workspace(String)

        public var workspaceID: String? {
            if case .workspace(let id) = self { return id }
            return nil
        }
    }

    /// The sidebar rows for `order` (normalized): a header before each group's members, which are left out while
    /// the group is collapsed.
    public static func entries(_ order: [String], groupOf: [String: String], collapsed: Set<String>) -> [Entry] {
        var result: [Entry] = []
        var current: String?
        for id in normalized(order, groupOf: groupOf) {
            let group = groupOf[id]
            if let group, group != current { result.append(.header(group)) }
            current = group
            if let group, collapsed.contains(group) { continue }
            result.append(.workspace(id))
        }
        return result
    }

    /// Where a drop of `moving` lands.
    public enum DropTarget: Equatable, Sendable {
        /// The gap before `entries[row]` (`entries.count`: the end).
        case gap(Int)
        /// On a group's header: join it, after its last member.
        case header(String)
    }

    /// The order and groups after dropping the workspaces `moving` (in their current order) on `target` in the rows
    /// `entries(order, groupOf:collapsed:)`.
    ///
    /// - A gap inside a group (between two of its rows, or right after its open header) joins that group; a gap at a
    ///   group's edge, below a collapsed group or among ungrouped rows leaves the moved workspaces without a group;
    ///   a header joins its group.
    /// - `keepGroups`: a whole group was dragged by its header: the workspaces keep their group and only move
    ///   (a gap inside another group puts them after it).
    public static func drop(_ moving: [String], on target: DropTarget, order: [String], groupOf: [String: String],
                            collapsed: Set<String>, keepGroups: Bool = false) -> (order: [String], groupOf: [String: String]) {
        let order = normalized(order, groupOf: groupOf)
        let movingSet = Set(moving)
        let moved = order.filter(movingSet.contains)
        guard !moved.isEmpty else { return (order, groupOf) }
        let rows = entries(order, groupOf: groupOf, collapsed: collapsed)
        var rest = order.filter { !movingSet.contains($0) }
        var groups = groupOf
        let joined: String?
        var insertAt: Int
        // Groups that keep a member when the moved workspaces are taken out: a header whose members all move is
        // their own and counts as nothing (dropping a group or a sole member next to its header stays in place).
        let remaining = Set(rest.compactMap { groupOf[$0] })
        /// Where `group` was, in `rest` (for a group that has no member left there).
        func placeOf(_ group: String) -> Int {
            let first = order.firstIndex { groupOf[$0] == group } ?? order.count
            return order[..<first].filter { !movingSet.contains($0) }.count
        }

        switch target {
        case .header(let group):
            joined = group
            let last = rest.lastIndex { groupOf[$0] == group }
            insertAt = last.map { $0 + 1 } ?? placeOf(group)
        case .gap(let gap):
            let gap = max(0, min(gap, rows.count))
            // The rows around the gap, not counting the moved workspaces' own rows and headers left empty.
            func counts(_ entry: Entry) -> Bool {
                switch entry {
                case .workspace(let id): return !movingSet.contains(id)
                case .header(let group): return remaining.contains(group)
                }
            }
            let before = rows[..<gap].last(where: counts)
            let after = rows[gap...].first(where: counts)
            switch before {
            case .header(let group)? where collapsed.contains(group):
                // Below a collapsed group's header is below the group: after its members, without a group.
                joined = nil
                insertAt = (rest.lastIndex { groupOf[$0] == group } ?? -1) + 1
            case .header(let group)?:
                // Right after an open group's header: first in that group.
                joined = group
                insertAt = rest.firstIndex { groupOf[$0] == group } ?? rest.count
            case .workspace(let id)?:
                let group = groupOf[id]
                if let group, case .workspace(let next)? = after, groupOf[next] == group {
                    joined = group
                } else {
                    joined = nil
                }
                // After the last workspace of the row before: for a collapsed group's header that is its last member.
                insertAt = (rest.firstIndex(of: id) ?? rest.count - 1) + 1
            case nil:
                joined = nil
                insertAt = 0
            }
            // Right under the header of their own group, which has no other member: they stay as they are.
            if !keepGroups, gap > 0, case .header(let own) = rows[gap - 1], !remaining.contains(own),
               moved.allSatisfy({ groupOf[$0] == own }) {
                return (order, groupOf)
            }
        }

        if keepGroups {
            // Not inside another group: after the group the place falls in.
            if insertAt > 0, insertAt < rest.count, let group = groupOf[rest[insertAt - 1]], groupOf[rest[insertAt]] == group,
               !moved.contains(where: { groupOf[$0] == group }) {
                insertAt = (rest.lastIndex { groupOf[$0] == group } ?? insertAt - 1) + 1
            }
        } else {
            for id in moved { groups[id] = joined }
        }
        rest.insert(contentsOf: moved, at: min(insertAt, rest.count))
        return (normalized(rest, groupOf: groups), groups)
    }

    /// The order after giving `ids` the group `name` (nil: no group). Workspaces joining a group move after its last
    /// member; a new group takes the place of the first of `ids`; leaving a group moves a workspace after it.
    public static func setGroup(_ name: String?, for ids: [String], order: [String],
                                groupOf: [String: String]) -> (order: [String], groupOf: [String: String]) {
        let order = normalized(order, groupOf: groupOf)
        // Those already in the group stay where they are.
        let set = Set(ids.filter { groupOf[$0] != name || name == nil && groupOf[$0] != nil })
        let moving = order.filter(set.contains)
        guard !moving.isEmpty else { return (order, groupOf) }
        var groups = groupOf
        var rest = order.filter { !set.contains($0) }
        let insertAt: Int
        if let name, let last = rest.lastIndex(where: { groupOf[$0] == name }) {
            insertAt = last + 1
        } else {
            // Where the first of them was; when that falls inside a group (they leave it), after that group.
            let first = order.firstIndex(of: moving[0]) ?? 0
            var at = order[..<first].filter { !set.contains($0) }.count
            if at > 0, at < rest.count, let group = groupOf[rest[at - 1]], groupOf[rest[at]] == group {
                at = (rest.lastIndex { groupOf[$0] == group } ?? at - 1) + 1
            }
            insertAt = at
        }
        for id in moving { groups[id] = name }
        rest.insert(contentsOf: moving, at: insertAt)
        return (normalized(rest, groupOf: groups), groups)
    }

    /// Workspace › Move Up / Move Down: one step in the sidebar. Inside a group it swaps with the next member; past
    /// the group's edge it leaves the group (just outside it). Without a group it steps over a whole group (Move to
    /// Group joins one). Nil when it cannot move further.
    public static func step(_ id: String, by delta: Int, order: [String],
                            groupOf: [String: String]) -> (order: [String], groupOf: [String: String])? {
        var order = normalized(order, groupOf: groupOf)
        guard delta == 1 || delta == -1, let index = order.firstIndex(of: id) else { return nil }
        var groups = groupOf
        let target = index + delta
        if let group = groupOf[id] {
            guard order.indices.contains(target), groupOf[order[target]] == group else {
                // At the edge: out of the group, just outside it.
                groups[id] = nil
                order.remove(at: index)
                let members = order.indices.filter { groupOf[order[$0]] == group && order[$0] != id }
                let at = delta == -1 ? (members.first ?? index) : (members.last.map { $0 + 1 } ?? index)
                order.insert(id, at: at)
                return (normalized(order, groupOf: groups), groups)
            }
            order.swapAt(index, target)
            return (order, groups)
        }
        guard order.indices.contains(target) else { return nil }
        if let other = groupOf[order[target]] {
            // Over the whole neighbouring group.
            order.remove(at: index)
            let members = order.indices.filter { groupOf[order[$0]] == other }
            let at = delta == -1 ? (members.first ?? 0) : ((members.last ?? order.count - 1) + 1)
            order.insert(id, at: at)
            return (order, groups)
        }
        order.swapAt(index, target)
        return (order, groups)
    }

    /// Moves a whole group one step: over the neighbouring workspace or group. Nil at the top or bottom.
    public static func stepGroup(_ name: String, by delta: Int, order: [String], groupOf: [String: String]) -> [String]? {
        let order = normalized(order, groupOf: groupOf)
        let indices = order.indices.filter { groupOf[order[$0]] == name }
        guard delta == 1 || delta == -1, let first = indices.first, let last = indices.last else { return nil }
        let members = Array(order[first...last])
        var rest = order
        rest.removeSubrange(first...last)
        let neighbour = delta == -1 ? first - 1 : first  // in `rest`
        guard rest.indices.contains(neighbour) else { return nil }
        let at: Int
        if let other = groupOf[rest[neighbour]] {
            let span = rest.indices.filter { groupOf[rest[$0]] == other }
            at = delta == -1 ? span.first! : span.last! + 1
        } else {
            at = delta == -1 ? neighbour : neighbour + 1
        }
        rest.insert(contentsOf: members, at: at)
        return rest
    }

    /// `workspace.move` with an index, and reordering in the compact rail (rows without headers): `id` goes to
    /// `index` of the order. It joins the group around it (between two members), keeps its own group when it lands
    /// beside a member of it, else leaves it; so moving up or down is symmetric and groups stay together.
    public static func move(_ id: String, to index: Int, order: [String],
                            groupOf: [String: String]) -> (order: [String], groupOf: [String: String]) {
        var rest = normalized(order, groupOf: groupOf)
        guard let from = rest.firstIndex(of: id) else { return (rest, groupOf) }
        rest.remove(at: from)
        let at = max(0, min(index, rest.count))
        let previous = at > 0 ? groupOf[rest[at - 1]] : nil
        let next = at < rest.count ? groupOf[rest[at]] : nil
        let own = groupOf[id]
        var groups = groupOf
        if let previous, previous == next {
            groups[id] = previous
        } else if let own, own == previous || own == next {
            groups[id] = own
        } else {
            groups[id] = nil
        }
        rest.insert(id, at: at)
        return (normalized(rest, groupOf: groups), groups)
    }

    /// The phone's workspace list (#529): the Mac's list cut into runs, a group's members (contiguous) under its
    /// name, workspaces without a group in runs of their own (no header).
    /// A blank name (from a Mac that sent one) counts as no group.
    public static func sections(_ workspaces: [WorkspaceInfo]) -> [Section] {
        var result: [Section] = []
        for workspace in workspaces {
            let group = workspace.group.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            if let last = result.last, last.group == group {
                result[result.count - 1].workspaces.append(workspace)
            } else {
                result.append(Section(group: group, workspaces: [workspace]))
            }
        }
        return result
    }

    /// A run of the phone's list: a group's members, or workspaces without a group.
    public struct Section: Sendable {
        public var group: String?
        public var workspaces: [WorkspaceInfo]
        /// Stable while the group and its first member stay (workspace ids are unique).
        public var id: String { "\(group ?? "")|\(workspaces.first?.id ?? "")" }
    }
}
