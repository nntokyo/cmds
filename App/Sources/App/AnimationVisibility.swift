import AppKit

/// Whether a view's endless Core Animation animations (a pulse, a sliding segment, a spinner) are seen now (#1158): its
/// window is on screen and not fully covered (`occlusionState`), and, with `whileActive`, cmds is the active app. An
/// unseen endless animation still commits frames on the main thread and wakes a display link, so a view starts its
/// animation only while `isLive` and stops it when `onChange` says it turned false (and starts it again when true).
@MainActor
final class AnimationVisibility {
    private weak var window: NSWindow?
    /// Removed in `deinit` too (NotificationCenter may be called from any thread).
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private let whileActive: Bool
    private let onChange: () -> Void
    /// Seen now: start (or keep) the animation.
    private(set) var isLive = false

    /// `whileActive`: also only while cmds is the active app (decorations); false for what tells state at a glance from
    /// another app (an attention ring, the working spinner).
    init(whileActive: Bool, onChange: @escaping () -> Void) {
        self.whileActive = whileActive
        self.onChange = onChange
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// From the view's `viewDidMoveToWindow`: follows `window` (nil: not live).
    func follow(_ window: NSWindow?) {
        if window !== self.window || (window != nil && observers.isEmpty) {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            self.window = window
            if let window {
                let center = NotificationCenter.default
                let update: @Sendable (Notification) -> Void = { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                }
                observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                    queue: .main, using: update))
                if whileActive {
                    observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                        queue: .main, using: update))
                    observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                        queue: .main, using: update))
                }
            }
        }
        update()
    }

    private func update() {
        let live = window.map { $0.isSeen && (!whileActive || NSApp.isActive) } ?? false
        guard live != isLive else { return }
        isLive = live
        onChange()
    }
}

extension NSWindow {
    /// On screen and not fully covered by other windows (`occlusionState`): someone may see it (#1158).
    var isSeen: Bool { isVisible && occlusionState.contains(.visible) }
}
