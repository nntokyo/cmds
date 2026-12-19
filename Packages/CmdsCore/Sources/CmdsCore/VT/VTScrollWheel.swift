import Foundation

/// Wheel and trackpad scrolling turned into rows and columns (#1047 stage 4), libghostty's `Surface.scrollCallback`:
/// precise deltas (a trackpad) are pixels, others wheel ticks of a cell each (at least one on macOS, which reports
/// slow single ticks as 0.1); both scaled by `mouse-scroll-multiplier` (1 precise, 3 discrete by default), what is
/// less than a cell kept for the next event.
public struct VTScrollWheel: Sendable {
    public var precisionMultiplier = 1.0
    public var discreteMultiplier = 3.0
    private var pendingX = 0.0
    private var pendingY = 0.0

    public init() {}

    /// Rows (`y`, positive: up, towards older output) and columns (`x`, AppKit's sign: positive scrolls left) for an event's deltas (as
    /// the view passes them to libghostty: AppKit's `scrollingDelta`, precise ones doubled) and the cell's size in
    /// pixels.
    public mutating func deltas(x: Double, y: Double, precise: Bool, cellWidth: Double, cellHeight: Double)
        -> (x: Int, y: Int) {
        var rows = 0, columns = 0
        if y != 0, cellHeight > 0 {
            let adjusted = precise ? y * precisionMultiplier
                : (y > 0 ? max(y, 1) : min(y, -1)) * cellHeight * discreteMultiplier
            let offset = pendingY + adjusted
            if abs(offset) < cellHeight {
                pendingY = offset
            } else {
                let amount = offset / cellHeight
                // libghostty keeps `offset - amount * cell`, which is 0: what is past whole rows is dropped.
                pendingY = offset - amount * cellHeight
                rows = Int(amount.rounded(.towardZero))
            }
        }
        if x != 0 {
            if !precise {
                columns = Int(x.rounded())
            } else if cellWidth > 0 {
                let offset = pendingX + x
                if abs(offset) < cellWidth {
                    pendingX = offset
                } else {
                    let amount = offset / cellWidth
                    pendingX = offset - amount * cellWidth
                    columns = Int(amount.rounded(.towardZero))
                }
            }
        }
        return (columns, rows)
    }
}

/// Where the wheel goes (`Surface.scrollCallback`).
public enum VTWheelTarget: Sendable, Equatable {
    /// The alternate screen without mouse reporting, with alternate scroll (mode 1007): cursor keys.
    case cursorKeys
    /// The program reports the mouse: wheel buttons 4 to 7.
    case program
    /// The viewport scrolls through the history.
    case viewport
}

#if os(macOS)
// macOS only, like VTPTY.
extension VTSession {
    /// Where the wheel goes now.
    public var wheelTarget: VTWheelTarget {
        withTerminal { terminal in
            if terminal.screen.onAlternateScreen, terminal.mouseTracking == nil, terminal.alternateScroll {
                return .cursorKeys
            }
            return terminal.mouseTracking != nil ? .program : .viewport
        }
    }

    /// The wheel on the alternate screen (`wheelTarget` `cursorKeys`): `rows` up (positive) or down as cursor keys,
    /// in the cursor key mode the program set; returns whether anything was sent.
    @discardableResult
    public func sendAlternateScroll(rows: Int) -> Bool {
        guard rows != 0 else { return false }
        // Sent under the same lock as the modes are checked: the program may have left the alternate screen since
        // `wheelTarget` was read, and the shell must not get cursor keys.
        let bytes: [UInt8] = withTerminal { terminal in
            guard terminal.screen.onAlternateScreen, terminal.mouseTracking == nil, terminal.alternateScroll else {
                return []
            }
            let key = (terminal.applicationCursorKeys ? "\u{1B}O" : "\u{1B}[") + (rows > 0 ? "A" : "B")
            return Array(String(repeating: key, count: abs(rows)).utf8)
        }
        return bytes.isEmpty ? false : send(bytes)
    }
}
#endif
