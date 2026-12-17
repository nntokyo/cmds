import AppKit

/// Buttons for the focused pane at the right of the window's title bar (#953), so no pane command needs a shortcut.
///
/// At the right, always: split right, split down, new tab, browser and files (they open panes). To their left, only
/// the commands the focused pane can use now and does not already show in its own bar: find and zoom, a terminal's
/// chat view, scrollback export, session resume…, a files pane's preview, edit, rename, trash, other-pane copy…,
/// including menu commands that have no shortcut. (A browser's back, forward, reload, developer menu, file watch and
/// point button, and a files pane's back, forward, up, tree, hidden files, follow and terminal buttons stay in the
/// pane.) Those that do not fit the window's width go to the … menu, which also holds the whole Pane menu and Close.
///
/// Each button runs the main menu's item for its action and takes from it the title, the shortcut shown in the
/// tooltip (the user's own, `cmds shortcuts set`), whether it can be used now and whether it is on, through the
/// router's menu validation, so the buttons never disagree with the menu. They are checked again after every event
/// (`NSApplication.didUpdateNotification`, like toolbar items), since a selection change in a files pane or a page
/// load does not go through the app's change stream.
@MainActor
final class PaneTitleButtons: NSTitlebarAccessoryViewController {
    struct Command {
        let action: Selector
        let symbol: String
        /// Shown, enabled or not, whatever pane is focused (the pane-opening commands).
        let always: Bool
        /// Not shown for a browser pane, whose own bar has it.
        var inBrowserBar = false
    }

