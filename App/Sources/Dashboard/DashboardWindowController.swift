import AppKit
import CmdsCore
import SwiftUI

/// Window › Dashboard (⇧⌘0, #1036): everything running at a glance — the agents that need you, every workspace with
/// its panes and agents (#1152: to go to, rename, group, close, start or stop an agent in, as the console's overview
/// does), the accounts' limits, the schedules ahead, team orders and the Mac's load (`DashboardView`). Read every few
/// seconds while the window is visible, and soon after the workspaces change (a workspace opened, closed, renamed,
/// moved or chosen; an agent started or stopped from the console; a question on the main window answered); a click
/// on an agent goes to its pane.
@MainActor
final class DashboardWindowController: NSWindowController, NSWindowDelegate {
    static let shared = DashboardWindowController()
    static let refreshInterval: TimeInterval = 3

    private let model = DashboardModel()
    private var timer: Timer?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 760),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        window.title = String(localized: "Dashboard", comment: "Dashboard window title (#1036)")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.dashboard")
        window.minSize = NSSize(width: 640, height: 480)
        // Where it was last time; centred the first time.
        if !window.setFrameUsingName("cmds.dashboard") { window.center() }
        window.setFrameAutosaveName("cmds.dashboard")
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: DashboardHost(model: model, actions: Self.actions) { paneID in
            DashboardWindowController.shared.go(to: paneID)
        })
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .cmdsStateDidChange, object: AppController.shared, queue: .main) { note in
                MainActor.assumeIsolated {
                    switch note.userInfo?["change"] as? StateChange {
                    case .workspaces?, .workspace?: DashboardWindowController.shared.refreshSoon()
                    default: break
                    }
                }
            },
            center.addObserver(forName: ConsoleWorkspaces.didAct, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { DashboardWindowController.shared.refreshSoon() }
            },
            // A question asked on the main window (rename, a new group, closing) answered or cancelled.
            center.addObserver(forName: NSWindow.didEndSheetNotification, object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    guard let window = note.object as? NSWindow, window === AppController.shared.window else { return }
                    DashboardWindowController.shared.refreshSoon()
                }
            },
        ]
    }

    private var observers: [NSObjectProtocol] = []
    private var refreshPending = false

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func showDashboard(_ sender: Any?) { showWindow(sender) }

    override func showWindow(_ sender: Any?) {
        refresh()
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        startTimer()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        // Nothing stays drawn (the relative times would keep updating in a closed window).
        model.snapshot = nil
        model.workspaces = nil
    }

    /// Shown again (another Space, unminimized): current at once, not at the next tick.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        if window?.occlusionState.contains(.visible) == true { refresh() }
    }

    /// A click on an agent: its pane in the main window. A pane closed meanwhile: a beep, and the card goes.
    private func go(to paneID: String) {
        do {
            try AppController.shared.focusPane(id: paneID)
            AppController.shared.window?.makeKeyAndOrderFront(nil)
        } catch {
            NSSound.beep()
            refresh()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { _ in
            MainActor.assumeIsolated { DashboardWindowController.shared.tick() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A read shortly, once for any number of calls before it, while the window is in view (as the console's
    /// `refreshSoon`); in the default run loop mode, so not while a menu is open.
    private func refreshSoon() {
        guard !refreshPending, window?.isVisible == true else { return }
        refreshPending = true
        let timer = Timer(timeInterval: 0.15, repeats: false) { _ in
            MainActor.assumeIsolated {
                let controller = DashboardWindowController.shared
                controller.refreshPending = false
                if controller.window?.occlusionState.contains(.visible) == true { controller.refresh() }
            }
        }
        RunLoop.main.add(timer, forMode: .default)
    }

    private func tick() {
        // Hidden (another Space, minimized, behind a full-screen window): nothing to keep current.
        guard let window, window.occlusionState.contains(.visible) else { return }
        refresh()
    }

    func refresh() {
        // It reads every few seconds itself: the team board's timer would sample every pane a second time.
        model.read(AppController.shared)
    }

    // MARK: The workspaces' actions (#1152)

    /// The main window: its sidebar asks the questions (rename, a new group, closing), on that window.
    private static var main: MainWindowController? {
        AppController.shared.window?.windowController as? MainWindowController
    }

    /// What the workspace cards do: as in the console's overview, with the main window brought forward where the
    /// result shows (the workspace gone to, a sheet asking a question). An agent started from here runs in its
    /// background tab; the console's chat waits for it when the console shows. No Talk in Chat: this window has no
    /// chat (a click on an agent goes to its pane).
    static let actions = ConsoleWorkspaces.Actions(
        go: { id in act { try AppController.shared.selectWorkspace(id: id) } },
        rename: { id in ask(id) { main?.sidebar.promptRename(workspaceID: id) } },
        moveToGroup: { id, group in act(front: false) { try AppController.shared.setGroup(group, for: [id]) } },
        newGroup: { id in ask(id) { main?.sidebar.promptNewGroup(for: [id]) } },
        close: { id in
            // Closed at once when nothing runs there: the main window stays where it is.
            let asks = AppController.shared.workspace(id: id).map { main?.sidebar.closeAsks($0) ?? true } ?? true
            ask(id, front: asks) { main?.sidebar.confirmClose(workspaceID: id) }
        },
        start: { id, command in
            // In its background tab, its card saying it starts; the console (and the agent or local model its chat
            // shows) is left as it is.
            act(front: false) { try ConsoleWorkspaces.start(command, in: id, controller: AppController.shared) }
        },
        talk: nil,
        showPane: { pane in shared.go(to: pane) },
        stop: { pane in
            guard ConsoleWorkspaces.stopTurn(of: pane, controller: AppController.shared) else { return }
            shared.refresh()
            // Shown again after the pause when the agent still works.
            DispatchQueue.main.asyncAfter(deadline: .now() + ChatComposerView.stopAgainAfter + 0.1) {
                MainActor.assumeIsolated {
                    if shared.window?.isVisible == true { shared.refresh() }
                }
            }
        },
        reopen: { id in act { try AppController.shared.reopenClosedWorkspace(id) } })

    /// `work`, the main window brought forward (`front`), and the dashboard read again; a beep when it cannot be done
    /// (the workspace closed meanwhile).
    private static func act(front: Bool = true, _ work: () throws -> Void) {
        do {
            try work()
            if front { AppController.shared.window?.makeKeyAndOrderFront(nil) }
        } catch {
            NSSound.beep()
        }
        shared.refresh()
    }

    /// A question about a workspace still open, asked on the main window, brought forward when it asks (`front`);
    /// a beep when the workspace closed. Read again after it (the answer comes later: `didEndSheetNotification`).
    private static func ask(_ workspaceID: String, front: Bool = true, _ question: () -> Void) {
        guard AppController.shared.workspace(id: workspaceID) != nil, main != nil else {
            NSSound.beep()
            shared.refresh()
            return
        }
        if front { AppController.shared.window?.makeKeyAndOrderFront(nil) }
        question()
        shared.refresh()
    }

    #if DEBUG
    /// `debug.offscreen_snapshot {what: dashboard}`: the dashboard as it would show now, in a view of the window's size
    /// that is never shown (the window itself is left alone); `size` in place of the window's; `compact` as the
    /// console's overview.
    func debugView(size: NSSize? = nil, compact: Bool = false) -> NSView {
        let model = DashboardModel()
        model.read(AppController.shared)
        let view = NSHostingView(rootView: DashboardHost(model: model, actions: Self.actions, compact: compact) { _ in })
        view.frame = NSRect(origin: .zero, size: size ?? window?.contentLayoutRect.size ?? NSSize(width: 1000, height: 760))
        view.layoutSubtreeIfNeeded()
        return view
    }
    #endif
}

/// What the dashboard shows (the window's and the console's overview); replaced by their reads.
@MainActor
final class DashboardModel: ObservableObject {
    @Published var snapshot: DashboardSnapshot?
    /// Every workspace with its panes and agents (#1152).
    @Published var workspaces: ConsoleWorkspaces?
    /// The Mac's load, published apart (#1156): a new figure draws its tile again, not the whole dashboard.
    let load = DashboardLoad()

    /// Both read now from one sample of the team board, and replaced only when what they show changed. The caller
    /// reads every few seconds itself: the board's own timer (which samples every pane again) is not started for it.
    func read(_ controller: AppController) {
        let members = controller.teamBoard.info(all: true, group: nil, caller: nil, forAgent: false, keepsTimer: false).members
        let snapshot = DashboardSnapshot.read(controller, keepsBoardTimer: false, members: members)
        let workspaces = ConsoleWorkspaces.read(controller, members: members)
        load.update(from: snapshot)
        if self.snapshot.map({ !snapshot.showsTheSame(as: $0) }) ?? true { self.snapshot = snapshot }
        if self.workspaces != workspaces { self.workspaces = workspaces }
    }
}

/// The Mac's CPU and memory as the dashboard shows them (#1156): they change at almost every read, so they are kept
/// out of the snapshot's comparison and only the Mac tile follows them.
@MainActor
final class DashboardLoad: ObservableObject {
    @Published private(set) var cpuPercent: Double?
    @Published private(set) var memoryPercent: Double?
    @Published private(set) var memoryPressure: Int?

    func update(from snapshot: DashboardSnapshot) {
        if cpuPercent != snapshot.cpuPercent { cpuPercent = snapshot.cpuPercent }
        if memoryPercent != snapshot.memoryPercent { memoryPercent = snapshot.memoryPercent }
        if memoryPressure != snapshot.memoryPressure { memoryPressure = snapshot.memoryPressure }
    }
}

private struct DashboardHost: View {
    @ObservedObject var model: DashboardModel
    let actions: ConsoleWorkspaces.Actions
    var compact = false
    let onSelectPane: (String) -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            DashboardView(snapshot: snapshot, workspaces: model.workspaces, load: model.load, actions: actions, onSelectPane: onSelectPane,
                          compact: compact)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
