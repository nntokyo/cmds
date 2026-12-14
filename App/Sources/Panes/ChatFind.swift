import AppKit

/// ⌘F in a chat view (#686): the terminal's find bar (TerminalFindBar) over the chat's top-right corner, searching
/// the texts shown (replies, prompts, notes, opened tool output). Hits are tinted, the selected one stronger and
/// scrolled to; Return / ⌘G go up to older text, ⇧Return / ⇧⌘G down, Esc closes. The count is "3/12" from the bottom,
/// as in the terminal. Closed tool calls are not searched (their output is not shown).
@MainActor
final class ChatFind {
    private weak var view: ChatTranscriptView?
    private(set) var bar: TerminalFindBar?
    private struct Hit {
        weak var field: NSTextField?
        let range: NSRange
    }
    private var hits: [Hit] = []
    private var index: Int?
    /// Each tinted field's text before the tint, restored on the next search and on close.
    private var originals: [ObjectIdentifier: (field: NSTextField, text: NSAttributedString, tinted: NSAttributedString)] = [:]
    private var invalid = false

    init(view: ChatTranscriptView) {
        self.view = view
    }

    var isOpen: Bool { bar != nil }

    /// `focus`: the search field takes the keyboard (false for an off-screen copy).
    func open(focus: Bool = true) {
        guard let view else { return }
        if bar == nil {
            let bar = TerminalFindBar()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.onChange = { [weak self] in self?.search() }
            bar.onNavigate = { [weak self] next in self?.navigate(next: next) }
            bar.onClose = { [weak self] in self?.close() }
            view.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: view.topAnchor, constant: 36),
                bar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
                bar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 10),
            ])
            self.bar = bar
        }
        if focus {
            view.window?.makeFirstResponder(bar?.field)
            bar?.field.currentEditor()?.selectAll(nil)
        }
        search()
    }

    func close() {
        restore()
        hits = []
        index = nil
        bar?.removeFromSuperview()
        bar = nil
        view?.focusMessageBox()
    }

    /// ⌘G / ⇧⌘G (enabled while the bar is open): the next / previous hit.
    func navigate(next: Bool) {
        guard isOpen else { return }
        if hits.isEmpty { search() } // the transcript may have changed since
        guard !hits.isEmpty else { return NSSound.beep() }
        let current = index ?? hits.count
        index = next ? (current - 1 + hits.count) % hits.count : (current + 1) % hits.count
        tint()
    }

    /// Searches again: the text or an option changed (from the newest hit), or the transcript did (`keepPosition`:
    /// the same place counted from the bottom, so new output does not move the selection).
    func search(keepPosition: Bool = false) {
        let fromBottom = keepPosition ? index.map { hits.count - $0 } : nil
        restore()
        hits = []
        index = nil
        invalid = false
        guard let view, let bar, !bar.field.stringValue.isEmpty else { return updateCount() }
        let needle = bar.field.stringValue
        var expression: NSRegularExpression?
        if bar.regex {
            expression = try? NSRegularExpression(pattern: needle, options: bar.matchCase ? [] : [.caseInsensitive])
            if expression == nil {
                invalid = true
                return updateCount()
            }
        }
        for field in view.findableFields() {
            let text = field.attributedStringValue.string as NSString
            let whole = NSRange(location: 0, length: text.length)
            if let expression {
                for match in expression.matches(in: text as String, range: whole) where match.range.length > 0 {
                    hits.append(Hit(field: field, range: match.range))
                }
            } else {
                var rest = whole
                while true {
                    let found = text.range(of: needle, options: bar.matchCase ? [] : [.caseInsensitive], range: rest)
                    guard found.location != NSNotFound else { break }
                    hits.append(Hit(field: field, range: found))
                    rest = NSRange(location: found.upperBound, length: text.length - found.upperBound)
                }
            }
            if hits.count >= 2000 { break } // enough to count; a huge chat stays quick
        }
        // The newest hit first, as the terminal's find starts at the bottom.
        index = hits.isEmpty ? nil : max(0, hits.count - (fromBottom ?? 1))
        // After an update the chat stays where it is (at its bottom while following).
        tint(scrolls: !keepPosition)
    }

    private func tint(scrolls: Bool = true) {
        restore()
        var byField: [ObjectIdentifier: (field: NSTextField, ranges: [(NSRange, Bool)])] = [:]
        for (number, hit) in hits.enumerated() {
            guard let field = hit.field else { continue }
            byField[ObjectIdentifier(field), default: (field, [])].ranges.append((hit.range, number == index))
        }
        for (key, entry) in byField {
            let text = entry.field.attributedStringValue
            let tinted = NSMutableAttributedString(attributedString: text)
            for (range, selected) in entry.ranges where range.upperBound <= tinted.length {
                tinted.addAttribute(.backgroundColor, value: selected ? NSColor.findHighlightColor
                                                                       : NSColor.systemYellow.withAlphaComponent(0.3), range: range)
                if selected { tinted.addAttribute(.foregroundColor, value: NSColor.black, range: range) }
            }
            entry.field.attributedStringValue = tinted
            originals[key] = (entry.field, text, entry.field.attributedStringValue)
        }
        if scrolls, let index, let field = hits[index].field { scroll(to: hits[index].range, in: field) }
        updateCount()
    }

    private func restore() {
        // Not a field gone, or one drawn again since (a table at a new width): that text is already untinted.
        for (_, entry) in originals where entry.field.superview != nil && entry.field.attributedStringValue == entry.tinted {
            entry.field.attributedStringValue = entry.text
        }
        originals = [:]
    }

    /// The hit's lines in view, with some of the text around them.
    private func scroll(to range: NSRange, in field: NSTextField) {
        field.superview?.layoutSubtreeIfNeeded()
        let storage = NSTextStorage(attributedString: field.attributedStringValue)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: max(1, field.bounds.width - 4), height: .greatestFiniteMagnitude))
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
        if !field.isFlipped { rect.origin.y = field.bounds.height - rect.maxY }
        field.scrollToVisible(rect.insetBy(dx: 0, dy: -60))
    }

    var countText: String {
        guard let bar, !bar.field.stringValue.isEmpty else { return "" }
        if invalid { return String(localized: "Invalid") }
        guard let index else { return "0" }
        return "\(hits.count - index)/\(hits.count)"
    }

    private func updateCount() {
        bar?.countLabel.stringValue = countText
        bar?.setInvalid(invalid)
    }

    #if DEBUG
    var debugState: (count: String, selected: String?) {
        guard let index, let field = hits[index].field else { return (countText, nil) }
        return (countText, (field.attributedStringValue.string as NSString).substring(with: hits[index].range))
    }
    #endif
}
