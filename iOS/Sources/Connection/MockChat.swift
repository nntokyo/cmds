import CmdsCore
import Foundation

/// The demo Mac's chat of its Claude Code pane (`p-agent`, `SyncFeature.chat`): a short conversation, a send that
/// gets an answer, a question answered with its buttons, and Stop; with `-mockLongChat`, pages for Show Earlier;
/// with `-mockToolStates`, tools that run, failed and have a shortened result.
struct MockChat {
    static let paneID = "p-agent"
    private(set) var items: [SyncChatItem] = [
        .init(kind: "prompt", text: "Add rate limiting to the login endpoint."),
        .init(kind: "thinking", text: "The login handler is in routes/auth.ts; a token bucket per IP fits."),
        .init(kind: "tool", name: "Read", summary: "src/routes/auth.ts", result: "export async function login(req, res) {\n  …\n}"),
        .init(kind: "tool", name: "Edit", summary: "src/routes/auth.ts", result: "Updated", added: 18, removed: 2),
        .init(kind: "tool", name: "Bash", summary: "npm test", result: "Tests: 142 passed, 142 total"),
        .init(kind: "reply", text: """
            Login now allows **5 attempts per minute** per IP; the sixth gets `429 Too Many Requests`. All 142 tests pass.

            ## Change
            ```ts
            app.post("/login", rateLimit({ windowMs: 60_000, max: 5 }), login)
            ```
            - Limit per IP
            - Counted in memory
            """),
    ]
    private(set) var composer = SyncChatComposer(agent: "claude", state: "ready", working: false)
    /// Index of the first item the phone has (paged as on the Mac: the latest page first, then Show Earlier).
    private var start = 0

    /// `-mockLongChat`: a conversation longer than one page, so Show Earlier has pages to load (#997).
    init() {
        if ProcessInfo.processInfo.arguments.contains("-mockToolStates") {
            let time = Calendar.current.date(bySettingHour: 14, minute: 5, second: 0, of: Date())
            let long = OutputCut.keepingEnds(String(repeating: "one line of a long log\n", count: 2000), SyncChat.resultLimit)
            items = [.init(kind: "prompt", text: "Run the checks.", time: time),
                     .init(kind: "images", images: 2, time: time),
                     .init(kind: "tool", name: "Edit", summary: "auth.ts", result: "Updated", added: 18, removed: 2, time: time),
                     .init(kind: "tool", name: "Bash", summary: "npm test", result: "1 failed", failed: true, added: 1, removed: 1),
                     .init(kind: "tool", name: "Bash", summary: "cat build.log", result: long),
                     .init(kind: "reply", text: "One test fails.", time: time),
                     .init(kind: "tool", name: "Bash", summary: "npm run lint")]
            composer.working = true
        }
        guard ProcessInfo.processInfo.arguments.contains("-mockLongChat") else { return }
        let earlier = (1...(SyncChat.pageSize * 2 + 30)).map { n in
            n % 2 == 1 ? SyncChatItem(kind: "prompt", text: "Earlier message \(n / 2 + 1)")
                       : SyncChatItem(kind: "reply", text: "Earlier answer \(n / 2)")
        }
        items = earlier + items
    }

    /// The latest page.
    mutating func page(session: String = "demo") -> ServerMessage.Chat {
        start = SyncChat.page(items, end: items.count)
        return .init(paneID: Self.paneID, session: session, total: items.count, start: start,
                     items: Array(items[start...]), reset: true, composer: composer)
    }

    /// Show Earlier: the page before what the phone has.
    mutating func earlier() -> ServerMessage.Chat {
        let end = start
        start = SyncChat.page(items, end: end)
        return .init(paneID: Self.paneID, session: "demo", total: items.count, start: start,
                     items: Array(items[start..<end]))
    }

    /// The answer to an action, and the chat after it (nil: unchanged).
    mutating func act(_ action: ClientMessage.ChatAction) -> (ServerMessage.ChatActionResult, ServerMessage.Chat?) {
        func result(_ ok: Bool, _ reason: SyncChatRefusal? = nil) -> ServerMessage.ChatActionResult {
            .init(id: action.id, ok: ok, reason: reason)
        }
        switch SyncChatAction(rawValue: action.action) {
        case .send?:
            guard composer.canSend, let text = action.text, !text.isEmpty else { return (result(false, .notNow), nil) }
            items.append(.init(kind: "prompt", text: text))
            items.append(.init(kind: "tool", name: "Bash", summary: "git push origin feature/auth-tokens"))
            if ProcessInfo.processInfo.arguments.contains("-mockOwnAnswer") {
                composer = .init(agent: "claude", state: "question", working: false, question: "Which branch?",
                                 options: [.init(number: 1, label: "main"), .init(number: 2, label: "develop"),
                                           .init(number: 3, label: "Type something else")], ownAnswer: 3)
                return (result(true), page())
            }
            composer = .init(agent: "claude", state: "question", working: false,
                             question: "Do you want to proceed?",
                             options: [.init(number: 1, label: "Yes"),
                                       .init(number: 2, label: "Yes, and don't ask again for git push"),
                                       .init(number: 3, label: "No, and tell Claude what to do differently (esc)")])
        case .pick?:
            guard composer.state == "question", composer.question == action.question,
                  let number = action.number else { return (result(false, .questionChanged), nil) }
            if let last = items.indices.last, items[last].kind == "tool" {
                items[last].result = number == 3 ? "The user doesn't want to proceed." : "To github.com:example/api.git"
                items[last].failed = number == 3 ? true : nil
            }
            items.append(.init(kind: "reply", text: number == 3 ? "OK, I won't push. What should I do instead?"
                                                                : "Pushed `feature/auth-tokens`."))
            composer = .init(agent: "claude", state: "ready", working: false)
        case .answer?:
            guard composer.state == "question", composer.ownAnswer != nil, composer.question == action.question,
                  let text = action.text, OwnAnswer.problem(text) == nil else { return (result(false, .questionChanged), nil) }
            items.append(.init(kind: "reply", text: "Your answer: \(text)"))
            composer = .init(agent: "claude", state: "ready", working: false)
        case .stop?:
            guard composer.working else { return (result(false, .notNow), nil) }
            items.append(.init(kind: "interrupted"))
            composer = .init(agent: "claude", state: "ready", working: false)
        case nil:
            return (result(false, .invalid), nil)
        }
        return (result(true), page())
    }
}
