import CmdsCore
import AppKit
import Foundation

extension AppController {
    /// `agent.notify_user` (#551, MCP `notify_user`): as `notify` (the pane's ring, the sidebar's text, a notification
    /// while cmds is in the background), then read out by the assistant when it is on (macOS 26) and Settings ›
    /// Assistant › Read out agents' messages is on. Returns `spoken`: queued, off or tooSoon; and `notification`:
    /// posted (handed to macOS; Focus may still hide it), notNeeded (the person is looking at cmds or at the pane) or
    /// off (`bannersOff`: macOS shows no banner for cmds, read by the caller just before, #919), so the agent does not
    /// believe a banner appeared.
    func notifyUser(paneID: String?, title: String?, body: String, level: NotificationLevel, speak: Bool,
                    bannersOff: Bool) throws -> JSONValue {
        let pane = try resolvePane(paneID)
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw RPCError.invalidParams("body is empty") }
        let notification: String
        if isVisiblyFocused(pane) || NSApp.isActive {
            notification = "notNeeded"
        } else {
            notification = bannersOff ? "off" : "posted"
        }
        raiseAttention(pane: pane, title: title, body: text, level: level)
        var spoken = "off"
        if speak, #available(macOS 26.0, *), let assistant = AssistantController.shared {
            let said = [title, text].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ": ")
            spoken = assistant.agentMessage(workspace: pane.workspaceID, text: said).rawValue
        }
        return ["spoken": .string(spoken), "notification": .string(notification)]
    }
}
