import CmdsCore
import Foundation
import os

private let assistantLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// Messages agents send the user (`notify_user`, `agent.notify_user`, #551): read out as "From <workspace>: …" through
/// the follow-through queue, so quiet times, calls and pacing apply as to the assistant's own reports.
@available(macOS 26.0, *)
extension AssistantController {
    /// Characters of a message read out; the rest is in the sidebar and the notification.
    static let agentMessageLimit = 300
    /// One message per workspace in this time; more are shown in the sidebar only.
    static let agentMessageInterval: TimeInterval = 30
    /// Lines waiting at most: a busy or quiet assistant does not pile up agents' messages.
    static let agentMessageQueueLimit = 5

    enum AgentMessageOutcome: String {
        /// Queued to be read out (now, or once a call ends; as text in the quiet hours).
        case queued
        /// The assistant is off, or Settings › Assistant › Read out agents' messages is off.
        case off
        /// The workspace's agent had one read out less than `agentMessageInterval` ago, or the queue is full.
        case tooSoon
    }

    /// Queues an agent's message, labelled with its workspace.
    func agentMessage(workspace: String, text: String, now: Date = Date()) -> AgentMessageOutcome {
        guard isOn, readsAgentMessages else { return .off }
        if let last = lastAgentMessage[workspace], now.timeIntervalSince(last) < Self.agentMessageInterval { return .tooSoon }
        guard announcements.count < Self.agentMessageQueueLimit else { return .tooSoon }
        let title = controller.workspace(id: workspace)?.displayTitle ?? workspace
        let flat = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        let cut = flat.count > Self.agentMessageLimit ? String(flat.prefix(Self.agentMessageLimit - 1)) + "…" : flat
        guard !cut.isEmpty else { return .off }
        lastAgentMessage[workspace] = now
        assistantLog.info("assistant queued an agent's message")
        announcements.append(AssistantStrings.localized(.agentMessage(workspace: title, text: cut)))
        tick()
        return .queued
    }
}
