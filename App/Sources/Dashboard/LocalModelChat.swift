import AppKit
import CmdsCore
import SwiftUI

/// A conversation with a local model in the console's chat (#1121): what you write goes to the model on its server
/// (`OllamaClient.chat`) with the conversation so far and nothing else (cmds adds no system prompt: the model's own, from
/// its Modelfile, applies), its reply comes in as it is written, and the conversation is kept per server and model
/// (`LocalChatStore`). Only that server gets it: the server set when the model was picked, and only while it is still
/// the one set (Settings › Agents › Local models, else `OLLAMA_HOST`, else this Mac).
@MainActor
final class LocalModelChat: ObservableObject {
    let endpoint: OllamaEndpoint
    let model: String
    /// "this Mac", or the server's host.
    let place: String
    /// The messages, the reply being written among them (its text so far is `partial`, not in it).
    @Published private(set) var conversation: LocalChatConversation
    /// The text so far of the reply being written (`replyID`), drawn in its place.
    @Published private(set) var partial = ""
    /// The reply being written (Stop shows); its events and its end count only while it is this one.
    @Published private(set) var replyID: UUID?
    /// The reply so far holds reasoning only (a thinking model): "Thinking…". The reasoning itself is not shown or kept.
    @Published private(set) var thinking = false
    @Published var draft = ""
    /// Said above the message box: the server changed, the conversation could not be kept.
    @Published private(set) var note: String?
    /// The kept conversation is read (in the background): nothing is sent before.
    @Published private(set) var loaded = false
    /// The kept file could be neither read nor set aside: nothing is saved over it (the chat still works).
    private(set) var writable = true
    /// Asks the message box for the keys (its value changes).
    @Published private(set) var focusRequest = 0
    /// When Stop was last pressed (Esc right after it does not leave the chat).
    private(set) var stoppedAt: TimeInterval = 0

    var replying: Bool { replyID != nil }

    /// Tokens come in faster than they are drawn: kept here and added to `partial` about 12 times a second.
    private var pending = ""
    private var flushScheduled = false
    /// The end's figures of the reply being written, once its last line came (Stop after it keeps it complete).
    private var replyStats: OllamaChatStats?
    private let runner = Runner()
    private let supportDirectory: URL
    private var lastSave = Date.distantPast

    /// Writes (and reads) of the conversations, in order, off the main thread.
    nonisolated static let storeQueue = DispatchQueue(label: "tokyo.n-n.cmds.local-chats", qos: .utility)
    /// Saves of a reply being written: at most this often (and at its end).
    static let saveEvery: TimeInterval = 2
    nonisolated static let flushEvery: TimeInterval = 0.08

    /// The reply's task and the quit observer: cancelled and removed when the chat goes.
    private final class Runner {
        var task: Task<Void, Never>?
        var observer: NSObjectProtocol?
        deinit {
            task?.cancel()
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
    }

