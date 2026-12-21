import Foundation

/// A chat (ChatTranscript items) as one Markdown document (#702): the person's prompts and the agent's replies as
/// written, tool calls as one line each (a file change with its diff, other results folded in `<details>`), thinking
/// folded, notes in italics. Terminal codes are taken out; times in UTC ISO 8601 when the transcript has them.
public enum ChatExport {
    /// Longest tool result (or command output) written per item: its start and end (#1028).
    public static let resultLimit = 4_000

    /// `header` false: without the title and export line (a copy of some messages, #1028), starting at the first
    /// message's heading.
    public static func markdown(items: [ChatTranscript.Item], times: [Date?] = [], agent: String,
                                title: String? = nil, exported: Date = Date(), header: Bool = true) -> String {
        var out: [String] = header ? ["# " + (title ?? "\(agent) chat"), "", "_Exported \(stamp(exported))._"] : []
        func heading(_ who: String, _ index: Int) {
            let time = times.indices.contains(index) ? times[index].map { " · " + stamp($0) } ?? "" : ""
            out += ["", "## \(who)\(time)", ""]
        }
        for (index, item) in items.enumerated() {
            switch item {
            case .prompt(let text, let images):
                heading("You", index)
                out.append(closingFences(clean(text)))
                if images > 0 { out += ["", "_(\(images) pasted image\(images == 1 ? "" : "s"))_"] }
            case .images(let pictures):
                // After the prompt they belong to (same heading).
                out += ["", "_(\(pictures.count) pasted image\(pictures.count == 1 ? "" : "s"))_"]
            case .reply(let text):
                if !lastIsAgent(items, before: index) { heading(agent, index) } else { out.append("") }
                out.append(closingFences(clean(text)))
            case .thinking(let text):
                if !lastIsAgent(items, before: index) { heading(agent, index) } else { out.append("") }
                // Fenced: text in a fold must not end the fold or run on (an unclosed fence, "</details>").
                out += details("Thinking", clean(text), fence: true)
            case .tool(let call):
                if !lastIsAgent(items, before: index) { heading(agent, index) } else { out.append("") }
                // In <summary> Markdown does not render: HTML there, Markdown for a call without a result.
                let input = call.summary.isEmpty ? "" : TranscriptText.firstLine(clean(call.summary), maxLength: 200)
                let mark = call.result == nil ? "" : call.failed ? " (failed)" : ""
                let html = "<b>\(escapeHTML(clean(call.name)))</b>" + (input.isEmpty ? "" : " <code>\(escapeHTML(input))</code>") + mark
                if let diff = call.diff, !call.failed {
                    out += details(html + " +\(diff.added) −\(diff.removed)", diffText(diff), fence: true, language: "diff")
                } else if let result = call.result, !result.isEmpty {
                    out += details(html, cutOutput(result), fence: true)
                } else {
                    out.append("**\(clean(call.name))**" + (input.isEmpty ? "" : " `" + inlineCode(input) + "`") + mark)
                }
            case .command(let name, let output):
                heading("You", index)
                out.append("`" + inlineCode(clean(name)) + "`")
                if !output.isEmpty { out += [""] + fenced(cutOutput(output)) }
            case .compacted:
                out += ["", "_Conversation compacted._"]
            case .interrupted:
                out += ["", "_Interrupted._"]
            case .notice(let text):
                out += ["", "_" + clean(text).replacingOccurrences(of: "\n", with: " ") + "_"]
            }
        }
        if !header { out = Array(out.drop { $0.isEmpty }) }
        return out.joined(separator: "\n") + "\n"
    }

    /// Whether the item before is the agent's (reply, thinking, tool): then no new heading.
    static func lastIsAgent(_ items: [ChatTranscript.Item], before index: Int) -> Bool {
        guard index > 0 else { return false }
        switch items[index - 1] {
        case .reply, .thinking, .tool: return true
        default: return false
        }
    }

    static func stamp(_ date: Date) -> String { formatter.string(from: date) }

    // ISO8601DateFormatter is thread-safe.
    nonisolated(unsafe) private static let formatter = ISO8601DateFormatter()

    /// Text as written, with a closing fence added when a code fence is left open (it would swallow the rest).
    static func closingFences(_ text: String) -> String {
        var open: String?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.drop { $0 == " " }
            guard line.count - trimmed.count < 4, let mark = trimmed.first, mark == "`" || mark == "~" else { continue }
            let run = trimmed.prefix { $0 == mark }
            guard run.count >= 3 else { continue }
            if let fence = open {
                // Closes with at least as many of the same mark and nothing after it.
                if run.first == fence.first, run.count >= fence.count,
                   trimmed.dropFirst(run.count).allSatisfy({ $0 == " " }) { open = nil }
            } else if mark == "~" || !trimmed.dropFirst(run.count).contains("`") {
                open = String(run)
            }
        }
        return open.map { text + "\n" + $0 } ?? text
    }

    /// A tool result or command output as exported: its start and end within `resultLimit` (#1028), markers as
    /// plain lines.
    static func cutOutput(_ text: String) -> String {
        OutputCut.plainMarkers(OutputCut.keepingEnds(clean(text), resultLimit))
    }

    static func clean(_ text: String) -> String {
        ChatStyledText.withoutEscapes(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func inlineCode(_ text: String) -> String {
        TranscriptText.firstLine(text, maxLength: 200).replacingOccurrences(of: "`", with: "'")
    }

    /// A code fence longer than any run of backticks in the text, so the text cannot close it.
    static func fenced(_ text: String, language: String = "") -> [String] {
        var longest = 0, run = 0
        for character in text {
            run = character == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return [fence + language, text, fence]
    }

    /// `summaryHTML` is HTML (escaped by the caller).
    static func details(_ summaryHTML: String, _ body: String, fence: Bool, language: String = "") -> [String] {
        ["<details><summary>\(summaryHTML)</summary>", ""] + (fence ? fenced(body, language: language) : [body])
            + ["", "</details>"]
    }

    static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func diffText(_ diff: EditDiff) -> String {
        diff.lines.map { line in
            switch line {
            case .same(let text): " " + text
            case .removed(let text): "-" + text
            case .added(let text): "+" + text
            case .gap: "@@"
            }
        }.joined(separator: "\n")
    }
}
