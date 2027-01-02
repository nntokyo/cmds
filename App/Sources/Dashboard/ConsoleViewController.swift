import AppKit
import CmdsCore
import SwiftUI

/// The console at the right of the main window (#1118), beside the workspace. View › Toggle Console (⌥⌘0).
/// - Overview: the whole of cmds at a glance — the agents that need you, every workspace with its panes and agents
///   (to go to, rename, group, close, and start or stop an agent in; #1152 merged the Workspaces tab into it), the
///   accounts' limits, the schedules ahead and the failed ones, team orders and the Mac's load (`DashboardView`,
///   narrowed). A click on an agent talks to it in the chat.
/// - Chat: an agent picked from any workspace and its conversation, to send it an instruction (`ConsoleChatView`).
/// - Timeline: the agents' turns over the last hour, 6 hours or day, one lane per pane; a click shows a turn's details
///   (`ConsoleTimelineView`).
/// Read every few seconds while it is shown and the window is visible.
@MainActor
final class ConsoleViewController: NSViewController {
    static let refreshInterval: TimeInterval = 3

    /// The raw values are what is saved for the next launch: 2 was the Workspaces tab, now part of the overview
    /// (#1152), so a saved 2 opens the overview (`Tab(saved:)`).
    enum Tab: Int, CaseIterable {
        case overview = 0, chat = 1, timeline = 3

        /// The saved choice; the overview for the Workspaces tab of before (#1152) or anything unknown.
        init(saved: Int) { self = Tab(rawValue: saved) ?? .overview }

        /// Its place in the tab control.
        var index: Int { Tab.allCases.firstIndex(of: self) ?? 0 }

        /// By its name in `debug.console` (`overview`, `chat`, `timeline`; `workspaces` is the overview now).
        init?(name: String) {
            if name == "workspaces" { self = .overview; return }
            guard let tab = Tab.allCases.first(where: { "\($0)" == name }) else { return nil }
            self = tab
        }

        var title: String {
            switch self {
            case .overview: String(localized: "Overview", comment: "console tab (#1118)")
            case .chat: String(localized: "Chat", comment: "console tab (#1118)")
            case .timeline: String(localized: "Timeline", comment: "console tab (#1118): the agents' turns over time")
            }
        }
    }

    let model = DashboardModel()
    let timelineModel = ConsoleTimelineModel()
    private var timelineView: ConsoleTimelineHostingView?
    private var timer: Timer?
    private let tabs = NSSegmentedControl()
    private var overview: NSHostingView<ConsoleView>?
    let chat = ConsoleChatView()
    static let tabDefaultsKey = "ConsoleTab"

    private(set) var tab: Tab = .overview
    /// The chat's next read asks the model server for its lists (#1121): set when the Chat tab or the console shows.
    private var chatReadsModels = true

