import Foundation
import CmdsCore

/// The last read of a terminal's screen for a periodic check (#1158: the chat view's tick, the usage-limit scan), taken
/// again instead of reading the screen while nothing says it changed (`ScreenReuse`: no write of the program to its
/// terminal, `TerminalSurface.outputStamp`, and the same grid and cursor since two identical reads, for up to
/// `ScreenReuse.maxAge`). A change of the screen without a write to the terminal is missed for at most that long; an
/// agent hook clears it (`reset`). Without an output stamp every call reads.
@MainActor
final class ScreenReadCache<Value> {
    private struct Key: Equatable {
        var stamp: UInt64
        var rows: Int, cols: Int
        var cursorRow: Int, cursorCol: Int
    }
    private var reuse = ScreenReuse<Key>()
    private var value: Value?
    private let same: (Value, Value) -> Bool

    init(same: @escaping (Value, Value) -> Bool) {
        self.same = same
    }

    /// `read()`'s result, or the last one while it may be reused.
    func value(_ terminal: TerminalSurface, now: TimeInterval = Date().timeIntervalSince1970, read: () -> Value) -> Value {
        guard let stamp = terminal.outputStamp else {
            reset()
            return read()
        }
        let grid = terminal.gridSize
        let cursor = terminal.cursorPosition
        let key = Key(stamp: stamp, rows: grid?.rows ?? -1, cols: grid?.cols ?? -1,
                      cursorRow: cursor?.row ?? -1, cursorCol: cursor?.col ?? -1)
        let outputAt = TimeInterval(stamp) / 1e9
        if let value, reuse.reuses(key: key, outputAt: outputAt, now: now) { return value }
        let fresh = read()
        reuse.noteRead(key: key, outputAt: outputAt, now: now, sameAsLast: value.map { same($0, fresh) } ?? false)
        value = fresh
        return fresh
    }

    /// Read again (twice) before reusing.
    func reset() {
        reuse.reset()
        value = nil
    }
}
