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
            return tab.attention
                ? String(localized: "\(title), needs attention", comment: "VoiceOver: a pane tab whose agent waits for you (#919)")
                : title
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
        case .tab(let id): bar.onSelect?(id)
        case .overflow: if let rect = bar.overflowRect { bar.showOverflowMenu(below: rect) } else { return false }
        case .newTab: bar.onNewTab?()
        }
        return true
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard case .tab(let id) = part else { return nil }
        return [NSAccessibilityCustomAction(name: String(localized: "Close Tab")) { [weak bar] in
            guard let bar else { return false }
            bar.onClose?(id)
            return true
        }]
    }
}

extension TabBarView {
    /// The elements VoiceOver reads, in order: the tabs drawn, then ⌄ (when tabs overflow) and +.
    func accessibilityParts() -> [TabBarAccessibilityElement] {
        var parts: [TabBarAccessibilityElement.Part] = visible.compactMap { tabs.indices.contains($0) ? .tab(paneID: tabs[$0].paneID) : nil }
        if overflowRect != nil { parts.append(.overflow) }
        parts.append(.newTab)
        // The same objects while the parts stay, so VoiceOver keeps its place when titles change.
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