    /// Shown (its split item expanded): reads now and every few seconds while its window is visible; hidden, it stops
    /// (what it drew stays for the collapse, and is read again when it shows).
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            // Hidden with the keys in its chat: they go back to the workspace (typing would reach a chat not shown).
            if !isShown {
                chat.giveBackKeyboard()
                giveBackTimelineKeyboard()
            } else {
                chatReadsModels = true
            }
            updateReading()
        }
    }

    /// Its timer runs (tests): while it is shown.
    var isReading: Bool { timer != nil }

    /// The window's keys go into the console (its chat's message box, its menu, a note holding them).
    var hasKeyboard: Bool {
        guard let view = viewIfLoaded, let responder = view.window?.firstResponder else { return false }
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field.isDescendant(of: view)
        }
        return (responder as? NSView)?.isDescendant(of: view) == true
    }

    private var occlusionObserver: NSObjectProtocol?

    override func loadView() {
        let root = ConsoleBackground()
        // Its colour is drawn by its layer (`updateLayer`), also in a picture of it taken off screen.
        root.wantsLayer = true
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(String(localized: "Console", comment: "console (#1118): VoiceOver name of the sidebar at the right of the main window"))
        tabs.segmentCount = Tab.allCases.count
        for tab in Tab.allCases {
            tabs.setLabel(tab.title, forSegment: tab.index)
            // Its whole name where a narrow console shortens the label.
            tabs.setToolTip(tab.title, forSegment: tab.index)
        }
        tabs.trackingMode = .selectOne
        // Each as wide as its label needs, the rest shared out: equal widths would make the console as wide as three of
        // the longest label (454 pt in Japanese), above its own minimum. Narrower than the labels, they are shortened.
        tabs.segmentDistribution = .fill
        tabs.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tabs.setAccessibilityLabel(String(localized: "Console view", comment: "console (#1118): VoiceOver name of its tabs (Overview, Chat)"))
        tabs.target = self
        tabs.action = #selector(tabClicked(_:))
        tabs.translatesAutoresizingMaskIntoConstraints = false
        let overview = NSHostingView(rootView: makeOverview())
        // The split item sets the width, not the content.
        overview.sizingOptions = []
        overview.translatesAutoresizingMaskIntoConstraints = false
        let timeline = ConsoleTimelineHostingView(rootView: makeTimelineView())
        timeline.sizingOptions = []
        // Esc closes a turn's details and keeps the keys; a second Esc (not a held one's repeats, which would then
        // reach the pane and stop its agent) gives them back to the pane you were in, as the chat's Esc does.
        timeline.onEscape = { [weak self] isRepeat in
            guard let self else { return }
            if self.timelineModel.selected != nil {
                self.timelineModel.clearByEscape()
            } else if !isRepeat {
                self.giveBackTimelineKeyboard()
            }
        }
        // Unselected otherwise (its bar clicked again, the card's close button, the turn gone): the keys go back.
        timelineModel.onCleared = { [weak self] in self?.giveBackTimelineKeyboard() }
        timeline.translatesAutoresizingMaskIntoConstraints = false
        chat.translatesAutoresizingMaskIntoConstraints = false
        chat.onShowPane = { [weak self] paneID in self?.go(to: paneID) }
        // The chosen agent's pane closed: the agents read again now, so another is chosen at once.
        chat.onStale = { [weak self] in
            guard let self, self.isShown else { return }
            self.refresh()
        }
        // Esc leaves the console's chat for the pane you were in (it does not switch workspaces).
        chat.onEscape = { AppController.shared.focusSelectedPaneView() }
        // A Start ran out of time: the chat waiting for that agent says so.
        ConsoleWorkspaces.onStartLapsed = { [weak self] paneID, name in self?.chat.startLapsed(paneID: paneID, name: name) }
        ConsoleWorkspaces.onStartGone = { [weak self] paneID, name in self?.chat.startGone(paneID: paneID, name: name) }
        root.addSubview(tabs)
        NSLayoutConstraint.activate([
            // Below the title bar, as the workspace beside it (the window's content runs under its transparent title
            // bar, where the pane buttons are).
            tabs.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
        ])
        self.overview = overview
        timelineView = timeline
        view = root
        // The chat stays in the view, hidden while another tab shows (its conversation reads nothing then); the
        // overview and the timeline are put in when their tab is chosen (`select`).
        attach(chat)
        select(Tab(saved: AppSettings.shared.defaults.integer(forKey: Self.tabDefaultsKey)), persist: false)
        // Shown again (unminimized, another Space): current at once, not at the next tick.
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                                   object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, window === self.viewIfLoaded?.window,
                      self.isShown, self.isInView else { return }
                self.refresh()
            }
        }
        // The overview's workspaces follow the sidebar at once (a workspace opened, closed, renamed, moved or chosen),
        // not at its next read; a burst of changes is read once.
        stateObserver = NotificationCenter.default.addObserver(forName: .cmdsStateDidChange, object: AppController.shared,
                                                               queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, self.tab == .overview, self.isShown, self.isInView,
                      let change = note.userInfo?["change"] as? StateChange else { return }
                switch change {
                case .workspaces, .workspace: self.refreshSoon()
                case .pane, .notification: break
                }
            }
        }
        // An agent started or stopped from the Dashboard window: its card here changes too.
        actObserver = NotificationCenter.default.addObserver(forName: ConsoleWorkspaces.didAct, object: nil,
                                                             queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.tab == .overview, self.isShown, self.isInView else { return }
                self.refreshSoon()
            }
        }
    }

    deinit {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        if let stateObserver { NotificationCenter.default.removeObserver(stateObserver) }
        if let actObserver { NotificationCenter.default.removeObserver(actObserver) }
    }

    private var stateObserver: NSObjectProtocol?
    private var actObserver: NSObjectProtocol?
    private var refreshPending = false

    /// The overview read shortly, once for any number of calls before it; in the default run loop mode, as the
    /// timer (not while a menu is open or a divider is dragged), and only while it shows in view.
    private func refreshSoon() {
        guard !refreshPending else { return }
        refreshPending = true
        let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshPending = false
                if self.isShown, self.isInView, self.tab == .overview { self.refresh() }
            }
        }
        RunLoop.main.add(timer, forMode: .default)
    }

    /// Shown: a read now (when its window is in view) and every few seconds; hidden: none. While its window is hidden
    /// (minimized, another Space, covered) the ticks read nothing, and it reads at once when the window shows again.
    private func updateReading() {
        if isShown {
            guard timer == nil else { return }
            if isInView { refresh() }
            startTimer()
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private var isInView: Bool { viewIfLoaded?.window?.occlusionState.contains(.visible) == true }

    @objc private func tabClicked(_ sender: NSSegmentedControl) {
        select(Tab.allCases.indices.contains(sender.selectedSegment) ? Tab.allCases[sender.selectedSegment] : .overview, persist: true)
        if tab == .chat { chat.focusMessageBox() }
    }

    /// `persist`: the user's choice, kept for the next launch (in the instance's own settings).
    /// The overview and the timeline are in the view only while their tab shows (#1156): hidden, they kept being laid
    /// out (their texts updating, the console's edge dragged). Their models are left as they are meanwhile, and read
    /// again here, before the tab is drawn, so it never shows what it read before.
    func select(_ tab: Tab, persist: Bool) {
        if tab == .chat, self.tab != .chat { chatReadsModels = true }
        self.tab = tab
        tabs.selectedSegment = tab.index
        if tab != .chat { chat.giveBackKeyboard() }
        if tab != .timeline { giveBackTimelineKeyboard() }
        if let overview {
            if tab == .overview { attach(overview) } else { overview.removeFromSuperview() }
        }
        if let timelineView {
            if tab == .timeline { attach(timelineView) } else { timelineView.removeFromSuperview() }
        }
        chat.isHidden = tab != .chat
        if persist { AppSettings.shared.defaults.set(tab.rawValue, forKey: Self.tabDefaultsKey) }
        if isShown { refresh() }
    }

    /// A tab's content put in the console below the tabs, filling it (when it is not in it already).
    private func attach(_ content: NSView) {
        guard content.superview == nil, let root = viewIfLoaded else { return }
        root.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
    }

    /// A click on an agent in the overview: the chat with it; its pane when it has no conversation the chat can show
    /// (another agent CLI, a session before its first message).
    func talk(to paneID: String) {
        guard AppController.shared.pane(id: paneID)?.chatSource != nil else { return go(to: paneID) }
        chat.choose(paneID)
        select(.chat, persist: true)
        chat.focusMessageBox()
    }

    /// The chat's Show CLI: the agent's pane (in whichever workspace), as its terminal also when the pane shows its own
    /// chat. A pane closed meanwhile: a beep, and it goes from the lists.
    func go(to paneID: String) {
        do {
            try AppController.shared.goToPanes { try AppController.shared.focusPane(id: paneID) }
            if let pane = AppController.shared.pane(id: paneID), pane.chatView != nil {
                try AppController.shared.setChatShown(pane, false)
            }
        } catch {
            NSSound.beep()
            refresh()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isShown, self.isInView else { return }
                self.refresh()
            }
        }
        timer.tolerance = 1
        // Not while a divider is dragged or a menu is open.
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    /// The console read again; drawn again only when what it shows changed (a new time alone, once a minute).
    func refresh() {
        // The Timeline tab reads only what it shows. Its span ends at now rounded up to a step of its own
        // (`ConsoleTimelineSpan.step`), so it is drawn again at most once a step (and when a turn changes).
        if tab == .timeline {
            timelineModel.read(AppController.shared)
            return
        }
        // Its own reads keep the team board current while it shows: the board's timer (which samples every pane
        // again, for 15 minutes after the last look) is not started for it. The chat needs only the agents; the
        // overview's model is left alone (#1156: it is read again when its tab shows).
        guard tab == .overview else {
            let snapshot = DashboardSnapshot.read(AppController.shared, keepsBoardTimer: false, readsLocalModels: false)
            if chatReadsModels {
                chatReadsModels = false
                LocalModelsMonitor.shared.touch()
            }
            chat.update(agents: snapshot.agents, localModels: snapshot.localModels)
            return
        }
        model.read(AppController.shared)
    }

    // MARK: The overview's workspaces

    private func makeOverview() -> ConsoleView {
        ConsoleView(model: model, actions: workspaceActions) { [weak self] paneID in self?.talk(to: paneID) }
    }

    /// What the overview's workspace cards do; the sidebar's own prompts for naming and closing (the same questions,
    /// on this window).
    private(set) lazy var workspaceActions = ConsoleWorkspaces.Actions(
        go: { [weak self] id in self?.act { try AppController.shared.goToPanes { try AppController.shared.selectWorkspace(id: id) } } },
        rename: { [weak self] id in self?.ifOpen(id) { self?.sidebar?.promptRename(workspaceID: id) } },
        moveToGroup: { [weak self] id, group in self?.act { try AppController.shared.setGroup(group, for: [id]) } },
        newGroup: { [weak self] id in self?.ifOpen(id) { self?.sidebar?.promptNewGroup(for: [id]) } },
        close: { [weak self] id in self?.ifOpen(id) { self?.sidebar?.confirmClose(workspaceID: id) } },
        start: { [weak self] id, command in
            guard let self else { return }
            do { try self.startAgent(command, in: id) } catch {
                NSSound.beep()
                if self.isShown { self.refresh() }
            }
        },
        talk: { [weak self] pane in self?.talk(to: pane) },
        showPane: { [weak self] pane in self?.go(to: pane) },
        stop: { [weak self] pane in self?.stopTurn(of: pane) },
        reopen: { [weak self] id in self?.act { try AppController.shared.goToPanes { try AppController.shared.reopenClosedWorkspace(id) } } })

    #if DEBUG
    /// Tests: the overview drawn from its model now. A window not on screen (a test instance in the background) gets
    /// no display cycles, where SwiftUI applies a change; its picture would show the model before.
    func debugRenderOverview() {
        guard let overview else { return }
        overview.rootView = makeOverview()
        overview.layoutSubtreeIfNeeded()
    }
    #endif

    private func makeTimelineView() -> ConsoleTimelineView {
        ConsoleTimelineView(model: timelineModel, onSpan: { [weak self] span in self?.setTimelineSpan(span) },
                            showPane: { [weak self] pane in self?.go(to: pane) },
                            talk: { [weak self] pane in self?.talk(to: pane) },
                            onSelect: { [weak self] in self?.timelineTakesKeys() })
    }

    /// A turn selected in the Timeline tab: the keys to the tab, so Esc closes its details.
    func timelineTakesKeys() {
        guard let timelineView, let window = timelineView.window, window.firstResponder !== timelineView else { return }
        timelineView.takesKeys = true
        if !window.makeFirstResponder(timelineView) { timelineView.takesKeys = false }
    }

    /// The Timeline tab holds the window's keys (a turn was clicked).
    var timelineHasKeyboard: Bool {
        guard let timelineView else { return false }
        return timelineView.window?.firstResponder === timelineView
    }

    /// The keys back to the workspace's pane when the Timeline tab holds them (the tab hidden).
    private func giveBackTimelineKeyboard() {
        guard timelineHasKeyboard else { return }
        AppController.shared.focusSelectedPaneView()
        timelineView?.takesKeys = false
    }

    /// The Timeline tab's span chosen: kept for the next launch (in the instance's own settings) and read again.
    func setTimelineSpan(_ span: ConsoleTimelineSpan) {
        timelineModel.span = span
        AppSettings.shared.defaults.set(span.rawValue, forKey: ConsoleTimelineSpan.defaultsKey)
        timelineModel.read(AppController.shared)
    }

    #if DEBUG
    /// Tests: the Timeline tab drawn from its model now (see `debugRenderOverview`).
    func debugRenderTimeline() {
        guard let timelineView else { return }
        timelineView.rootView = makeTimelineView()
        timelineView.layoutSubtreeIfNeeded()
    }
    #endif

    private var sidebar: SidebarViewController? {
        (view.window?.windowController as? MainWindowController)?.sidebar
    }

    /// `ask` (a sheet) for a workspace still open; a beep and the overview read again when it closed meanwhile.
    private func ifOpen(_ workspaceID: String, _ ask: () -> Void) {
        guard AppController.shared.workspace(id: workspaceID) != nil else {
            NSSound.beep()
            if isShown { refresh() }
            return
        }
        ask()
    }

    /// A Start (#1118): the agent runs in a background tab of the workspace, and the chat waits for it, so you talk to
    /// it here, not in a terminal. The tab's pane id.
    @discardableResult
    func startAgent(_ command: String, in workspaceID: String) throws -> String {
        let paneID = try ConsoleWorkspaces.start(command, in: workspaceID, controller: AppController.shared)
        // The chat shows Claude Code's conversation; another agent (Codex) runs in its tab, which its card goes to.
        guard ConsoleWorkspaces.chatShows(command) else { return paneID }
        chat.awaitStart(of: paneID, name: ConsoleWorkspaces.agentName(command))
        // Not saved as the tab you chose: the next launch opens the one you picked last.
        select(.chat, persist: false)
        chat.focusMessageBox()
        return paneID
    }

    /// `work`, then the overview read again at once; a beep when it cannot be done (the workspace closed meanwhile).
    private func act(_ work: () throws -> Void) {
        do { try work() } catch { NSSound.beep() }
        if isShown { refresh() }
    }

    /// An agent's turn stopped, as the chat's Stop does (`ConsoleWorkspaces.stopTurn`).
    private func stopTurn(of paneID: String) {
        guard ConsoleWorkspaces.stopTurn(of: paneID, controller: AppController.shared) else { return }
        if isShown { refresh() }
        // Shown again after the pause when the agent still works (the Esc did not take, or a new turn began).
        DispatchQueue.main.asyncAfter(deadline: .now() + ChatComposerView.stopAgainAfter + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isShown, self.tab == .overview else { return }
                self.refresh()
            }
        }
    }
}

