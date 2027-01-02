import AppKit
import CmdsCore
import SwiftUI

/// Window › Agent Turns (#1096): every prompt an agent answered in any pane, newest first, with its workspace, pane,
/// account, model, time taken and cost (`AppController.agentTurns`). The search field matches the workspace, pane,
/// account, model and agent; the total is of the turns shown. A double-click goes to the turn's pane when it is open.
@MainActor
final class AgentTurnsWindowController: NSWindowController, NSWindowDelegate {
    static let shared = AgentTurnsWindowController()

    private let model = AgentTurnsModel()
    private var observer: NSObjectProtocol?

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 520),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        window.title = String(localized: "Agent Turns", comment: "Agent Turns window title (#1096)")
        window.isReleasedWhenClosed = false
        window.identifier = NSUserInterfaceItemIdentifier("cmds.agentTurns")
        window.minSize = NSSize(width: 560, height: 300)
        // Isolated instances keep no frame (#1163).
        let frameName = CmdsEnv.autosaveName("cmds.agentTurns")
        if frameName.isEmpty || !window.setFrameUsingName(frameName) { window.center() }
        window.setFrameAutosaveName(frameName)
        super.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: AgentTurnsView(model: model, onOpen: { paneID in
            AgentTurnsWindowController.shared.go(to: paneID)
        }, onClear: {
            AgentTurnsWindowController.shared.confirmClear()
        }))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc func showAgentTurns(_ sender: Any?) { showWindow(sender) }

    override func showWindow(_ sender: Any?) {
        refresh()
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: .agentTurnsChanged, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { AgentTurnsWindowController.shared.refresh() }
            }
        }
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
    }

    func windowWillClose(_ notification: Notification) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if !AppDelegate.isTerminating { model.turns = [] }
    }

    func refresh() {
        // The turns that end with cmds each ask for this.
        guard !AppDelegate.isTerminating else { return }
        model.turns = AppController.shared.agentTurns.turns
    }

    private func go(to paneID: String) {
        do {
            try AppController.shared.goToPanes { try AppController.shared.focusPane(id: paneID) }
            AppController.shared.window?.makeKeyAndOrderFront(nil)
        } catch {
            NSSound.beep()
        }
    }

    private func confirmClear() {
        guard let window, !AppController.shared.agentTurns.turns.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Clear the turn log?", comment: "Agent Turns (#1096): clear confirmation")
        alert.informativeText = String(localized: "Every turn in the list is removed. Agents and their sessions are not affected.",
                                       comment: "Agent Turns (#1096): clear confirmation detail")
        let clear = alert.addButton(withTitle: String(localized: "Clear", comment: "Agent Turns (#1096): clear button"))
        clear.hasDestructiveAction = true
        clear.keyEquivalent = ""
        alert.addButton(withTitle: String(localized: "Cancel")).keyEquivalent = "\r"
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            AppController.shared.clearAgentTurns()
        }
    }
}

@MainActor
final class AgentTurnsModel: ObservableObject {
    @Published var turns: [AgentTurn] = []
}

struct AgentTurnsView: View {
    @ObservedObject var model: AgentTurnsModel
    let onOpen: (String) -> Void
    let onClear: () -> Void
    @State private var query = ""
    @State private var selection: AgentTurn.ID?

    private var shown: [AgentTurn] { model.turns.filter { $0.matches(query) } }

    var body: some View {
        let shown = shown
        VStack(spacing: 0) {
            TextField(String(localized: "Workspace, pane, account or model", comment: "Agent Turns (#1096): search prompt"),
                      text: $query)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            Divider()
            Table(shown, selection: $selection) {
                TableColumn(String(localized: "Started", comment: "Agent Turns column (#1096)")) { turn in
                    Text(turn.startedAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                        .monospacedDigit()
                }
                .width(min: 90, ideal: 120)
                TableColumn(String(localized: "Workspace", comment: "Agent Turns column (#1096)")) { turn in
                    Text(turn.workspace ?? "—").lineLimit(1)
                }
                TableColumn(String(localized: "Pane", comment: "Agent Turns column (#1096)")) { turn in
                    Text(turn.pane).lineLimit(1)
                }
                TableColumn(String(localized: "Account", comment: "Agent Turns column (#1096)")) { turn in
                    Text(turn.account ?? turn.agent.displayName).lineLimit(1)
                }
                .width(min: 60, ideal: 90)
                TableColumn(String(localized: "Model", comment: "Agent Turns column (#1096)")) { turn in
                    Text(turn.model ?? "—").lineLimit(1)
                }
                .width(min: 60, ideal: 90)
                TableColumn(String(localized: "Time", comment: "Agent Turns column (#1096): how long the turn took")) { turn in
                    Text(Self.duration(turn.duration)).monospacedDigit()
                }
                .width(min: 50, ideal: 60)
                TableColumn(String(localized: "Cost", comment: "Agent Turns column (#1096)")) { turn in
                    Text(turn.costUSD.map(Self.cost) ?? "—").monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .width(min: 50, ideal: 70)
            }
            .contextMenu(forSelectionType: AgentTurn.ID.self) { _ in } primaryAction: { ids in
                if let id = ids.first, let turn = shown.first(where: { $0.id == id }) { onOpen(turn.paneID) }
            }
            Divider()
            HStack {
                Text(Self.summary(shown)).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button(String(localized: "Clear…", comment: "Agent Turns (#1096): clear the log")) { onClear() }
                    .disabled(model.turns.isEmpty)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .overlay {
            if model.turns.isEmpty {
                Text(String(localized: "Turns of Claude Code panes appear here with their cost.",
                            comment: "Agent Turns (#1096): empty list"))
                    .foregroundStyle(.secondary)
            }
        }
    }

    static func cost(_ value: Double) -> String { String(format: "$%.2f", value) }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func summary(_ turns: [AgentTurn]) -> String {
        let total = AgentTurnLog.totalCost(turns).map(cost) ?? "—"
        return String(localized: "\(turns.count) turns · \(total)", comment: "Agent Turns (#1096): count and total cost of the turns shown")
    }
}
