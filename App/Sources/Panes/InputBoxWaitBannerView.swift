import AppKit

/// Slim bar at the top of an agent's pane whose text waits because cmds finds no input box there (#1320,
/// `InputBoxWait`): how much waits and what to do. Never takes the keyboard.
final class InputBoxWaitBannerView: NSVisualEffectView {
    var onDismiss: (() -> Void)?
    private let label = NSTextField(wrappingLabelWithString: "")

    init(text: String) {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        LayerColors.set(self, border: .separatorColor)
        let icon = NSImageView(image: NSImage(systemSymbolName: "text.cursor", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = ChromeColors.caution
        icon.setContentHuggingPriority(.required, for: .horizontal)
        label.font = .systemFont(ofSize: 12)
        label.isSelectable = false
        label.maximumNumberOfLines = 3
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        let dismiss = NSButton(title: String(localized: "Dismiss"), target: self, action: #selector(dismissClicked))
        dismiss.bezelStyle = .rounded
        dismiss.controlSize = .small
        dismiss.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        dismiss.refusesFirstResponder = true
        dismiss.setContentHuggingPriority(.required, for: .horizontal)
        dismiss.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = NSStackView(views: [icon, label, dismiss])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 10, bottom: 5, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        self.text = text
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var text: String {
        get { label.stringValue }
        set {
            guard newValue != label.stringValue || accessibilityLabel() == nil else { return }
            label.stringValue = newValue
            toolTip = newValue
            setAccessibilityLabel(newValue)
        }
    }

    override var acceptsFirstResponder: Bool { false }

    @objc private func dismissClicked() { onDismiss?() }
}