    init(endpoint: OllamaEndpoint, model: String, supportDirectory: URL = CmdsEnv.supportDirectoryURL()) {
        self.endpoint = endpoint
        self.model = model
        self.supportDirectory = supportDirectory
        place = LocalModelsMonitor.place(of: endpoint)
        conversation = LocalChatConversation(endpoint: endpoint.url.absoluteString, model: model)
        // Read after any save still queued (this model closed a moment ago).
        let address = endpoint.url.absoluteString
        Self.storeQueue.async { [weak self] in
            let loaded = LocalChatStore.load(endpoint: address, model: model, supportDirectory: supportDirectory)
            var kept = loaded.conversation
            // A reply that was being written when cmds quit (or the chat closed elsewhere): stopped where it was.
            kept.markUnfinishedStopped()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.conversation = kept
                    self.writable = loaded.writable
                    if !loaded.writable {
                        self.note = String(localized: "The kept conversation could not be read, and it is left as it is: this one is not kept.",
                                           comment: "console chat with a local model (#1121): the conversation file is damaged and could not be moved aside")
                    }
                    self.loaded = true
                }
            }
        }
        runner.observer = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                                 queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    var canSend: Bool { loaded && !replying && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func focusMessageBox() { focusRequest += 1 }

    /// Said above the message box (a chat opened again for another server says why).
    func say(_ text: String) { note = text }

    /// The conversation as shown: the reply being written with its text so far.
    var shown: LocalChatConversation {
        var shown = conversation
        if let replyID, let index = shown.messages.lastIndex(where: { $0.id == replyID }) {
            shown.messages[index].content = partial + pending
        }
        return shown
    }

    /// The message box's text to the model.
    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard loaded, !replying, !text.isEmpty else { return }
        // Only to the server it was picked on: a server set since (Settings, OLLAMA_HOST) is another conversation.
        guard LocalModelsMonitor.currentEndpoint() == endpoint else {
            note = String(localized: "The model server was changed in Settings: choose the model again from the menu.",
                          comment: "console chat with a local model (#1121): the server setting moved while this conversation was open")
            return
        }
        guard !LocalModelsMonitor.shared.isCloud(model) else {
            note = String(localized: "\(model) runs in Ollama's cloud service: cmds sends prompts only to your own model server.",
                          comment: "console chat with a local model (#1121): a cloud model is refused; %@ is its name")
            return
        }
        note = nil
        draft = ""
        conversation.append(LocalChatMessage(role: .user, content: text))
        let messages = conversation.requestMessages()
        let reply = LocalChatMessage(role: .assistant, content: "")
        conversation.append(reply)
        let id = reply.id
        replyID = id
        partial = ""
        pending = ""
        replyStats = nil
        thinking = false
        save(force: true)
        let stream = OllamaClient(endpoint: endpoint).chat(model: model, messages: messages)
        runner.task = Task { [weak self] in
            var failure: String?
            do {
                for try await event in stream {
                    // Stopped: what is still buffered is not taken.
                    if Task.isCancelled { break }
                    guard let self, self.replyID == id else { return }
                    switch event {
                    case .text(let text):
                        self.thinking = false
                        self.pending += text
                        self.scheduleFlush()
                    case .thinking:
                        // Its reasoning is not shown or kept: only that it reasons, before any of the reply.
                        if self.partial.isEmpty, self.pending.isEmpty { self.thinking = true }
                    case .done(let stats):
                        self.replyStats = stats
                    }
                }
            } catch is CancellationError {
            } catch {
                failure = Self.describe(error)
            }
            guard let self, self.replyID == id else { return }
            self.finish(stopped: Task.isCancelled, failure: failure)
        }
    }

    /// Stops the reply where it is (it stays, marked as stopped; one complete already stays complete).
    func stop() {
        guard replying else { return }
        stoppedAt = ProcessInfo.processInfo.systemUptime
        runner.task?.cancel()
        finish(stopped: true, failure: nil)
    }

    /// A new conversation: the kept one is removed (a reply being written stops).
    func newConversation() {
        replyID = nil
        runner.task?.cancel()
        runner.task = nil
        partial = ""
        pending = ""
        thinking = false
        note = nil
        conversation.messages = []
        save(force: true)
        focusMessageBox()
    }

    /// Called when the chat is closed (another agent or model chosen, the console gone): a reply being written stops
    /// and is kept as far as it came.
    func close() {
        stop()
    }

