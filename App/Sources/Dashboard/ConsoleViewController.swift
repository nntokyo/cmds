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

    /// Shown (its split item expanded): reads now and every few seconds while its window is visible; hidden, it stops
    /// (what it drew stays for the collapse, and is read again when it shows).
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            updateReading()
        }
    }

    /// Its timer runs (tests): while it is shown.
    var isReading: Bool { timer != nil }

    private var occlusionObserver: NSObjectProtocol?

    override func loadView() {
        let host = NSHostingView(rootView: ConsoleView(model: model) { [weak self] paneID in
            self?.go(to: paneID)
        })
        // The split item sets the width, not the content.
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        // Below the title bar, as the workspace beside it (the window's content runs under its transparent title bar,
        // where the pane buttons are).
        let root = NSView()
        root.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            host.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(String(localized: "Console", comment: "console (#1118): VoiceOver name of the sidebar at the right of the main window"))
        view = root
        // Shown again (unminimized, another Space): current at once, not at the next tick.
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                                   object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let self, let window = note.object as? NSWindow, window === self.viewIfLoaded?.window,
                      self.isShown, self.isInView else { return }
                self.refresh()
            }
        }
    }

    deinit {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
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

    /// A click on an agent: its pane (in whichever workspace). A pane closed meanwhile: a beep, and its card goes.
    private func go(to paneID: String) {
        do {
            try AppController.shared.focusPane(id: paneID)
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
        // Its own reads keep the team board current while it shows: the board's timer (which samples every pane
        // again, for 15 minutes after the last look) is not started for it.
        let snapshot = DashboardSnapshot.read(AppController.shared, keepsBoardTimer: false)
        if model.snapshot.map({ !snapshot.showsTheSame(as: $0) }) ?? true { model.snapshot = snapshot }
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
                .accessibilityLabel(String(localized: "Reading the console", comment: "console (#1118): VoiceOver while its first read is pending"))
        }
    }
}
