import CmdsCore
import SwiftUI

@MainActor
final class OperationsModel: ObservableObject {
    /// Nil until the first reading.
    @Published var shown: Shown?

    struct Shown: Equatable {
        var list: OperationsList
        /// The times in the rows are as of this moment (whole minutes).
        var at: Date
    }

    /// Replaced only when something that is drawn changed: a row, or a minute went by.
    func show(_ list: OperationsList, at now: Date) {
        let minute = { (date: Date) in (date.timeIntervalSinceReferenceDate / 60).rounded(.down) }
        if let shown, shown.list == list, minute(shown.at) == minute(now) { return }
        shown = Shown(list: list, at: now)
    }
}

/// The operations view (#1488): what is under way and what has stopped. Takes its rows from `OperationsList`, reads nothing.
struct OperationsView: View {
    @ObservedObject var model: OperationsModel
    let goTo: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let shown = model.shown {
                    section(Text("Stopped", comment: "Operations view: agents whose turn ended in an error (#1488)"), shown.list.stopped, at: shown.at,
                            empty: Text("No agent has stopped on an error.", comment: "Operations view, Stopped is empty"))
                    section(Text("Under way", comment: "Operations view: agents at work, schedules, waiting instructions (#1488)"),
                            shown.list.underWay, at: shown.at,
                            empty: Text("No agent is at work, and nothing waits.", comment: "Operations view, Under way is empty"))
                } else {
                    Text("Reading…", comment: "Operations view before its first rows").foregroundStyle(Color.text2)
                }
            }
            .padding(20)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: ChromeColors.window))
    }

    private func section(_ title: Text, _ rows: [OperationsList.Row], at now: Date, empty: Text) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                title.font(.headline)
                Text("\(rows.count)").font(.caption.monospacedDigit().weight(.medium)).foregroundStyle(Color.text2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            if rows.isEmpty {
                empty.font(.subheadline).foregroundStyle(Color.text2).padding(.vertical, 4)
            } else {
                VStack(spacing: 6) {
                    ForEach(rows) { OperationsRow(row: $0, now: now, goTo: goTo) }
                }
            }
        }
    }
}

private struct OperationsRow: View {
    let row: OperationsList.Row
    let now: Date
    let goTo: (String) -> Void

