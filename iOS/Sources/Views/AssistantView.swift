import CmdsCore
import SwiftUI

/// Asking the Mac's assistant from the iPhone (#243 P3a; docs/guide/iphone.md "The assistant"): type a request, or say
/// it with the microphone button (recognised on this iPhone; only the text goes to the Mac). The Mac answers with the
/// state of its workspaces; a spoken request's answer is read out. Anything it would do comes back as a card (P3b):
/// Confirm or Cancel here, or answer it on the Mac. A spoken request's card is read out and, when a spoken yes may
/// confirm it, the phone listens a few seconds for "yes" or "no" (P3c); one that needs care waits for a tap.
struct AssistantView: View {
    @Environment(CompanionClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var speech = AssistantSpeech()
    @State private var text = ""
    /// Listening for "yes" or "no" to the card just read out.
    @State private var answering: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let exchange = client.assistantExchange {
                            ExchangeView(exchange: exchange) { confirm in
                                stopAnswering()
                                speech.stopSpeaking()
                                client.answerAssistantCard(confirm: confirm)
                            }
                        } else {
                            Text("Ask about your agents: “What's the status?”, “What is api doing?”, “Summarise web”.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
                Divider()
                inputBar
            }
            .navigationTitle("Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onChange(of: client.assistantExchange) { old, new in
            if new?.card == nil || new?.cardAnswered == true { stopAnswering() }
            // A spoken request's card question and answer are read out once each.
            guard let new, new.spoken, new.isDone || new.card != nil, old?.id != new.id || old?.state != new.state else { return }
            if let card = new.card {
                readOut(card, said: new.text, listens: new.id != shortcutExchangeID)
            } else if let answer = new.text {
                speech.speak(answer)
            }
        }
        // A Siri or Shortcuts request (AssistantInbox): sent as said (the answer is read out) once the Mac is there.
        .task(id: client.status.isLive) { sendShortcutRequest() }
        .onChange(of: AssistantInbox.shared.pending) { _, _ in sendShortcutRequest() }
        .task {
            // Screenshots (`-mock -mockShowAssistant YES -mockAssistantAsk "delete dist in web"`): a request at once;
            // `-mockAssistantSpoken YES` sends it as said.
            if client.target?.kind == .mock, client.assistantExchange == nil,
               let ask = UserDefaults.standard.string(forKey: "mockAssistantAsk") {
                try? await Task.sleep(for: .seconds(1))
                client.askAssistant(ask, spoken: UserDefaults.standard.bool(forKey: "mockAssistantSpoken"))
            }
        }
        .onDisappear {
            // Closed before it could be sent: not sent later.
            AssistantInbox.shared.pending = nil
            stopAnswering()
            speech.stop()
            speech.stopSpeaking()
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if speech.isListening {
                Text(speech.transcript.isEmpty
                     ? (answering != nil ? String(localized: "Say yes or no…") : String(localized: "Listening…"))
                     : speech.transcript)
                    .font(.callout)
                    .foregroundStyle(speech.transcript.isEmpty ? .secondary : .primary)
                    .accessibilityIdentifier("assistantHeard")
            } else if let problem = speech.problem ?? shortcutProblem {
                Text(problem).font(.footnote).foregroundStyle(.orange)
                    .accessibilityIdentifier("assistantProblem")
            }
            HStack(spacing: 10) {
                TextField("Ask the assistant", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .focused($fieldFocused)
                    .submitLabel(.send)
                    .onSubmit(sendTyped)
                    .accessibilityIdentifier("assistantField")
                if text.isEmpty {
                    Button(action: toggleMicrophone) {
                        Image(systemName: speech.isListening ? "stop.circle.fill" : "mic.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(speech.isListening ? .red : .accentColor)
                    }
                    .accessibilityLabel(speech.isListening ? String(localized: "Stop and Send") : String(localized: "Speak"))
                    .accessibilityIdentifier("assistantMic")
                } else {
                    Button(action: sendTyped) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                    }
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("assistantSend")
                }
            }
        }
        .padding()
        .disabled(!client.status.isLive)
    }

    @State private var shortcutProblem: String?
    /// The exchange a Siri or Shortcuts request started: read out, but its card is never confirmed by a spoken yes
    /// (an automation may run it with nobody at the phone, and anything nearby could say "yes"): a tap only.
    @State private var shortcutExchangeID: AssistantExchange.ID?

    private func sendShortcutRequest() {
        guard let pending = AssistantInbox.shared.pending else { return }
        guard Date().timeIntervalSince(pending.createdAt) <= AssistantInbox.lifetime else {
            AssistantInbox.shared.pending = nil
            shortcutProblem = String(localized: "The request from Siri or Shortcuts was not sent: the Mac could not be reached in time.")
            return
        }
        guard client.status.isLive else { return }
        guard client.macHasAssistant else {
            AssistantInbox.shared.pending = nil
            shortcutProblem = String(localized: "This Mac's assistant is not available (it needs macOS 26 and the assistant turned on).")
            return
        }
        guard let request = AssistantInbox.shared.take() else { return }
        shortcutProblem = nil
        client.askAssistant(request.text, spoken: true)
        shortcutExchangeID = client.assistantExchange?.id
    }

    private func sendTyped() {
        let request = text
        text = ""
        // The keyboard would cover the card and its buttons.
        fieldFocused = false
        client.askAssistant(request, spoken: false)
    }

    /// Reads a spoken request's card out; then, when a spoken yes may confirm it, listens for "yes" or "no" (a card that
    /// needs care is only confirmed by a tap; "no" still cancels it). Screenshots and UI tests
    /// (`-mockAssistantSpokenAnswer yes`, mock only) answer at once without the microphone.
    private func readOut(_ card: SyncAssistantCard, said: String?, listens: Bool = true) {
        let hint = card.allowsSpokenYes && listens ? String(localized: "Say yes or no.") : String(localized: "Tap to confirm.")
        guard listens else { return speech.speak([said, hint].compactMap { $0 }.joined(separator: " ")) }
        let question = [said, hint].compactMap { $0 }.joined(separator: " ")
        if client.target?.kind == .mock, let heard = UserDefaults.standard.string(forKey: "mockAssistantSpokenAnswer") {
            answering = Task {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { answerBySpeech(SyncAssistantCard.spokenAnswer(heard)) }
            }
            return
        }
        speech.speak(question) {
            answering = Task {
                let answer = await speech.listenForAnswer()
                if !Task.isCancelled { answerBySpeech(answer) }
            }
        }
    }

    private func answerBySpeech(_ answer: Bool?) {
        answering = nil
        guard let answer else { return } // nothing heard: the card waits for a tap
        client.answerAssistantCard(confirm: answer, spoken: true)
    }

    private func stopAnswering() {
        guard let task = answering else { return }
        answering = nil
        task.cancel()
        speech.stop()
    }

    private func toggleMicrophone() {
        if answering != nil {
            // Stop: what was heard so far answers the card (or nothing does).
            speech.stop()
            return
        }
        if speech.isListening {
            let heard = speech.stop()
            if !heard.isEmpty { client.askAssistant(heard, spoken: true) }
        } else {
            fieldFocused = false
            speech.stopSpeaking()
            Task { await speech.start() }
        }
    }
}

private struct ExchangeView: View {
    let exchange: AssistantExchange
    let answerCard: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exchange.question)
                .padding(10)
                .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("assistantQuestion")
            if let card = exchange.card {
                if let said = exchange.text {
                    Label(said, systemImage: "questionmark.bubble").foregroundStyle(.primary)
                }
                CardView(card: card, answered: exchange.cardAnswered, answer: answerCard)
            } else if exchange.isDone, let text = exchange.text {
                Label {
                    Text(text).textSelection(.enabled)
                } icon: {
                    Image(systemName: icon).foregroundStyle(color)
                }
                .accessibilityIdentifier("assistantAnswer")
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("The Mac is working on it…").foregroundStyle(.secondary)
                }
                .accessibilityIdentifier("assistantThinking")
            }
        }
    }

    private var icon: String {
        switch exchange.state {
        case .answer: return "sparkles"
        case .onMac: return "desktopcomputer"
        default: return "exclamationmark.triangle"
        }
    }

    private var color: Color {
        switch exchange.state {
        case .answer: return .accentColor
        default: return .orange
        }
    }
}

