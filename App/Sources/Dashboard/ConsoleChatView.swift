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
    /// Under the note of an agent without a conversation here (another agent CLI, a Claude Code session before its
    /// first message): its pane.
    private let showPaneButton = NSButton(title: String(localized: "Show Pane", comment: "console chat (#1118): button that goes to the chosen agent's pane, which has no conversation to show in the console"),
                                          target: nil, action: nil)
    private let chatArea = NSView()
    private var chat: ChatTranscriptView?
    /// The pane `chat` was made for.
    private var chatPaneID: String?
    /// The pane the chat shows, kept while it exists.
    private(set) var paneID: String?
    /// The menu as built: pane ids and titles.
    private var listed: [(id: String, title: String)] = []
    /// The local models in the menu (#1121), by name.
    private var listedModels: [String] = []
    /// The models the server set now listed last, kept while a read of it is under way (the monitor forgets a list
    /// it has not read for a while): the menu does not lose them for a moment. Dropped when a read fails or the
    /// server setting changes.
    private var knownModels: (endpoint: OllamaEndpoint, names: [String])?
    /// The local model the chat talks to instead of an agent (#1121), and its conversation shown.
    private(set) var localModel: String?
    private var localChat: LocalModelChat?
    private var localHost: LocalChatHostView?
    /// What was typed for a local model and not sent, by server and model, kept while another is chosen.
    private var localDrafts: [String: String] = [:]
    /// The menu's first item while there is no agent and no model is chosen (the section's header is not a choice).
    private let modelPlaceholder: NSMenuItem = {
        let item = NSMenuItem(title: String(localized: "Choose a local model", comment: "console chat (#1121): the menu's first item when no agent runs and no local model is chosen"),
                              action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }()
    /// Show CLI: the agent's pane in its workspace (the console goes there).
    var onShowPane: ((String) -> Void)?
    /// Esc in the chat with nothing to stop or answer: the keys back to the workspace.
    var onEscape: (() -> Void)?
    /// The chosen pane is gone (closed): the agents are to be read again.
    var onStale: (() -> Void)?
    /// What was typed for an agent and not sent, kept while another is chosen.
    private var drafts: [String: String] = [:]
    /// The chosen agent ended (its pane closed, or it exited) while you typed to it, or with text not sent: its menu
    /// title and that text.
    /// No other agent is chosen for you meanwhile (the rest of the message would go to it): the console keeps the keys
    /// and waits for your choice, whose message box gets the text (`carried`).
    private var closed: (title: String, draft: String)?
    /// Typed for an agent whose pane closed: put into the next message box shown, not sent.
    private var carried: String?
    /// The agent a Start in the console runs (#1118): its new tab's pane, chosen while it starts, and its name. Until it
    /// is listed as an agent the chat says it is starting; no other agent is chosen for you.
    private var awaited: (paneID: String, name: String)?
    /// That Start ran out of time, or its agent did not run: said instead of the chat until you choose an agent.
    private var notStartedNote: String?
    /// The tab of a Start whose agent did not run, which Show Pane goes to (what it printed is there).
    private var notStartedPane: String?
    /// The menu's first item while `closed`.
    private let choosePlaceholder: NSMenuItem = {
        let item = NSMenuItem(title: String(localized: "Choose an agent", comment: "console chat (#1118): the menu's item after the chosen agent's pane closed"),
                              action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }()
    /// The menu's first item while the agent of a Start is not listed yet ("Starting Claude Code…").
    private let startingPlaceholder: NSMenuItem = {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }()

    /// The Start's agent the chat waits for is not in the menu yet.
    private var awaitingUnlisted: Bool {
        guard let awaited else { return false }
        return paneID == awaited.paneID && !listed.contains { $0.id == awaited.paneID }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        picker.target = self
        picker.action = #selector(picked(_:))
        // Its placeholder stays disabled.
        picker.autoenablesItems = false
        picker.translatesAutoresizingMaskIntoConstraints = false
        picker.setAccessibilityLabel(String(localized: "Agent or model to talk to", comment: "console (#1118, #1121): the menu of agent panes and local models the console's chat talks to"))
        // The model server's lists read again when the menu opens (#1121): not read while the chat only shows.
        NotificationCenter.default.addObserver(forName: NSPopUpButton.willPopUpNotification, object: picker, queue: .main) { _ in
            MainActor.assumeIsolated { LocalModelsMonitor.shared.touch() }
        }
        // As wide as the console, its title cut: a long workspace name never widens the console (it holds its width at
        // 480; a menu resists at 750 by default).
        picker.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        (picker.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingTail
        showPaneButton.target = self
        showPaneButton.action = #selector(showPane)
        showPaneButton.bezelStyle = .rounded
        showPaneButton.translatesAutoresizingMaskIntoConstraints = false
        showPaneButton.isHidden = true
        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        chatArea.translatesAutoresizingMaskIntoConstraints = false
        addSubview(picker)
        addSubview(chatArea)
        addSubview(emptyLabel)
        addSubview(showPaneButton)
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
            showPaneButton.topAnchor.constraint(equalTo: emptyLabel.bottomAnchor, constant: 10),
            showPaneButton.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        showEmpty(String(localized: "No agent is running.", comment: "console chat (#1118): no agent pane to talk to"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// The agents to choose from, in the overview's order (the ones that need you first). The chosen one stays while it
    /// is listed; without one, the first that needs you, else the focused pane's agent, else the first.
    /// `localModels`: the model server's last answer (#1121); its installed models that run on it (not Ollama's cloud)
    /// follow the agents in the menu.
    func update(agents listedAgents: [DashboardSnapshot.Agent], localModels: LocalModelsMonitor.Status? = nil) {
        // Only panes there now (the team board may still list one just closed).
        let agents = listedAgents.filter { AppController.shared.pane(id: $0.id) != nil }
        if let awaited {
            if AppController.shared.pane(id: awaited.paneID) == nil {
                // Its tab closed before the agent ran: waits for your choice, as for an agent that ended.
                self.awaited = nil
                if paneID == awaited.paneID {
                    paneID = nil
                    if notStartedNote == nil { closed = (awaited.name, "") }
                }
            } else if let agent = agents.first(where: { $0.id == awaited.paneID }),
                      agent.needsYou || AppController.shared.pane(id: awaited.paneID)
                          .map({ $0.chatSource != nil || !$0.chatComesLater }) ?? true {
                // It runs (its conversation can show, or never will here), or it asks you something: an agent like
                // the others from now on.
                self.awaited = nil
            }
        }
        if let paneID, paneID != awaited?.paneID, !agents.contains(where: { $0.id == paneID }) { chosenPaneClosed(paneID) }
        drafts = drafts.filter { id, _ in AppController.shared.pane(id: id) != nil }
        let items = zip(agents, Self.titles(agents)).map { (id: $0.id, title: $1) }
        var models = currentModels(localModels)
        // The model talked to stays in the menu while its server does not list it (not answering, the model removed).
        if let localModel, !models.contains(localModel) { models.append(localModel) }
        if items.map(\.id) != listed.map(\.id) || items.map(\.title) != listed.map(\.title) || models != listedModels {
            picker.removeAllItems()
            for (agent, item) in zip(agents, items) {
                // Not `addItem(withTitle:)`: it drops an item with the same title as one already there.
                let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
                menuItem.representedObject = agent.id
                menuItem.image = Self.dot(NSColor(agent.state.color))
                picker.menu?.addItem(menuItem)
            }
            if !models.isEmpty {
                if !agents.isEmpty { picker.menu?.addItem(.separator()) }
                let header = NSMenuItem(title: String(localized: "Local Models", comment: "console chat (#1121): the menu's section of local models (Ollama) to talk to"),
                                        action: nil, keyEquivalent: "")
                header.isEnabled = false
                picker.menu?.addItem(header)
                for model in models {
                    let menuItem = NSMenuItem(title: model, action: nil, keyEquivalent: "")
                    menuItem.representedObject = LocalModelPick(name: model)
                    menuItem.image = NSImage(systemSymbolName: "cpu", accessibilityDescription: nil)
                    menuItem.indentationLevel = 1
                    picker.menu?.addItem(menuItem)
                }
            }
            listed = items
            listedModels = models
        }
        if paneID == nil, closed == nil, localModel == nil {
            let focused = AppController.shared.focusedPane?.id
            paneID = agents.first(where: \.needsYou)?.id ?? agents.first(where: { $0.id == focused })?.id ?? agents.first?.id
        }
        updatePlaceholder()
        selectChosen()
        showChat()
    }

    /// The agent started in `paneID` (a new tab) by the console's Start: chosen now, with a note while it starts.
    func awaitStart(of paneID: String, name: String) {
        // A local model talked to is left: the Start's agent is chosen, and its notes show.
        removeLocal()
        // What was typed for the agent shown so far stays with it.
        if let chat, let chatPaneID, !chat.composer.draft.isEmpty { drafts[chatPaneID] = chat.composer.draft }
        awaited = (paneID, name)
        notStartedNote = nil
        notStartedPane = nil
        // Text typed for an agent that ended goes into the new agent's message box, as when you choose one.
        if let closed, !closed.draft.isEmpty {
            carried = [carried, closed.draft].compactMap { $0 }.joined(separator: "\n\n")
        }
        closed = nil
        self.paneID = paneID
        updatePlaceholder()
        selectChosen()
        showChat()
    }

    /// The Start the chat waits for ran out of time (`ConsoleWorkspaces.startLapsed`): said here; no other agent is
    /// chosen for you.
    func startLapsed(paneID: String, name: String) {
        guard awaited?.paneID == paneID else { return }
        awaited = nil
        notStartedNote = String(localized: "\(name) did not start: no terminal was ready in time",
                                comment: "console workspaces (#1118): a Start dropped after 30 s without a ready shell prompt")
        notStartedPane = nil
        closed = (name, "")
        self.paneID = nil
        updatePlaceholder()
        selectChosen()
        showChat()
    }

    /// The Start the chat waits for was typed, but its agent does not run in the tab (`ConsoleWorkspaces.startEnded`:
    /// not installed, it exited at once): said here, with Show Pane to see what it printed; no other agent is chosen.
    func startGone(paneID: String, name: String) {
        guard awaited?.paneID == paneID else { return }
        awaited = nil
        notStartedNote = String(localized: "\(name) is not running in its tab. Show Pane shows what it printed.",
                                comment: "console workspaces (#1118): a Start was typed but the agent did not run (not installed, exited at once)")
        notStartedPane = paneID
        closed = (name, "")
        self.paneID = nil
        updatePlaceholder()
        selectChosen()
        showChat()
    }

    /// Talk to `paneID` (picked in the menu, a click on its card in the overview).
    func choose(_ paneID: String) {
        removeLocal()
        if awaited?.paneID != paneID { awaited = nil }
        notStartedNote = nil
        notStartedPane = nil
        self.paneID = paneID
        if let closed, !closed.draft.isEmpty {
            carried = [carried, closed.draft].compactMap { $0 }.joined(separator: "\n\n")
        }
        closed = nil
        updatePlaceholder()
        selectChosen()
        showChat()
    }

    /// Talk to the local model `name` on the server its menu item came from (#1121).
    func chooseModel(_ name: String) {
        // The same model on the same server: as it is (picked again after the server changed: a new conversation).
        if localModel == name, localChat?.endpoint == LocalModelsMonitor.currentEndpoint() { return }
        removeChat()
        // The same model picked again after the server changed: `showLocal` moves it (its draft, why it changed).
        if localModel != name { removeLocal() }
        awaited = nil
        notStartedNote = nil
        notStartedPane = nil
        paneID = nil
        localModel = name
        // What was typed for an agent that ended goes into this message box, as when you choose another agent.
        if let closed, !closed.draft.isEmpty {
            carried = [carried, closed.draft].compactMap { $0 }.joined(separator: "\n\n")
        }
        closed = nil
        updatePlaceholder()
        selectChosen()
        showChat()
    }

    /// The installed models the chat can talk to: Ollama's cloud models are left out (their prompts would leave the
    /// server's computer).
    static func chatModels(_ status: LocalModelsMonitor.Status?) -> [String] {
        guard let status else { return [] }
        return status.installed.filter { !$0.isCloud }.map(\.name)
    }

    /// The models of the server set now: its last answer, else the ones it listed before while a read of it is under
    /// way; none after a failed read, or when the answer is another server's.
    private func currentModels(_ status: LocalModelsMonitor.Status?) -> [String] {
        let endpoint = LocalModelsMonitor.currentEndpoint()
        if let status, status.endpoint == endpoint {
            knownModels = (endpoint, Self.chatModels(status))
        } else if status != nil || !LocalModelsMonitor.shared.isReading || knownModels?.endpoint != endpoint {
            knownModels = nil
        }
        return knownModels?.names ?? []
    }

    /// The chosen agent is gone (its pane closed, or it is no longer listed as an agent). While you type in the
    /// console, or with text not sent, it waits for your choice (`closed`); otherwise the next read chooses another
    /// agent.
    private func chosenPaneClosed(_ id: String) {
        let draft = chatPaneID == id ? (chat?.composer.draft ?? "") : (drafts[id] ?? "")
        if hasKeyboard(self) || !draft.isEmpty {
            closed = (listed.first { $0.id == id }?.title ?? "", draft)
        }
        paneID = nil
    }

    /// "Choose an agent" first in the menu while the console waits for a choice; "Starting …" while a Start's agent is
    /// not listed yet.
    private func updatePlaceholder() {
        guard let menu = picker.menu else { return }
        if menu.items.contains(where: { $0 === startingPlaceholder }), !awaitingUnlisted {
            menu.removeItem(startingPlaceholder)
        }
        let shown = menu.items.first === choosePlaceholder
        if closed != nil, !shown { menu.insertItem(choosePlaceholder, at: 0) }
        if closed == nil, shown { menu.removeItem(choosePlaceholder) }
        // Only models and none chosen: "Choose a local model" first, not the section's header.
        let wantsModelPlaceholder = listed.isEmpty && !listedModels.isEmpty && localModel == nil && closed == nil && !awaitingUnlisted
        let hasModelPlaceholder = menu.items.contains { $0 === modelPlaceholder }
        if wantsModelPlaceholder, !hasModelPlaceholder { menu.insertItem(modelPlaceholder, at: 0) }
        if !wantsModelPlaceholder, hasModelPlaceholder { menu.removeItem(modelPlaceholder) }
        if awaitingUnlisted, let awaited {
            startingPlaceholder.title = String(localized: "Starting \(awaited.name)…",
                                               comment: "console workspaces (#1118): a Start waits for a terminal's prompt to type the agent's command")
            if !menu.items.contains(where: { $0 === startingPlaceholder }) { menu.insertItem(startingPlaceholder, at: 0) }
        }
        // The menu shows while it has something to say.
        picker.isHidden = listed.isEmpty && listedModels.isEmpty && !awaitingUnlisted
    }

    /// The menu shows the chosen pane (found by its id: titles may repeat), or "Choose an agent".
    private func selectChosen() {
        let item = localModel.map { model in
                picker.itemArray.first { ($0.representedObject as? LocalModelPick)?.name == model }
            } ?? (picker.menu?.items.first === modelPlaceholder ? modelPlaceholder
            : paneID == nil && closed != nil ? choosePlaceholder
            : awaitingUnlisted ? startingPlaceholder
            : picker.itemArray.first(where: { $0.representedObject as? String == paneID }))
        guard let item, picker.selectedItem !== item else { return }
        picker.select(item)
    }

    @objc private func showPane() {
        if let id = paneID ?? notStartedPane { onShowPane?(id) }
    }

    /// The keys to the message box. While it shows a note, they stay in the console when they are in it (not handed to
    /// a terminal), and are not taken from a pane (typing would only beep).
    func focusMessageBox() {
        if let localChat {
            localChat.focusMessageBox()
        } else if let chat {
            chat.focusMessageBox()
        } else if hasKeyboard(self) {
            holdKeyboard()
        }
    }

    /// Esc while it holds the keys on a note: the keys back to the workspace's pane (also ⌘. through
    /// `cancelOperation`). Other keys beep, as before.
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
            onEscape?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    /// The keys back to the workspace's pane when they are in the console's chat (the chat hidden).
    func giveBackKeyboard() {
        guard hasKeyboard(self) else { return }
        AppController.shared.focusSelectedPaneView()
    }

    @objc private func picked(_ sender: NSPopUpButton) {
        if let model = sender.selectedItem?.representedObject as? LocalModelPick {
            chooseModel(model.name)
            focusMessageBox()
            return
        }
        guard let id = sender.selectedItem?.representedObject as? String else { return }
        choose(id)
        focusMessageBox()
    }

    /// The chosen pane's conversation: a view made for it, following its session; a note when it has none yet. The
    /// keyboard stays in the console when the chat it was in is replaced.
    private func showChat() {
        // The keys in the console (its chat, its menu, itself while it showed a note) stay in it.
        let hadKeyboard = hasKeyboard(self)
        if let localModel {
            showLocal(localModel, hadKeyboard: hadKeyboard)
            return
        }
        guard let paneID, let pane = AppController.shared.pane(id: paneID) else {
            if let paneID {
                // Its pane closed between reads: the agents are read now (another chosen, or a choice waited for).
                chosenPaneClosed(paneID)
                DispatchQueue.main.async { [weak self] in self?.onStale?() }
            }
            removeChat()
            if let notStartedNote {
                showEmpty(notStartedNote, paneButton: notStartedPane.map { AppController.shared.pane(id: $0) != nil } ?? false)
            } else if let closed, !listed.isEmpty {
                showEmpty(closed.draft.isEmpty
                    ? String(localized: "“\(closed.title)” is no longer running. Choose another agent from the menu.",
                             comment: "console chat (#1118): the agent typed to ended (its pane closed, or it exited); %@ is its menu title")
                    : String(localized: "“\(closed.title)” is no longer running. Choose another agent from the menu: what you typed goes into its message box.",
                             comment: "console chat (#1118): the agent typed to ended (its pane closed, or it exited) with text not sent; %@ is its menu title"))
            } else if !listedModels.isEmpty {
                showEmpty(String(localized: "No agent is running. You can talk to a local model from the menu.",
                                 comment: "console chat (#1121): no agent pane to talk to, local models listed"))
            } else {
                showEmpty(String(localized: "No agent is running.", comment: "console chat (#1118): no agent pane to talk to"))
            }
            updatePlaceholder()
            selectChosen()
            if hadKeyboard { holdKeyboard() }
            return
        }
        guard let source = pane.chatSource else {
            removeChat()
            if let awaited, awaited.paneID == paneID {
                // Its tab is starting the agent: the conversation shows here once it runs (its CLI is in the tab).
                showEmpty(String(localized: "Starting \(awaited.name)… Its conversation shows here once it runs.",
                                 comment: "console chat (#1118): an agent started from a workspace card (the Dashboard window or the console's Overview), not running yet; %@ is its name (Claude Code)"),
                          paneButton: true)
                if hadKeyboard { holdKeyboard() }
                return
            }
            showEmpty(pane.chatComesLater
                ? String(localized: "No conversation in this pane yet.", comment: "console chat (#1118): the chosen agent pane has no session file yet")
                : String(localized: "This agent's conversation cannot be shown here.",
                         comment: "console chat (#1118): an agent whose conversation the chat does not read (over SSH, another agent CLI)"),
                      paneButton: true)
            if hadKeyboard { holdKeyboard() }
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
        // Its own text kept from before, and what was typed for an agent whose pane closed.
        let draft = [drafts.removeValue(forKey: paneID), carried].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        carried = nil
        let view = AppController.shared.makeChatView(pane, source: source, path: source.path, draft: draft)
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
        view.onEscape = { [weak self] in self?.onEscape?() }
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
        showPaneButton.isHidden = true
        if hadKeyboard { view.focusMessageBox() }
    }

    /// Whether the keys go into `view` (its message box, its find bar, the transcript).
    private func hasKeyboard(_ view: NSView) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field.isDescendant(of: view)
        }
        return (responder as? NSView)?.isDescendant(of: view) == true
    }

    /// Takes the keys while it shows a note: not handed to the window, whose next workspace rebuild would give them
    /// to a terminal (typing meant for an agent would land there).
    override var acceptsFirstResponder: Bool { chat == nil && localHost == nil }

    private func holdKeyboard() {
        window?.makeFirstResponder(self)
    }

    private func removeChat() {
        if let chat, let chatPaneID {
            // Typed and not sent: back when this agent is chosen again.
            drafts[chatPaneID] = chat.composer.draft.isEmpty ? nil : chat.composer.draft
        }
        chat?.removeFromSuperview()
        chat = nil
        chatPaneID = nil
    }

    /// Key of a draft for a local model: its server and name.
    private static func draftKey(_ endpoint: OllamaEndpoint, _ model: String) -> String { "\(endpoint.url.absoluteString)\n\(model)" }

    /// The conversation with the local model `name` (#1121) on the server set now (the one its menu lists).
    private func showLocal(_ name: String, hadKeyboard: Bool) {
        let endpoint = LocalModelsMonitor.currentEndpoint()
        if let localChat, localChat.model == name, localChat.endpoint == endpoint { return }
        // The same model opened again because the server setting changed: what was typed goes along, and a reply being
        // written (stopped now) is said.
        let moved = localChat.flatMap { $0.model == name ? $0 : nil }
        let stoppedByMove = moved?.replying == true
        removeChat()
        removeLocal()
        let movedDraft = moved.flatMap { localDrafts.removeValue(forKey: Self.draftKey($0.endpoint, $0.model)) }
        localModel = name
        let chat = LocalModelChat(endpoint: endpoint, model: name)
        chat.draft = [localDrafts.removeValue(forKey: Self.draftKey(endpoint, name)), movedDraft, carried].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        carried = nil
        if moved != nil {
            chat.say(stoppedByMove
                ? String(localized: "The model server was changed in Settings: the reply being written was stopped, and this is the model's conversation on the new server.",
                         comment: "console chat with a local model (#1121): the server setting changed while a reply was written")
                : String(localized: "The model server was changed in Settings: this is the model's conversation on the new server.",
                         comment: "console chat with a local model (#1121): the server setting changed; the chat shows the new server's conversation"))
        }
        let host = LocalChatHostView(chat: chat)
        host.onEscape = { [weak self] in self?.onEscape?() }
        host.translatesAutoresizingMaskIntoConstraints = false
        chatArea.addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: chatArea.topAnchor),
            host.leadingAnchor.constraint(equalTo: chatArea.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: chatArea.trailingAnchor),
            host.bottomAnchor.constraint(equalTo: chatArea.bottomAnchor),
        ])
        localChat = chat
        localHost = host
        emptyLabel.isHidden = true
        showPaneButton.isHidden = true
        if hadKeyboard { chat.focusMessageBox() }
    }

    /// The local model's conversation closed (a reply being written stops); its text not sent is kept.
    private func removeLocal() {
        if let localChat {
            localChat.close()
            localDrafts[Self.draftKey(localChat.endpoint, localChat.model)] = localChat.draft.isEmpty ? nil : localChat.draft
            // Drafts for other servers go once there are many; the server set now keeps all of its own (also for models
            // it did not list for a moment).
            if localDrafts.count > 10 {
                let prefix = "\(LocalModelsMonitor.currentEndpoint().url.absoluteString)\n"
                localDrafts = localDrafts.filter { $0.key.hasPrefix(prefix) }
            }
        }
        localHost?.removeFromSuperview()
        localHost = nil
        localChat = nil
        localModel = nil
    }

    private func showEmpty(_ text: String, paneButton: Bool = false) {
        emptyLabel.stringValue = text
        emptyLabel.isHidden = false
        showPaneButton.isHidden = !paneButton
    }

    /// "Claude Code (Idle) — proj": the agent first, so a long workspace name cut at the menu's width leaves it. Agents
    /// of one kind in one workspace numbered in the order of their panes ("Claude Code 2 (Idle) — proj").
    static func titles(_ agents: [DashboardSnapshot.Agent]) -> [String] {
        let keys = agents.map { [$0.workspace, $0.agent] }
        var panes: [[String]: [String]] = [:]
        for (agent, key) in zip(agents, keys) { panes[key, default: []].append(agent.id) }
        // Pane ids are "p" and a number given in order of opening.
        func opened(_ a: String, _ b: String) -> Bool { (a.count, a) < (b.count, b) }
        return zip(agents, keys).map { agent, key in
            let same = (panes[key] ?? []).sorted(by: opened)
            let number = same.count > 1 ? " \((same.firstIndex(of: agent.id) ?? 0) + 1)" : ""
            return String(localized: "\(agent.agent)\(number) (\(agent.state.label)) — \(agent.workspaceTitle)",
                          comment: "console chat (#1118): an agent in the menu: the agent and its number among its kind in the workspace (empty for one), its state, its workspace")
        }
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
            // The menu's choice (its pane) and title, and whether Show Pane is offered.
            "selected": (picker.selectedItem?.representedObject as? String).map(JSONValue.string) ?? .null,
            "selected_title": picker.selectedItem.map { .string($0.title) } ?? .null,
            "show_pane": .bool(!showPaneButton.isHidden),
            "holds_keys": .bool(window?.firstResponder === self),
            "waits_for_choice": .bool(closed != nil),
            "carried": carried.map(JSONValue.string) ?? .null,
            // A Start's agent the chat waits for (its tab's pane).
            "awaiting": awaited.map { .string($0.paneID) } ?? .null,
            // #1121: the local models listed, the one talked to and its conversation.
            "local_models": .array(listedModels.map(JSONValue.string)),
            "local_model": localModel.map(JSONValue.string) ?? .null,
        ]
        if let localChat {
            state["local"] = .object([
                "endpoint": .string(localChat.endpoint.url.absoluteString),
                "replying": .bool(localChat.replying), "thinking": .bool(localChat.thinking),
                "draft": .string(localChat.draft), "note": localChat.note.map(JSONValue.string) ?? .null,
                "focused": .bool(localHost?.hasKeyboard ?? false), "loaded": .bool(localChat.loaded),
                "last_key": .string(localHost?.debugLastKey ?? ""),
                "messages": .array(localChat.shown.messages.map { message in
                    .object(["role": .string(message.role.rawValue), "content": .string(message.content),
                             "ending": message.ending.map { .string($0.rawValue) } ?? .null,
                             "error": message.error.map(JSONValue.string) ?? .null,
                             "tokens": message.replyTokens.map { .number(Double($0)) } ?? .null])
                }),
            ])
        }
        if let chat {
            chat.updateComposer()
            if case .object(let shown) = chat.debugState() { state["items"] = shown["items"] ?? .null; state["kinds"] = shown["kinds"] ?? .null }
            state["draft"] = .string(chat.composer.draft)
            state["working"] = .bool(chat.composer.state.working)
            state["focused"] = .bool(chat.window?.firstResponder === chat.composer.textView)
            state["path"] = .string(chat.path)
            state["find_open"] = .bool(chat.find.isOpen)
            if let question = chat.composer.state.question {
                state["question"] = question.question.map(JSONValue.string) ?? .null
                state["options"] = .array(question.options.map { .string("\($0.number). \($0.label)") })
            }
        }
        return state
    }

    /// The local model talked to (#1121): `pick` chosen in the menu as a person's choice; `send` typed and sent,
    /// `stop` and `new` as their buttons. Whether the menu had `pick`.
    func debugLocal(pick: String?, send: String?, stop: Bool, new: Bool, draft: String? = nil) -> Bool? {
        var found: Bool?
        if let pick {
            found = false
            if let item = picker.itemArray.first(where: { ($0.representedObject as? LocalModelPick)?.name == pick }) {
                picker.select(item)
                picked(picker)
                found = true
            }
        }
        if let send, let localChat {
            localChat.draft = send
            localChat.send()
        }
        // Text into the message box, not sent (then `llm_key`).
        if let draft, let localChat { localChat.draft = draft }
        if stop { localChat?.stop() }
        if new { localChat?.newConversation() }
        return found
    }

    /// An option of the question shown, as a click on its button does.
    func debugPick(_ number: Int) { chat?.composer.debugPick(number) }

    /// An agent chosen in the menu, as a person's choice (`picked`).
    func debugChoose(_ paneID: String) -> Bool {
        guard let item = picker.itemArray.first(where: { $0.representedObject as? String == paneID }) else { return false }
        picker.select(item)
        picked(picker)
        return true
    }

    /// Show Pane pressed (when it is offered).
    func debugShowPane() -> Bool {
        guard !showPaneButton.isHidden else { return false }
        showPaneButton.performClick(nil)
        return true
    }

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

/// A local model's item in the chat's menu (#1121).
private final class LocalModelPick: NSObject {
    let name: String
    init(name: String) { self.name = name }
}
