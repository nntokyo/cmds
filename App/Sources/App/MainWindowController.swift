import AppKit
import CmdsCore
import Combine

/// The single main window: sidebar (vertical tabs) + selected workspace's split tree.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let controller: AppController
    let sidebar: SidebarViewController
    let content: WorkspaceContentViewController
    private(set) var operations: OperationsPart?
    private let splitViewController = NSSplitViewController()
    private let sidebarItem: NSSplitViewItem
    /// The console at the right (#1118), in its own split with the workspace: the sidebar's split and its saved width
    /// stay as they were.
    let console = ConsoleViewController()
    private let consoleSplit = NSSplitViewController()
    private let consoleItem: NSSplitViewItem
    /// The workspace and the console together, in the sidebar's split.
    private let contentItem: NSSplitViewItem
    private var consoleObservation: NSKeyValueObservation?
    /// Sidebar width before switching to the compact rail, restored when leaving it.
    private var expandedSidebarWidth: CGFloat = 220
    private var subscription: AnyCancellable?
    /// Follows Settings › General › Main window.
    private var appearanceObserver: NSObjectProtocol?
    private var usageSubscription: AnyCancellable?
    private var mouseMonitor: Any?
    /// The focused pane's command buttons in the title bar (#953).
    private(set) var paneButtons: PaneTitleButtons?
    /// The window's title and subtitle in full; the window has what fits (`fitTitle`).
    private var titleText = TitleBarText(title: "cmds", subtitle: "")
    private var titleFit = Memo<TitleFit, TitleBarText>()
    private var titleWidth = Memo<TitleBarText, Double>()

    init(controller: AppController) {
        self.controller = controller
        sidebar = SidebarViewController(controller: controller)
        content = WorkspaceContentViewController(controller: controller)

        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = Self.sidebarMinimum
        sidebarItem.maximumThickness = Self.sidebarMaximum
        sidebarItem.canCollapse = true
        let workspaceItem = NSSplitViewItem(viewController: content)
        workspaceItem.minimumThickness = Self.workspaceMinimum
        consoleItem = NSSplitViewItem(viewController: console)
        consoleItem.minimumThickness = Self.consoleMinimum
        consoleItem.maximumThickness = Self.consoleMaximum
        consoleItem.canCollapse = true
        // The workspace takes a window resize; the console keeps its width. Above the chat's wish to fit a message's
        // bubble to its text (450): a long message wraps in the console instead of widening it to its widest; below a
        // drag of its edge (490), which it would otherwise hold against.
        consoleItem.holdingPriority = .init(rawValue: 480)
        let consoleSplitView = ConsoleSplitView()
        // A split view made here is thick (9 points); the controller's own is thin, like the sidebar's.
        consoleSplitView.dividerStyle = .thin
        consoleSplit.splitView = consoleSplitView
        consoleSplit.splitView.isVertical = true
        consoleSplit.addSplitViewItem(workspaceItem)
        consoleSplit.addSplitViewItem(consoleItem)
        // Hidden at first; shown again at the end of `init` if it was shown at quit.
        consoleItem.isCollapsed = true
        contentItem = NSSplitViewItem(viewController: consoleSplit)
        contentItem.minimumThickness = Self.workspaceMinimum
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(contentItem)
        // Isolated test instances (CMDS_SUPPORT_DIR) share the defaults domain: keep the user's layout.
        let isolated = CmdsEnv.supportDirectoryOverride() != nil
        // The console's split keeps no autosave: whether it shows and its width are kept in Settings' defaults (an
        // isolated instance has its own), so the menu, a drag of its edge and a launch agree on them.
        if !isolated { splitViewController.splitView.autosaveName = "cmds.sidebar" }

        let window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                backing: .buffered, defer: false)
        window.content = content
        window.title = "cmds"
        window.titlebarAppearsTransparent = true
        window.appearance = AppSettings.shared.windowAppearance.appearance
        window.backgroundColor = ChromeColors.window
        window.contentViewController = splitViewController
        window.minSize = NSSize(width: 640, height: 400)
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.center()
        if !isolated { window.setFrameAutosaveName("cmds.main") }
        super.init(window: window)
        window.delegate = self
        controller.window = window
        appearanceObserver = NotificationCenter.default.addObserver(forName: AppSettings.didChange, object: nil,
                                                                    queue: .main) { [weak window] _ in
            MainActor.assumeIsolated {
                let wanted = AppSettings.shared.windowAppearance.appearance
                // Only when it changed: setting it draws the whole window again.
                if let window, window.appearance?.name != wanted?.name { window.appearance = wanted }
            }
        }

        subscription = controller.changes.sink { [weak self] change in self?.refresh(change) }
        // Usage samples only touch the usage labels and the footer, never a full sidebar reload.
        usageSubscription = controller.usageChanges.sink { [weak self] in
            PerfProbe.measure("usage.sidebar") { self?.sidebar.updateUsage() }
        }
        installMouseMonitor()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(contrastMayHaveChanged),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(appDidUnhide(_:)),
                                               name: NSApplication.didUnhideNotification, object: nil)
        sidebar.onToggleCompact = { [weak self] in self?.toggleCompactSidebar() }
        // The tiled view follows the sidebar's order and filter.
        controller.visibleWorkspaceOrder = { [weak self] in self?.sidebar.visibleWorkspaceIDs ?? [] }
        sidebar.onRowsChanged = { [weak self] filtering in
            guard let self else { return }
            self.controller.tileSourceDidChange(filtering: filtering, typingInFilter: self.sidebar.filterHasKeyboard)
        }
        controller.currentTileShape = { [weak self] in self?.content.tileGridShape ?? [] }
        refresh()
        if Self.storedCompact { setCompactSidebar(true, persist: false) }
        // Collapsed or expanded by the menu, its divider or AppKit: the console reads only while shown and the
        // workspace beside it keeps its narrowest width.
        consoleObservation = consoleItem.observe(\.isCollapsed, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.consoleStateChanged()
                // A double-click on its edge shuts it at the end of an animation: the user's choice too.
                if let since = self.consoleEdgeShutPending, Date().timeIntervalSince(since) < 2, !self.isConsoleShown {
                    self.consoleEdgeShutPending = nil
                    self.saveConsoleShown(false)
                }
            }
        }
        // The user's width and choice: the end of a drag of its edge (not a window resize or the sidebar squeezing it).
        consoleSplitView.onDividerLetGo = { [weak self] change in self?.consoleEdgeMoved(change) }
        // As it was at quit, at its width; hidden when the window has no room for it now (kept shown for a next launch).
        if Self.storedConsoleShown {
            window.layoutIfNeeded()
            if let width = makeRoomForConsole() { expandConsole(width: width) }
        }
        consoleStateChanged()
    }

    static let workspaceMinimum: CGFloat = 300
    static let consoleMinimum: CGFloat = 300
    static let consoleMaximum: CGFloat = 640
    /// The console's width the first time it shows.
    static let consoleDefaultWidth: CGFloat = 340
    static let consoleShownKey = "ConsoleShown"
    static let consoleWidthKey = "ConsoleWidth"

    private static var storedConsoleShown: Bool { AppSettings.shared.defaults.bool(forKey: consoleShownKey) }

    /// The width it opens at: as the user left it, within its limits.
    private static var storedConsoleWidth: CGFloat {
        let saved = CGFloat(AppSettings.shared.defaults.double(forKey: consoleWidthKey))
        return min(max(saved > 0 ? saved : consoleDefaultWidth, consoleMinimum), consoleMaximum)
    }

    var isConsoleShown: Bool { !consoleItem.isCollapsed }

    /// ⌥⌘0: shows or hides the console (#1118).
    func toggleConsole() {
        setConsoleShown(consoleItem.isCollapsed)
    }

    /// What the user chose with the menu or the edge: kept for the next launch (not cmds restoring or hiding it).
    private func saveConsoleShown(_ shown: Bool) {
        let defaults = AppSettings.shared.defaults
        if defaults.bool(forKey: Self.consoleShownKey) != shown { defaults.set(shown, forKey: Self.consoleShownKey) }
    }

    /// When the user double-clicked the console's edge and it still showed: it shuts at the end of an animation
    /// (saved then, within two seconds).
    private var consoleEdgeShutPending: Date?

    /// The user let go of the console's edge: what changed is kept for the next launch. Dragged shut, the width it had
    /// stays (the drag passed its narrowest on the way); a click that moved nothing saves nothing.
    private func consoleEdgeMoved(_ change: ConsoleSplitView.Change) {
        consoleEdgeShutPending = nil
        if change.collapsed { saveConsoleShown(isConsoleShown) }
        if change.doubleClick, !change.moved, isConsoleShown {
            consoleEdgeShutPending = Date()
            return
        }
        guard change.moved, isConsoleShown else { return }
        saveConsoleShown(true)
        let width = console.view.frame.width.rounded()
        guard width >= Self.consoleMinimum, width <= Self.consoleMaximum else { return }
        let defaults = AppSettings.shared.defaults
        if defaults.double(forKey: Self.consoleWidthKey) != Double(width) { defaults.set(Double(width), forKey: Self.consoleWidthKey) }
    }

    /// Shown at the width the user left it (narrower when the window has less room; the window widens when even its
    /// narrowest would leave the workspace too narrow); without the room (full screen, a small screen) a beep instead.
    /// Hidden: the keys go back to the workspace if they were in the console (`consoleStateChanged`).
    /// `persist` false: cmds hides it for room (the sidebar shown), not the user.
    func setConsoleShown(_ shown: Bool, animated: Bool = true, persist: Bool = true) {
        consoleEdgeShutPending = nil
        guard shown != isConsoleShown else { return }
        if shown {
            guard let width = makeRoomForConsole() else {
                NSSound.beep()
                return
            }
            expandConsole(width: width)
        } else if animated {
            consoleItem.animator().isCollapsed = true
        } else {
            consoleItem.isCollapsed = true
        }
        consoleStateChanged()
        // What was asked: an animated collapse may end later.
        if persist { saveConsoleShown(shown) }
    }

    /// At once, at `width`: AppKit opens a collapsed item at the width its view kept, and widens the window itself
    /// when that does not fit; the view gets the width that fits first.
    private func expandConsole(width: CGFloat) {
        console.view.setFrameSize(NSSize(width: width, height: console.view.frame.height))
        consoleItem.isCollapsed = false
        setConsoleWidth(width)
    }

    private func consoleStateChanged() {
        let shown = isConsoleShown
        if !shown, console.isShown { returnFocusFromConsole() }
        console.isShown = shown
        let minimum = Self.workspaceMinimum + (shown ? Self.consoleMinimum + consoleSplit.splitView.dividerThickness : 0)
        if contentItem.minimumThickness != minimum { contentItem.minimumThickness = minimum }
    }

    /// The console went away (the menu, its edge dragged shut): the keys go to the focused pane when they were in it
    /// (or nowhere: AppKit gives them to the window when a hidden view had them).
    private func returnFocusFromConsole() {
        guard let window else { return }
        let responder = window.firstResponder
        let inConsole = (responder as? NSView)?.isDescendant(of: console.view) == true
        guard inConsole || responder === window || responder == nil else { return }
        controller.focusedPane.map { try? controller.focusPane(id: $0.id) }
        if inConsole, window.firstResponder === responder { window.makeFirstResponder(nil) }
    }

    /// The console `width` wide (its divider moved as a drag would; the items' limits hold).
    private func setConsoleWidth(_ width: CGFloat) {
        let split = consoleSplit.splitView
        split.layoutSubtreeIfNeeded()
        split.setPosition(split.bounds.width - width - split.dividerThickness, ofDividerAt: 0)
    }

    /// The width the console can open at, with the workspace beside it at least its narrowest: the user's width when
    /// it fits, else what fits down to the console's narrowest; else the window widens within the screen. Nil: no room
    /// (full screen, a screen too small).
    private func makeRoomForConsole() -> CGFloat? {
        guard let window else { return nil }
        let sidebarWidth = sidebarItem.isCollapsed ? 0 : sidebar.view.frame.width
        let dividers = splitViewController.splitView.dividerThickness + consoleSplit.splitView.dividerThickness
        let others = sidebarWidth + Self.workspaceMinimum + dividers
        let wanted = Self.storedConsoleWidth
        let frame = window.frame
        let fits = (frame.width - others).rounded(.down)
        if fits >= Self.consoleMinimum { return min(wanted, fits) }
        guard !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main else { return nil }
        let room = (screen.visibleFrame.width - others).rounded(.down)
        guard room >= Self.consoleMinimum else { return nil }
        let width = min(wanted, room)
        var widened = frame
        widened.size.width = others + width
        // Grows to the right, else as far left as the screen needs, never past its left edge.
        widened.origin.x = max(screen.visibleFrame.minX, min(frame.origin.x, screen.visibleFrame.maxX - widened.width))
        window.setFrame(widened, display: true, animate: false)
        return width
    }

    /// Before the sidebar shows or widens to `width` while the console shows: the window widens within the screen when
    /// the workspace and the console would be narrower than their narrowest, else the console hides (AppKit would
    /// otherwise widen the window past the screen or its tile).
    private func makeRoomForSidebar(width: CGFloat) {
        guard isConsoleShown, let window else { return }
        let dividers = splitViewController.splitView.dividerThickness + consoleSplit.splitView.dividerThickness
        let needed = (width + dividers + Self.workspaceMinimum + Self.consoleMinimum).rounded(.up)
        let frame = window.frame
        guard frame.width < needed else { return }
        if !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main,
           screen.visibleFrame.width >= needed, window.maxSize.width >= needed {
            var widened = frame
            widened.size.width = needed
            widened.origin.x = max(screen.visibleFrame.minX, min(frame.origin.x, screen.visibleFrame.maxX - needed))
            window.setFrame(widened, display: true, animate: false)
            // Held back (a tile, a size limit): no room after all.
            if window.frame.width >= needed - 0.5 { return }
        }
        setConsoleShown(false, animated: false, persist: false)
    }

    /// The sidebar's width when it shows again: the rail, else the width it had.
    private var sidebarShowingWidth: CGFloat {
        sidebar.isCompact ? SidebarViewController.compactWidth : expandedShowingWidth(sidebar.view.frame.width)
    }

    /// An expanded sidebar's width within its limits.
    private func expandedShowingWidth(_ width: CGFloat) -> CGFloat {
        min(max(width, Self.sidebarMinimum), Self.sidebarMaximum)
    }

    static let sidebarMinimum: CGFloat = 180
    static let sidebarMaximum: CGFloat = 420
    static let compactDefaultsKey = "SidebarCompact"
    static let expandedWidthDefaultsKey = "SidebarExpandedWidth"

    /// Isolated test instances share the defaults domain with the app in use: they neither read nor write the setting
    /// and start compact only with `CMDS_SIDEBAR_COMPACT=1`.
    private static var storedCompact: Bool {
        if CmdsEnv.supportDirectoryOverride() != nil {
            return ProcessInfo.processInfo.environment["CMDS_SIDEBAR_COMPACT"] == "1"
        }
        return UserDefaults.standard.bool(forKey: compactDefaultsKey)
    }

    func toggleCompactSidebar() {
        setCompactSidebar(!sidebar.isCompact, persist: true)
    }

    /// Compact: a fixed `SidebarViewController.compactWidth` rail (workspace numbers, attention, status colour).
    func setCompactSidebar(_ compact: Bool, persist: Bool) {
        guard compact != sidebar.isCompact else { return }
        makeRoomForSidebar(width: compact ? SidebarViewController.compactWidth : expandedShowingWidth(expandedSidebarWidth))
        // Shown as the rail, not at the width it had: its limits first.
        if compact, sidebarItem.isCollapsed {
            sidebarItem.minimumThickness = SidebarViewController.compactWidth
            sidebarItem.maximumThickness = SidebarViewController.compactWidth
        }
        if sidebarItem.isCollapsed { sidebarItem.animator().isCollapsed = false }
        let isolated = CmdsEnv.supportDirectoryOverride() != nil
        if compact {
            // At launch (`persist == false`) the frame is not restored yet: use the width saved when compacting.
            let width = persist ? sidebar.view.frame.width : 0
            if width >= Self.sidebarMinimum {
                expandedSidebarWidth = width
                if !isolated { UserDefaults.standard.set(Double(width), forKey: Self.expandedWidthDefaultsKey) }
            } else if !isolated, UserDefaults.standard.double(forKey: Self.expandedWidthDefaultsKey) >= Self.sidebarMinimum {
                // Launched compact: the autosaved divider is the rail; use the width saved when compacting.
                expandedSidebarWidth = UserDefaults.standard.double(forKey: Self.expandedWidthDefaultsKey)
            }
            sidebar.isCompact = true
            sidebarItem.minimumThickness = SidebarViewController.compactWidth
            sidebarItem.maximumThickness = SidebarViewController.compactWidth
            splitViewController.splitView.setPosition(SidebarViewController.compactWidth, ofDividerAt: 0)
        } else {
            sidebar.isCompact = false
            // Raise the maximum first so min never exceeds max.
            sidebarItem.maximumThickness = Self.sidebarMaximum
            sidebarItem.minimumThickness = Self.sidebarMinimum
            splitViewController.splitView.setPosition(expandedSidebarWidth, ofDividerAt: 0)
        }
        if persist, !isolated {
            UserDefaults.standard.set(compact, forKey: Self.compactDefaultsKey)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// At the start: every sidebar row, the workspace's panes and the title.
    func refresh() {
        PerfProbe.measure("window.sidebarReload") { sidebar.reload() }
        refreshContent()
    }

    /// After a state change. The sidebar collects the changes and shows them once per turn of the event loop while
    /// the window is seen (#1170); the workspace's panes and the title follow at once.
    func refresh(_ change: StateChange) {
        sidebar.noteChange(change)
        refreshContent()
    }

    private func refreshContent() {
        PerfProbe.measure("window.contentRender") { content.render() }
        paneButtons?.setNeedsRefresh()  // state changes that come without an event (an SSH drop, a resume offer)
        let title: String, subtitle: String
        if let workspace = controller.selectedWorkspace {
            title = workspace.displayTitle
            // An agent's title without its spinner glyph (glyph-only title changes are not emitted).
            subtitle = workspace.focusedPane.map { $0.agentTopic ?? DefaultTitle.localized($0.title) } ?? ""
        } else {
            title = "cmds"
            subtitle = ""
        }
        titleText = TitleBarText(title: title, subtitle: subtitle)
        fitTitle()
    }

    /// Shortens the title to what fits before the buttons (#1423); again when their number, the window or the sidebar changes
    /// (`PaneTitleButtons.refresh`).
    private func fitTitle() {
        guard let window else { return }
        let room = titleRoom(in: window).forTitle(buttons: Double(paneButtons?.view.frame.width ?? 0))
        let fitted = titleFit.value(for: TitleFit(text: titleText, room: room)) { titleText.fitted(room: room, width: Self.titleWidth) }
        if window.title != fitted.title { window.title = fitted.title }
        if window.subtitle != fitted.subtitle { window.subtitle = fitted.subtitle }
        // AppKit gives the Window menu the shortened title each time it is set (#1432).
        if let item = NSApp.windowsMenu?.items.first(where: { $0.target === window }), item.title != titleText.title {
            NSApp.changeWindowsItem(window, title: titleText.title, filename: false)
        }
    }

    /// The title starts beside the sidebar, or beside the window's buttons when the sidebar is hidden or a rail (macOS 27).
    private func titleRoom(in window: NSWindow) -> TitleBarRoom {
        let sidebar = sidebarItem.isCollapsed ? 0 : self.sidebar.view.frame.maxX
        let start = max(sidebar, window.standardWindowButton(.zoomButton)?.frame.maxX ?? 0) + PaneTitleButtons.titleMargin
        // Seen on macOS 27 only; for an older macOS the title is taken to be centred, as cmds did before #1423.
        let centred = if #available(macOS 27, *) { false } else { true }
        return TitleBarRoom(window: window.frame.width - (operations?.width ?? 0), start: start, margin: PaneTitleButtons.titleMargin, centred: centred)
    }

    private static func titleWidth(_ line: String) -> Double {
        (line as NSString).size(withAttributes: [.font: NSFont.titleBarFont(ofSize: 0)]).width
    }

    /// The window was resized, or the sidebar shown, hidden or resized, also while no event follows.
    @objc private func titleRoomChanged(_ notification: Notification) {
        if let window { operations?.fit(windowWidth: window.frame.width) }
        paneButtons?.setNeedsRefresh()
    }

    private struct TitleFit: Equatable {
        let text: TitleBarText
        let room: Double
    }

    /// Puts the focused pane's command buttons at the right of the title bar (#953); after the main menu is built,
    /// since the buttons take their titles, shortcuts and states from its items.
    func installPaneButtons(router: CommandRouter) {
        guard paneButtons == nil, let window else { return }
        let controller = controller
        let buttons = PaneTitleButtons(router: router) { [weak self] in
            self?.window
        } focusedKind: {
            guard let pane = controller.focusedPane else { return .none }
            if pane.browser != nil { return .browser }
            if pane.files != nil { return .files }
            if pane.preview != nil { return .preview }
            return .terminal
        } hasOtherFilesPane: {
            controller.focusedPane?.files?.otherPane?() != nil
        }
        buttons.buttonRoom = { [weak self] in
            guard let self, let window = self.window else { return 0 }
            let whole = titleWidth.value(for: titleText) { Self.titleWidth(self.titleText.line) }
            return titleRoom(in: window).forButtons(title: whole)
        }
        buttons.onRefresh = { [weak self] in self?.fitTitle() }
        NotificationCenter.default.addObserver(self, selector: #selector(titleRoomChanged(_:)),
                                               name: NSSplitView.didResizeSubviewsNotification, object: splitViewController.splitView)
        window.addTitlebarAccessoryViewController(buttons)
        paneButtons = buttons
        let operations = OperationsPart(controller: controller, content: content, window: window)
        operations.onSwitchChanged = { [weak self] in self?.paneButtons?.setNeedsRefresh() }
        self.operations = operations
    }

    func toggleSidebar() {
        if sidebarItem.isCollapsed { makeRoomForSidebar(width: sidebarShowingWidth) }
        splitViewController.toggleSidebar(nil)
    }

    /// ⌥⌘F: shows the sidebar (expanded) with its filter field focused.
    func showSidebarFilter() {
        if sidebarItem.isCollapsed {
            // The filter leaves the rail (`beginFilter`): room for the expanded sidebar.
            makeRoomForSidebar(width: sidebar.isCompact ? expandedShowingWidth(expandedSidebarWidth) : sidebarShowingWidth)
            sidebarItem.isCollapsed = false
        }
        sidebar.beginFilter()
    }

    func focusNeighbor(_ direction: FocusDirection) {
        guard let current = controller.focusedPane,
              let target = content.neighbor(of: current.id, direction: direction) else { return }
        try? controller.focusPane(id: target)
    }

    /// Clicking anywhere inside a pane focuses it (covers browser panes and engine views alike).
    #if DEBUG
    /// debug.console's local-model chat (#1121): `llm_pick`, `llm_send`, `llm_stop`, `llm_new`; `llm_key` ("return",
    /// "option-return") a key typed into it through the event queue, after `llm_draft` put text in its box.
    struct DebugLocal {
        var pick: String?
        var send: String?
        var stop: Bool
        var new: Bool
        var key: String? = nil
        var draft: String? = nil
    }

    /// For `debug.console`: shows or hides the console as the menu does (nil: as it is) and gives its state; `png`: the
    /// console drawn (cacheDisplay, no screen capture).
    func debugConsole(show: Bool?, png: Bool, windowWidth: Double? = nil, consoleWidth: Double? = nil, tab: String? = nil,
                      pane: String? = nil, type: String? = nil, send: Bool = false, pick: Int? = nil,
                      dark: Bool = true, choose: String? = nil, showPane: Bool = false,
                      escape: Bool = false, workspaceAction: DebugWorkspaceAction? = nil,
                      timeline: DebugTimeline? = nil, local: DebugLocal? = nil) async throws -> [String: JSONValue] {
        // The window as a person would size it, before showing (the room the console needs): within its smallest
        // size and the screen.
        if let windowWidth, let window {
            var frame = window.frame
            let widest = (window.screen ?? NSScreen.main)?.visibleFrame.width ?? 10_000
            frame.size.width = min(max(CGFloat(windowWidth), window.minSize.width), widest)
            window.setFrame(frame, display: true, animate: false)
        }
        if let show {
            setConsoleShown(show, animated: false)
            consoleSplit.splitView.layoutSubtreeIfNeeded()
        }
        // `console_width`: its edge dragged to that width (and let go).
        if let consoleWidth, isConsoleShown {
            setConsoleWidth(CGFloat(consoleWidth))
            consoleSplit.splitView.layoutSubtreeIfNeeded()
            consoleEdgeMoved(ConsoleSplitView.Change(moved: true, collapsed: false, doubleClick: false))
        }
        // `workspaces`, the tab of before (#1152), is the overview.
        if let tab, let chosen = ConsoleViewController.Tab(name: tab) {
            console.select(chosen, persist: false)
        }
        if let pane { console.talk(to: pane) }
        // `choose`: an agent picked in the chat's menu; `show_pane`: its Show Pane pressed.
        let chose = choose.map { console.chat.debugChoose($0) }
        let pressedShowPane = showPane ? console.chat.debugShowPane() : nil
        // `escape`: Esc as typed, through the app's event queue (where the chat's key monitor sees it); to the window
        // itself while the chat holds the keys on a note or the Timeline tab holds them (a test window in the
        // background is not the key window, which the queue gives key events to).
        if escape, let window, let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                                            windowNumber: window.windowNumber, context: nil,
                                                            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                                            isARepeat: false, keyCode: 53) {
            if window.firstResponder === console.chat || console.timelineHasKeyboard {
                window.sendEvent(event)
            } else {
                NSApp.postEvent(event, atStart: false)
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        var actionState: [String: JSONValue] = [:]
        if let workspaceAction, workspaceAction.action != nil {
            actionState = try await debugWorkspaceAction(workspaceAction)
        }
        if let timeline { try debugTimeline(timeline) }
        console.viewIfLoaded?.layoutSubtreeIfNeeded()
        // #1121: the chat's menu read again (its local models), then the local model picked, written to, stopped.
        var localPicked: Bool?
        if let local {
            console.refresh()
            localPicked = console.chat.debugLocal(pick: local.pick, send: local.send, stop: local.stop, new: local.new,
                                                   draft: local.draft)
            if let key = local.key, let window {
                guard ["return", "option-return"].contains(key) else { throw RPCError.invalidParams("llm_key: return or option-return") }
                if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key == "return" ? [] : [.option],
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                                isARepeat: false, keyCode: 36) {
                    NSApp.postEvent(event, atStart: false)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
        }
        let sent = console.chat.debugType(type, send: send)
        if let pick { console.chat.debugPick(pick) }
        await console.chat.debugSync()
        var state: [String: JSONValue] = ["shown": .bool(isConsoleShown), "width": .number(Double(console.viewIfLoaded?.frame.width ?? 0)),
                                          "content_minimum": .number(Double(contentItem.minimumThickness)),
                                          "window_width": .number(Double(window?.frame.width ?? 0)),
                                          "workspace_width": .number(Double(content.view.frame.width)),
                                          "saved_shown": .bool(AppSettings.shared.defaults.bool(forKey: Self.consoleShownKey)),
                                          "saved_width": .number(AppSettings.shared.defaults.double(forKey: Self.consoleWidthKey)),
                                          "reading": .bool(console.isReading),
                                          "visible": .bool(window?.occlusionState.contains(.visible) == true),
                                          "tab": .string("\(console.tab)"), "chat": .object(console.chat.debugState)]
        if let sent { state["sent"] = .bool(sent) }
        if let localPicked { state["local_picked"] = .bool(localPicked) }
        if let chose { state["chose"] = .bool(chose) }
        if let pressedShowPane { state["pressed_show_pane"] = .bool(pressedShowPane) }
        state["focused_pane"] = AppController.shared.focusedPane.map { .string($0.id) } ?? .null
        // Where the window's keys are: in the console, or (`keys_in_pane`) in the focused pane's view.
        let responder = window?.firstResponder as? NSView
        state["keys_in_console"] = .bool(console.viewIfLoaded.map { responder?.isDescendant(of: $0) == true } ?? false)
        state["keys_in_pane"] = .bool(AppController.shared.focusedPane.map { responder?.isDescendant(of: $0.container) == true } ?? false)
        state["selected_workspace"] = AppController.shared.selectedWorkspaceID.map(JSONValue.string) ?? .null
        state.merge(actionState) { _, new in new }
        // Read now for the drawing: a test window behind others is not in view, where the console does not read.
        if png || console.tab == .overview || console.tab == .timeline, isConsoleShown { console.refresh() }
        if png, console.tab == .overview { console.debugRenderOverview() }
        if console.tab == .timeline, isConsoleShown {
            state["timeline"] = console.timelineModel.debugJSON
            if png { console.debugRenderTimeline() }
        }
        if console.tab == .overview, let snapshot = console.model.workspaces {
            state["workspaces"] = snapshot.debugJSON
            state["closed"] = snapshot.debugClosedJSON
        }
        if png, isConsoleShown, let data = OffscreenSnapshot.png(of: console.view, dark: dark) {
            // On the window's grey: the console draws on the window's background, which a bitmap does not have.
            state["png_base64"] = .string(data.base64EncodedString())
        }
        return state
    }

    /// `debug.console`'s action on the overview's workspaces (tests only).
    struct DebugWorkspaceAction {
        var action: String?
        var workspace: String?
        var pane: String?
        var group: String?
        var command: String?
        var dismissSheet: Bool
        /// `reopen`: the closed workspace's id (nil: the newest).
        var closed: Int? = nil
    }

    /// Does what a workspace card's menu item or button `action` does, through the overview's own actions (`start`:
    /// through the function they call, to tell where it went). Gives `sheet` when the action opened one.
    private func debugWorkspaceAction(_ request: DebugWorkspaceAction) async throws -> [String: JSONValue] {
        let actions = console.workspaceActions
        let id = request.workspace ?? "", pane = request.pane ?? ""
        var state: [String: JSONValue] = [:]
        switch request.action {
        case "go": actions.go(id)
        case "group": actions.moveToGroup(id, request.group)
        case "ungroup": actions.moveToGroup(id, nil)
        case "new_group": actions.newGroup(id)
        case "rename": actions.rename(id)
        case "close": actions.close(id)
        case "talk": actions.talk?(pane)
        case "show_pane": actions.showPane(pane)
        case "stop": actions.stop(pane)
        case "reopen":
            // The tab's Reopen for one by id; else File › Reopen Closed Workspace, validated as when the menu opens
            // (`menu_enabled`: false when it is disabled, and nothing was done).
            if let closed = request.closed {
                actions.reopen(closed)
            } else {
                state["menu_enabled"] = .bool(Self.debugPerformMenuItem(#selector(CommandRouter.reopenClosedWorkspace(_:))))
            }
        case "start":
            do {
                // As the menu item does: the chat then waits for the agent.
                let started = try console.startAgent(request.command ?? "claude", in: id)
                state["started_in"] = .string(started)
            } catch {
                state["error"] = .string("\(error)")
            }
        default: throw RPCError.invalidParams("unknown ws_do: \(request.action ?? "")")
        }
        // Sheets open on the next turn of the run loop.
        try? await Task.sleep(nanoseconds: 300_000_000)
        state["sheet"] = .bool(window?.attachedSheet != nil)
        if request.dismissSheet, let window, let sheet = window.attachedSheet {
            window.endSheet(sheet, returnCode: .cancel)
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return state
    }

    /// `debug.console`'s Timeline tab requests (tests only).
    struct DebugTimeline {
        /// `[{pane, start_ago, end_ago, cost?, model?}]`: turns logged for open panes, seconds before now.
        var add: JSONValue?
        /// A pane whose agent begins a turn 90 seconds ago; shown under way only while the pane's agent works.
        var open: String?
        /// `hour`, `sixHours` or `day`, as the span's control.
        var span: String?
        /// A turn's id as a click on its bar (`none`: unselected).
        var select: String?
    }

    private func debugTimeline(_ request: DebugTimeline) throws {
        let controller = AppController.shared
        let now = Date()
        if case .array(let items)? = request.add {
            for item in items {
                guard case .object(let fields) = item, case .string(let paneID)? = fields["pane"],
                      case .number(let startAgo)? = fields["start_ago"], case .number(let endAgo)? = fields["end_ago"],
                      let pane = controller.pane(id: paneID) else {
                    throw RPCError.invalidParams("tl_add: {pane, start_ago, end_ago} of an open pane")
                }
                var cost: Double?
                if case .number(let value)? = fields["cost"] { cost = value }
                var model: String?
                if case .string(let value)? = fields["model"] { model = value }
                controller.logAgentTurn(AgentTurn(agent: .claude, startedAt: now.addingTimeInterval(-startAgo),
                                                       endedAt: now.addingTimeInterval(-endAgo),
                                                       workspace: controller.workspace(id: pane.workspaceID)?.title,
                                                       pane: pane.title, paneID: pane.id, model: model, costUSD: cost))
            }
        }
        if let paneID = request.open {
            guard let pane = controller.pane(id: paneID) else { throw RPCError.notFound("tl_open: no pane \(paneID)") }
            // As a real prompt starts one: a turn already open is logged, and the sweep settles this one.
            controller.agentTurnBegan(pane, agent: .claude, now: now.addingTimeInterval(-90))
        }
        if let name = request.span {
            guard let span = ConsoleTimelineSpan.allCases.first(where: { "\($0)" == name }) else {
                throw RPCError.invalidParams("tl_span: hour, sixHours or day")
            }
            console.setTimelineSpan(span)
        }
        if let select = request.select {
            console.timelineModel.read(controller)
            console.timelineModel.selected = select == "none" ? nil : UUID(uuidString: select)
            // As a click: the keys to the tab, so `escape` closes the details.
            if console.timelineModel.selected != nil { console.timelineTakesKeys() }
        }
    }

    /// The main menu's item for `action`, validated as when its menu opens and chosen when enabled; whether it was.
    static func debugPerformMenuItem(_ action: Selector) -> Bool {
        func find(in menu: NSMenu) -> (NSMenu, Int)? {
            for (index, item) in menu.items.enumerated() {
                if item.action == action { return (menu, index) }
                if let submenu = item.submenu, let found = find(in: submenu) { return found }
            }
            return nil
        }
        guard let main = NSApp.mainMenu, let (menu, index) = find(in: main) else { return false }
        menu.update()
        guard menu.items[index].isEnabled else { return false }
        menu.performActionForItem(at: index)
        return true
    }

    /// For `debug.sidebar_width`: moves the divider to `width` as a drag would (nil: only reads) and gives the
    /// sidebar's width then, the narrowest its content allows and the item's limits.
    func debugSidebarWidth(set width: Double?) -> [String: Double] {
        let split = splitViewController.splitView
        if let width {
            split.setPosition(CGFloat(width), ofDividerAt: 0)
            split.layoutSubtreeIfNeeded()
        }
        return ["width": Double(sidebar.view.frame.width), "fitting": Double(sidebar.view.fittingSize.width),
                "minimum": Double(sidebarItem.minimumThickness), "maximum": Double(sidebarItem.maximumThickness)]
    }
    #endif

    private func installMouseMonitor() {
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, event.window === self.window,
                  let id = self.content.paneID(atWindowPoint: event.locationInWindow),
                  let pane = self.controller.pane(id: id) else { return event }
            self.controller.paneDidBecomeFocused(pane)
            return event
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        controller.windowDidBecomeKey()
        sidebarCatchUp()
    }

    /// Increase Contrast (or another display option) was switched: the quieter texts and the lines have other colours (#1498).
    @objc private func contrastMayHaveChanged() { window?.contentView?.redrawAll() }

    // The window may be seen again (#1170): the occlusion notification can come before the window is visible again
    // (un-minimize, unhide, a window ordered front), so these catch up too, at once and after what is going on now.
    func windowDidBecomeMain(_ notification: Notification) { sidebarCatchUp() }
    func windowDidDeminiaturize(_ notification: Notification) { sidebarCatchUp() }
    func windowDidEnterFullScreen(_ notification: Notification) { sidebarCatchUp() }
    func windowDidExitFullScreen(_ notification: Notification) { sidebarCatchUp() }
    @objc private func appDidUnhide(_ notification: Notification) { sidebarCatchUp() }

    private func sidebarCatchUp() {
        if window?.isSeen == true { sidebar.updateRowsIfStale() }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.window?.isSeen == true else { return }
                self.sidebar.updateRowsIfStale()
            }
        }
    }

    /// Seen again: the sidebar rows catch up with the state changes and samples that came while covered (#1158, #1170).
    func windowDidChangeOcclusionState(_ notification: Notification) {
        operations?.seenChanged()
        if window?.isSeen == true { sidebar.updateRowsIfStale() }
    }
}

/// The main window. Nothing behind the operations view takes the keyboard (#1488): a pane that is focused by a program, a
/// page or a search bar would get what the person types, unseen. The focused pane gets it when the view goes.
final class MainWindow: NSWindow {
    weak var content: WorkspaceContentViewController?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard let content, let cover = content.coverView else { return super.makeFirstResponder(responder) }
        let refused = (responder as? NSView).map(content.covers) ?? false
        // Keys that nobody has go to the view, as after the sidebar's filter or the console closed.
        if responder == nil || (refused && firstResponder === self) { return super.makeFirstResponder(cover) && !refused }
        return !refused && super.makeFirstResponder(responder)
    }
}

/// The console's split (#1118): tells when the user lets go of its divider, and what changed. NSSplitView tracks a
/// drag of a divider inside `mouseDown` until the mouse goes up. A click a pane does not take comes here too (the
/// responder chain): only a press on the divider itself (the split view is what it hits) counts.
final class ConsoleSplitView: NSSplitView {
    struct Change {
        /// The divider moved.
        var moved: Bool
        /// A side was collapsed or expanded.
        var collapsed: Bool
        var doubleClick: Bool
    }

    var onDividerLetGo: ((Change) -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = superview.map { $0.convert(event.locationInWindow, from: nil) } ?? event.locationInWindow
        guard hitTest(point) === self else {
            super.mouseDown(with: event)
            return
        }
        let before = arrangedSubviews.map { ($0.frame.width, isSubviewCollapsed($0)) }
        super.mouseDown(with: event)
        let after = arrangedSubviews.map { ($0.frame.width, isSubviewCollapsed($0)) }
        let moved = zip(before, after).contains { abs($0.0 - $1.0) > 0.5 }
        let collapsed = zip(before, after).contains { $0.1 != $1.1 }
        onDividerLetGo?(Change(moved: moved, collapsed: collapsed, doubleClick: event.clickCount >= 2))
    }
}
