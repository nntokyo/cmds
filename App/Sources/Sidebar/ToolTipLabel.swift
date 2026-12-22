import AppKit

/// A label whose tooltip is made when it is about to show, not every time what it says changes (#1185): the agent
/// lines' tooltip changes with every status report, about once a second per agent, and is seldom read.
final class ToolTipLabel: NSTextField, NSViewToolTipOwner {
    /// The tooltip's text now; nil or empty: none.
    var makeToolTip: (() -> String?)?
    private var toolTipTag: NSView.ToolTipTag?

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed || toolTipTag == nil else { return }
        if let toolTipTag { removeToolTip(toolTipTag) }
        toolTipTag = bounds.isEmpty ? nil : addToolTip(bounds, owner: self, userData: nil)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        makeToolTip?() ?? ""
    }

    /// `NSView` gives `toolTip` as the help text to VoiceOver; the same, made when asked.
    override func accessibilityHelp() -> String? { makeToolTip?() ?? super.accessibilityHelp() }

    #if DEBUG
    /// What AppKit would show: nil while no tooltip area is set.
    var debugToolTip: String? {
        toolTipTag.map { view(self, stringForToolTip: $0, point: .zero, userData: nil) }
    }
    #endif
}
