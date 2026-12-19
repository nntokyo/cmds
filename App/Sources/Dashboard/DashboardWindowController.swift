import AppKit
import CmdsCore
import SwiftUI

/// Window › Dashboard (⇧⌘0, #1036): everything running at a glance — the agents and what they do, the ones that need
/// you, the accounts' limits, the schedules ahead, team orders and the Mac's load (`DashboardView`). Read every few
/// seconds while the window is visible; a click on an agent goes to its pane.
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
        window.contentView = NSHostingView(rootView: DashboardHost(model: model) { paneID in
            DashboardWindowController.shared.go(to: paneID)
        })
    }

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

    private func tick() {
        // Hidden (another Space, minimized, behind a full-screen window): nothing to keep current.
        guard let window, window.occlusionState.contains(.visible) else { return }
        refresh()
    }

    func refresh() {
        // It reads every few seconds itself: the team board's timer would sample every pane a second time.
        let snapshot = DashboardSnapshot.read(AppController.shared, keepsBoardTimer: false)
        if model.snapshot.map({ !snapshot.showsTheSame(as: $0) }) ?? true { model.snapshot = snapshot }
    }

    #if DEBUG
    /// `debug.offscreen_snapshot {what: dashboard}`: the dashboard as it would show now, in a view of the window's size
    /// that is never shown (the window itself is left alone).
    func debugView() -> NSView {
        let view = NSHostingView(rootView: DashboardView(snapshot: DashboardSnapshot.read(AppController.shared)) { _ in })
        view.frame = NSRect(origin: .zero, size: window?.contentLayoutRect.size ?? NSSize(width: 1000, height: 760))
        view.layoutSubtreeIfNeeded()
        return view
    }
    #endif
}

/// The snapshot the view shows; replaced by the window controller.
@MainActor
final class DashboardModel: ObservableObject {
    @Published var snapshot: DashboardSnapshot?
}

private struct DashboardHost: View {
    @ObservedObject var model: DashboardModel
    let onSelectPane: (String) -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            DashboardView(snapshot: snapshot, onSelectPane: onSelectPane)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