    /// The reply being written ends: its text in its message, how it ended, kept.
    private func finish(stopped: Bool, failure: String?) {
        guard let id = replyID else { return }
        let text = partial + pending
        let stats = replyStats
        update(id) {
            $0.content = text
            if let stats {
                // Complete (also when Stop came after its last line): 0 when the server gave no count.
                $0.replyTokens = stats.replyTokens ?? 0
                $0.tokensPerSecond = stats.tokensPerSecond
                $0.promptCut = stats.promptCut ? true : nil
            } else if stopped {
                $0.ending = .stopped
            } else {
                $0.ending = .failed
                $0.error = failure ?? String(localized: "The reply failed.",
                                             comment: "console chat with a local model (#1121): a reply that failed without a reason")
            }
        }
        replyID = nil
        partial = ""
        pending = ""
        replyStats = nil
        thinking = false
        runner.task = nil
        save(force: true)
        if stats != nil {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: String(localized: "\(model) replied", comment: "console chat with a local model (#1121): VoiceOver says a reply is complete; %@ is the model"),
                                            .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flushEvery) { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private func flush() {
        flushScheduled = false
        guard replyID != nil, !pending.isEmpty else { return }
        partial += pending
        pending = ""
        save(force: false)
    }

    private func update(_ id: UUID, _ change: (inout LocalChatMessage) -> Void) {
        guard let index = conversation.messages.lastIndex(where: { $0.id == id }) else { return }
        change(&conversation.messages[index])
    }

    /// Kept in the background (a reply being written: at most every `saveEvery`); before the conversation is read,
    /// nothing is written over it.
    private func save(force: Bool) {
        guard loaded, writable else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastSave) >= Self.saveEvery else { return }
        lastSave = now
        let snapshot = shown
        let supportDirectory = supportDirectory
        Self.storeQueue.async { [weak self] in
            do {
                try LocalChatStore.save(snapshot, supportDirectory: supportDirectory)
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.note = String(localized: "The conversation could not be kept: \(message)",
                                            comment: "console chat with a local model (#1121): writing it to the support folder failed")
                    }
                }
            }
        }
    }

    /// cmds quits: kept now (a reply being written as far as it came, stopped).
    private func saveNow() {
        guard loaded, writable else { return }
        var snapshot = shown
        snapshot.markUnfinishedStopped()
        let supportDirectory = supportDirectory
        Self.storeQueue.sync { try? LocalChatStore.save(snapshot, supportDirectory: supportDirectory) }
    }

    /// Why a reply failed, as the chat says it.
    static func describe(_ error: any Error) -> String {
        guard let error = error as? OllamaError else { return error.localizedDescription }
        switch error {
        case .unreachable(let address):
            return String(localized: "No model server answers at \(address).",
                          comment: "console chat with a local model (#1121): Ollama not running or not reachable")
        case .timedOut(let address):
            return String(localized: "The model server at \(address) did not answer in time.",
                          comment: "console chat with a local model (#1121): no reply in time")
        case .interrupted(let address):
            return String(localized: "The connection to \(address) ended before the reply did.",
                          comment: "console chat with a local model (#1121): the stream ended early")
        case .cloudModel(let model):
            return String(localized: "\(model) runs in Ollama's cloud service: cmds sends prompts only to your own model server.",
                          comment: "console chat with a local model (#1121): a cloud model is refused; %@ is its name")
        case .cannotCheck(let model, _):
            return String(localized: "The model server did not say where \(model) runs, so nothing was sent. cmds sends prompts only to your own model server.",
                          comment: "console chat with a local model (#1121): the model's details could not be read, so it might run in the cloud")
        case .cloudReply(let model, _):
            return String(localized: "\(model) answered from another computer (Ollama's cloud): the reply was stopped.",
                          comment: "console chat with a local model (#1121): the server passed the prompt on to the cloud")
        case .cloudServer:
            return String(localized: "Ollama's cloud service is not a local model server: set your own in Settings › Agents",
                          comment: "dashboard › Local models (#1121): the server set is ollama.com")
        case .server(let message):
            return String(localized: "The model server said: \(message)",
                          comment: "console chat with a local model (#1121): Ollama's own error message")
        case .http(let status):
            return String(localized: "The model server answered HTTP \(status).",
                          comment: "console chat with a local model (#1121): an HTTP error without a message")
        case .malformed(let what):
            return String(localized: "Unexpected answer from the model server: \(what)",
                          comment: "console chat with a local model (#1121): the server's answer could not be read")
        case .network(let message):
            return String(localized: "Could not reach the model server: \(message)",
                          comment: "console chat with a local model (#1121): a network failure (certificate, TLS) as the system words it")
        case .insecureHTTP(let address):
            return String(localized: "macOS does not let cmds read \(address) over plain HTTP: use https:// or its IP address",
                          comment: "dashboard › Local models (#1121): App Transport Security refused a server by host name over http")
        }
    }
}

/// The console's host of a `LocalModelChatView`: Return, Esc and new lines in it go through a key monitor, so an input
/// method's composition keeps them, and a held Esc does not reach the workspace's terminal.
@MainActor
final class LocalChatHostView: NSView {
    let chat: LocalModelChat
    /// Esc with no reply to stop: the keys back to the workspace.
    var onEscape: (() -> Void)?
    private var monitor: Any?
    /// Esc right after Stop stays in the chat (a second press meant for the reply).
    static let escapeAfterStop: TimeInterval = 0.5
    /// After Esc gave the keys back: a held Esc's repeats are dropped while they keep coming (each within this of the
    /// last), so they never reach the terminal's agent.
    static let repeatsAfterLeaving: TimeInterval = 0.5
    private var leftAt: TimeInterval = -.infinity