    /// The contextual commands, in priority order: the first ones stay when the window is narrow.
    static let contextual: [Command] = [
        // Any pane kind
        .init(action: #selector(CommandRouter.find(_:)), symbol: "magnifyingglass", always: false),
        .init(action: #selector(CommandRouter.toggleZoom(_:)), symbol: "arrow.up.left.and.arrow.down.right", always: false),
        .init(action: #selector(CommandRouter.jumpToAttention(_:)), symbol: "bell.badge", always: false),
        // Previews ("Reload Preview"), files panes ("Reload Folder") and disconnected SSH panes ("Reconnect SSH"); a
        // browser has its own reload button.
        .init(action: #selector(CommandRouter.browserReload(_:)), symbol: "arrow.clockwise", always: false,
              inBrowserBar: true),
        // Terminals and agents
        .init(action: #selector(CommandRouter.resumeAgentSession(_:)), symbol: "arrow.uturn.forward.circle", always: false),
        .init(action: #selector(CommandRouter.toggleChatView(_:)), symbol: "bubble.left.and.bubble.right", always: false),
        .init(action: #selector(CommandRouter.exportScrollback(_:)), symbol: "square.and.arrow.up", always: false),
        .init(action: #selector(CommandRouter.installRemoteHelper(_:)), symbol: "arrow.down.app", always: false),
        // Files panes
        .init(action: #selector(CommandRouter.filesPreview(_:)), symbol: "doc.text.magnifyingglass", always: false),
        .init(action: #selector(CommandRouter.filesEdit(_:)), symbol: "pencil", always: false),
        .init(action: #selector(CommandRouter.filesStopEditing(_:)), symbol: "pencil.slash", always: false),
        .init(action: #selector(CommandRouter.filesNewFolder(_:)), symbol: "folder.badge.plus", always: false),
        .init(action: #selector(CommandRouter.filesRename(_:)), symbol: "character.cursor.ibeam", always: false),
        .init(action: #selector(CommandRouter.filesMoveToTrash(_:)), symbol: "trash", always: false),
        .init(action: #selector(CommandRouter.filesCopyToOtherPane(_:)), symbol: "doc.on.doc", always: false),
        .init(action: #selector(CommandRouter.filesMoveToOtherPane(_:)), symbol: "arrow.right.doc.on.clipboard", always: false),
        .init(action: #selector(CommandRouter.filesCompare(_:)), symbol: "arrow.left.arrow.right", always: false),
        .init(action: #selector(CommandRouter.filesGoToFolder(_:)), symbol: "arrow.right.to.line", always: false),
        .init(action: #selector(CommandRouter.filesConnectToServer(_:)), symbol: "server.rack", always: false),
    ]

    /// The pane-opening commands, always at the right.
    static let fixed: [Command] = [
        .init(action: #selector(CommandRouter.splitRight(_:)), symbol: "rectangle.split.2x1", always: true),
        .init(action: #selector(CommandRouter.splitDown(_:)), symbol: "rectangle.split.1x2", always: true),
        .init(action: #selector(CommandRouter.newTab(_:)), symbol: "plus.square.on.square", always: true),
        .init(action: #selector(CommandRouter.openBrowser(_:)), symbol: "globe", always: true),
        .init(action: #selector(CommandRouter.openFilesPane(_:)), symbol: "folder", always: true),
    ]

    private struct Entry {
        let command: Command
        let button: NSButton
    }

    static let buttonWidth: CGFloat = 24
    static let spacing: CGFloat = 2
    /// Room left for the traffic lights and the title (`availableWidth` subtracts the sidebar).
    static let titleRoom: CGFloat = 240

    private let router: CommandRouter
    /// The width the buttons may take (the window's width less the sidebar and `titleRoom`).
    private let availableWidth: () -> CGFloat
    /// The focused pane is a browser (its bar has some of the commands).
    private let focusedIsBrowser: () -> Bool
    private let stack = NSStackView()
    private let divider = NSBox()
    private let moreButton = NSButton()
    private var contextualEntries: [Entry] = []
    private var fixedEntries: [Entry] = []
    /// Contextual commands usable now that did not fit; listed first in the … menu.
    private(set) var overflow: [Command] = []
    /// The main menu's items by action (a menu item keeps its identity when the user changes its shortcut).
    private var itemCache: [Selector: NSMenuItem] = [:]
    /// Lives as long as the window (the app's lifetime); the observer holds it weakly.
    private var updateObserver: NSObjectProtocol?
    private var refreshing = false
    /// Tests only: the available width to use instead of the window's (`debug.title_buttons` `width`).
    private var debugWidth: CGFloat?

    init(router: CommandRouter, availableWidth: @escaping () -> CGFloat, focusedIsBrowser: @escaping () -> Bool) {
        self.router = router
        self.availableWidth = availableWidth
        self.focusedIsBrowser = focusedIsBrowser
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .trailing
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        stack.orientation = .horizontal
        stack.spacing = Self.spacing
        stack.alignment = .centerY
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 10)
        contextualEntries = Self.contextual.map { Entry(command: $0, button: makeButton($0.symbol)) }
        fixedEntries = Self.fixed.map { Entry(command: $0, button: makeButton($0.symbol)) }
        contextualEntries.forEach { stack.addArrangedSubview($0.button) }
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        divider.heightAnchor.constraint(equalToConstant: 14).isActive = true
        stack.addArrangedSubview(divider)
        stack.setCustomSpacing(6, after: divider)
        if let last = contextualEntries.last?.button { stack.setCustomSpacing(6, after: last) }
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
        view = stack
        updateObserver = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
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
        return (item, router.validateMenuItem(item))
    }

    /// Shows the usable commands, their titles, tooltips and on states; moves what does not fit to the … menu.
    func refresh() {
        guard isViewLoaded, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        for entry in fixedEntries {
            let state = validate(entry.command)
            apply(state, to: entry.button)
        }
        let room = (debugWidth ?? availableWidth()) - CGFloat(fixedEntries.count + 1) * (Self.buttonWidth + Self.spacing) - 30
        let fitting = max(0, Int(room / (Self.buttonWidth + Self.spacing)))
        var shown = 0
        var resized = false
        var overflowed: [Command] = []
        let browser = focusedIsBrowser()
        for entry in contextualEntries {
            let state = validate(entry.command)
            let usable = state?.enabled == true && !(browser && entry.command.inBrowserBar)
            let fits = usable && shown < fitting
            if usable && !fits { overflowed.append(entry.command) }
            if fits {
                shown += 1
                apply(state, to: entry.button)
            }
            if entry.button.isHidden == fits {
                entry.button.isHidden = !fits
                resized = true
            }
        }
        if divider.isHidden != (shown == 0) {
            divider.isHidden = shown == 0
            resized = true
        }
        overflow = overflowed
        // Measured only when the row changed: this runs after every event.
        if resized || view.frame.width == 0 {
            let size = stack.fittingSize
            if view.frame.size != size { view.frame.size = size }
        }
    }

    private func apply(_ state: (item: NSMenuItem, enabled: Bool)?, to button: NSButton) {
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
        if button.contentTintColor != tint {
            button.contentTintColor = tint
            button.setAccessibilityValue(on ? String(localized: "On", comment: "Title bar button state (#953)") : nil)
        }
    }

    @objc private func buttonClicked(_ sender: NSButton) {
        guard let entry = (contextualEntries + fixedEntries).first(where: { $0.button === sender }) else { return }
        run(entry.command.action)
    }

    private func run(_ action: Selector) {
        // Checked again at the click: the pane may have changed since the last refresh.
        guard let item = menuItem(for: action), router.validateMenuItem(item) else { NSSound.beep(); return }
        NSApp.sendAction(action, to: router, from: item)
        refresh()
    }

    /// The commands that did not fit, then a copy of the main menu's Pane menu (with the user's shortcuts), then
    /// Close Pane / Close Tab. Copies keep their targets, so the menu validates them as it opens.
    func moreMenu() -> NSMenu {
        let menu = NSMenu()
        for command in overflow {
            guard let item = menuItem(for: command.action)?.copy() as? NSMenuItem else { continue }
            item.image = Self.image(command.symbol)
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        if let pane = menuItem(for: #selector(CommandRouter.splitRight(_:)))?.menu?.copy() as? NSMenu {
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
    /// Tests only (`debug.title_buttons`): the buttons shown, in order, and the … menu's first items.
    /// `press`: clicks the shown button with that title first (its action, as `buttonClicked` runs it).
    func debugState(width: CGFloat?, press: String? = nil) -> (shown: [(title: String, enabled: Bool, on: Bool)], overflow: [String], png: Data?) {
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
        let shown = (contextualEntries + fixedEntries).filter { !$0.button.isHidden }.map { entry in
            (title: entry.button.accessibilityLabel() ?? "", enabled: entry.button.isEnabled,
             on: entry.button.contentTintColor == .controlAccentColor)
        }
        let overflow = overflow.compactMap { menuItem(for: $0.action)?.title }
        return (shown, overflow, OffscreenSnapshot.png(of: stack, dark: true))
    }
    #endif
}
