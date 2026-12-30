import AppKit

/// Buttons for the focused pane at the right of the window's title bar (#953), so no pane command needs a shortcut.
///
/// From right to left: the … menu; the pane-opening commands (split right, split down, new tab, browser, files), always;
/// the commands of the focused pane's kind (terminal, browser or files pane) in fixed places, dimmed while they cannot
/// be used, so a button never moves under the pointer when a selection changes; and leftmost the commands that only
/// sometimes apply (resume sessions, jump to attention, show as chat, back to one workspace…), shown only then.
/// Commands the pane already shows in its own bar are left out (a browser's back, forward, reload, developer menu, file
/// watch and point button; a files pane's back, forward, up, tree, hidden files, follow and terminal buttons; a
/// preview's reload; a disconnected SSH pane's Reconnect). Menu commands without a shortcut are included.
///
/// What does not fit beside the centred window title goes to the … menu, which also holds the whole Pane menu and
/// Close Pane. Each button runs the main menu's item for its action and takes from it the title, the shortcut in the
/// tooltip (the user's own, `cmds shortcuts set`), whether it can be used and whether it is on, through the router's
/// menu validation, so the buttons never disagree with the menu.
@MainActor
final class PaneTitleButtons: NSTitlebarAccessoryViewController {
    /// What the focused pane is, for choosing the commands.
    enum Kind { case none, terminal, browser, files, preview }

    struct Command {
        let action: Selector
        let symbol: String
        /// The symbol while the command is on (Zoom), so the state is not shown by colour alone.
        var onSymbol: String? = nil
        /// The pane kinds it is offered for (empty: the pane-opening commands, always shown).
        var kinds: Set<Kind> = []
        /// Shown only while it can be used (leftmost, where its coming and going moves no other button).
        var occasional = false
        /// Dimmed unless the workspace has a second files pane (Copy / Move to Other Pane). The menu keeps them enabled
        /// so that choosing them explains how to open one.
        var needsOtherFilesPane = false
    }

    private static let any: Set<Kind> = [.terminal, .browser, .files, .preview]

