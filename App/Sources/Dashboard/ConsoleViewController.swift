import AppKit
import CmdsCore
import SwiftUI

/// The console at the right of the main window (#1118): the whole of cmds at a glance, in a sidebar beside the
/// workspace — the agents and what they do (the ones that need you first), the accounts' limits, the schedules ahead
/// and the failed ones, team orders and the Mac's load (`DashboardView`, narrowed). View › Toggle Console (⌥⌘0).
/// Read every few seconds while it is shown and the window is visible; a click on an agent goes to its pane.
@MainActor
final class ConsoleViewController: NSViewController {
    static let refreshInterval: TimeInterval = 3

    private let model = DashboardModel()
    private var timer: Timer?

    /// Shown (its split item expanded): reads now and every few seconds; hidden, it stops and lets go of what it drew.
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            if isShown {
                refresh()
                startTimer()
            } else {
                timer?.invalidate()
                timer = nil
                model.snapshot = nil
            }
        }
    }

    override func loadView() {
        view = NSHostingView(rootView: ConsoleView(model: model) { paneID in
            ConsoleViewController.go(to: paneID)
        })
    }

    /// A click on an agent: its pane (in whichever workspace). A pane closed meanwhile: a beep.
    static func go(to paneID: String) {
        do {
            try AppController.shared.focusPane(id: paneID)
        } catch {
            NSSound.beep()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        // The window hidden (another Space, minimized): nothing to keep current; read again when it shows.
        guard isShown, let window = view.window, window.occlusionState.contains(.visible) else { return }
        refresh()
    }

    func refresh() {
        let snapshot = DashboardSnapshot.read(AppController.shared)
        if snapshot != model.snapshot { model.snapshot = snapshot }
    }
}

/// The console's content: the overview for now (#1118 adds sending to an agent, the workspaces and the work timeline).
@MainActor
struct ConsoleView: View {
    @ObservedObject var model: DashboardModel
    let onSelectPane: (String) -> Void

    var body: some View {
        if let snapshot = model.snapshot {
            DashboardView(snapshot: snapshot, onSelectPane: onSelectPane, compact: true)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
