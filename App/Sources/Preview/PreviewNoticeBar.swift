import AppKit

/// A line under a preview pane's header that says why the content is not current, with one button to fix it
/// (#919: a device's live view that stopped). Hidden while there is nothing to say.
@MainActor
final class PreviewNoticeBar: NSView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private let separator = NSBox()
    private var action: (() -> Void)?
    /// The button was pressed: the next text is news even when it is the same (a Resume that failed again).
    private var pressedSinceShown = false
    private var height: NSLayoutConstraint!

    var text: String? { isHidden ? nil : label.stringValue }

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        LayerColors.set(self, background: .windowBackgroundColor)
        iconView.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: nil)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.bezelStyle = .push
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.target = self
        button.action = #selector(pressed)
        button.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [iconView, label, button])
        row.orientation = .horizontal
        row.spacing = 6
        row.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        row.translatesAutoresizingMaskIntoConstraints = false
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        addSubview(separator)
        height = heightAnchor.constraint(equalToConstant: 0)
        // While hidden the bar is 0 points high: the row and separator give way instead of breaking `height`.
        let top = row.topAnchor.constraint(equalTo: topAnchor)
        top.priority = .defaultHigh
        let rowBottom = row.bottomAnchor.constraint(equalTo: separator.topAnchor)
        rowBottom.priority = .defaultHigh
        clipsToBounds = true
        NSLayoutConstraint.activate([
            height,
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            top,
            rowBottom,
            iconView.widthAnchor.constraint(equalToConstant: 14),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Shows `text` with a button titled `actionTitle` that runs `action`; nil text hides the bar.
    func show(_ text: String?, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        guard let text else {
            isHidden = true
            height.constant = 0
            self.action = nil
            return
        }
        label.toolTip = text
        setAccessibilityLabel(text)
        button.title = actionTitle ?? ""
        button.isHidden = actionTitle == nil || action == nil
        button.isEnabled = true
        self.action = action
        let wasHidden = isHidden, changed = text != label.stringValue || wasHidden || pressedSinceShown
        pressedSinceShown = false
        label.stringValue = text
        isHidden = false
        height.constant = 28
        if wasHidden { NSAccessibility.post(element: self, notification: .layoutChanged) }
        guard changed else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    @objc private func pressed() {
        pressedSinceShown = true
        button.isEnabled = false // until the action shows the next state; a second press would start twice
        action?()
    }

    #if DEBUG
    /// Tests: presses the button as a click would.
    func debugPress() -> Bool {
        guard !isHidden, !button.isHidden, button.isEnabled else { return false }
        button.performClick(nil)
        return true
    }
    #endif
}
