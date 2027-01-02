import AppKit
import CmdsCore

/// One thing the command palette (⇧⌘P) can find and run.
@MainActor
struct CommandPaletteItem {
    enum Kind: String {
        case workspace, pane, command, session, port
        /// A workspace group (#543): shows its workspaces side by side.
        case group
        /// A line of a terminal's scrollback (Find in All Terminals).
        case line
        /// A file of the project, a line of one, and a word about the search (Find in Project, #1368).
        case file, text, note

        var label: String {
            switch self {
            case .workspace: String(localized: "Workspace")
            case .group: String(localized: "Group", comment: "command palette kind: a workspace group (#543)")
            case .pane: String(localized: "Pane")
            case .command: String(localized: "Command")
            case .session: String(localized: "Agent Session")
            case .port: String(localized: "Port")
            case .line: String(localized: "Terminal")
            case .file: String(localized: "File")
            case .text: String(localized: "Text")
            case .note: ""
            }
        }

        var symbol: String {
            switch self {
            case .workspace: "rectangle.stack"
            case .group: "square.grid.2x2"
            case .pane: "rectangle.split.2x1"
            case .command: "command"
            case .session: "clock.arrow.circlepath"
            case .port: "network"
            case .line: "terminal"
            case .file: "doc"
            case .text: "text.alignleft"
            case .note: "info.circle"
            }
        }
    }

    let kind: Kind
    let title: String
    let detail: String
    /// Key equivalent of a menu command (`⇧⌘D`), else "".
    var shortcut = ""
    let run: () -> Void
    /// Matched against the title and the detail, and against `alternates` (their English names in a localized UI).
    let candidate: FuzzyMatch.Candidate