/// The console's overview (#1118), with every workspace (#1152).
@MainActor
struct ConsoleView: View {
    @ObservedObject var model: DashboardModel
    let actions: ConsoleWorkspaces.Actions
    let onSelectPane: (String) -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            DashboardView(snapshot: snapshot, workspaces: model.workspaces, load: model.load, actions: actions,
                          onSelectPane: onSelectPane, compact: true)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(String(localized: "Reading the console", comment: "console (#1118): VoiceOver while its first read is pending"))
        }
    }
}

/// The Timeline tab (#1118). It takes the keys only when a turn is clicked (`ConsoleViewController.timelineTakesKeys`),
/// so Esc reaches it (`onEscape`, with whether it is a held key's repeat; also ⌘. through `cancelOperation`); Esc
/// typed in a pane stays the pane's.
final class ConsoleTimelineHostingView: NSHostingView<ConsoleTimelineView> {
    var onEscape: ((_ isRepeat: Bool) -> Void)?
    /// Asked for the keys (a turn selected); not on any other click in it. Cleared when it gives them up.
    var takesKeys = false

    override var acceptsFirstResponder: Bool { takesKeys }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { takesKeys = false }
        return resigned
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onEscape?(event.isARepeat)
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?(false)
    }
}

/// The window's background colour under the console's tabs and agent menu, following the appearance.
private final class ConsoleBackground: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }
}