    init(chat: LocalModelChat) {
        self.chat = chat
        super.init(frame: .zero)
        let host = NSHostingView(rootView: LocalModelChatView(chat: chat))
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: topAnchor),
            host.leadingAnchor.constraint(equalTo: leadingAnchor),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Not `self?.handle(event) ?? event`: a key it takes (nil) would go on as if not handled.
            MainActor.assumeIsolated {
                guard let self else { return event }
                return self.handle(event)
            }
        }
    }

    /// Whether the keys are in this chat (its message box, a message's text).
    var hasKeyboard: Bool {
        guard let responder = window?.firstResponder else { return false }
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field.isDescendant(of: self)
        }
        return (responder as? NSView)?.isDescendant(of: self) == true
    }

    #if DEBUG
    /// What the key monitor did with the last Esc or Return (tests).
    var debugLastKey = ""
    #endif

    private func handle(_ event: NSEvent) -> NSEvent? {
        // Before the keys check (they are in the pane now): the held Esc that left the chat.
        if event.keyCode == 53, event.isARepeat, event.window === window,
           ProcessInfo.processInfo.systemUptime - leftAt < Self.repeatsAfterLeaving {
            leftAt = ProcessInfo.processInfo.systemUptime
            return nil
        }
        #if DEBUG
        if [53, 36, 76].contains(event.keyCode) { debugLastKey = "key \(event.keyCode) replying \(chat.replying)" }
        #endif
        guard event.window === window, hasKeyboard else { return event }
        let editor = window?.firstResponder as? NSTextView
        // An input method's composition (Japanese conversion) takes Return and Esc itself.
        if editor?.hasMarkedText() == true { return event }
        let modifiers = event.modifierFlags.intersection([.shift, .option, .command, .control])
        switch event.keyCode {
        case 53 where modifiers.isEmpty:
            // While it writes (also from a message's text): Stop. A held key's repeats and a press right after Stop go
            // nowhere; else the keys back to the workspace.
            if chat.replying {
                chat.stop()
                return nil
            }
            if event.isARepeat || ProcessInfo.processInfo.systemUptime - chat.stoppedAt < Self.escapeAfterStop { return nil }
            leftAt = ProcessInfo.processInfo.systemUptime
            onEscape?()
            return nil
        case 36, 76:
            // Only in the message box (an editable text), not in a message's selectable text.
            guard let editor, editor.isEditable else { return event }
            if modifiers == .option || modifiers == .shift {
                editor.insertNewlineIgnoringFieldEditor(nil)
                return nil
            }
            guard modifiers.isEmpty else { return event }
            chat.send()
            return nil
        default:
            return event
        }
    }

}

