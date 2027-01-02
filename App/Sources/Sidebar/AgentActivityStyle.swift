import AppKit
import CmdsCore

/// The one word and colour of each state (#1364), the same in the sidebar, the tabs, the menu bar and the dashboard.
extension StateMark {
    /// Looked up once (#1170: the sidebar asks on every refresh).
    var text: String {
        switch self {
        case .question: return Self.questionText
        case .failure: return Self.failureText
        case .finished: return Self.finishedText
        case .notice: return Self.noticeText
        case .working: return Self.workingText
        case .idle: return Self.idleText
        case .stopped: return Self.stoppedText
        }
    }

    private static let questionText = String(localized: "Needs Input", comment: "sidebar agent state: waiting for the user's answer or permission")
    private static let failureText = String(localized: "Failed")
    private static let finishedText = String(localized: "Done", comment: "an agent or subagent finished")
    private static let noticeText = String(localized: "Notice", comment: "state: a bell or a program's notice, not seen yet")
    private static let workingText = String(localized: "Working", comment: "sidebar agent state: the agent is busy")
    private static let idleText = String(localized: "Idle", comment: "sidebar agent state: waiting for the next prompt")
    private static let stoppedText = String(localized: "Stopped", comment: "sidebar agent state: the agent exited")

    var color: NSColor {
        switch ink {
        case .orange: return ChromeColors.needsYou
        case .red: return ChromeColors.failed
        case .green: return ChromeColors.done
        case .blue: return ChromeColors.notice
        case .accent: return ChromeColors.horizon
        case .grey: return self == .stopped ? ChromeColors.text3 : ChromeColors.text2
        }
    }
}

/// How a workspace's agent state looks in the sidebar (full rows and the compact rail).
@MainActor
enum AgentActivityStyle {
    /// Nil when nothing calls and no agent ran in the workspace in this run (plain shells get no mark).
    static func mark(for workspace: Workspace) -> StateMark? {
        let activity: StateMark.Activity? = switch workspace.agentActivity {
        case .busy: workspace.agentRetrying ? .failing : .working
        case .needsInput: .asks
        case .idle: .idle
        case .none: workspace.hadAgent ? .stopped : nil
        }
        return .of(calls: workspace.panes.values.compactMap(\.attentionKind), activity: activity)
    }

    /// The agent works and nothing waits to be seen: a spinner (full row) or a pulsing dot (rail) instead of a still mark.
    static func isWorking(_ workspace: Workspace) -> Bool { mark(for: workspace) == .working }

    /// An agent asks and waits.
    static func needsUser(_ workspace: Workspace) -> Bool { mark(for: workspace) == .question }

    /// The mark in front of the title and next to the rail's number: nothing for a stopped agent.
    static func shown(for workspace: Workspace) -> StateMark? { mark(for: workspace).flatMap { $0 == .stopped ? nil : $0 } }
}

/// A state's mark: its shape in its colour (#1364). Working and idle are plain dots.
@MainActor
final class StateMarkView: NSImageView {
    var mark: StateMark? {
        didSet { if mark != oldValue { apply() } }
    }

    init(size: CGFloat) {
        pointSize = size
        super.init(frame: .zero)
        imageScaling = .scaleNone
        isHidden = true
    }

    private let pointSize: CGFloat

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func apply() {
        isHidden = mark == nil
        guard let mark else { return }
        let small = !mark.calls
        let symbol = NSImage(systemSymbolName: small ? "circle.fill" : mark.symbol, accessibilityDescription: mark.text)?
            .withSymbolConfiguration(.init(pointSize: small ? pointSize * 0.62 : pointSize, weight: .semibold))
        image = symbol?.filled(with: mark.color)
    }
}

extension NSImage {
    /// The image's shape in `color`, resolved for the appearance it is drawn in. Not a tint: with Increase Contrast the
    /// system lightens a tint in Dark, and the orange of a question came out as the yellow of a warning (#1498).
    func filled(with color: NSColor) -> NSImage {
        let filled = NSImage(size: size, flipped: false) { [self] rect in
            draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        filled.alignmentRect = alignmentRect
        filled.accessibilityDescription = accessibilityDescription
        return filled
    }
}

/// A path label that drops leading components rather than cutting a name in the middle: `…/projects/my-app`.
final class PathLabel: NSTextField {
    var path = "" {
        didSet { if path != oldValue { fit() } }
    }
    private var fittedWidth: CGFloat = -1

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - fittedWidth) > 0.5 { fit() }
    }

    private func fit() {
        fittedWidth = frame.width
        let text = Self.fitted(path, width: frame.width, font: font ?? .systemFont(ofSize: 11))
        if stringValue != text { stringValue = text }
    }

    /// The whole path if it fits, else `…/` + as many trailing components as fit (at least the last one, which the
    /// label then truncates at its head).
    static func fitted(_ path: String, width: CGFloat, font: NSFont) -> String {
        guard width > 0 else { return path }
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        func fits(_ text: String) -> Bool { (text as NSString).size(withAttributes: attributes).width <= width - 4 }
        if fits(path) { return path }
        let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard components.count > 1 else { return path }
        for count in stride(from: components.count - 1, through: 1, by: -1) {
            let candidate = "…/" + components.suffix(count).joined(separator: "/")
            if fits(candidate) { return candidate }
        }
        return "…/" + (components.last ?? path)
    }
}
