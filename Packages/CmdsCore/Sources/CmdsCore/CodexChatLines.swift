import Foundation

/// A Codex session read from its rollout file (`$CODEX_HOME/sessions/YYYY/MM/DD/rollout-*.jsonl`) as chat items
/// (#593). Only the items Codex reports as completed (`event_msg` / `item_completed`) and a stopped turn (`turn_aborted`)
/// are used, and in the records of older versions `user_message` and `agent_message`: the
/// person's messages, the agent's messages, the commands it ran, its file changes, MCP tool calls, web
/// searches, images it looked at, code reviews and compactions. The model's own request copies
/// (`response_item`, which also carry the instructions and environment Codex adds), reasoning and usage lines are
/// skipped; unknown item types too, so a newer Codex that adds items still reads.
///
/// PRIVACY: like a Claude Code transcript, the file holds the conversation; it is only shown in the chat view, never
/// logged or kept.
extension ChatTranscript {
    /// Adds one rollout line; lines that are not chat items (or not JSON) are ignored.
    public mutating func append(codexLine line: some DataProtocol) {
        let data = line as? Data ?? Data(line)
        guard let entry = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = entry["payload"] as? [String: Any] else { return }
        guard entry["type"] as? String == "event_msg" else { return }
        switch payload["type"] as? String {
        case "item_completed":
            guard let item = payload["item"] as? [String: Any] else { return }
            // The same item can be written again (a resumed session): its id counts once.
            if let id = item["id"] as? String {
                guard seen.insert("codex:" + id).inserted else { return }
            }
            appendCodexItem(item)
            codexEcho = items.last
        case "user_message":
            // The form of older versions, and of a session begun in an editor: messages without ids, and no tools.
            // Some versions told the instructions and the environment from the person's words by `kind`.
            defer { codexEcho = nil }
            if let kind = payload["kind"] as? String, kind != "plain" { return }
            let text = (payload["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let images = (payload["images"] as? [Any] ?? []).count + (payload["local_images"] as? [Any] ?? []).count
            guard !text.isEmpty || images > 0, codexEcho != .prompt(text: text, images: images) else { return }
            add(.prompt(text: text, images: images))
        case "agent_message":
            defer { codexEcho = nil }
            guard let text = payload["message"] as? String,
                  codexEcho != .reply(text: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
            appendReply(text)
        case "turn_aborted":
            if let turn = payload["turn_id"] as? String {
                guard seen.insert("codex-abort:" + turn).inserted else { return }
            }
            add(.interrupted)
        case "task_started":
            // A turn begins (before its prompt's item), at the line's time (#1028, the working badge).
            sawTurnLine(begins: true, at: (entry["timestamp"] as? String).flatMap(Self.time))
        case "task_complete":
            endTurn(marked: true)
        default:
            return
        }
    }

    private mutating func appendCodexItem(_ item: [String: Any]) {
        let id = item["id"] as? String ?? UUID().uuidString
        switch item["type"] as? String {
        case "UserMessage":
            var texts: [String] = []
            var images = 0
            for part in item["content"] as? [[String: Any]] ?? [] {
                let type = part["type"] as? String ?? ""
                if type == "text" {
                    texts.append(part["text"] as? String ?? "")
                } else if type.lowercased().contains("image") {
                    images += 1
                }
            }
            let text = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || images > 0 else { return }
            add(.prompt(text: text, images: images))
        case "AgentMessage":
            let parts = item["content"] as? [[String: Any]] ?? []
            appendReply(parts.compactMap { $0["text"] as? String }.joined(separator: "\n"))
        case "CommandExecution":
            let status = item["status"] as? String
            let exit = item["exit_code"] as? Int
            add(.tool(ToolCall(id: id, name: "Shell", summary: Self.codexCommand(item["command"]),
                               result: Self.result(item["aggregated_output"] as? String ?? ""),
                               failed: (status != nil && status != "completed") || (exit ?? 0) != 0)))
        case "FileChange":
            // One row per file, as Claude Code's edits show.
            let changes = item["changes"] as? [String: [String: Any]] ?? [:]
            let failed = (item["status"] as? String).map { $0 != "completed" } ?? false
            let error = (item["stderr"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? item["stdout"] as? String ?? ""
            for (index, path) in changes.keys.sorted().enumerated() {
                let change = changes[path] ?? [:]
                let name = switch change["type"] as? String {
                case "add": "Write"
                case "delete": "Delete"
                default: "Edit"
                }
                let place = (change["move_path"] as? String).map { "\(path) → \($0)" } ?? path
                add(.tool(ToolCall(id: index == 0 ? id : "\(id)#\(index)", name: name,
                                   summary: TranscriptText.firstLine(place, maxLength: 200),
                                   result: failed ? Self.result(error) : "", failed: failed,
                                   diff: EditDiff.from(codexChange: change))))
            }
        case "ContextCompaction":
            add(.compacted(summary: ""))
        case "McpToolCall":
            let server = item["server"] as? String ?? ""
            let tool = item["tool"] as? String ?? "tool"
            let result = item["result"] as? [String: Any]
            let text = (result?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
                .joined(separator: "\n")
            add(.tool(ToolCall(id: id, name: server.isEmpty ? tool : "\(server) · \(tool)",
                               summary: Self.summary(name: tool, input: item["arguments"] as? [String: Any]),
                               result: Self.result(text),
                               failed: item["status"] as? String == "failed" || result?["isError"] as? Bool == true)))
        case "Extension" where item["kind"] as? String == "web.search":
            let action = item["action"] as? [String: Any]
            let query = (item["query"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? action?["query"] as? String ?? action?["url"] as? String ?? ""
            let results = (item["results"] as? [[String: Any]] ?? []).compactMap { found -> String? in
                guard let url = found["url"] as? String else { return nil }
                let title = (found["title"] as? String).map { TranscriptText.firstLine($0, maxLength: 200) } ?? ""
                return title.isEmpty ? url : "\(title) — \(url)"
            }
            add(.tool(ToolCall(id: id, name: "Web search", summary: TranscriptText.firstLine(query, maxLength: 200),
                               result: Self.result(results.joined(separator: "\n")))))
        case "ImageView":
            add(.tool(ToolCall(id: id, name: "View image",
                               summary: TranscriptText.firstLine(item["path"] as? String ?? "", maxLength: 200), result: "")))
        case "EnteredReviewMode":
            let hint = (item["user_facing_hint"] as? String).map { TranscriptText.firstLine($0, maxLength: 200) } ?? ""
            add(.notice(text: hint.isEmpty ? "Code review" : "Code review: \(hint)"))
        case "ExitedReviewMode":
            guard let review = item["review_output"] as? [String: Any] else { return }
            appendReply(Self.reviewText(review))
        default:
            return  // Reasoning (its summary is usually empty), review-mode markers, newer items
        }
    }

    /// A command in one line: the script of `zsh -lc '<script>'` (how Codex runs commands), else the words joined.
    static func codexCommand(_ command: Any?) -> String {
        let words = command as? [String] ?? []
        let line = words.count == 3 && ["-lc", "-c"].contains(words[1]) ? words[2] : words.joined(separator: " ")
        return TranscriptText.firstLine(line, maxLength: 200)
    }

    /// A result as the chat keeps it: at most `resultLimit` characters, its start and end (#1028).
    static func result(_ text: String) -> String {
        OutputCut.keepingEnds(text.trimmingCharacters(in: .whitespacesAndNewlines), resultLimit)
    }

    /// A finished code review as Markdown: the verdict's explanation, then each finding's title, place and body.
    static func reviewText(_ review: [String: Any]) -> String {
        var lines: [String] = []
        if let explanation = review["overall_explanation"] as? String, !explanation.isEmpty { lines.append(explanation) }
        for finding in review["findings"] as? [[String: Any]] ?? [] {
            var heading = "- **\(TranscriptText.firstLine(finding["title"] as? String ?? "", maxLength: 200))**"
            if let location = finding["code_location"] as? [String: Any],
               let path = location["absolute_file_path"] as? String {
                var place = (path as NSString).lastPathComponent
                if let range = location["line_range"] as? [String: Any], let start = range["start"] as? Int { place += ":\(start)" }
                heading += " (`\(place)`)"
            }
            lines.append(heading)
            if let body = finding["body"] as? String, !body.isEmpty { lines.append("  " + body.replacingOccurrences(of: "\n", with: "\n  ")) }
        }
        return lines.joined(separator: "\n\n")
    }
}
