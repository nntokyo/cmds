import Foundation

// What ends a browser pane's own reloads and loads when they set themselves off again (#1209;
// docs/internals/architecture.md "Loops, repeats and limits"). Pure: the app asks before it acts.

/// Reload on file changes: a server that writes a file into the watched folder with each request makes every reload
/// the cause of the next one.
public struct ReloadGuard: Equatable, Sendable {
    /// A reload this soon after the last one may be set off by it.
    public static let echoTime: TimeInterval = 2
    /// Reloads in a row, each within `echoTime` of the one before.
    public static let maxInARow = 5
    /// The bound for a server that writes later than `echoTime`.
    public static let maxPerWindow = 30
    public static let window: TimeInterval = 10 * 60
    /// After `maxPerWindow`: this long without a change, then the next one reloads again.
    public static let quietTime: TimeInterval = 10

    private var reloads: [Date] = []
    private var inARow = 0
    /// The last reload refused for `maxPerWindow`; nil: that limit is not reached.
    private var refusedAt: Date?
    /// The last reload was refused.
    public private(set) var isHeld = false

    public init() {}

    /// Files changed and the page is due to reload `now`: whether it does. A reload allowed here is counted.
    public mutating func reloads(at now: Date) -> Bool {
        if let refusedAt {
            guard now.timeIntervalSince(refusedAt) >= Self.quietTime else { return refuse(at: now) }
            self = ReloadGuard()
        }
        reloads.removeAll { now.timeIntervalSince($0) >= Self.window }
        if reloads.count >= Self.maxPerWindow { return refuse(at: now) }
        if let last = reloads.last, now.timeIntervalSince(last) < Self.echoTime {
            guard inARow < Self.maxInARow else {
                isHeld = true
                return false
            }
            inARow += 1
        } else {
            inARow = 1
        }
        reloads.append(now)
        isHeld = false
        return true
    }

    private mutating func refuse(at now: Date) -> Bool {
        refusedAt = now
        isHeld = true
        return false
    }
}

/// Responsive view: pages that redirect by width send the frames back and forth, each frame's redirect being loaded in
/// the others, which redirect again.
public struct FrameBounce: Equatable, Sendable {
    /// Changes of the URL in a row that come from another frame than the one before; the last one is not followed.
    public static let maxInARow = 3
    /// Only within this time of the change before.
    public static let window: TimeInterval = 30

    private var last: (frame: Int, at: Date)?
    private var inARow = 0

    public init() {}

    /// The frames do not follow each other now.
    public var isHeld: Bool { inARow >= Self.maxInARow }

    /// The URL of `frame` changed by itself (a link, a redirect): whether the other frames load it.
    public mutating func follows(_ frame: Int, at now: Date) -> Bool {
        if let last, now.timeIntervalSince(last.at) < Self.window {
            if isHeld {
                self.last = (frame, now)
                return false
            }
            inARow = last.frame == frame ? 0 : inARow + 1
        } else {
            inARow = 0
        }
        last = (frame, now)
        return !isHeld
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.last?.frame == b.last?.frame && a.last?.at == b.last?.at && a.inARow == b.inARow
    }
}

/// A web view whose web content process ended is reloaded by itself, but not a page that ends it each time.
public struct CrashReloads: Equatable, Sendable {
    public static let window: TimeInterval = 60
    private var last: Date?

    public init() {}

    /// The process ended `now`: whether the page is loaded again.
    public mutating func reloads(at now: Date) -> Bool {
        if let last, now.timeIntervalSince(last) <= Self.window { return false }
        last = now
        return true
    }
}