/// What the assistant would do, as the Mac's HUD shows it: where, exactly what is typed, why it needs care; Confirm
/// or Cancel (#243 P3b). A tap is the phone's click, so it also confirms what needs Return or a click on the Mac.
private struct CardView: View {
    let card: SyncAssistantCard
    let answered: Bool
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(card.items.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 4) {
                    Text(Self.target(item)).font(.subheadline.weight(.semibold))
                    Text(item.label.map { "\(item.text)  — \($0)" } ?? item.text)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if !card.reasons.isEmpty {
                Label(Self.caution(card.reasons), systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("assistantCardCaution")
            }
            HStack(spacing: 12) {
                Button(role: .cancel) { answer(false) } label: {
                    Text("Cancel").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("assistantCancel")
                Button { answer(true) } label: {
                    Text(Self.confirmTitle(card)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(card.reasons.isEmpty ? .accentColor : .orange)
                .accessibilityIdentifier("assistantConfirm")
            }
            .controlSize(.large)
            .disabled(answered)
            if answered {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("The Mac is working on it…").foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.orange.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.orange.opacity(0.6)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("assistantCard")
    }

    static func target(_ item: SyncAssistantCard.Item) -> String {
        if item.kind == "start" { return String(localized: "New workspace in \(item.workspace)") }
        guard let pane = item.pane, !pane.isEmpty else { return item.workspace }
        return "\(item.workspace) › \(pane)"
    }

    static func confirmTitle(_ card: SyncAssistantCard) -> String {
        if card.items.count > 1 { return String(localized: "All \(card.items.count)") }
        switch card.items.first?.kind {
        case "choose": return String(localized: "Choose")
        case "start": return String(localized: "Start")
        default: return String(localized: "Send")
        }
    }

    /// Why the Mac wants Return or a click for it (a spoken yes is not enough there).
    static func caution(_ reasons: [String]) -> String {
        let why = reasons.map { reason -> String in
            switch reason {
            case "destructive": return String(localized: "it may delete things.")
            case "publish": return String(localized: "it may push or publish.")
            case "deploy": return String(localized: "it may deploy.")
            case "permissions": return String(localized: "it widens permissions.")
            case "sshPane": return String(localized: "the pane is an SSH session.")
            default: return String(localized: "it needs care.")
            }
        }
        let separator = Locale.current.language.languageCode == .japanese ? "" : " "
        return ([String(localized: "Check before you confirm:")] + why).joined(separator: separator)
    }
}
