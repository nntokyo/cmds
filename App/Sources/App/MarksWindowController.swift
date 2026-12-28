import AppKit
import CmdsCore
import SwiftUI

/// Help › What the Marks Mean (#1364): every state's mark and word, as they show in the sidebar, the tabs, the menu bar and the widget.
@MainActor
final class MarksWindowController: NSWindowController {
    static let shared = MarksWindowController()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 420), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.title = String(localized: "What the Marks Mean", comment: "Help menu and window title (#1364)")
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let view = NSHostingView(rootView: MarksView())
        window.contentView = view
        window.setContentSize(view.fittingSize)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    #if DEBUG
    /// For `debug.offscreen_snapshot` `marks`.
    static func debugView() -> NSView {
        let view = NSHostingView(rootView: MarksView())
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        return view
    }
    #endif
}

private struct MarksView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(StateMark.allCases, id: \.self) { mark in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    // Working and idle are plain dots in the sidebar.
                    Image(systemName: mark == .idle ? "circle.fill" : mark.symbol)
                        .font(.system(size: mark == .idle || mark == .stopped ? 8 : 15, weight: .semibold))
                        .foregroundStyle(Color(nsColor: mark.color))
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mark.text).font(.body.weight(.semibold))
                        Text(mark.meaning).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Divider()
            Text(String(localized: "Among these marks, orange means one thing only: an agent waits for your answer. ⇧⌘U goes to the next pane with a mark that calls you, questions first.", comment: "What the Marks Mean (#1364)"))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 460, alignment: .leading)
    }
}

private extension StateMark {
    var meaning: String {
        switch self {
        case .question: String(localized: "An agent asks for a permission or an answer, and does not go on without it. The mark stays until you answer, the agent goes on or ends, or you clear the notification.", comment: "What the Marks Mean (#1364)")
        case .failure: String(localized: "A long command or a scheduled run failed, or an agent could not be resumed. The mark goes when you look at the pane.", comment: "What the Marks Mean (#1364)")
        case .finished: String(localized: "An agent or a long command is finished, and you have not looked at it yet.", comment: "What the Marks Mean (#1364)")
        case .notice: String(localized: "A program rang the bell or sent a notification you have not seen yet.", comment: "What the Marks Mean (#1364)")
        case .working: String(localized: "An agent is at work. Nothing to do for you. The sidebar shows a turning spinner.", comment: "What the Marks Mean (#1364)")
        case .idle: String(localized: "An agent waits for its next instruction.", comment: "What the Marks Mean (#1364)")
        case .stopped: String(localized: "The agent that ran here has ended. The sidebar shows only the word; a short row with a branch does not show it.", comment: "What the Marks Mean (#1364)")
        }
    }
}