/// The console's view of a `LocalModelChat`: the model and its server, New Conversation, the messages (each with Copy),
/// the reply as it is written and the message box with Send or Stop.
struct LocalModelChatView: View {
    @ObservedObject var chat: LocalModelChat
    @FocusState private var boxFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            messages
            if let note = chat.note {
                Label {
                    Text(note).foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.caution)
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.top, 6)
            }
            composer
        }
        .onChange(of: chat.focusRequest) { _, _ in boxFocused = true }
        .onAppear { if chat.focusRequest > 0 { boxFocused = true } }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "cpu")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(chat.model)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(String(localized: "Local model on \(chat.place)",
                            comment: "console chat with a local model (#1121): under the model's name; %@ is \"this Mac\" or the server's host"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                chat.newConversation()
            } label: {
                Label(String(localized: "New Conversation", comment: "console chat with a local model (#1121): clears the conversation"),
                      systemImage: "square.and.pencil")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .disabled(chat.conversation.messages.isEmpty && !chat.replying)
            .help(String(localized: "New Conversation", comment: "console chat with a local model (#1121): clears the conversation"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if chat.loaded, chat.conversation.messages.isEmpty {
                        Text(String(localized: "Write to \(chat.model). Your messages go only to its model server, and the conversation is kept on this Mac.",
                                    comment: "console chat with a local model (#1121): an empty conversation; %@ is the model's name"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                            .padding(.top, 30)
                    }
                    ForEach(chat.conversation.messages) { message in
                        let writing = message.id == chat.replyID
                        LocalChatBubble(message: message, text: writing ? chat.partial : message.content, model: chat.model,
                                        writing: writing, thinking: writing && chat.thinking)
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(10)
            }
            .onChange(of: chat.partial) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.conversation.messages.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.loaded) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
            // Return sends, Option- or Shift-Return starts a new line, Esc stops or leaves (`LocalChatHostView`).
            TextField(String(localized: "Message \(chat.model)", comment: "console chat with a local model (#1121): the message box's placeholder; %@ is the model's name"),
                      text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($boxFocused)
                .padding(7)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
                .accessibilityLabel(String(localized: "Message to the local model", comment: "console chat with a local model (#1121): VoiceOver name of the message box"))
            if chat.replying {
                Button {
                    chat.stop()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Stop", comment: "console chat with a local model (#1121): stops the reply being written"))
                .accessibilityLabel(String(localized: "Stop", comment: "console chat with a local model (#1121): stops the reply being written"))
            } else {
                Button {
                    chat.send()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.borderless)
                .disabled(!chat.canSend)
                .help(String(localized: "Send", comment: "console chat with a local model (#1121): sends the message"))
                .accessibilityLabel(String(localized: "Send", comment: "console chat with a local model (#1121): sends the message"))
            }
        }
        .padding(10)
    }
}

/// One message: yours at the right, the model's at the left, its text selectable, Copy on it (and in its menu).
private struct LocalChatBubble: View {
    let message: LocalChatMessage
    /// What it says (the reply being written: its text so far).
    let text: String
    let model: String
    /// The reply being written now.
    let writing: Bool
    let thinking: Bool
    @State private var hovering = false

    var body: some View {
        let mine = message.role == .user
        HStack(alignment: .top, spacing: 4) {
            if mine { Spacer(minLength: 30) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if text.isEmpty, writing {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.small)
                        Text(thinking
                             ? String(localized: "Thinking…", comment: "console chat with a local model (#1121): a thinking model reasons before its reply")
                             : String(localized: "Writing…", comment: "console chat with a local model (#1121): waiting for the reply's first words"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                } else if !text.isEmpty {
                    Text(text)
                        .textSelection(.enabled)
                        .font(.body)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 9)
                            .fill(mine ? Color.horizon.opacity(0.22) : Color.primary.opacity(0.07)))
                        .contextMenu { copyButton }
                }
                footer
            }
            .overlay(alignment: mine ? .topLeading : .topTrailing) {
                if hovering, !text.isEmpty, !writing {
                    copyButton
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .padding(3)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                        .offset(x: mine ? -22 : 22)
                }
            }
            if !mine { Spacer(minLength: 30) }
        }
        .onHover { hovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mine
            ? String(localized: "You: \(text)", comment: "console chat with a local model (#1121): VoiceOver reads your message; %@ is its text")
            : "\(model): \(text)")
        .accessibilityAction(named: String(localized: "Copy", comment: "console chat with a local model (#1121): copies a message")) { copy() }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private var copyButton: some View {
        Button {
            copy()
        } label: {
            Label(String(localized: "Copy", comment: "console chat with a local model (#1121): copies a message"), systemImage: "doc.on.doc")
        }
        .help(String(localized: "Copy", comment: "console chat with a local model (#1121): copies a message"))
    }

    @ViewBuilder private var footer: some View {
        if message.ending == .stopped {
            Text(String(localized: "Reply stopped", comment: "console chat with a local model (#1121): a reply cut by Stop"))
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if message.ending == .failed {
            Label {
                Text(message.error ?? String(localized: "The reply failed.", comment: "console chat with a local model (#1121): a reply that failed without a reason"))
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.caution)
            }
            .font(.caption)
        } else if message.role == .assistant, !writing, let tokens = message.replyTokens, tokens > 0 {
            HStack(spacing: 4) {
                if let speed = message.tokensPerSecond {
                    Text(String(localized: "\(tokens) tokens · \(speed.formatted(.number.precision(.fractionLength(0)))) tokens/s",
                                comment: "console chat with a local model (#1121): under a reply; its tokens and speed"))
                } else {
                    Text(String(localized: "\(tokens) tokens", comment: "console chat with a local model (#1121): under a reply; its tokens"))
                }
                if message.promptCut == true {
                    Text(String(localized: "· the model read only the end of the conversation",
                                comment: "console chat with a local model (#1121): Ollama cut the prompt to fit the model's context"))
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
