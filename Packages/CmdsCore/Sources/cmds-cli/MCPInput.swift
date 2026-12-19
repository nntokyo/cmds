import CmdsCore
import Foundation

/// The MCP server's incoming lines (`cmds mcp`), read on a thread of their own while a tool call runs, so a call can
/// be stopped: the client cancelling it (`notifications/cancelled`, sent when the user interrupts the agent or the
/// client gives up waiting) or going away (stdin closed). A tool whose work can stop registers how (`stops(with:)`;
/// local_llm_chat, #1121); a cancelled request gets no answer, as MCP asks.
final class MCPInput: @unchecked Sendable {
    private let condition = NSCondition()
    private var lines: [String] = []
    private var ended = false
    /// The request being answered (its id as JSON text), and how to stop its work.
    private var current: String?
    private var stop: (@Sendable () -> Void)?
    /// Requests the client cancelled that have not ended (one may be cancelled before it is read).
    private var cancelled: Set<String> = []

    /// `read`: the next line, nil at the end (stdin by default).
    init(read: @escaping @Sendable () -> String? = { readLine(strippingNewline: true) }) {
        let thread = Thread { [self] in
            while let line = read() { receive(line) }
            condition.lock()
            ended = true
            let stop = self.stop
            condition.broadcast()
            condition.unlock()
            // Nobody is left to read the answer.
            stop?()
        }
        thread.name = "mcp-input"
        thread.start()
    }

    /// The next line to answer, in order; nil once stdin ended and every line was taken.
    func next() -> String? {
        condition.lock()
        defer { condition.unlock() }
        while lines.isEmpty, !ended { condition.wait() }
        return lines.isEmpty ? nil : lines.removeFirst()
    }

    /// A cancellation stops the request it names now when it runs (and keeps it from being answered); any other line
    /// waits its turn.
    private func receive(_ line: String) {
        if let id = Self.cancelledRequest(line) {
            condition.lock()
            cancelled.insert(id)
            let stop = current == id ? self.stop : nil
            condition.unlock()
            stop?()
            return
        }
        condition.lock()
        lines.append(line)
        condition.signal()
        condition.unlock()
    }

    /// The request of `line` starts being answered (nil: a notification or a batch, which cannot be cancelled).
    func begin(_ line: String) {
        condition.lock()
        current = Self.requestID(line)
        stop = nil
        condition.unlock()
    }

    /// The answer is ready: whether to send it (not when the client cancelled the request).
    func end() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let answer = current.map { !cancelled.contains($0) } ?? true
        if let current { cancelled.remove(current) }
        current = nil
        stop = nil
        return answer
    }

    /// How to stop the running call's work (nil: it can no longer be stopped). Stopped at once when the client cancelled
    /// it already, or went away.
    func stops(with stop: (@Sendable () -> Void)?) {
        condition.lock()
        self.stop = stop
        let now = stop != nil && (ended || current.map(cancelled.contains) == true)
        condition.unlock()
        if now { stop?() }
    }

    /// The id (as JSON text) of a request; nil for a notification, a response or a batch.
    static func requestID(_ line: String) -> String? {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
              case .object = message, message["method"] != nil, let id = message["id"], id != .null else { return nil }
        return encodeJSON(id, pretty: false)
    }

    /// The request a `notifications/cancelled` line names (as JSON text).
    static func cancelledRequest(_ line: String) -> String? {
        // Most lines are not: a cheap look before decoding.
        guard line.contains("notifications/cancelled"),
              let message = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)),
              message["method"]?.stringValue == "notifications/cancelled", message["id"] == nil,
              let id = message["params"]?["requestId"], id != .null else { return nil }
        return encodeJSON(id, pretty: false)
    }
}
