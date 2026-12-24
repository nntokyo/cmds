import AppKit
import CmdsCore

/// ⌘F in a chat view (#686): the terminal's find bar (TerminalFindBar) over the chat's top-right corner, searching
/// the texts shown (replies, prompts, notes, opened tool output). Hits are tinted, the selected one stronger and
/// scrolled to; Return / ⌘G go up to older text, ⇧Return / ⇧⌘G down, Esc closes. The count is "3/12" from the bottom,
/// as in the terminal. Closed tool calls are not searched (their output is not shown). Items behind "Show Earlier" are
/// counted too ("+5" after the count, #1028), and those behind "Show Later" (#1280): going past the oldest or newest shown
/// hit shows them.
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
    /// What each tinted field shows: its text before the tint, the tinted text, and the tinted ranges (selected one
    /// marked), so a search that finds the same keeps the field as it is.
    private struct Tinted {
        weak var field: NSTextField?
        let original: NSAttributedString
        let tinted: NSAttributedString
        let marks: Set<Mark>
    }
    private struct Mark: Hashable {
        let range: NSRange
        let selected: Bool
    }
    private var tinted: [ObjectIdentifier: Tinted] = [:]
    /// Each field's text when it was searched: a hit in a field whose text changed since is not used.
    private var searchedText: [ObjectIdentifier: String] = [:]
    private var invalid = false
    /// Items behind "Show Earlier" with hits, newest first (their hits estimated from their text, `ChatFindText`).
    private var earlier: [(item: Int, hits: Int)] = []
    /// The same behind "Show Later", oldest first.
    private var later: [(item: Int, hits: Int)] = []
    private var hiddenHits: Int { (earlier + later).reduce(0) { $0 + $1.hits } }
    /// The last counts of `earlier` and `later` and what they were made for: the shown text is searched again each second
    /// while the agent writes, the items behind "Show Earlier" do not change meanwhile.
    private var earlierCache: HiddenCount?
    private var laterCache: HiddenCount?
    private struct HiddenCount {
        let key: HiddenKey
        let count: Int
        let last: ChatTranscript.Item?
        let result: [(item: Int, hits: Int)]
    }
    private struct HiddenKey: Equatable {
        let path: String, needle: String, matchCase: Bool, regex: Bool, start: Int
    }

    /// Enough to count and move through; a huge chat (or `.` over a long output) stays quick.
    static let maxHits = 2000

    /// Text of tinted fields before the tint, for copying (ChatCopyEditor writes RTF from it, without the tints).
    static let originals = NSMapTable<NSTextField, NSAttributedString>.weakToStrongObjects()

    init(view: ChatTranscriptView) {
        self.view = view
    }

    var isOpen: Bool { bar != nil }

    /// Another transcript came in place of the one the counts were made from.
    func forgetHidden() {
        earlierCache = nil
        laterCache = nil
    }

    /// `focus`: the search field takes the keyboard (false for an off-screen copy).
    func open(focus: Bool = true) {
        guard let view else { return }
        if bar == nil {
            let bar = TerminalFindBar()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.onChange = { [weak self] in self?.search() }
            bar.onNavigate = { [weak self] next in self?.navigate(next: next) }
            bar.onClose = { [weak self] in self?.close() }
            // A click into the field focuses the chat's pane, so ⌘G / ⇧⌘G go to this bar.
            bar.onFocus = { [weak view] in view?.onFocus?() }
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
        apply([:])
        hits = []
        index = nil
        earlier = []
        later = []
        forgetHidden()
        searchedText = [:]
        bar?.removeFromSuperview()
        bar = nil
        view?.focusMessageBox()
    }

    /// ⌘G / ⇧⌘G (enabled while the bar is open): the next / previous hit.
    func navigate(next: Bool) {
        guard isOpen else { return }
        if hits.isEmpty || hits.contains(where: { !isCurrent($0) }) { search(keepPosition: true) }
        // Past the oldest or newest shown hit: the nearest one behind "Show Earlier" or "Show Later" (its item drawn), else
        // round to the other end of the conversation.
        if next, index == 0 || hits.isEmpty, reveal(earlier, up: true) || reveal(later.reversed(), up: true) { return }
        if !next, index == hits.count - 1 || hits.isEmpty, reveal(later, up: false) || reveal(earlier.reversed(), up: false) { return }
        guard !hits.isEmpty else { return NSSound.beep() }
        let current = index ?? hits.count
        index = next ? (current - 1 + hits.count) % hits.count : (current + 1) % hits.count
        tint()
    }

    /// Searches again: the text or an option changed (from the newest hit), or the shown text did (`keepPosition`: the
    /// same hit stays selected when it is still there, and the chat is not scrolled).
    func search(keepPosition: Bool = false) {
        let kept: (field: ObjectIdentifier, location: Int)? = keepPosition ? index.flatMap { index in
            hits[index].field.map { (ObjectIdentifier($0), hits[index].range.location) }
        } : nil
        let keptFromBottom = keepPosition ? index.map { hits.count - $0 } : nil
        hits = []
        index = nil
        invalid = false
        earlier = []
        later = []
        searchedText = [:]
        guard let view, let bar, !bar.field.stringValue.isEmpty else {
            apply([:])
            return updateCount()
        }
        let needle = bar.field.stringValue
        var expression: NSRegularExpression?
        if bar.regex {
            expression = try? NSRegularExpression(pattern: needle, options: bar.matchCase ? [] : [.caseInsensitive])
            if expression == nil {
                invalid = true
                apply([:])
                return updateCount()
            }
        }
        // Newest first, so the cap leaves out the oldest hits; put back in reading order after.
        var found: [[Hit]] = []
        var total = 0
        for field in view.findableFields().reversed() where total < Self.maxHits {
            let source = untinted(field)
            let string = source.string
            searchedText[ObjectIdentifier(field)] = string
            let text = string as NSString
            let whole = NSRange(location: 0, length: text.length)
            var ranges: [NSRange] = []
            if let expression {
                expression.enumerateMatches(in: string, range: whole) { match, _, stop in
                    guard let range = match?.range, range.length > 0 else { return }
                    ranges.append(range)
                    if total + ranges.count >= Self.maxHits { stop.pointee = true }
                }
            } else {
                var rest = whole
                while total + ranges.count < Self.maxHits {
                    let range = text.range(of: needle, options: bar.matchCase ? [] : [.caseInsensitive], range: rest)
                    guard range.location != NSNotFound else { break }
                    ranges.append(range)
                    rest = NSRange(location: range.upperBound, length: text.length - range.upperBound)
                }
            }
            // From the end of this field, as the fields go newest first.
            found.append(ranges.reversed().map { Hit(field: field, range: $0) })
            total += ranges.count
        }
        hits = found.flatMap { $0 }.reversed()
        if total < Self.maxHits {
            // Counted up to the whole cap once, then cut to what the shown hits leave (they change while the agent writes).
            // From the shown items on, in both directions: what is cut is the farthest.
            func count(_ items: ArraySlice<ChatTranscript.Item>, oldestFirst: Bool, _ cache: inout HiddenCount?) -> [(item: Int, hits: Int)] {
                let key = HiddenKey(path: view.path, needle: needle, matchCase: bar.matchCase, regex: expression != nil,
                                    start: items.startIndex)
                func hits(_ items: ArraySlice<ChatTranscript.Item>) -> [(item: Int, hits: Int)] {
                    ChatFindText.hits(in: items, needle: needle, matchCase: bar.matchCase, expression: expression, limit: Self.maxHits,
                                      oldestFirst: oldestFirst)
                }
                if let old = cache, old.key == key, old.count > 0, old.count <= items.count {
                    // Only what came since, and the last one then, which may have grown.
                    let from = items.startIndex + old.count - 1
                    if old.count < items.count || old.last != items.last {
                        let new = hits(items[from...]), before = old.result.filter { $0.item < from }
                        cache = HiddenCount(key: key, count: items.count, last: items.last,
                                            result: oldestFirst ? before + new : new + before)
                    }
                } else {
                    cache = HiddenCount(key: key, count: items.count, last: items.last, result: hits(items))
                }
                var left = Self.maxHits - total
                return (cache?.result ?? []).compactMap { entry in
                    guard left > 0 else { return nil }
                    defer { left -= min(left, entry.hits) }
                    return (entry.item, min(left, entry.hits))
                }
            }
            later = count(view.laterItems, oldestFirst: true, &laterCache)
            earlier = count(view.earlierItems, oldestFirst: false, &earlierCache)
        }
        if hits.isEmpty {
            index = nil
        } else if let kept, let same = hits.firstIndex(where: {
            $0.field.map(ObjectIdentifier.init) == kept.field && $0.range.location == kept.location
        }) {
            index = same
        } else {
            index = max(0, hits.count - (keptFromBottom ?? 1))
        }
        // After a change of the shown text the chat stays where it is (at its bottom while following).
        tint(scrolls: !keepPosition)
    }

    /// The selected hit as its item and its number among that item's hits: the same after the items are drawn again.
    var selectedPlace: (item: Int, number: Int)? {
        guard isOpen, let index, let item = itemIndex(of: hits[index]) else { return nil }
        return (item, hits[..<index].reversed().prefix { itemIndex(of: $0) == item }.count)
    }

    /// Selects that hit without scrolling; when its item is no longer drawn, the one `search` chose stays.
    func select(_ place: (item: Int, number: Int)) {
        let same = hits.indices.filter { itemIndex(of: hits[$0]) == place.item }
        guard !same.isEmpty else { return }
        index = same[min(place.number, same.count - 1)]
        tint(scrolls: false)
    }

    /// Draws the first of `items` (those around it with it) and selects its hit nearest to where the search comes from:
    /// going `up` its last one. False when `items` is empty.
    private func reveal(_ items: [(item: Int, hits: Int)], up: Bool) -> Bool {
        guard let view, !items.isEmpty else { return false }
        // Counts are estimates: after two items drawn without a hit, the next press goes on from there.
        var found: Int?
        for target in items.prefix(2) where found == nil {
            view.showItems(around: target.item)  // searches again
            found = up ? hits.lastIndex { itemIndex(of: $0).map { $0 <= target.item } ?? false }
                       : hits.firstIndex { itemIndex(of: $0).map { $0 >= target.item } ?? false }
        }
        index = found ?? (hits.isEmpty ? nil : up ? 0 : hits.count - 1)
        tint()
        return true
    }

    private func itemIndex(of hit: Hit) -> Int? { hit.field.flatMap { view?.itemIndex(of: $0) } }

    /// The field's text without find tints: the kept original while it shows our tinted text, else what it shows (it
    /// was drawn again since: a table at a new width, Show All).
    private func untinted(_ field: NSTextField) -> NSAttributedString {
        if let entry = tinted[ObjectIdentifier(field)], field.attributedStringValue == entry.tinted { return entry.original }
        return field.attributedStringValue
    }

    private func isCurrent(_ hit: Hit) -> Bool {
        guard let field = hit.field, field.superview != nil else { return false }
        return searchedText[ObjectIdentifier(field)] == untinted(field).string
    }

    private func tint(scrolls: Bool = true) {
        var wanted: [ObjectIdentifier: (field: NSTextField, marks: Set<Mark>)] = [:]
        for (number, hit) in hits.enumerated() where isCurrent(hit) {
            guard let field = hit.field else { continue }
            wanted[ObjectIdentifier(field), default: (field, [])].marks.insert(Mark(range: hit.range, selected: number == index))
        }
        apply(wanted)
        if scrolls, let index, isCurrent(hits[index]), let field = hits[index].field { scroll(to: hits[index].range, in: field) }
        updateCount()
    }

    /// Tints the fields in `wanted`, restores the others; a field already showing the same tint is left as it is (no
    /// new layout while the agent streams).
    private func apply(_ wanted: [ObjectIdentifier: (field: NSTextField, marks: Set<Mark>)]) {
        for (key, entry) in tinted where wanted[key] == nil {
            if let field = entry.field, field.superview != nil, field.attributedStringValue == entry.tinted {
                field.attributedStringValue = entry.original
            }
            if let field = entry.field { Self.originals.removeObject(forKey: field) }
            tinted[key] = nil
        }
        for (key, entry) in wanted {
            let field = entry.field
            if let old = tinted[key], old.marks == entry.marks, field.attributedStringValue == old.tinted { continue }
            // The text without tints: the kept original when this field is tinted now, else what it shows.
            let original: NSAttributedString = if let old = tinted[key], field.attributedStringValue == old.tinted {
                old.original
            } else {
                field.attributedStringValue
            }
            let text = NSMutableAttributedString(attributedString: original)
            for mark in entry.marks where mark.range.upperBound <= text.length {
                text.addAttribute(.backgroundColor, value: mark.selected ? NSColor.findHighlightColor
                                                                        : NSColor.systemYellow.dynamicAlpha(0.3), range: mark.range)
                if mark.selected { text.addAttribute(.foregroundColor, value: NSColor.black, range: mark.range) }
            }
            field.attributedStringValue = text
            tinted[key] = Tinted(field: field, original: original, tinted: field.attributedStringValue, marks: entry.marks)
            Self.originals.setObject(original, forKey: field)
        }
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
        let more = hiddenHits > 0 ? " +\(hiddenHits)" : ""
        guard let index else { return "0" + more }
        return "\(hits.count - index)/\(hits.count)" + more
    }

    private func updateCount() {
        bar?.countLabel.stringValue = countText
        bar?.countLabel.toolTip = hiddenHits == 0 ? nil : later.isEmpty
            ? String(localized: "About \(hiddenHits) more in earlier messages; Return or ⌘G at the oldest match shows them",
                     comment: "chat view (#1028): find bar count tooltip; hits in messages behind Show Earlier")
            : String(localized: "About \(hiddenHits) more in messages not shown now; going past the oldest or newest match shows them",
                     comment: "chat view (#1280): find bar count tooltip; hits in messages behind Show Earlier and Show Later")
        bar?.setInvalid(invalid)
    }

    #if DEBUG
    var debugState: (count: String, selected: String?) {
        guard let index, let field = hits[index].field else { return (countText, nil) }
        let text = untinted(field)
        return (countText, (text.string as NSString).substring(with: hits[index].range))
    }
    #endif
}
