import CmdsCore
import Foundation

/// The demo Mac's chat of its Claude Code pane (`p-agent`, `SyncFeature.chat`): a short conversation, a send that
/// gets an answer, a question answered with its buttons, and Stop.
struct MockChat {
    static let paneID = "p-agent"
    private(set) var items: [SyncChatItem] = [
        .init(kind: "prompt", text: "Add rate limiting to the login endpoint."),
        .init(kind: "thinking", text: "The login handler is in routes/auth.ts; a token bucket per IP fits."),
        .init(kind: "tool", name: "Read", summary: "src/routes/auth.ts", result: "export async function login(req, res) {\n  …\n}"),
        .init(kind: "tool", name: "Edit", summary: "src/routes/auth.ts", result: "Updated", added: 18, removed: 2),
        .init(kind: "tool", name: "Bash", summary: "npm test", result: "Tests: 142 passed, 142 total"),
        .init(kind: "reply", text: "Login now allows **5 attempts per minute** per IP; the sixth gets `429 Too Many Requests`. All 142 tests pass."),
    ]
    private(set) var composer = SyncChatComposer(agent: "claude", state: "ready", working: false)

    func page(session: String = "demo") -> ServerMessage.Chat {
        .init(paneID: Self.paneID, session: session, total: items.count, start: 0, items: items, reset: true,
              composer: composer)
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
