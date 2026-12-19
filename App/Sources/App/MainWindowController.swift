import AppKit
import CmdsCore
import Combine

/// The single main window: sidebar (vertical tabs) + selected workspace's split tree.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let controller: AppController
    let sidebar: SidebarViewController
    let content: WorkspaceContentViewController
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
    private var usageSubscription: AnyCancellable?
    private var mouseMonitor: Any?
    /// The focused pane's command buttons in the title bar (#953).
    private(set) var paneButtons: PaneTitleButtons?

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
        // The workspace takes a window resize; the console keeps its width.
        consoleItem.holdingPriority = .init(rawValue: 260)
        consoleSplit.splitView.isVertical = true
        consoleSplit.addSplitViewItem(workspaceItem)
        consoleSplit.addSplitViewItem(consoleItem)
        // Hidden at first; the saved layout (`cmds.console`) shows it again, at its width, if it was shown at quit.
        consoleItem.isCollapsed = !Self.isolatedConsoleShown
        contentItem = NSSplitViewItem(viewController: consoleSplit)
        contentItem.minimumThickness = Self.workspaceMinimum
        splitViewController.addSplitViewItem(sidebarItem)
        splitViewController.addSplitViewItem(contentItem)
        // Isolated test instances (CMDS_SUPPORT_DIR) share the defaults domain: keep the user's layout.
        let isolated = CmdsEnv.supportDirectoryOverride() != nil
        if !isolated {
            splitViewController.splitView.autosaveName = "cmds.sidebar"
            consoleSplit.splitView.autosaveName = "cmds.console"
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "cmds"
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1)
        window.contentViewController = splitViewController
        window.minSize = NSSize(width: 640, height: 400)
        window.tabbingMode = .disallowed
        window.setContentSize(NSSize(width: 1280, height: 800))
        window.center()
        if !isolated { window.setFrameAutosaveName("cmds.main") }
        super.init(window: window)
        window.delegate = self
        controller.window = window

        subscription = controller.changes.sink { [weak self] _ in self?.refresh() }
        // Usage samples only touch the usage labels and the footer, never a full sidebar reload.
        usageSubscription = controller.usageChanges.sink { [weak self] in self?.sidebar.updateUsage() }
        installMouseMonitor()
        sidebar.onToggleCompact = { [weak self] in self?.toggleCompactSidebar() }
        // The tiled view follows the sidebar's order and filter.
        controller.visibleWorkspaceOrder = { [weak self] in self?.sidebar.visibleWorkspaceIDs ?? [] }
        sidebar.onRowsChanged = { [weak self] in self?.controller.tileSourceDidChange() }
        controller.currentTileShape = { [weak self] in self?.content.tileGridShape ?? [] }
        refresh()
        if Self.storedCompact { setCompactSidebar(true, persist: false) }
        // Collapsed or expanded by the menu, its divider, the saved layout or AppKit: the console reads only while
        // shown, and the workspace beside it keeps its narrowest width.
        consoleObservation = consoleItem.observe(\.isCollapsed, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.consoleStateChanged() }
        }
    }

    static let workspaceMinimum: CGFloat = 300
    static let consoleMinimum: CGFloat = 300
    static let consoleMaximum: CGFloat = 640

    /// Isolated test instances keep no layout (they share the defaults domain with the app in use): the console shows
    /// at launch only with `CMDS_CONSOLE=1`.
    private static var isolatedConsoleShown: Bool {
        CmdsEnv.supportDirectoryOverride() != nil && ProcessInfo.processInfo.environment["CMDS_CONSOLE"] == "1"
    }

    var isConsoleShown: Bool { !consoleItem.isCollapsed }

    /// ⌥⌘0: shows or hides the console (#1118).
    func toggleConsole() {
        setConsoleShown(consoleItem.isCollapsed)
    }

    /// Shown: the window widens first when the workspace would get too narrow; without the room (full screen, a small
    /// screen) a beep instead. Hidden: the keys go back to the workspace if they were in the console.
    func setConsoleShown(_ shown: Bool, animated: Bool = true) {
        guard shown != isConsoleShown else { return }
        if shown {
            guard let widened = makeRoomForConsole() else {
                NSSound.beep()
                return
            }
            // A window just widened: the console comes at once, not after the workspace was drawn wide.
            if widened || !animated { consoleItem.isCollapsed = false } else { consoleItem.animator().isCollapsed = false }
        } else {
            if let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: console.view) {
                controller.focusedPane.map { try? controller.focusPane(id: $0.id) }
                if window.firstResponder === responder { window.makeFirstResponder(nil) }
            }
            if animated { consoleItem.animator().isCollapsed = true } else { consoleItem.isCollapsed = true }
        }
        consoleStateChanged()
    }

    private func consoleStateChanged() {
        let shown = isConsoleShown
        console.isShown = shown
        contentItem.minimumThickness = Self.workspaceMinimum
            + (shown ? Self.consoleMinimum + consoleSplit.splitView.dividerThickness : 0)
    }

    /// Room for the sidebar, a workspace of its narrowest and the console: the window widened within the screen
    /// (true), wide enough already (false), or no room (nil: full screen, a screen too small).
    private func makeRoomForConsole() -> Bool? {
        guard let window else { return nil }
        let sidebarWidth = sidebarItem.isCollapsed ? 0 : sidebar.view.frame.width
        let dividers = splitViewController.splitView.dividerThickness + consoleSplit.splitView.dividerThickness
        let needed = sidebarWidth + Self.workspaceMinimum + Self.consoleMinimum + dividers
        let frame = window.frame
        if frame.width >= needed { return false }
        guard !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main,
              needed <= screen.visibleFrame.width else { return nil }
        var widened = frame
        widened.size.width = needed
        // Grows to the right, else as far left as the screen needs, never past its left edge.
        widened.origin.x = max(screen.visibleFrame.minX, min(frame.origin.x, screen.visibleFrame.maxX - needed))
        window.setFrame(widened, display: true, animate: false)
        return true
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

    func refresh() {
        PerfProbe.measure("window.sidebarReload") { sidebar.reload() }
        PerfProbe.measure("window.contentRender") { content.render() }
        paneButtons?.setNeedsRefresh()  // state changes that come without an event (an SSH drop, a resume offer)
        if let workspace = controller.selectedWorkspace {
            window?.title = workspace.displayTitle
            // An agent's title without its spinner glyph (glyph-only title changes are not emitted).
            window?.subtitle = workspace.focusedPane.map { $0.agentTopic ?? DefaultTitle.localized($0.title) } ?? ""
        } else {
            window?.title = "cmds"
            window?.subtitle = ""
        }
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
        window.addTitlebarAccessoryViewController(buttons)
        paneButtons = buttons
    }

    func toggleSidebar() {
        splitViewController.toggleSidebar(nil)
    }

    /// ⌥⌘F: shows the sidebar (expanded) with its filter field focused.
    func showSidebarFilter() {
        if sidebarItem.isCollapsed { sidebarItem.isCollapsed = false }
        sidebar.beginFilter()
    }

    func focusNeighbor(_ direction: FocusDirection) {
        guard let current = controller.focusedPane,
              let target = content.neighbor(of: current.id, direction: direction) else { return }
        try? controller.focusPane(id: target)
    }

    /// Clicking anywhere inside a pane focuses it (covers browser panes and engine views alike).
    #if DEBUG
    /// For `debug.console`: shows or hides the console as the menu does (nil: as it is) and gives its state; `png`: the
    /// console drawn (cacheDisplay, no screen capture).
    func debugConsole(show: Bool?, png: Bool, windowWidth: Double? = nil) -> [String: JSONValue] {
        // The window as a person would size it, before showing (the room the console needs).
        if let windowWidth, let window {
            var frame = window.frame
            frame.size.width = CGFloat(windowWidth)
            window.setFrame(frame, display: true, animate: false)
        }
        if let show {
            setConsoleShown(show, animated: false)
            consoleSplit.splitView.layoutSubtreeIfNeeded()
        }
        var state: [String: JSONValue] = ["shown": .bool(isConsoleShown), "width": .number(Double(console.viewIfLoaded?.frame.width ?? 0)),
                                          "content_minimum": .number(Double(contentItem.minimumThickness)),
                                          "window_width": .number(Double(window?.frame.width ?? 0))]
        if png, isConsoleShown {
            let view = console.view
            view.layoutSubtreeIfNeeded()
            if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: rep)
                if let data = rep.representation(using: .png, properties: [:]) {
                    state["png_base64"] = .string(data.base64EncodedString())
                }
            }
        }
        return state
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
    }
}
