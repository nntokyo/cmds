import CmdsCore
import SwiftUI

/// Asking the Mac's assistant from the iPhone (#243 P3a; docs/guide/iphone.md "The assistant"): type a request, or say
/// it with the microphone button (recognised on this iPhone; only the text goes to the Mac). The Mac answers with the
/// state of its workspaces; a spoken request's answer is read out. Anything it would do waits for an OK on the Mac.
struct AssistantView: View {
    @Environment(CompanionClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @State private var speech = AssistantSpeech()
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let exchange = client.assistantExchange {
                            ExchangeView(exchange: exchange)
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
            guard let new, new.spoken, new.isDone, old?.id != new.id || old?.isDone == false,
                  let answer = new.text else { return }
            speech.speak(answer)
        }
        .onDisappear {
            speech.stop()
            speech.stopSpeaking()
        }
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if speech.isListening {
                Text(speech.transcript.isEmpty ? String(localized: "Listening…") : speech.transcript)
                    .font(.callout)
                    .foregroundStyle(speech.transcript.isEmpty ? .secondary : .primary)
                    .accessibilityIdentifier("assistantHeard")
            } else if let problem = speech.problem {
                Text(problem).font(.footnote).foregroundStyle(.orange)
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

    private func sendTyped() {
        let request = text
        text = ""
        client.askAssistant(request, spoken: false)
    }

    private func toggleMicrophone() {
        if speech.isListening {
            let heard = speech.stop()
            if !heard.isEmpty { client.askAssistant(heard, spoken: true) }
        } else {
            fieldFocused = false
            Task { await speech.start() }
        }
    }
}

private struct ExchangeView: View {
    let exchange: AssistantExchange

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exchange.question)
                .padding(10)
                .background(.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityIdentifier("assistantQuestion")
            if exchange.isDone, let text = exchange.text {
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
        case .onMac: return .orange
        default: return .orange
        }
    }
}
