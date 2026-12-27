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
    /// `show` (#1385): another pane the user should look at (`pointToPane`).
    func notifyUser(paneID: String?, title: String?, body: String, level: NotificationLevel, speak: Bool,
                    show: String? = nil, bannersOff: Bool) throws -> JSONValue {
        if show != nil, paneID == nil { throw RPCError.invalidParams("show needs pane: the pane of the agent that asks") }
        let pane = try resolvePane(paneID)
        let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw RPCError.invalidParams("body is empty") }
        if let show {
            let target = try resolvePane(show)
            return try pointToPane(target, from: pane, title: title, text: text, level: level, speak: speak, bannersOff: bannersOff)
        }
        let notification: String
        if isVisiblyFocused(pane) || NSApp.isActive {
            notification = "notNeeded"
        } else {
            notification = bannersOff ? "off" : "posted"
        }
        raiseAttention(pane: pane, title: title, body: text, level: level)
        let said = [title, text].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ": ")
        return ["spoken": .string(speak ? readOut(said, of: pane) : "off"), "notification": .string(notification)]
    }

    private func readOut(_ text: String, of pane: Pane) -> String {
        guard #available(macOS 26.0, *), let assistant = AssistantController.shared else { return "off" }
        return assistant.agentMessage(workspace: pane.workspaceID, text: text).rawValue
    }

    /// `pane`'s agent asks the user to look at `target` (#1385). The ring and the sidebar's text are the asking pane's,
    /// as with every message: the target's agent has its own state there, which another agent must neither replace nor
    /// seem to report. The notification also comes while cmds is in front (unless the user is in `target`), as nothing
    /// else there leads to it; its click is the only thing that shows `target` (AppDelegate). cmds says who asks and
    /// which pane is meant; the agent's words are quoted. `shows` in the answer: the pane the click shows.
    private func pointToPane(_ target: Pane, from pane: Pane, title: String?, text: String, level: NotificationLevel,
                             speak: Bool, bannersOff: Bool) throws -> JSONValue {
        guard let from = workspace(id: pane.workspaceID), let place = workspace(id: target.workspaceID) else {
            throw RPCError.notFound("the pane's workspace is gone")
        }
        guard panePointers.take(pane.id) else {
            throw RPCError.invalidParams("nothing was shown: pane \(pane.id) may point the user to a pane once a minute")
        }
        let words = PanePointer.quotable([title, text].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ": "), limit: 1000)
        let there = PanePointer.quotable(place.displayTitle, limit: 40)
        let look = String(localized: "Look at “\(there)” (\(target.id)): “\(words)”",
                          comment: "sidebar text: an agent points the user to another pane (#1385); its workspace, its id, the agent's words")
        raiseAttention(pane: pane, title: nil, body: look, level: level, posts: false)
        let notification: String
        if isVisiblyFocused(target) {
            notification = "notNeeded"
        } else {
            postPointer(to: target,
                        title: String(localized: "An agent in “\(PanePointer.quotable(from.displayTitle, limit: 40))” asks you to look at a pane",
                                      comment: "notification title (#1385)"),
                        subtitle: String(localized: "“\(there)” (\(target.id)): click to show it",
                                         comment: "notification subtitle: the workspace and id of the pane a click shows (#1385)"),
                        body: String(localized: "The agent says: “\(words)”", comment: "notification body: the words of the agent that asks (#1385)"))
            notification = bannersOff ? "off" : "posted"
        }
        return ["spoken": .string(speak ? readOut(look, of: pane) : "off"), "notification": .string(notification),
                "shows": .string(target.id)]
    }
}
