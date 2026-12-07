import Foundation
import CmdsCore

/// Named workspace groups and reordering (#525). The order and the groups change only here (and through
/// `moveWorkspace` / `insertWorkspace`), always through `WorkspaceGrouping`, so a group's members stay next to each
/// other in `workspaces`. Every change emits `.workspaces` (saved with the session, sent to the API and the phone).
extension AppController {
    var groupOf: [String: String] {
        Dictionary(uniqueKeysWithValues: workspaces.compactMap { workspace in workspace.group.map { (workspace.id, $0) } })
    }

    /// The groups in sidebar order with their members.
    var workspaceGroups: [(name: String, members: [String])] {
        WorkspaceGrouping.groups(workspaces.map(\.id), groupOf: groupOf)
    }

    func isCollapsed(_ workspace: Workspace) -> Bool {
        workspace.group.map(collapsedGroups.contains) ?? false
    }

    /// Puts the workspaces in `order` with the groups `groupOf` (ids not in `order` keep their place at the end).
    func applyOrder(_ order: [String], groupOf: [String: String]) {
        var byID = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        var result: [Workspace] = order.compactMap { byID.removeValue(forKey: $0) }
        result += workspaces.filter { byID[$0.id] != nil }
        for workspace in result { workspace.group = groupOf[workspace.id] }
        replaceWorkspaceOrder(result)
        normalizeGroups()
    }

    /// Members together; collapsed names of groups that are gone forgotten. No emit.
    func normalizeGroups() {
        let order = WorkspaceGrouping.normalized(workspaces.map(\.id), groupOf: groupOf)
        if order != workspaces.map(\.id) {
            let byID = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
            replaceWorkspaceOrder(order.compactMap { byID[$0] })
        }
        let groups = Set(workspaces.compactMap(\.group))
        collapsedGroups = collapsedGroups.filter(groups.contains)
    }

    /// A group name, or the API's invalid-params error.
    private func validName(_ raw: String) throws -> String {
        do { return try WorkspaceGrouping.validatedName(raw) } catch let error as WorkspaceGrouping.InvalidName {
            throw RPCError.invalidParams(error.description)
        }
    }

    private func requireGroup(_ name: String) throws -> String {
        guard workspaces.contains(where: { $0.group == name }) else { throw RPCError.notFound("no group named \(name)") }
        return name
    }

    /// Gives `ids` the group `name` (nil: none): Move to Group, New Group from Selection, `workspace.set_group`.
    func setGroup(_ name: String?, for ids: [String]) throws {
        let name = try name.map(validName)
        guard !ids.isEmpty else { throw RPCError.invalidParams("no workspaces given") }
        let resolved = try ids.map { try resolveWorkspace($0).id }
        // A new group starts open (a collapsed name could be left from a group that is gone).
        if let name, !workspaces.contains(where: { $0.group == name }) { collapsedGroups.remove(name) }
        let result = WorkspaceGrouping.setGroup(name, for: resolved, order: workspaces.map(\.id), groupOf: groupOf)
        applyOrder(result.order, groupOf: result.groupOf)
        emit(.workspaces)
    }

    func renameGroup(_ name: String, to newName: String) throws {
        let name = try requireGroup(name)
        let newName = try validName(newName)
        guard newName != name else { return }
        guard !workspaces.contains(where: { $0.group == newName }) else {
            throw RPCError.invalidParams("a group named \(newName) exists already")
        }
        for workspace in workspaces where workspace.group == name { workspace.group = newName }
        if collapsedGroups.remove(name) != nil { collapsedGroups.insert(newName) }
        emit(.workspaces)
    }

    /// Ungroup: its workspaces stay where they are, without a group.
    func removeGroup(_ name: String) throws {
        let name = try requireGroup(name)
        for workspace in workspaces where workspace.group == name { workspace.group = nil }
        collapsedGroups.remove(name)
        emit(.workspaces)
    }

    /// Collapses or expands a group. Collapsing the selected workspace's group hides its row; the selection stays
    /// (its header is marked) until another workspace is chosen.
    func setGroup(_ name: String, collapsed: Bool) throws {
        let name = try requireGroup(name)
        guard collapsed != collapsedGroups.contains(name) else { return }
        if collapsed { collapsedGroups.insert(name) } else { collapsedGroups.remove(name) }
        emit(.workspaces)
    }

    /// Workspace › Move Up / Move Down (`WorkspaceGrouping.step`). False when it cannot move further.
    @discardableResult
    func stepWorkspace(id: String?, by delta: Int) throws -> Bool {
        let workspace = try resolveWorkspace(id)
        guard let result = WorkspaceGrouping.step(workspace.id, by: delta, order: workspaces.map(\.id), groupOf: groupOf)
        else { return false }
        applyOrder(result.order, groupOf: result.groupOf)
        emit(.workspaces)
        return true
    }