    init(kind: Kind, title: String, detail: String, shortcut: String = "", alternates: [String] = [],
         run: @escaping () -> Void) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.shortcut = shortcut
        self.run = run
        candidate = FuzzyMatch.Candidate(detail.isEmpty ? title : "\(title) \(detail)", alternates: alternates)
    }

    /// The English names of the app's localized strings, in the language the UI runs in (none in English), so
    /// "split" also finds 右に分割 (#186).
    static let sourceTitles: SourceTitles = {
        guard let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings"),
              let table = NSDictionary(contentsOf: url) as? [String: String] else { return SourceTitles(table: [:]) }
        return SourceTitles(table: table)
    }()

    /// Between a menu command's menus (`View › Split`).
    private static let menuPathSeparator = " › "

    /// Workspaces and their panes (sidebar order), recent agent sessions, listening ports, then the enabled menu
    /// commands. Call while `window` has the keyboard: menu items are validated against its first responder.
    static func collect(controller: AppController, window: NSWindow) -> [CommandPaletteItem] {
        var items = groups(controller) + workspaces(controller) + panes(controller) + sessions(controller) + ports(controller)
        if let menu = NSApp.mainMenu { items += commands(in: menu, path: []) }
        return items
    }

    /// The sidebar's groups (#543): choosing one shows its workspaces side by side; its members' names are searched too.
    private static func groups(_ controller: AppController) -> [CommandPaletteItem] {
        controller.workspaceGroups.map { group in
            let name = group.name
            let titles = group.members.compactMap { controller.workspace(id: $0)?.displayTitle }
            let count = group.members.count == 1
                ? String(localized: "1 workspace", comment: "command palette: a group's size, one workspace (#543)")
                : String(localized: "\(group.members.count) workspaces", comment: "command palette: a group's size (#543)")
            return CommandPaletteItem(kind: .group, title: name, detail: ([count] + titles).joined(separator: " · "),
                                      alternates: ["Group \(name)", "Show Group \(name)"]) { [weak controller] in
                do { try controller?.showGroup(name) } catch { NSSound.beep() }
            }
        }
    }

    private static func workspaces(_ controller: AppController) -> [CommandPaletteItem] {
        controller.workspaces.map { workspace in
            let id = workspace.id
            // The group first (#543): typing a group's name finds its workspaces.
            let place = [workspace.group, workspace.workingDirectory?.abbreviatingHome, workspace.gitBranch].compactMap { $0 }
            return CommandPaletteItem(kind: .workspace, title: workspace.displayTitle,
                                      detail: place.joined(separator: " · ")) { [weak controller] in
                try? controller?.selectWorkspace(id: id)
            }
        }
    }

    /// Where Move to Workspace… can put `paneID` (#218): every other workspace in sidebar order, then a new workspace.
    static func moveDestinations(for paneID: String, controller: AppController) -> [CommandPaletteItem] {
        guard let pane = controller.pane(id: paneID), let own = controller.workspace(id: pane.workspaceID) else { return [] }
        var items = controller.workspaces.filter { $0 !== own }.map { workspace in
            let id = workspace.id
            let place = [workspace.group, workspace.workingDirectory?.abbreviatingHome, workspace.gitBranch].compactMap { $0 }
            return CommandPaletteItem(kind: .workspace, title: workspace.displayTitle,
                                      detail: place.joined(separator: " · ")) { [weak controller] in
                do { try controller?.movePane(paneID: paneID, toWorkspace: id) } catch { NSSound.beep() }
            }
        }
        if own.panes.count > 1 {
            items.append(CommandPaletteItem(kind: .command, title: String(localized: "New Workspace"), detail: "",
                                            alternates: ["New Workspace"]) { [weak controller] in
                controller?.movePaneToNewWorkspaceFromUI(paneID: paneID)
            })
        }
        return items
    }

    private static func panes(_ controller: AppController) -> [CommandPaletteItem] {
        controller.workspaces.flatMap { workspace in
            workspace.orderedPanes.map { pane in
                let paneID = pane.id
                let title = pane.agentTopic ?? DefaultTitle.localized(pane.title)
                // The model keeps default titles in English (DefaultTitle). Same as the shown text in English.
                let english = "\(pane.agentTopic ?? pane.title) \(workspace.displayTitle) · "
                    + sourceTitles.englishOrSame(pane.kind.label)
                return CommandPaletteItem(kind: .pane, title: title,
                                          detail: "\(workspace.group.map { "\($0) › " } ?? "")\(workspace.displayTitle) · \(pane.kind.label)",
                                          alternates: [english]) { [weak controller] in
                    try? controller?.focusPane(id: paneID)
                }
            }
        }
    }

    private static func sessions(_ controller: AppController) -> [CommandPaletteItem] {
        let now = Date()
        return controller.agentHistory.recent().map { session in
            CommandPaletteItem(kind: .session, title: RecentAgentSessionsMenu.title(session, now: now),
                               detail: session.cwd?.abbreviatingHome ?? "") { [weak controller] in
                guard let controller else { return }
                RecentAgentSessionsMenu.open(session, controller: controller)
            }
        }
    }

    private static func ports(_ controller: AppController) -> [CommandPaletteItem] {
        controller.workspaces.flatMap { workspace in
            let id = workspace.id
            return workspace.ports.map { port in
                CommandPaletteItem(kind: .port, title: "localhost:\(port)",
                                   detail: String(localized: "Open in a browser split — \(workspace.displayTitle)")) { [weak controller] in
                    controller?.openPort(port, workspaceID: id)
                }
            }
        }
    }

    /// Menu commands that would be enabled now. Skips submenus filled when they open (Recent Agent Sessions: the
    /// palette lists those sessions itself), Services, the Workspace 1–9 items (the workspaces are listed) and the
    /// palette itself.
    private static func commands(in menu: NSMenu, path: [String]) -> [CommandPaletteItem] {
        menu.update()
        var items: [CommandPaletteItem] = []
        let englishPath = path.map(sourceTitles.englishOrSame).joined(separator: menuPathSeparator)
        for item in menu.items where !item.isSeparatorItem && !item.isHidden {
            if let submenu = item.submenu {
                guard submenu.delegate == nil, submenu !== NSApp.servicesMenu else { continue }
                items += commands(in: submenu, path: path + [item.title])
                continue
            }
            guard let action = item.action, item.isEnabled, !item.isHidden || item.allowsKeyEquivalentWhenHidden,
                  action != #selector(CommandRouter.showCommandPalette(_:)),
                  action != #selector(CommandRouter.selectWorkspace(_:)) else { continue }
            let target = item.target
            let alternates = sourceTitles.english(for: item.title).map { "\($0) \(englishPath)" }
            items.append(CommandPaletteItem(kind: .command, title: item.title, detail: path.joined(separator: menuPathSeparator),
                                            shortcut: shortcut(of: item), alternates: alternates) { [weak item] in
                guard let item else { return }
                NSApp.sendAction(action, to: target, from: item)
            })
        }
        return items
    }

    /// `⌥⌘N`, `⇧⌘↩` as the menu shows them.
    static func shortcut(of item: NSMenuItem) -> String {
        let key = item.keyEquivalent
        guard !key.isEmpty else { return "" }
        var modifiers = item.keyEquivalentModifierMask
        if key.count == 1, let character = key.first, character.isUppercase { modifiers.insert(.shift) }
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        let names: [Int: String] = [NSLeftArrowFunctionKey: "←", NSRightArrowFunctionKey: "→", NSUpArrowFunctionKey: "↑",
                                    NSDownArrowFunctionKey: "↓"]
        if let scalar = key.unicodeScalars.first, let name = names[Int(scalar.value)] {
            text += name
        } else {
            switch key {
            case "\r": text += "↩"
            case "\t": text += "⇥"
            case "\u{8}", "\u{7f}": text += "⌫"
            case " ": text += String(localized: "Space")
            default: text += key.uppercased()
            }
        }
        return text
    }
}

extension PaneKind {
    /// The pane kind for the UI.
    var label: String {
        switch self {
        case .terminal: String(localized: "Terminal")
        case .browser: String(localized: "Browser")
        case .preview: String(localized: "Preview")
        case .files: String(localized: "Files")
        case .mail: String(localized: "Mail", comment: "a pane that shows mail (#1444)")
        }
    }
}