    var body: some View {
        if let pane = row.pane {
            Button { goTo(pane) } label: { content }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Shows the pane.", comment: "VoiceOver hint of a row of the operations view"))
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: row.status.symbol)
                .foregroundStyle(row.status.color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: [row.title, row.workspace ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let since = row.since {
                        time(since).font(.caption.monospacedDigit()).foregroundStyle(Color.text2).fixedSize()
                    }
                }
                Text(verbatim: row.status.text(now: now))
                    .font(.subheadline)
                    .foregroundStyle(row.needsPerson ? Color.failed : Color.text2)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = row.detail, !detail.isEmpty {
                    Text(verbatim: detail).font(.caption).foregroundStyle(Color.text2).lineLimit(1).truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: ChromeColors.bar), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func time(_ since: Date) -> some View {
        if row.sinceAtLeast {
            // “At least less than a minute” says nothing.
            if now.timeIntervalSince(since) >= 60 { Text("at least \(DashboardTime.sinceText(since, now: now))",
                 comment: "Operations view: for how long, when its beginning was not seen; the argument is a time such as 5m") }
        } else {
            DashboardTime.sinceText(since, now: now)
        }
    }
}

extension OperationsList.Status {
    var symbol: String {
        switch self {
        case .working, .background: "circle.fill"
        case .switching: "arrow.left.arrow.right"
        case .waiting: "clock"
        case .scheduleRuns: "calendar"
        case .stopped(_, let need): need.needsPerson ? "exclamationmark.triangle.fill" : "arrow.clockwise"
        }
    }

    var color: Color {
        switch self {
        case .working: MemberState.working.color
        case .background: MemberState.background.color
        case .switching, .waiting, .scheduleRuns: .text2
        case .stopped(_, let need): need.needsPerson ? .failed : .caution
        }
    }

    func text(now: Date) -> String {
        switch self {
        case .working: return String(localized: "working", comment: "Operations view: an agent")
        case .background: return String(localized: "its subagent is working", comment: "Operations view: an agent")
        case .switching(let account?):
            return String(localized: "moving to the account “\(account)”", comment: "Operations view: an agent's account switch")
        case .switching(nil): return String(localized: "moving to another account", comment: "Operations view: an agent's account switch")
        case .scheduleRuns: return String(localized: "scheduled run", comment: "Operations view: a schedule that runs now")
        case .waiting(let hold, let behind):
            let why = hold?.text ?? String(localized: "an instruction is next", comment: "Operations view: the queue")
            guard behind > 0 else { return why }
            return String(localized: "\(why) · \(behind) more behind it", comment: "Operations view: why an instruction waits, and how many wait after it")
        case .stopped(let kind, let need): return "\(kind.operationsText) · \(need.text(now: now))"
        }
    }
}

private extension OperationsList.Need {
    func text(now: Date) -> String {
        switch self {
        case .stillTrying: return String(localized: "still trying", comment: "Operations view: the agent repeats the request itself")
        case .cmdsGoesOn: return String(localized: "cmds tells it to go on", comment: "Operations view: Carry on after errors will answer")
        case .goOn: return String(localized: "needs you: tell it to go on", comment: "Operations view: a stopped agent")
        case .signIn: return String(localized: "needs you: sign in again", comment: "Operations view: a stopped agent")
        case .limit(let reset?) where reset > now:
            let time = reset.formatted(date: Calendar.current.isDate(reset, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened)
            return String(localized: "opens again at \(time)", comment: "Operations view: a usage limit; the argument is a time")
        case .limit: return String(localized: "waits for the limit to open again", comment: "Operations view: a usage limit")
        }
    }
}

private extension TurnError.Kind {
    var operationsText: String {
        switch self {
        case .api: String(localized: "API error", comment: "Operations view: why an agent stopped")
        case .network: String(localized: "no connection", comment: "Operations view: why an agent stopped")
        case .login: String(localized: "signed out", comment: "Operations view: why an agent stopped")
        case .limit: String(localized: "usage limit reached", comment: "Operations view: why an agent stopped")
        case .exit: ""  // never listed
        }
    }
}

private extension PaneQueueHold {
    /// `english` in the app's language, short.
    var text: String {
        switch self {
        case .busy: String(localized: "an instruction waits: the agent is working", comment: "Operations view: the queue")
        case .noConnection: String(localized: "an instruction waits: the agent has no connection", comment: "Operations view: the queue")
        case .needsInput, .choiceOnScreen: String(localized: "an instruction waits: the agent asks something", comment: "Operations view: the queue")
        case .noInputBox: String(localized: "an instruction waits: the agent's input box is not on screen", comment: "Operations view: the queue")
        case .typedInput: String(localized: "an instruction waits: the input box holds typed text", comment: "Operations view: the queue")
        case .agentNotRunning: String(localized: "an instruction waits: no agent runs in the pane", comment: "Operations view: the queue")
        case .otherProgram, .remoteProgram: String(localized: "an instruction waits: another program runs in the pane", comment: "Operations view: the queue")
        case .otherInput: String(localized: "an instruction waits: a schedule or an account switch uses the pane", comment: "Operations view: the queue")
        case .accountLimited: String(localized: "an instruction waits: the account is at its limit", comment: "Operations view: the queue")
        case .paneNotFound: String(localized: "an instruction waits: the pane is not open", comment: "Operations view: the queue")
        case .agentInPane: String(localized: "a command waits: an agent runs in the pane", comment: "Operations view: the queue")
        case .notAtPrompt, .notOwnShell, .noShellIntegration:
            String(localized: "a command waits: the shell is not at an empty prompt", comment: "Operations view: the queue")
        }
    }
}
