import AppKit

/// Slim bar at the top of an SSH pane whose host has not answered a key for `SSHAnswerWatch.limit` (#919): "No answer
/// from home for 10 s. The connection may be lost." with Reconnect and Dismiss. Never takes the keyboard.
final class SSHNoAnswerBannerView: NSVisualEffectView {
    var onReconnect: (() -> Void)?
    var onDismiss: (() -> Void)?

    init(host: String, seconds: Int) {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        LayerColors.set(self, border: .separatorColor)
        let icon = NSImageView(image: NSImage(systemSymbolName: "wifi.exclamationmark", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        icon.contentTintColor = ChromeColors.caution
        icon.setContentHuggingPriority(.required, for: .horizontal)
        let text = String(localized: "No answer from \(host) for \(seconds) s. The connection may be lost.",
                          comment: "SSH pane banner (#919): the host did not echo a key")
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolTip = String(localized: "Reconnect ends this ssh and starts it again. Dismiss keeps waiting.",
                         comment: "SSH pane banner tooltip (#919)")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
        let stack = NSStackView(views: [icon, label, button(String(localized: "Reconnect"), #selector(reconnectClicked), primary: true),
                                        button(String(localized: "Dismiss"), #selector(dismissClicked))])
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
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }

    private func button(_ title: String, _ action: Selector, primary: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.refusesFirstResponder = true
        if primary { button.bezelColor = .controlAccentColor }
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    @objc private func reconnectClicked() { onReconnect?() }
    @objc private func dismissClicked() { onDismiss?() }
}
