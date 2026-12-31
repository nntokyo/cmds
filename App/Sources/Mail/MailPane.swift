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

    init(account: String? = nil, folder: String? = nil) {
        model = MailModel(account: account, folder: folder)
        super.init(frame: .zero)
        model.previewOwner = self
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

    /// The list, so that the arrows and Delete work at once; what is being typed in the pane keeps the keys.
    func focus() {
        if let now = window?.firstResponder as? NSView, now !== self, now.isDescendant(of: self) { return }
        window?.makeFirstResponder(Self.list(in: self) ?? self)
    }

    private static func list(in view: NSView) -> NSTableView? {
        for child in view.subviews { if let found = child as? NSTableView ?? list(in: child) { return found } }
        return nil
    }

    func tearDown() {
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        onFocus = nil
        MailAttachments.shared.close(for: self)
        // Holds the model until the connection ended.
        Task { [model] in await model.close() }
    }
}
