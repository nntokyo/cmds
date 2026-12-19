import AppKit
import CmdsCore
import SwiftUI

/// The console's chat (#1118): an agent pane picked from any workspace, and its conversation with the message box as
/// the pane's own chat view has them (`AppController.makeChatView`), so an instruction goes to that agent without
/// leaving the workspace you are in. "Show CLI" in it goes to the pane.
@MainActor
final class ConsoleChatView: NSView {
    private let picker = NSPopUpButton(frame: .zero, pullsDown: false)
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private let chatArea = NSView()
    private var chat: ChatTranscriptView?
    /// The pane `chat` was made for.
    private var chatPaneID: String?
    /// The pane the chat shows, kept while it exists.
    private(set) var paneID: String?
    /// The menu as built: pane ids and titles.
    private var listed: [(id: String, title: String)] = []
    /// Show CLI: the agent's pane in its workspace (the console goes there).
    var onShowPane: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        picker.target = self
        picker.action = #selector(picked(_:))
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.setAccessibilityLabel(String(localized: "Agent to talk to", comment: "console (#1118): the menu of agent panes the console's chat talks to"))
        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        chatArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(picker)
        addSubview(chatArea)
        addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            picker.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            picker.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            chatArea.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 6),
            chatArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            chatArea.trailingAnchor.constraint(equalTo: trailingAnchor),
            chatArea.bottomAnchor.constraint(equalTo: bottomAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: chatArea.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24),
        ])
        showEmpty(String(localized: "No agent is running.", comment: "console chat (#1118): no agent pane to talk to"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The agents to choose from, in the overview's order (the ones that need you first). The chosen one stays while it
    /// is listed; without one, the first that needs you, else the focused pane's agent, else the first.
    func update(agents: [DashboardSnapshot.Agent]) {
        let items = agents.map { (id: $0.id, title: Self.title($0)) }
        if items.map(\.id) != listed.map(\.id) || items.map(\.title) != listed.map(\.title) {
            picker.removeAllItems()
            for (index, agent) in agents.enumerated() {
                picker.addItem(withTitle: items[index].title)
                picker.lastItem?.representedObject = agent.id
                picker.lastItem?.image = Self.dot(NSColor(agent.state.color))
            }
            listed = items
        }
        if paneID == nil || !agents.contains(where: { $0.id == paneID }) {
            let focused = AppController.shared.focusedPane?.id
            paneID = agents.first(where: \.needsYou)?.id ?? agents.first(where: { $0.id == focused })?.id ?? agents.first?.id
        }
        if let index = listed.firstIndex(where: { $0.id == paneID }), picker.indexOfSelectedItem != index {
            picker.selectItem(at: index)
        }
        picker.isHidden = listed.isEmpty
        showChat()
    }

    /// Talk to `paneID` (a click on its card in the overview).
    func choose(_ paneID: String) {
        self.paneID = paneID
        if let index = listed.firstIndex(where: { $0.id == paneID }) { picker.selectItem(at: index) }
        showChat()
    }

    func focusMessageBox() {
        chat?.focusMessageBox()
    }

    @objc private func picked(_ sender: NSPopUpButton) {
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        choose(id)
        focusMessageBox()
    }

    /// The chosen pane's conversation: a view made for it, following its session; a note when it has none yet.
    private func showChat() {
        guard let paneID, let pane = AppController.shared.pane(id: paneID) else {
            removeChat()
            showEmpty(String(localized: "No agent is running.", comment: "console chat (#1118): no agent pane to talk to"))
            return
        }
        guard let source = pane.chatSource else {
            removeChat()
            showEmpty(String(localized: "No conversation in this pane yet.", comment: "console chat (#1118): the chosen agent pane has no session file yet"))
            return
        }
        if let chat, chatPaneID == paneID {
            // Another session in the pane, or the file of a new one now there.
            if chat.sessionKey != source.key || chat.pendingPath?() != nil {
                AppController.shared.followSession(chat, of: pane, source: source)
            }
            return
        }
        removeChat()
        let view = AppController.shared.makeChatView(pane, source: source, path: source.path)
        // As the pane's own chat: the same view reads the pane's other session; no session any more: the note.
        view.onSessionChanged = { [weak self, weak view] in
            guard let self, let view, self.chat === view else { return }
            guard let pane = AppController.shared.pane(id: paneID), let source = pane.chatSource else {
                self.showChat()
                return
            }
            AppController.shared.followSession(view, of: pane, source: source)
        }
        view.onShowCLI = { [weak self] in self?.onShowPane?(paneID) }
        view.translatesAutoresizingMaskIntoConstraints = false
        chatArea.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: chatArea.topAnchor),
            view.leadingAnchor.constraint(equalTo: chatArea.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: chatArea.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: chatArea.bottomAnchor),
        ])
        chat = view
        chatPaneID = paneID
        emptyLabel.isHidden = true
    }

    private func removeChat() {
        chat?.removeFromSuperview()
        chat = nil
        chatPaneID = nil
    }

    private func showEmpty(_ text: String) {
        emptyLabel.stringValue = text
        emptyLabel.isHidden = false
    }

    /// "proj — Claude Code (Idle)".
    private static func title(_ agent: DashboardSnapshot.Agent) -> String {
        "\(agent.workspaceTitle) — \(agent.agent) (\(agent.state.label))"
    }

    private static func dot(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 8, height: 8), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }

    #if DEBUG
    var debugState: [String: JSONValue] {
        var state: [String: JSONValue] = [
            "pane": paneID.map(JSONValue.string) ?? .null, "agents": .array(listed.map { .string($0.title) }),
            "chat": .bool(chat != nil), "note": emptyLabel.isHidden ? .null : .string(emptyLabel.stringValue),
        ]
        if let chat {
            chat.updateComposer()
            if case .object(let shown) = chat.debugState() { state["items"] = shown["items"] ?? .null; state["kinds"] = shown["kinds"] ?? .null }
            state["draft"] = .string(chat.composer.draft)
            state["working"] = .bool(chat.composer.state.working)
            state["focused"] = .bool(chat.window?.firstResponder === chat.composer.textView)
            state["path"] = .string(chat.path)
            if let question = chat.composer.state.question {
                state["question"] = question.question.map(JSONValue.string) ?? .null
                state["options"] = .array(question.options.map { .string("\($0.number). \($0.label)") })
            }
        }
        return state
    }

    /// An option of the question shown, as a click on its button does.
    func debugPick(_ number: Int) { chat?.composer.debugPick(number) }

    /// What the view's timer does while its window is on screen (a test instance's is not): the session check and a
    /// read of the transcript.
    func debugSync() async {
        guard let chat else { return }
        if let current = chat.currentSessionKey, current() != chat.sessionKey || chat.pendingPath?() != nil {
            chat.onSessionChanged?()
        }
        await withCheckedContinuation { continuation in chat.refresh { continuation.resume() } }
    }

    /// Text as typed into the message box, then Return in it (the person's path); whether the box emptied (sent).
    func debugType(_ text: String?, send: Bool) -> Bool? {
        guard let chat else { return nil }
        if let text { chat.composer.draft = text }
        guard send else { return nil }
        let before = chat.composer.draft
        chat.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        return chat.composer.draft.isEmpty && !before.isEmpty
    }
    #endif
}
