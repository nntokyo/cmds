import Foundation

/// Whether an agent's last turn ended in an error, read from the rows between its last reply and its input box (#839).
/// A turn that started after the error puts its reply below it, so the error is no longer reported.
/// Rules per kind; a kind without rules never reports one. A usage or rate limit is `ClaudeLimitDetector`'s, checked
/// first by `TeamBoard` (a 429 must never read as `api`: a recovery rule would type "carry on" into it).
public enum AgentTurnError {
    /// Rows above the input box looked at when no reply marker is on screen.
    public static let rowsWithoutMarker = 12

    public static func detect(kind: MemberKind, screen: String) -> TurnError? {
        guard kind == .claude else { return nil }
        let rows = screen.components(separatedBy: "\n")
        let end = AgentInputBox.claudeBox(rows).map { $0.lowerBound - 1 } ?? rows.count
        guard end > 0 else { return nil }
        let start: Int
        if let marker = rows[..<end].indices.last(where: { TeamBoard.isClaudeReply(rows[$0]) }) {
            start = marker + 1  // below the reply: its own words ("fixed the connection error") are not an error
        } else {
            start = max(0, end - rowsWithoutMarker)
        }
        guard start < end else { return nil }
        for row in rows[start..<end].reversed() {
            let line = row.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, isErrorLine(line), ClaudeLimitDetector.kind(of: line) == nil else { continue }
            if let kind = claudeKind(of: line) {
                return TurnError(kind: kind, line: TeamBoard.cut(stripMarks(line)))
            }
        }
        return nil
    }

    /// Claude Code prints its own errors as a result row (`⎿  API Error: …`) or a notice of its own, never inside a
    /// reply's text: only those rows are read, so a reply continued below its marker is not mistaken for one.
    /// A tool's own output under `⎿` (curl printing "Connection error") does not count: the row must begin with one of
    /// Claude Code's error texts.
    static func isErrorLine(_ line: String) -> Bool {
        let text = stripMarks(line)
        return ["API Error", "Claude went to sleep", "OAuth token", "Invalid API key", "Please run /login",
                "Connection error", "Request timed out"].contains { text.hasPrefix($0) }
    }

    static func claudeKind(of line: String) -> TurnError.Kind? {
        let lower = line.lowercased()
        if lower.contains("token has expired") || lower.contains("run /login") || lower.contains("invalid api key")
            || lower.contains("please run /login") {
            return .login
        }
        if lower.contains("connection error") || lower.contains("went to sleep mid-response")
            || lower.contains("resend your message") || lower.contains("network error") {
            return .network
        }
        if lower.contains("overloaded") { return .api }
        if lower.contains("api error"), lower.range(of: #"\b5\d\d\b"#, options: .regularExpression) != nil {
            return .api
        }
        return nil
    }

    /// `⎿  API Error: …` → `API Error: …`.
    static func stripMarks(_ line: String) -> String {
        String(line.drop { "⎿⏺✻·│ ".contains($0) })
    }
}

/// Which kind of answer a pane that asks waits for (#839). Only what real screens show is called a `question` (Claude
/// Code's AskUserQuestion selector, #838); anything else is `unknown`, which every check treats as a permission prompt.
public enum AskDetector {
    /// Claude Code's permission prompts ("Do you want to proceed?", "Do you want to make this edit to …").
    static let claudePermission = [
        "do you want to proceed", "do you want to make this edit", "do you want to create", "do you want to allow",
        "do you want to run", "do you want to delete", "do you want to overwrite", "do you want to fetch",
        "yes, and don't ask again", "yes, allow all edits",
    ]
    /// Codex's approval screen.
    static let codexPermission = ["allow command", "approve", "allow this", "run the following command", "apply patch",
                                  "yes, proceed", "don't ask again for"]

    public static func kind(_ kind: MemberKind, screen: String) -> AskKind {
        let lower = screen.lowercased()
        switch kind {
        case .claude where claudePermission.contains(where: lower.contains): return .permission
        // Its AskUserQuestion selector, recognised in full from a real screen (`ClaudeQuestionScreen`).
        case .claude where ClaudeQuestionScreen.parse(screen) != nil: return .question
        case .codex where codexPermission.contains(where: lower.contains): return .permission
        default: return .unknown
        }
    }
}