    /// The occasional and per-kind commands, left to right.
    static let contextual: [Command] = [
        .init(action: #selector(CommandRouter.showSingleWorkspace(_:)), symbol: "rectangle.inset.filled", kinds: any,
              occasional: true),
        .init(action: #selector(CommandRouter.resumeAllAgentSessions(_:)), symbol: "arrow.uturn.forward.square", kinds: any,
              occasional: true),
        .init(action: #selector(CommandRouter.resumeAgentSession(_:)), symbol: "arrow.uturn.forward.circle",
              kinds: [.terminal], occasional: true),
        .init(action: #selector(CommandRouter.jumpToAttention(_:)), symbol: "bell.badge", kinds: any, occasional: true),
        .init(action: #selector(CommandRouter.installRemoteHelper(_:)), symbol: "arrow.down.app", kinds: [.terminal],
              occasional: true),
        .init(action: #selector(CommandRouter.flutterHotReload(_:)), symbol: "bolt", kinds: [.preview], occasional: true),
        .init(action: #selector(CommandRouter.flutterHotRestart(_:)), symbol: "bolt.badge.clock", kinds: [.preview],
              occasional: true),
        .init(action: #selector(CommandRouter.toggleChatView(_:)), symbol: "bubble.left.and.bubble.right",
              kinds: [.terminal], occasional: true),
        .init(action: #selector(CommandRouter.filesStopEditing(_:)), symbol: "pencil.slash", kinds: [.files],
              occasional: true),
        // Per kind, in fixed places.
        .init(action: #selector(CommandRouter.filesPreview(_:)), symbol: "eye", kinds: [.files]),
        .init(action: #selector(CommandRouter.filesEdit(_:)), symbol: "pencil", kinds: [.files]),
        .init(action: #selector(CommandRouter.filesRename(_:)), symbol: "character.cursor.ibeam", kinds: [.files]),
        .init(action: #selector(CommandRouter.filesNewFolder(_:)), symbol: "plus.rectangle.on.folder", kinds: [.files]),
        .init(action: #selector(CommandRouter.filesCopyToOtherPane(_:)), symbol: "doc.badge.plus", kinds: [.files],
              needsOtherFilesPane: true),
        .init(action: #selector(CommandRouter.filesMoveToOtherPane(_:)), symbol: "arrowshape.turn.up.right",
              kinds: [.files], needsOtherFilesPane: true),
        .init(action: #selector(CommandRouter.filesCompare(_:)), symbol: "arrow.left.arrow.right", kinds: [.files]),
        .init(action: #selector(CommandRouter.filesGoToFolder(_:)), symbol: "arrow.forward.circle", kinds: [.files]),
        .init(action: #selector(CommandRouter.filesConnectToServer(_:)), symbol: "server.rack", kinds: [.files]),
        // "Reload Folder" (a browser and a preview have their own reload button).
        .init(action: #selector(CommandRouter.browserReload(_:)), symbol: "arrow.clockwise", kinds: [.files]),
        // Last of the files commands, away from the others.
        .init(action: #selector(CommandRouter.filesMoveToTrash(_:)), symbol: "trash", kinds: [.files]),
        .init(action: #selector(CommandRouter.exportScrollback(_:)), symbol: "square.and.arrow.down", kinds: [.terminal]),
        .init(action: #selector(CommandRouter.showChanges(_:)), symbol: "plus.forwardslash.minus", kinds: [.terminal]),
        .init(action: #selector(CommandRouter.find(_:)), symbol: "magnifyingglass", kinds: [.terminal, .browser]),
        .init(action: #selector(CommandRouter.toggleZoom(_:)), symbol: "arrow.up.left.and.arrow.down.right",
              onSymbol: "arrow.down.right.and.arrow.up.left", kinds: any),
    ]

    /// The pane-opening commands, always at the right.
    static let fixed: [Command] = [
        .init(action: #selector(CommandRouter.splitRight(_:)), symbol: "rectangle.split.2x1"),
        .init(action: #selector(CommandRouter.splitDown(_:)), symbol: "rectangle.split.1x2"),
        .init(action: #selector(CommandRouter.newTab(_:)), symbol: "plus.square.on.square"),
        .init(action: #selector(CommandRouter.openBrowser(_:)), symbol: "globe"),
        .init(action: #selector(CommandRouter.openFilesPane(_:)), symbol: "folder"),
    ]

    private struct Entry {
        let command: Command
        let button: NSButton
    }

    static let buttonWidth: CGFloat = 24
    static let spacing: CGFloat = 2
    /// Space kept on each side of the centred title.
    static let titleMargin: CGFloat = 16

    private let router: CommandRouter
    private let window: () -> NSWindow?
    private let focusedKind: () -> Kind
    private let hasOtherFilesPane: () -> Bool
    private let stack = NSStackView()
    /// The contextual buttons, in their own row so the gap to the divider is the same whichever are shown.
    private let contextualRow = NSStackView()
    private let divider = NSBox()
    private let moreButton = NSButton()
    private var contextualEntries: [Entry] = []
    private var fixedEntries: [Entry] = []
    /// Contextual commands usable now that did not fit; listed first in the … menu.
    private(set) var overflow: [Command] = []
    /// The main menu's items by action (a menu item keeps its identity when the user changes its shortcut).
    private var itemCache: [Selector: NSMenuItem] = [:]
    /// Lives as long as the window (the app's lifetime); the observer holds the buttons weakly.
    private var updateObserver: NSObjectProtocol?
    private var refreshPending = false
    /// After the buttons were worked out: the title takes what they leave (#1423).
    var onRefresh: (() -> Void)?
    private var refreshing = false
    /// Tests only: the room to use instead of the window's (`debug.title_buttons` `width`).
    private var debugWidth: CGFloat?

    init(router: CommandRouter, window: @escaping () -> NSWindow?, focusedKind: @escaping () -> Kind,
         hasOtherFilesPane: @escaping () -> Bool) {
        self.router = router
        self.window = window
        self.focusedKind = focusedKind
        self.hasOtherFilesPane = hasOtherFilesPane
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        for row in [stack, contextualRow] {
            row.orientation = .horizontal
            row.spacing = Self.spacing
            row.alignment = .centerY
        }
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        contextualEntries = Self.contextual.map { Entry(command: $0, button: makeButton($0.symbol)) }
        fixedEntries = Self.fixed.map { Entry(command: $0, button: makeButton($0.symbol)) }
        contextualEntries.forEach { contextualRow.addArrangedSubview($0.button) }
        stack.addArrangedSubview(contextualRow)
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            divider.heightAnchor.constraint(equalToConstant: 14),
            divider.widthAnchor.constraint(equalToConstant: 1),
        ])
        stack.addArrangedSubview(divider)
        stack.setCustomSpacing(6, after: contextualRow)
        stack.setCustomSpacing(6, after: divider)
        fixedEntries.forEach { stack.addArrangedSubview($0.button) }
        moreButton.image = Self.image("ellipsis.circle")
        style(moreButton)
        moreButton.target = self
        moreButton.action = #selector(moreClicked(_:))
        let moreTitle = String(localized: "More Pane Commands", comment: "Title bar button (#953): menu with the rest of the Pane menu")
        moreButton.toolTip = moreTitle
        moreButton.setAccessibilityLabel(moreTitle)
        stack.addArrangedSubview(moreButton)
        stack.setHuggingPriority(.required, for: .horizontal)
        // With no width yet, the row's fixed-size buttons conflict one by one, with a log message each (#1219).
        // The contextual ones come with the first refresh.
        contextualRow.isHidden = true
        divider.isHidden = true
        stack.setFrameSize(stack.fittingSize)
        view = stack
        // After events (a selection in a files pane, a page load), coalesced to once per turn of the run loop.
        updateObserver = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setNeedsRefresh() }
        }
        refresh()
    }

    /// Refreshes soon, once however many events come in between.
    func setNeedsRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshPending = false
                self?.refresh()
            }
        }
    }

    private static func image(_ symbol: String) -> NSImage? {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "questionmark.square", accessibilityDescription: nil)
        return image?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
    }

    private func style(_ button: NSButton) {
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .secondaryLabelColor
        // A click must not take the keyboard from the terminal or page the command is for.
        button.refusesFirstResponder = true
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Self.buttonWidth),
            button.heightAnchor.constraint(equalToConstant: 22),
        ])
    }

    private func makeButton(_ symbol: String) -> NSButton {
        let button = NSButton()
        button.image = Self.image(symbol)
        style(button)
        button.target = self
        button.action = #selector(buttonClicked(_:))
        return button
    }

    /// The main menu's item for an action of the router (nil before the menu is built).
    private func menuItem(for action: Selector) -> NSMenuItem? {
        if let cached = itemCache[action], cached.menu != nil { return cached }
        func search(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.action == action, item.target === router { return item }
                if let submenu = item.submenu, let found = search(submenu) { return found }
            }
            return nil
        }
        let found = NSApp.mainMenu.flatMap(search)
        itemCache[action] = found
        return found
    }

    /// Validates a command like its menu item does (title, state and enabled come from the item).
    private func validate(_ command: Command) -> (item: NSMenuItem, enabled: Bool)? {
        guard let item = menuItem(for: command.action) else { return nil }
        var enabled = router.validateMenuItem(item)
        if enabled, command.needsOtherFilesPane { enabled = hasOtherFilesPane() }
        return (item, enabled)
    }

    /// The room for the buttons: from the right edge to the centred title (with its subtitle), less a margin.
    private func room(in window: NSWindow) -> CGFloat {
        if let debugWidth { return debugWidth }
        let font = NSFont.titleBarFont(ofSize: NSFont.systemFontSize)
        let title = (window.title as NSString).size(withAttributes: [.font: font]).width
        let subtitle = (window.subtitle as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]).width
        let titleWidth = min(max(title, subtitle), window.frame.width / 3)
        return window.frame.width / 2 - titleWidth / 2 - Self.titleMargin
    }

    /// Shows the focused pane's commands, their titles, tooltips and states; moves what does not fit to the … menu.
    func refresh() {
        guard isViewLoaded, !refreshing, let window = window(), window.isVisible || debugWidth != nil else { return }
        refreshing = true
        defer { refreshing = false }
        for entry in fixedEntries {
            apply(validate(entry.command), command: entry.command, to: entry.button)
        }
        let fixedWidth = CGFloat(fixedEntries.count + 1) * (Self.buttonWidth + Self.spacing) + 18 + 13
        let fitting = max(0, Int((room(in: window) - fixedWidth) / (Self.buttonWidth + Self.spacing)))
        let kind = focusedKind()
        // Offered now: the kind's commands (enabled or not) and the occasional ones that can be used.
        var offered: [(entry: Entry, state: (item: NSMenuItem, enabled: Bool)?)] = []
        for entry in contextualEntries where entry.command.kinds.contains(kind) {
            let state = validate(entry.command)
            if entry.command.occasional && state?.enabled != true { continue }
            offered.append((entry, state))
        }
        // The kind's fixed places first, then the occasional ones, as long as they fit.
        let priority = offered.filter { !$0.entry.command.occasional } + offered.filter { $0.entry.command.occasional }
        let shown = Set(priority.prefix(fitting).map { ObjectIdentifier($0.entry.button) })
        overflow = priority.dropFirst(fitting).filter { $0.state?.enabled == true }.map(\.entry.command)
        var resized = false
        for entry in contextualEntries {
            let visible = shown.contains(ObjectIdentifier(entry.button))
            if visible, let offer = offered.first(where: { $0.entry.button === entry.button }) {
                apply(offer.state, command: entry.command, to: entry.button)
            }
            if entry.button.isHidden == visible {
                entry.button.isHidden = !visible
                resized = true
            }
        }
        let anyShown = !shown.isEmpty
        if contextualRow.isHidden == anyShown {
            contextualRow.isHidden = !anyShown
            divider.isHidden = !anyShown
            resized = true
        }
        // Only the width: AppKit gives a side accessory the title bar's height.
        if resized || view.frame.width == 0 {
            let width = stack.fittingSize.width
            if view.frame.width != width { view.frame.size.width = width }
        }
        onRefresh?()
    }

    private func apply(_ state: (item: NSMenuItem, enabled: Bool)?, command: Command, to button: NSButton) {
        guard let state else {
            if button.isEnabled { button.isEnabled = false }
            return
        }
        let title = state.item.title
        let shortcut = CommandPaletteItem.shortcut(of: state.item)
        let tip = shortcut.isEmpty ? title : "\(title)  \(shortcut)"
        if button.toolTip != tip {
            button.toolTip = tip
            button.setAccessibilityLabel(title)
        }
        if button.isEnabled != state.enabled { button.isEnabled = state.enabled }
        let on = state.item.state == .on
        let tint: NSColor = on ? .controlAccentColor : .secondaryLabelColor
        if button.contentTintColor != tint { button.contentTintColor = tint }
        let value: String? = on ? String(localized: "On", comment: "Title bar button state (#953)") : nil
        if (button.accessibilityValue() as? String) != value { button.setAccessibilityValue(value) }
        if let onSymbol = command.onSymbol {
            let symbol = on ? onSymbol : command.symbol
            if button.identifier?.rawValue != symbol {
                button.identifier = NSUserInterfaceItemIdentifier(symbol)
                button.image = Self.image(symbol)
            }
        }
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        guard let entry = (contextualEntries + fixedEntries).first(where: { $0.button === sender }) else { return }
        // Checked again at the click: the pane may have changed since the last refresh.
        guard let state = validate(entry.command), state.enabled else { NSSound.beep(); return }
        NSApp.sendAction(entry.command.action, to: router, from: state.item)
        refresh()
    }

    /// The commands that did not fit (those the Pane menu does not list), then a copy of the main menu's Pane menu
    /// (with the user's shortcuts), then Close Pane / Close Tab. Copies keep their targets, so the menu validates them
    /// as it opens.
    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        let pane = menuItem(for: #selector(CommandRouter.splitRight(_:)))?.menu?.copy() as? NSMenu
        func actions(_ menu: NSMenu?) -> Set<Selector> {
            var found = Set<Selector>()
            for item in menu?.items ?? [] {
                if let action = item.action { found.insert(action) }
                found.formUnion(actions(item.submenu))
            }
            return found
        }
        let inPaneMenu = actions(pane)
        for command in overflow where !inPaneMenu.contains(command.action) {
            guard let item = menuItem(for: command.action)?.copy() as? NSMenuItem else { continue }
            item.image = Self.image(command.symbol)
            menu.addItem(item)
        }
        if let pane {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for item in pane.items {
                pane.removeItem(item)
                menu.addItem(item)
            }
        }
        if let close = menuItem(for: #selector(CommandRouter.closePane(_:)))?.copy() as? NSMenuItem {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(close)
        }
        return menu
    }

    @objc private func moreClicked(_ sender: NSButton) {
        moreMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    #if DEBUG
    /// Tests only (`debug.title_buttons`): the buttons shown, in order, the commands moved to the … menu and the
    /// … menu's titles. `press`: clicks the shown button with that title first (`performClick`, its own action).
    func debugState(width: CGFloat?, press: String? = nil)
        -> (shown: [(title: String, enabled: Bool, on: Bool)], overflow: [String], more: [String], png: Data?) {
        if let press, let entry = (contextualEntries + fixedEntries).first(where: {
            !$0.button.isHidden && $0.button.accessibilityLabel() == press
        }) {
            entry.button.performClick(nil)
        }
        debugWidth = width
        defer {
            debugWidth = nil
            refresh()
        }
        refresh()
        let shown = (contextualEntries + fixedEntries).filter { !$0.button.isHidden && $0.button.superview?.isHidden != true }
            .map { entry in
                (title: entry.button.accessibilityLabel() ?? "", enabled: entry.button.isEnabled,
                 on: entry.button.contentTintColor == .controlAccentColor)
            }
        let overflow = overflow.compactMap { menuItem(for: $0.action)?.title }
        let more = moreMenu().items.map { $0.isSeparatorItem ? "—" : $0.title }
        return (shown, overflow, more, OffscreenSnapshot.png(of: stack, dark: true))
    }
    #endif
}
