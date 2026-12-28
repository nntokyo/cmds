import Foundation

/// When a terminal shown again is drawn at once, on the main thread, instead of with the next frame of its renderer: no old or
/// empty picture is seen then. The draw waits for the renderer and the GPU, usually some 3 ms, and nothing ends that wait:
/// on a very busy Mac it once held all of cmds for 17 s (#1155).
public struct SyncDrawBudget: Sendable {
    /// Many terminals shown in one turn (the tiled view, the window coming back): so many, or about so long, and the renderers
    /// do the rest.
    static let maxDraws = 4
    static let maxSeconds = 0.012
    /// After one draw that took this long there are none for a while.
    static let slowSeconds = 0.1
    static let pause: TimeInterval = 60
    /// The load average for each processor core from which on nothing is drawn at once: 200 with eight. A terminal is empty for a
    /// moment then, so not on every busy Mac; the wait of 17 s was at 568.
    static let maxLoadPerCore = 25.0

    private var draws = 0
    private var seconds = 0.0
    private var pausedUntil: TimeInterval = 0

    public init() {}

    /// Whether to draw one more now. `now`: seconds of a clock that only goes forward.
    public mutating func take(now: TimeInterval, load: Double, cores: Int) -> Bool {
        guard now >= pausedUntil, load < Self.maxLoadPerCore * Double(max(cores, 1)) else { return false }
        guard draws < Self.maxDraws, seconds < Self.maxSeconds else { return false }
        draws += 1
        return true
    }

    /// A draw is over and took `elapsed`.
    public mutating func spent(_ elapsed: TimeInterval, now: TimeInterval) {
        seconds += elapsed
        if elapsed >= Self.slowSeconds { pausedUntil = now + Self.pause }
    }

    /// The next turn of the main thread: a new budget, but a pause stays.
    public mutating func nextTurn() { (draws, seconds) = (0, 0) }
}
