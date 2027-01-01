import AppKit
import CmdsCore
import SwiftUI

/// The open mail for an agent of this workspace (#1446). The person sees what the agent gets and whose service that is, each time, and
/// presses the button; it goes into the agent's empty input and waits there for Return. No agent, command or phone can start it.
struct MailHandoverSheet: Identifiable {
    struct Target: Identifiable, Equatable {
        var id: String
        var name: String
        var folder: String
        var label: String { ([name] + [service.agent, folder].filter { !$0.isEmpty && $0 != name }).joined(separator: " – ") }
        var service: MailHandover.Service
    }

    let id = UUID()
    var mail: MailHandover
    var targets: [Target]
}

extension MailHandover.Service {
    /// Said before anything is handed over.
    var note: String {
        String(localized: "When you send it, \(agent) passes this text on to \(company), or to the service you set up in it.", comment: "a mail for an agent (#1446): Claude Code, Anthropic")
    }
}

struct MailHandoverView: View {
    @ObservedObject var model: MailModel
    var sheet: MailHandoverSheet
    @State private var chosen: String?

    private var target: MailHandoverSheet.Target? { sheet.targets.first { $0.id == chosen } ?? sheet.targets.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Ask an Agent About This Mail", comment: "a mail for an agent (#1446)")).font(.headline)
            if let target {
                Picker(String(localized: "Agent", comment: "a mail for an agent (#1446): which one"), selection: .init(get: { target.id }, set: { chosen = $0 })) {
                    ForEach(sheet.targets) { Text(verbatim: $0.label).tag($0.id) }
                }
                Text(target.service.note).fixedSize(horizontal: false, vertical: true)
                Text(String(localized: "The agent gets this, marked as somebody else's words, and no attachments:", comment: "a mail for an agent (#1446)")).foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: sheet.mail.shown).font(.callout).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(minHeight: 120, maxHeight: 260).background(.quaternary.opacity(0.5)).clipShape(RoundedRectangle(cornerRadius: 6))
                if sheet.mail.leftQuotes { Text(String(localized: "Quotes of older mails are left out.", comment: "a mail for an agent (#1446)")) }
                if sheet.mail.isShortened { Text(String(localized: "The mail is longer: only this part is handed over.", comment: "a mail for an agent (#1446)")) }
                Text(String(localized: "It is put into the agent's input. Write your question after it, then press Return there.", comment: "a mail for an agent (#1446)")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(String(localized: "No agent is open in a terminal of this workspace. Start Claude Code, Codex or Antigravity here first. Agents on servers and agents on local models are not offered.", comment: "a mail for an agent (#1446)"))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = model.handoverProblem {
                Label(problem, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel"), role: .cancel) { model.handover = nil }.keyboardShortcut(.cancelAction)
                // Not the default button: Return must not hand a mail over.
                if let target { Button(String(localized: "Put into the Input", comment: "a mail for an agent (#1446)")) { model.handOverMail(to: target) } }
            }
        }
        .padding(20).frame(width: 480)
    }
}

extension AppController {
    /// The agents a mail of `pane` can be handed to: in front in a terminal of its workspace on this Mac, by a service cmds can name.
    func mailTargets(for pane: Pane) -> [MailHandoverSheet.Target] {
        guard let workspace = workspace(id: pane.workspaceID) else { return [] }
        return workspace.orderedPanes.sorted { $0.focusedAt > $1.focusedAt }.compactMap(mailTarget)
    }

    private func mailTarget(_ pane: Pane) -> MailHandoverSheet.Target? {
        guard pane.kind == .terminal, pane.ssh == nil, let terminal = pane.terminal,
              let service = MailHandover.service(of: pane.agentInFront(terminal, now: Date()), isLocalModel: pane.localModel != nil) else { return nil }
        return .init(id: pane.id, name: pointTargetName(pane), folder: pane.workingDirectory.map { ($0 as NSString).lastPathComponent } ?? "", service: service)
    }

    /// Nil: it is in the input. Else why not, and nothing of it is there.
    func handOverMail(_ mail: MailHandover, to target: MailHandoverSheet.Target, from pane: Pane) -> String? {
        let now = Date()
        // Another agent, or none, since the question was shown: that one's service was not named.
        guard let there = self.pane(id: target.id), there.workspaceID == pane.workspaceID, let terminal = there.terminal, mailTarget(there)?.service == target.service else {
            return String(localized: "Another program runs in that terminal now. Nothing was handed over.", comment: "a mail for an agent (#1446)")
        }
        let input = there.inputState(terminal, now: now)
        let isFull = now.timeIntervalSince(there.textSentAt) < PaneSendGate.sentTextSettles
            || PaneSendGate.refusal(state: input.state, composing: there.isConverting(terminal, now: now), personTyping: input.personTyping, ifEmpty: true, answer: false) != nil
        // A program that does not take a paste as one piece would take each line as sent off.
        guard !isFull, terminal.takesPastesWhole != false else {
            return String(localized: "The agent's input is not empty, or it takes no text now. Nothing was handed over.", comment: "a mail for an agent (#1446)")
        }
        there.textSentAt = now
        terminal.pastePrompt(mail.prompt())
        try? focusPane(id: there.id)
        return nil
    }
}
