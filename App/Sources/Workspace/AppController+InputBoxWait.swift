import AppKit
import CmdsCore

/// Tells the person when text for an agent waits because its input box is not found (#1320): a bar in the pane and one
/// notification. Only tells: whether text is typed is decided by the queue's and the schedules' own rules.
extension AppController {
    /// After a tick of `waiter`: the panes where its text waits for a box that is not found. Also with none.
    func inputBoxMissing(in panes: Set<String>, for waiter: InputBoxWaits.Waiter, now: Date = Date()) {
        for (id, step) in inputBoxWaits.step(missing: panes, for: waiter, at: now, isOpen: { self.pane(id: $0).map { !$0.isClosing } ?? false }) {
            guard let pane = pane(id: id) else { continue }
            switch step {
            case .nothing: break
            case .hide: hideInputBoxBanner(pane)
            case .show: showInputBoxBanner(pane)
            case .tell:
                showInputBoxBanner(pane)
                raiseAttention(pane: pane, title: nil, body: inputBoxText(pane), level: .info)
            }
        }
    }

    /// Text was typed into the pane: the next wait is a new one.
    func inputBoxTyped(paneID: String) {
        if inputBoxWaits.typed(paneID), let pane = pane(id: paneID) { hideInputBoxBanner(pane) }
    }

    private func inputBoxText(_ pane: Pane) -> String {
        let queued = inputBoxWaits.waits(.queue, for: pane.id) ? paneQueue.waitingCount(for: pane) : 0
        if queued > 0 {
            return String(localized: "cmds does not find the agent's input box, so \(queued) queued instructions wait. Check this pane.",
                          comment: "pane bar and notification (#1320)")
        }
        return String(localized: "cmds does not find the agent's input box, so a scheduled prompt waits. Check this pane.",
                      comment: "pane bar and notification (#1320)")
    }

    private func showInputBoxBanner(_ pane: Pane) {
        if let banner = pane.container.banner as? InputBoxWaitBannerView {
            banner.text = inputBoxText(pane)
            return
        }
        // Another bar (a resume, an account switch) goes first; this one follows at a later look.
        guard pane.container.banner == nil else { return }
        let banner = InputBoxWaitBannerView(text: inputBoxText(pane))
        banner.onDismiss = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.inputBoxWaits.dismiss(pane.id)
            self.hideInputBoxBanner(pane)
        }
        pane.container.setBanner(banner)
    }

    private func hideInputBoxBanner(_ pane: Pane) {
        if pane.container.banner is InputBoxWaitBannerView { pane.container.setBanner(nil) }
    }
}