    /// Moves a whole group one step up or down. False at the top or bottom.
    @discardableResult
    func stepGroup(_ name: String, by delta: Int) throws -> Bool {
        let name = try requireGroup(name)
        guard let order = WorkspaceGrouping.stepGroup(name, by: delta, order: workspaces.map(\.id), groupOf: groupOf)
        else { return false }
        applyOrder(order, groupOf: groupOf)
        emit(.workspaces)
        return true
    }

    /// A drop in the sidebar (`WorkspaceGrouping.drop`).
    func dropWorkspaces(_ ids: [String], on target: WorkspaceGrouping.DropTarget, keepGroups: Bool) {
        let result = WorkspaceGrouping.drop(ids, on: target, order: workspaces.map(\.id), groupOf: groupOf,
                                            collapsed: collapsedGroups, keepGroups: keepGroups)
        applyOrder(result.order, groupOf: result.groupOf)
        emit(.workspaces)
    }

    /// Make Groups from Projects: the ungrouped workspaces of each project (`projectOf`: its key, e.g. the
    /// repository path, and title) with two or more of them, or one when a group of that title exists, join a group
    /// named after the project. Projects sharing a title get their key's last folders added. Returns how many groups
    /// were made or joined.
    @discardableResult
    func makeGroupsFromProjects(_ projectOf: (Workspace) -> (key: String, title: String)?) -> Int {
        var members: [String: [String]] = [:]
        var titles: [String: String] = [:]
        for workspace in workspaces where workspace.group == nil {
            guard let project = projectOf(workspace) else { continue }
            members[project.key, default: []].append(workspace.id)
            titles[project.key] = project.title
        }
        // Same title, different projects (two "api" folders): "api (work)", "api (personal)".
        var names: [String: String] = [:]
        for (key, title) in titles {
            let clash = titles.contains { $0.key != key && $0.value == title }
            let parent = ((key as NSString).deletingLastPathComponent as NSString).lastPathComponent
            names[key] = (try? WorkspaceGrouping.validatedName(clash && !parent.isEmpty ? "\(title) (\(parent))" : title))
        }
        let existing = Set(workspaces.compactMap(\.group))
        var order = workspaces.map(\.id)
        var groups = groupOf
        var made = 0
        for (key, ids) in members.sorted(by: { $0.key < $1.key }) {
            guard let project = names[key], ids.count >= 2 || existing.contains(project) else { continue }
            let result = WorkspaceGrouping.setGroup(project, for: ids, order: order, groupOf: groups)
            (order, groups) = (result.order, result.groupOf)
            made += 1
        }
        guard made > 0 else { return 0 }
        applyOrder(order, groupOf: groups)
        emit(.workspaces)
        return made
    }

    /// Shows a group's workspaces (#543): side by side in the tiled view (the first `TileLayout.maxTiles`), or its
    /// only workspace. `active` (a member) gets the keyboard, else the selected workspace when it is a member, else
    /// the first. Clicking a group's header in the sidebar, the command palette and `cmds group show` use it. The group
    /// is expanded in the sidebar (its tiles' rows show), and showing the group already shown keeps a dragged arrangement.
    func showGroup(_ name: String, active: String? = nil) throws {
        let name = try requireGroup(name)
        let members = workspaces.filter { $0.group == name }.map(\.id)
        guard let first = members.first else { throw RPCError.notFound("no such group: \(name)") }
        let alreadyShown = shownGroup == name
        collapsedGroups.remove(name)
        let keyboard = active.flatMap { members.contains($0) ? $0 : nil }
            ?? selectedWorkspaceID.flatMap { members.contains($0) ? $0 : nil } ?? first
        if members.count == 1 {
            if isTiling { try setTiling(.off, active: first) } else { try selectWorkspace(id: first) }
        } else {
            try setTiling(.selected(members), active: keyboard, keepArrangement: alreadyShown)
        }
    }

    /// The group whose workspaces the tiled view shows, exactly (nil when tiling something else).
    var shownGroup: String? {
        // Closed workspaces may stay in the tile set: only the open ones count.
        guard isTiling, case .selected(let all) = tileMode else { return nil }
        let ids = all.filter { workspace(id: $0) != nil }
        guard let group = ids.first.flatMap({ workspace(id: $0)?.group }) else { return nil }
        let members = workspaces.filter { $0.group == group }.map(\.id)
        return Set(members) == Set(ids) ? group : nil
    }

    /// `workspace.groups`: the groups in order with their members and whether collapsed.
    func groupInfos() -> [WorkspaceGroupInfo] {
        workspaceGroups.map { WorkspaceGroupInfo(name: $0.name, collapsed: collapsedGroups.contains($0.name), workspaces: $0.members) }
    }
}
