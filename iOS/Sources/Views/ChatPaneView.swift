import CmdsCore
import SwiftUI

/// A pane's agent conversation as a chat (`SyncFeature.chat`, #593): the Mac's chat view items, with Show Earlier,
/// and a message box that sends, answers the agent's question with buttons and stops a turn. The Mac does each as its
/// own chat view would (`ChatSendGate`), so what can be done here follows what the agent's screen shows.
struct ChatPaneView: View {
    @Environment(CompanionClient.self) private var client
    let pane: PaneInfo
    @FocusState private var messageFocused: Bool
    @State private var atBottom = true
    @State private var latestRequests = 0
    @State private var questionHeight: CGFloat = 0
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// The question's area at most: the rest stays for the conversation (less of it in a landscape phone).
    private var maxQuestionHeight: CGFloat { verticalSizeClass == .compact ? 110 : 260 }

    private var chat: ChatStore.Chat? { client.chats.chats[pane.id] }
    /// Kept by the store, so it outlives a look at the terminal or another pane (#1028).
    private var draft: String { client.chats.drafts[pane.id] ?? "" }
    private var draftBinding: Binding<String> {
        Binding(get: { client.chats.drafts[pane.id] ?? "" }, set: { client.chats.drafts[pane.id] = $0 })
    }
    private var waiting: Bool { client.chats.isWaiting(pane.id) || !client.status.isLive }
    private var tooLong: Bool { draft.utf8.count > SyncChat.maxMessageBytes }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if let chat, chat.start > 0 {
                            Button {
                                client.loadEarlierChat(pane.id)
                            } label: {
                                if chat.loadingEarlier { ProgressView() } else { Text("Show Earlier") }
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityIdentifier("chat.earlier")
                        }
                        if let chat {
                            // By index in the conversation, so rows keep their identity when an earlier page goes in front.
                            ForEach(Array(zip(chat.start..., chat.items)), id: \.0) { index, item in
                                ChatItemRow(item: item, working: item.result == nil && chat.composer?.working == true).id(index)
                            }
                        }
                        // In view (laid out by the lazy stack) while the reader is at the end (#1028).
                        Color.clear.frame(height: 1).id("bottom")
                            .onAppear { atBottom = true }
                            .onDisappear { atBottom = false }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .overlay {
                    if chat?.loaded != true, !client.status.isLive {
                        ContentUnavailableView("Not connected to the Mac", systemImage: "wifi.slash")
                    } else if chat?.loaded != true {
                        ProgressView()
                    } else if chat?.items.isEmpty == true {
                        ContentUnavailableView("No messages yet", systemImage: "bubble.left.and.bubble.right")
                    }
                }
                // New items or a growing last one: followed only while the reader is at the end; reading earlier
                // messages stays put and Latest offers the way back (#1028).
                .onChange(of: chat?.total) { follow(proxy) }
                .onChange(of: chat?.items.last) { follow(proxy) }
                .onChange(of: latestRequests) { withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) } }
                .overlay(alignment: .bottomTrailing) {
                    if !atBottom, chat?.loaded == true, chat?.items.isEmpty == false {
                        Button { latestRequests += 1 } label: {
                            Label("Latest", systemImage: "arrow.down.to.line")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .padding(10)
                        .accessibilityHint(Text("Scrolls to the newest message."))
                        .accessibilityIdentifier("chat.latest")
                    }
                }
            }
            Divider()
            composer
        }
        .onAppear { client.openChat(pane.id) }
        .onDisappear { client.closeChat(pane.id) }
        .onChange(of: client.status.isLive) { _, live in if live { client.openChat(pane.id) } }
        .alert(noticeText ?? "", isPresented: Binding(get: { client.chats.notices[pane.id] != nil },
                                                      set: { if !$0 { client.chats.notices[pane.id] = nil } })) {
            if case .answerTooLate(let text)? = client.chats.notices[pane.id] {
                Button("Copy Answer") { UIPasteboard.general.string = text }
            }
            Button("OK", role: .cancel) {}
        }
    }

    @ViewBuilder private func questionContent(_ state: SyncChatComposer, _ options: [SyncChatComposer.Option]) -> some View {
        if let question = state.question { Text(question).font(.subheadline.bold()) }
        // The option for an own answer is the field below (from a Mac that types it, #1282).
        ForEach(options.filter { $0.number != state.ownAnswer }, id: \.number) { option in
            Button {
                client.pickChat(option, question: state.question, in: pane.id)
                atBottom = true
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(option.number)").bold().monospacedDigit()
                    Text(option.label).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.bordered)
            .disabled(waiting)
            .accessibilityIdentifier("chat.option.\(option.number)")
        }
        if state.ownAnswer != nil { ownAnswer(to: state.question) }
    }

    /// An answer in the person's own words, in a box of its own: a message half written is never sent as one.
    @ViewBuilder private func ownAnswer(to question: String?) -> some View {
        let box = ChatStore.answerBox(pane.id, question: question)
        let text = client.chats.drafts[box] ?? ""
        let problem = OwnAnswer.problem(text)
        // Above the field, so it is in sight where the question's area ends.
        if let note = problemText(problem) { Text(note).font(.footnote).foregroundStyle(.red) }
        HStack(spacing: 8) {
            TextField("Your own answer", text: Binding(get: { client.chats.drafts[box] ?? "" }, set: { client.chats.drafts[box] = $0 }))
                .textFieldStyle(.roundedBorder)
                .submitLabel(.send)
                .onSubmit { sendAnswer(box, question: question) }
                .accessibilityHint(Text(problemText(problem) ?? ""))
                .accessibilityIdentifier("chat.answer")
            Button {
                sendAnswer(box, question: question)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .disabled(waiting || problem != nil)
            .accessibilityLabel(Text("Send Answer"))
            .accessibilityIdentifier("chat.answer.send")
        }
        // Another question gets a new field: what is still being typed does not go into it.
        .id(box)
    }

    private func sendAnswer(_ box: String, question: String?) {
        guard !waiting, let text = client.chats.drafts[box], OwnAnswer.problem(text) == nil else { return }
        client.chats.drafts[box] = nil
        client.answerChat(text, question: question, in: pane.id)
        atBottom = true
    }

    private func problemText(_ problem: OwnAnswer.Problem?) -> String? {
        switch problem {
        case nil, .empty?: nil
        case .tooLong?: String(localized: "An answer has at most \(OwnAnswer.limit) characters.")
        case .control?: String(localized: "An answer is one line of plain text (no line breaks or joined emoji).")
        case .backslash?: String(localized: "An answer cannot end with a backslash.")
        case .misread?: String(localized: "The Mac cannot type this answer safely, as it reads like a permission question. Switch to Terminal for it.")
        }
    }

    private func follow(_ proxy: ScrollViewProxy) {
        guard atBottom else { return }
        withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    // MARK: Message box

    @ViewBuilder private var composer: some View {
        let state = chat?.composer
        VStack(alignment: .leading, spacing: 8) {
            if let state, state.state == "question", let options = state.options {
                // At most part of the screen, scrolling within it: many or long options (a small phone, large text,
                // the keyboard up) no longer push the conversation and the last options off screen (#1028).
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) { questionContent(state, options) }
                        .background(GeometryReader { geometry in
                            Color.clear.onAppear { questionHeight = geometry.size.height }
                                .onChange(of: geometry.size.height) { _, height in questionHeight = height }
                        })
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(questionHeight, maxQuestionHeight))
                .onAppear { messageFocused = false }
            } else if let note = blockedText(state) {
                Text(note).font(.footnote).foregroundStyle(.secondary)
            }
            if tooLong {
                Text("Too long to send from the phone (at most 16 KB).").font(.footnote).foregroundStyle(.red)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message", text: draftBinding, axis: .vertical)
                    .lineLimit(1...6)
                    .textFieldStyle(.roundedBorder)
                    .focused($messageFocused)
                    .accessibilityIdentifier("chat.message")
                if state?.working == true {
                    Button {
                        client.stopChat(pane.id)
                    } label: {
                        Image(systemName: "stop.circle.fill").font(.title)
                    }
                    .tint(.red)
                    .disabled(waiting)
                    .accessibilityLabel(Text("Stop"))
                    .accessibilityIdentifier("chat.stop")
                }
                Button {
                    let text = draft
                    client.chats.drafts[pane.id] = nil
                    client.sendChat(text, to: pane.id)
                    // One's own message: its items are followed to the end (not a scroll of its own here, which
                    // with the question area appearing at the same time kept the layout busy).
                    atBottom = true
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title)
                }
                .disabled(!canSend)
                .accessibilityLabel(Text("Send"))
                .accessibilityIdentifier("chat.send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var canSend: Bool {
        chat?.composer?.canSend == true && !waiting && !tooLong
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func agentName(_ state: SyncChatComposer?) -> String {
        switch state?.agent ?? pane.chat {
        case "claude": "Claude Code"
        case "antigravity": "Antigravity"
        case "codex": "Codex"
        default: String(localized: "The agent")
        }
    }

    /// Why the box cannot send now, as the Mac's chat view says it.
    private func blockedText(_ state: SyncChatComposer?) -> String? {
        guard let state else { return nil }
        let name = agentName(state)
        switch state.state {
        case "ready": return nil
        case "question": return String(localized: "Answer the agent's question first.")
        case "typed": return String(localized: "\(name)'s own input has text. Switch to Terminal to send or clear it.")
        case "otherMode":
            return String(localized: "Claude Code's input is in another mode (such as ! for shell commands). Switch to Terminal to leave it.")
        case "working": return String(localized: "\(name) is working. Wait for it, or Stop it.")
        case "notRunning": return String(localized: "\(name) is not running in this pane.")
        case "inDoubt":
            return String(localized: "Another Codex runs or ran in the same folder, so the Mac cannot tell which conversation is the one in this pane. Switch to Terminal to go on with it.")
        default: return String(localized: "\(name) is not at its prompt. Switch to Terminal to see what it shows.")
        }
    }

    private var noticeText: String? {
        switch client.chats.notices[pane.id] {
        case nil: nil
        case .connectionLost(true)?:
            String(localized: "The connection dropped before the Mac answered, so it may not have been done. Check the chat before trying again (a message is back in the box).")
        case .connectionLost(false)?:
            String(localized: "The connection dropped before the Mac answered, so it may not have been done. Check the chat before trying again.")
        case .noAnswer(_, true, answer: true)?:
            String(localized: "The Mac has not answered, so your answer may not have been sent. Check the chat before sending it again (it is back in its box).")
        case .noAnswer(_, true, _)?:
            String(localized: "The Mac has not answered, so it may not have been sent. Check the chat before sending it again (the message is back in the box).")
        case .noAnswer(_, false, _)?:
            String(localized: "The Mac has not answered, so it may not have been done. Check the chat before trying again.")
        case .answerTooLate?:
            String(localized: "The question was answered or changed in the meantime. Your answer was not sent.")
        case .refused(.unsent, answer: true)?:
            String(localized: "Your answer is typed under the agent's question but was not sent. Switch to Terminal to send it.")
        case .sentAfterAll(answer: true)?:
            String(localized: "The Mac has answered now: your earlier answer was sent.")
        case .sentAfterAll?:
            String(localized: "The Mac has answered now: your earlier message was sent. Check the chat before you send what is in the box.")
        case .refused(let refusal, _)?: refusalText(refusal)
        }
    }

    private func refusalText(_ refusal: SyncChatRefusal) -> String {
        switch refusal {
        case .notNow: String(localized: "The agent cannot take that now.")
        case .unsent: String(localized: "The message is in the agent's input but was not sent. Switch to Terminal to send it.")
        case .questionChanged: String(localized: "The question was answered or changed in the meantime.")
        case .noChat: String(localized: "There is no chat in this pane now.")
        case .rateLimited: String(localized: "Too much input at once. Try again in a moment.")
        case .invalid, .other: String(localized: "That could not be done.")
        }
    }
}

/// One item of a chat.
struct ChatItemRow: View {
    let item: SyncChatItem
    /// The agent works now: a tool without a result is running.
    var working = false

    /// A tool result or command output with the Mac's "characters left out" lines (`OutputCut`, #1028) in the
    /// reader's language.
    static func output(_ text: String) -> String {
        OutputCut.replacingMarkers(in: text) { omitted in
            let count = omitted.formatted()
            return String(localized: "… \(count) characters not kept: the chat keeps the start and end of long output …",
                          comment: "iPhone chat (#1028): in place of the middle of a long tool or command output; %@ is how many characters")
        }
    }

    /// What VoiceOver says for a row (#1283): `name`, how a tool stands (before its command, which may be long), that a
    /// result is shortened, and when it was.
    static func spoken(_ item: SyncChatItem, _ name: String?, working: Bool = false, now: Date = Date()) -> String {
        var parts = [name ?? ""]
        if item.kind == "tool" {
            parts.append(item.failed == true ? String(localized: "Failed", comment: "iPhone chat, VoiceOver: a tool's status")
                : item.result == nil && working ? String(localized: "Running", comment: "iPhone chat, VoiceOver: a tool's status")
                // The agent ended before it, or waits for a permission.
                : item.result == nil ? String(localized: "No result", comment: "iPhone chat, VoiceOver: a tool's status")
                : String(localized: "Done", comment: "iPhone chat, VoiceOver: a tool's status"))
            if item.failed != true, let added = item.added, let removed = item.removed { // a failed change changed nothing
                parts.append(String(localized: "Lines added: \(added), removed: \(removed)", comment: "iPhone chat, VoiceOver: an edit"))
            }
        }
        let long = item.kind == "tool" ? item.result : item.kind == "command" ? item.text : nil
        if let long, OutputCut.omitted(in: long) > 0 {
            parts.append(String(localized: "Output shortened", comment: "iPhone chat, VoiceOver: a tool's result without its middle"))
        }
        if item.kind == "tool" { parts.append(item.summary ?? "") }
        if let time = item.time {
            let today = Calendar.current.isDate(time, inSameDayAs: now)
            parts.append(time.formatted(date: today ? .omitted : .abbreviated, time: .shortened))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    var body: some View {
        switch item.kind {
        case "prompt":
            HStack {
                Spacer(minLength: 40)
                VStack(alignment: .trailing, spacing: 4) {
                    if let text = item.text, !text.isEmpty { Text(text).textSelection(.enabled) }
                    if let images = item.images { Label("\(images) images", systemImage: "photo").font(.caption) }
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                // A group, so its text is still read (and selected) by itself.
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Self.spoken(item, String(localized: "Your message", comment: "iPhone chat, VoiceOver: a group; the time follows")))
            }
        case "reply":
            ChatReplyText(text: item.text ?? "")
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Self.spoken(item, String(localized: "Reply from the agent", comment: "iPhone chat, VoiceOver: a group; the time follows")))
        case "tool":
            DisclosureGroup {
                if let result = item.result {
                    Text(Self.output(result)).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: item.failed == true ? "xmark.circle" : (item.result == nil ? "circle.dotted" : "checkmark.circle"))
                        .foregroundStyle(item.failed == true ? .red : .secondary)
                    Text(item.name ?? "").bold()
                    Text(item.summary ?? "").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    if item.failed != true, let added = item.added, let removed = item.removed {
                        Text("+\(added)").foregroundStyle(.green)
                        Text("−\(removed)").foregroundStyle(.red)
                    }
                }
                .font(.caption.monospaced())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.spoken(item, item.name, working: working))
            }
        case "command":
            DisclosureGroup {
                Text(Self.output(item.text ?? "")).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text(item.name ?? "").font(.caption.monospaced().bold())
                    .accessibilityLabel(Self.spoken(item, item.name))
            }
        case "thinking":
            DisclosureGroup {
                Text(item.text ?? "").font(.callout).italic().foregroundStyle(.secondary)
            } label: {
                Text("Thinking").font(.caption).foregroundStyle(.secondary)
            }
        case "compacted":
            DisclosureGroup {
                Text(item.text ?? "").font(.callout).foregroundStyle(.secondary)
            } label: {
                Label("Conversation compacted", systemImage: "arrow.down.right.and.arrow.up.left").font(.caption)
            }
        case "interrupted":
            Label("Stopped", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
        case "images":
            Label("\(item.images ?? 0) images", systemImage: "photo").font(.caption).foregroundStyle(.secondary)
                .accessibilityLabel(Self.spoken(item, String(localized: "Your message", comment: "iPhone chat, VoiceOver: a group; the time follows"))
                    + ", " + String(localized: "\(item.images ?? 0) images"))
        default:
            Text(item.text ?? "").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Inline Markdown with its line breaks; the text as it is when it does not parse.
    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}

/// An agent's reply with its blocks drawn (#1028), as in the Mac's chat: code blocks in a box that scrolls sideways,
/// headings in bold, list items with their markers, quotes with a bar, tables as typed; the rest as inline Markdown.
struct ChatReplyText: View {
    let text: String

    var body: some View {
        let blocks = ChatMarkdownBlocks.split(text)
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                Self.view(block)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    static func view(_ block: ChatMarkdownBlocks.Block) -> some View {
        switch block {
        case .text(let text):
            Text(ChatItemRow.markdown(text))
        case .heading(let level, let text):
            Text(ChatItemRow.markdown(text))
                .font(level <= 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
                .accessibilityAddTraits(.isHeader)
        case .code(let language, let code, let inset):
            ScrollView(.horizontal) {
                Text(code)
                    .font(.footnote.monospaced())
                    .fixedSize()
                    .padding(8)
            }
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            .padding(.leading, CGFloat(inset) * 16)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(language.flatMap { $0.isEmpty ? nil : String(localized: "Code, \($0)") } ?? String(localized: "Code"))
            .accessibilityValue(code)
        case .listItem(let item):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if !item.continuation {
                    if let checked = item.checked {
                        Image(systemName: checked ? "checkmark.square" : "square")
                            .accessibilityLabel(checked ? String(localized: "Done") : String(localized: "Not done"))
                    } else {
                        Text(item.marker ?? "•").monospacedDigit().accessibilityHidden(item.marker == nil)
                    }
                } else {
                    Text("•").hidden()
                }
                Text(ChatItemRow.markdown(item.text))
            }
            .padding(.leading, CGFloat(item.level) * 16)
            .accessibilityElement(children: .combine)
        case .quote(let level, let text):
            HStack(spacing: 8) {
                ForEach(0..<max(1, level), id: \.self) { _ in
                    Rectangle().fill(Color.secondary.opacity(0.4)).frame(width: 3)
                }
                Text(ChatItemRow.markdown(text)).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .table(_, _, _, let source):
            ScrollView(.horizontal) {
                Text(source)
                    .font(.footnote.monospaced())
                    .fixedSize()
            }
        }
    }
}
