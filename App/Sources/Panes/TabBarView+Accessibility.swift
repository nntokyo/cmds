import AppKit

/// VoiceOver for a pane's tab bar (#919): the bar is drawn in one view, so each tab, the overflow button (⌄) and the
/// + are given to accessibility as their own elements. A tab is a tab button (selected or not) that shows its pane
/// when pressed and has a Close Tab action; tabs that do not fit are reached through the overflow button's menu.
@MainActor
final class TabBarAccessibilityElement: NSAccessibilityElement {
    enum Part: Equatable {
        case tab(paneID: String)
        case overflow
        case newTab
    }

    let part: Part
    private weak var bar: TabBarView?

    /// A tab was shown or closed from VoiceOver: the tab bars are rebuilt for it (new views), so after the rebuild
    /// VoiceOver is moved onto the new bar's shown tab (`WorkspaceContentViewController.rebuild`).
    /// Only for a rebuild that follows soon (pressing the tab already shown rebuilds nothing).
    private static var voiceOverActionAt: Date?

    static func noteVoiceOverAction() { voiceOverActionAt = Date() }

    /// True once, for the first rebuild within a second of a VoiceOver action.
    static func takeVoiceOverAction() -> Bool {
        defer { voiceOverActionAt = nil }
        return voiceOverActionAt.map { Date().timeIntervalSince($0) < 1 } ?? false
    }

    init(part: Part, bar: TabBarView) {
        self.part = part
        self.bar = bar
        super.init()
        setAccessibilityParent(bar)
        switch part {
        case .tab:
            setAccessibilityRole(.radioButton)
            setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXTabButton")) // as NSTabView's tabs
        case .overflow, .newTab:
            setAccessibilityRole(.button)
        }
    }

    private var tabIndex: Int? {
        guard case .tab(let id) = part else { return nil }
        return bar?.tabs.firstIndex { $0.paneID == id }
    }

    /// Where the part is drawn, in screen coordinates (empty for a tab that is only in the overflow menu).
    override func accessibilityFrame() -> NSRect {
        guard let bar, let window = bar.window else { return .zero }
        let rect: NSRect?
        switch part {
        case .tab: rect = tabIndex.flatMap { bar.visible.contains($0) ? bar.tabRect($0) : nil }
        case .overflow: rect = bar.overflowRect
        case .newTab: rect = bar.plusRect
        }
        guard let rect else { return .zero }
        return window.convertToScreen(bar.convert(rect, to: nil))
    }

    override func accessibilityLabel() -> String? {
        switch part {
        case .tab:
            guard let bar, let index = tabIndex else { return nil }
            let tab = bar.tabs[index]
            let title = tab.title.isEmpty ? TabBarView.defaultTitle(tab.kind) : tab.title
            return tab.mark.map { String(localized: "\(title), \($0.text)", comment: "VoiceOver: a pane tab and what it calls for: Needs you, Failed, Done (#919, #1364)") }
                ?? title
        case .overflow:
            return String(localized: "All Tabs", comment: "VoiceOver: the tab bar's ⌄ button listing every tab (#919)")
        case .newTab:
            return String(localized: "New Tab")
        }
    }

    override func accessibilityHelp() -> String? {
        guard let bar, let index = tabIndex else { return nil }
        return bar.tabs[index].detail
    }

    override func accessibilityValue() -> Any? {
        guard case .tab(let id) = part else { return nil }
        return NSNumber(value: bar?.selectedID == id)
    }

    override func isAccessibilitySelected() -> Bool {
        guard case .tab(let id) = part else { return false }
        return bar?.selectedID == id
    }

    override func accessibilityPerformPress() -> Bool {
        guard let bar else { return false }
        switch part {
        case .tab(let id):
            Self.noteVoiceOverAction()
            bar.onSelect?(id)
        case .overflow:
            guard let rect = bar.overflowRect else { return false }
            // The menu tracks until it closes: answer VoiceOver's press first.
            DispatchQueue.main.async { [weak bar] in bar?.showOverflowMenu(below: rect) }
        case .newTab:
            Self.noteVoiceOverAction()
            bar.onNewTab?()
        }
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard case .tab(let id) = part else { return nil }
        return [NSAccessibilityCustomAction(name: String(localized: "Close Tab")) { [weak bar] in
            guard let bar else { return false }
            TabBarAccessibilityElement.noteVoiceOverAction()
            bar.onClose?(id)
            return true
        }]
    }

    /// VO-Shift-M: the tab's right-click menu (Close Other Tabs, Duplicate Tab…), after answering VoiceOver.
    override func accessibilityPerformShowMenu() -> Bool {
        guard let bar, let index = tabIndex, bar.visible.contains(index) else { return false }
        DispatchQueue.main.async { [weak bar] in
            guard let bar, bar.tabs.indices.contains(index), let menu = bar.tabMenu(index) else { return }
            let rect = bar.tabRect(index)
            menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY + 2), in: bar)
        }
        return true
    }
}

extension TabBarView {
    /// The elements VoiceOver reads, in order: the tabs drawn, then ⌄ (when tabs overflow) and +.
    func accessibilityParts() -> [TabBarAccessibilityElement] {
        var parts: [TabBarAccessibilityElement.Part] = visible.compactMap { tabs.indices.contains($0) ? .tab(paneID: tabs[$0].paneID) : nil }
        if overflowRect != nil { parts.append(.overflow) }
        parts.append(.newTab)
        // The same objects while the parts stay (titles and attention change in place; a new tab list or shown tab
        // comes with a new bar).
        let kept = Dictionary(accessibilityElementsCache.map { ($0.partKey, $0) }, uniquingKeysWith: { first, _ in first })
        let elements = parts.map { kept[TabBarAccessibilityElement.key($0)] ?? TabBarAccessibilityElement(part: $0, bar: self) }
        accessibilityElementsCache = elements
        return elements
    }

    override func accessibilityChildren() -> [Any]? { accessibilityParts() }

    override func accessibilityTabs() -> [Any]? { accessibilityParts().filter { if case .tab = $0.part { true } else { false } } }

    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        accessibilityParts().first { NSPointInRect(point, $0.accessibilityFrame()) } ?? self
    }
}

extension TabBarAccessibilityElement {
    static func key(_ part: Part) -> String {
        switch part {
        case .tab(let id): "tab:" + id
        case .overflow: "overflow"
        case .newTab: "new"
        }
    }

    var partKey: String { Self.key(part) }
}

extension TabBarView {
    /// The shown tab's element, for moving VoiceOver onto it.
    var selectedAccessibilityElement: TabBarAccessibilityElement? {
        accessibilityParts().first { $0.part == .tab(paneID: selectedID ?? "") }
    }
}
