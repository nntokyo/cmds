import Foundation

/// The last read of a terminal's screen for a periodic check (#1158: the chat view's tick, the limit scan), read again
/// only when the program may have drawn something since: it wrote to its terminal (`TerminalSurface.outputStamp`), the
/// grid or the cursor moved, or the read is `maxAge` old. A read within `settle` of the last output is never reused:
/// the terminal may not have drawn all of it yet. Without an output stamp every call reads.
@MainActor
final class ScreenReadCache<Value> {
    static var settle: TimeInterval { 0.5 }
    static var maxAge: TimeInterval { 5 }

    private struct Key: Equatable {
        var stamp: UInt64
        var rows: Int, cols: Int
        var cursorRow: Int, cursorCol: Int
    }
    private var key: Key?
    private var value: Value?
    private var readAt: TimeInterval = 0

    /// `read()`'s result, or the last one while nothing changed.
    func value(_ terminal: TerminalSurface, now: TimeInterval = Date().timeIntervalSince1970, read: () -> Value) -> Value {
        guard let stamp = terminal.outputStamp else {
            key = nil
            value = nil
            return read()
        }
        let grid = terminal.gridSize
        let cursor = terminal.cursorPosition
        let current = Key(stamp: stamp, rows: grid?.rows ?? -1, cols: grid?.cols ?? -1,
                          cursorRow: cursor?.row ?? -1, cursorCol: cursor?.col ?? -1)
        let outputAt = TimeInterval(stamp) / 1e9
        if current == key, let value, readAt - outputAt >= Self.settle, now - readAt < Self.maxAge, now >= readAt {
            return value
        }
        let fresh = read()
        key = current
        value = fresh
        readAt = now
        return fresh
    }
}
