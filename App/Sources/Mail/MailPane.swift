import AppKit
import CmdsCore
import SwiftUI

/// A mail pane (#1444): the list and the open mail of one account, in SwiftUI.
@MainActor
final class MailPane: NSView {
    let model: MailModel
    var onStateChange: (() -> Void)? { didSet { model.onStateChange = onStateChange } }
    var onFocus: (() -> Void)?
    private var clicks: Any?
    private var keyboard: NSKeyValueObservation?
    /// Whether the keyboard was last in this pane.
    private var hadKeyboard = false

    init(account: String? = nil, folder: String? = nil) {
        model = MailModel(account: account, folder: folder)
        super.init(frame: .zero)
        model.previewOwner = self
        model.onListShown = { [weak self] in
            // The pane held the keyboard for it; after SwiftUI's update.
            DispatchQueue.main.async { if let self, let window = self.window, window.firstResponder === self { self.focus() } }
        }
        let content = NSHostingView(rootView: MailPaneView(model: model))
        content.sizingOptions = []
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        // SwiftUI takes the clicks: seen here first, to focus the pane.
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window === self.window, self.window != nil,
                   self.bounds.contains(self.convert(event.locationInWindow, from: nil)), !self.isHiddenOrHasHiddenAncestor { self.onFocus?() }
            }
            return event
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    /// SwiftUI takes the list away when the pane gets narrow (and a closed draft's fields): the keyboard would be left
    /// with the window, and the next key go nowhere (#1480).
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hadKeyboard = false
        keyboard = window?.observe(\.firstResponder, options: [.initial]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.keyboardMoved() }
        }
    }

    private func keyboardMoved() {
        guard let window else { return }
        if window.firstResponder !== window {
            let responder = (window.firstResponder as? NSText)?.delegate as? NSView ?? window.firstResponder as? NSView
            hadKeyboard = responder?.isDescendant(of: self) == true
        } else if hadKeyboard {
            hadKeyboard = false
            // After SwiftUI's update.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.firstResponder === window, !self.isHiddenOrHasHiddenAncestor else { return }
                self.focus()
            }
        }
    }

    /// The list, so that the arrows work at once; what is being typed in the pane keeps the keys.
    func focus() {
        if let now = window?.firstResponder as? NSView, now !== self, now.isDescendant(of: self) { return }
        // Not while an open mail has its place.
        let list = Self.list(in: self).flatMap { $0.isEnabled && !$0.visibleRect.isEmpty ? $0 : nil }
        window?.makeFirstResponder(list ?? self)
    }

    private static func list(in view: NSView) -> NSTableView? {
        for child in view.subviews { if let found = child as? NSTableView ?? list(in: child) { return found } }
        return nil
    }

    func tearDown() {
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        keyboard = nil
        onFocus = nil
        MailAttachments.shared.close(for: self)
        // Holds the model until the connection ended.
        Task { [model] in await model.close() }
    }
}
