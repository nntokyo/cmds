import AppKit
import WebKit

/// Find in page (#338), in a browser pane and in a preview pane that shows a page (#1367): the terminal's find bar (`TerminalFindBar`, without the
/// regular-expression toggle) over the page's top-right corner; WebKit's find selects and scrolls to the match. Return / ⌘G: next (down the page),
/// ⇧Return / ⇧⌘G: previous, Esc closes. Searches wrap.
@MainActor
final class PageFind {
    private(set) var bar: TerminalFindBar?
    var isOpen: Bool { bar != nil }
    /// The bar's field was clicked.
    var onFocus: (() -> Void)?
    private let identifier: String
    /// A pane may change its web view.
    private let page: () -> WKWebView?

    /// `identifier`: `<identifier>-find-bar` and `<identifier>-find-field` for accessibility.
    init(_ identifier: String, page: @escaping () -> WKWebView?) {
        self.identifier = identifier
        self.page = page
    }

    /// Shows the bar in `owner`, at the top right of `area` (or focuses it again), with its text selected.
    func open(in owner: NSView, over area: NSView) {
        if bar == nil {
            let bar = TerminalFindBar()
            bar.regexButton.isHidden = true
            bar.setAccessibilityIdentifier("\(identifier)-find-bar")
            bar.field.setAccessibilityIdentifier("\(identifier)-find-field")
            bar.onChange = { [weak self] in self?.changed() }
            bar.onNavigate = { [weak self] next in self?.navigate(forward: next) }
            bar.onClose = { [weak self] in self?.close() }
            bar.onFocus = { [weak self] in self?.onFocus?() }
            bar.translatesAutoresizingMaskIntoConstraints = false
            owner.addSubview(bar) // above all else in the pane
            NSLayoutConstraint.activate([
                bar.leadingAnchor.constraint(greaterThanOrEqualTo: area.leadingAnchor, constant: 8),
                bar.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -8),
                bar.topAnchor.constraint(equalTo: area.topAnchor, constant: 8),
            ])
            self.bar = bar
        }
        guard let bar else { return }
        bar.window?.makeFirstResponder(bar.field)
        bar.field.currentEditor()?.selectAll(nil)
    }

    /// Esc or the close button: the page takes the keyboard again; the match stays selected.
    func close() {
        guard let bar else { return }
        let window = bar.window, hadKeyboard = bar.fieldHasKeyboard
        bar.removeFromSuperview()
        self.bar = nil
        if hadKeyboard { window?.makeFirstResponder(page()) }
    }

    /// ⌘G / ⇧⌘G and the bar's Return: the next / previous match of the bar's text.
    func navigate(forward: Bool) {
        guard let bar, !bar.field.stringValue.isEmpty else { return }
        let text = bar.field.stringValue
        Task { show(await find(text, backwards: !forward, caseSensitive: bar.matchCase), for: text) }
    }

    /// The text or Match Case changed: the first match from where the current one starts.
    func changed() {
        guard let bar else { return }
        let text = bar.field.stringValue
        guard !text.isEmpty else { return show(true, for: text) }
        Task {
            // Typing more of a word keeps the match it is on rather than moving past it.
            _ = try? await page()?.callAsyncJavaScript("const s = getSelection(); if (s && s.rangeCount) s.collapseToStart();",
                                                       arguments: [:], in: nil, contentWorld: .defaultClient)
            let found = await find(text, caseSensitive: bar.matchCase)
            guard self.bar?.field.stringValue == text else { return } // typed on meanwhile
            show(found, for: text)
        }
    }

    /// Another page, or the file saved again: what was not found may be there now.
    func pageChanged() { show(true, for: "") }

    private func show(_ found: Bool, for text: String) {
        let notFound = !found && !text.isEmpty
        bar?.countLabel.stringValue = notFound ? String(localized: "Not found") : ""
        bar?.setInvalid(notFound)
    }

    /// WebKit's find from the current selection: selects and scrolls to the next (or previous) match, wrapping.
    func find(_ text: String, backwards: Bool = false, caseSensitive: Bool = false) async -> Bool {
        guard let page = page() else { return false }
        let configuration = WKFindConfiguration()
        configuration.backwards = backwards
        configuration.caseSensitive = caseSensitive
        configuration.wraps = true
        return await withCheckedContinuation { continuation in
            page.find(text, configuration: configuration) { result in continuation.resume(returning: result.matchFound) }
        }
    }
}
