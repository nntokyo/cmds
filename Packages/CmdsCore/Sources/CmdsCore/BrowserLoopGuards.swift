import Foundation

// What ends a browser pane's own reloads and loads when they set themselves off again (#1209;
// docs/internals/architecture.md "Loops, repeats and limits"). Pure: the app asks before it acts.

/// Reload on file changes: a server that writes a file into the watched folder with each request makes every reload
/// the cause of the next one. FSEvents can leave out only the changes of cmds itself (`kFSEventStreamCreateFlagIgnoreSelf`),
/// not the server's, and does not say who made one; so the reloads are counted.
public struct ReloadGuard: Equatable, Sendable {
    /// A reload this soon after the last one may be set off by it.
    public static let echoTime: TimeInterval = 2
    /// Reloads in a row, each within `echoTime` of the one before.
    public static let maxInARow = 5
    /// The rate for a server that writes later than `echoTime`.
    public static let maxPerWindow = 30
    public static let window: TimeInterval = 10 * 60
    /// The end of it: reloads while nobody touched the Mac.
    public static let maxUnattended = 100
    /// Held: this long without a change, then one reload.
    public static let quietTime: TimeInterval = 10

    /// What to do with a change.
    public enum Decision: Equatable, Sendable {
        case reload
        /// Held: `catchUp` this long after the last change, so the page shows the last state of the files.
        case later(TimeInterval)
        /// Held, and caught up.
        case drop
    }

    private var reloads: [Date] = []
    private var lastAt: Date?
    private var inARow = 0
    private var unattended = 0
    private var caughtUp = false
    /// The last change was refused.
    public private(set) var isHeld = false

    public init() {}

    /// Files changed and the page is due to reload `now`. A reload allowed here is counted. `personAt`: when somebody
    /// last used the keyboard or pointer of this Mac.
    public mutating func changed(at now: Date, personAt: Date? = nil) -> Decision {
        if let personAt, let lastAt, personAt > lastAt { unattended = 0 }
        reloads.removeAll { now.timeIntervalSince($0) >= Self.window || $0 > now }
        isHeld = true
        if unattended >= Self.maxUnattended { return caughtUp ? .drop : .later(Self.quietTime) }
        if reloads.count >= Self.maxPerWindow, let oldest = reloads.first {
            // Caught up: the next one when the rate has room again.
            return .later(caughtUp ? max(Self.quietTime, Self.window - now.timeIntervalSince(oldest)) : Self.quietTime)
        }
        if let last = reloads.last, now.timeIntervalSince(last) < Self.echoTime {
            guard inARow < Self.maxInARow else { return caughtUp ? .drop : .later(Self.quietTime) }
            inARow += 1
        } else {
            inARow = 1
        }
        count(now)
        isHeld = false
        caughtUp = false
        return .reload
    }

    /// The reload of a hold, `later` after the last change: a build that wrote for long is shown finished.
    public mutating func catchUp(at now: Date) {
        caughtUp = true
        count(now)
    }

    private mutating func count(_ now: Date) {
        reloads.append(now)
        lastAt = now
        unattended += 1
    }
}

/// Responsive view: pages that redirect by width send the frames back and forth, each frame's redirect being loaded in
/// the others, which redirect again.
public struct FrameBounce: Equatable, Sendable {
    /// Changes of the URL that come from another frame than the one before, since a person last clicked or typed in
    /// the pane; the last one is not followed.
    public static let maxInARow = 3

    private struct Change: Equatable { var frame: Int; var at: Date }
    private var last: Change?
    private var turns = 0

    public init() {}

    /// The frames do not follow each other now.
    public var isHeld: Bool { turns >= Self.maxInARow }

    /// The URL of `frame` changed by itself (a link, a redirect): whether the other frames load it. `personAt`: when a
    /// person last clicked or typed in the pane.
    public mutating func follows(_ frame: Int, at now: Date, personAt: Date? = nil) -> Bool {
        if let last {
            if let personAt, personAt > last.at { turns = 0 } else if last.frame != frame, !isHeld { turns += 1 }
        }
        last = Change(frame: frame, at: now)
        return !isHeld
    }
}

/// A web view whose web content process ended is reloaded by itself, but not a page that ends it each time.
public struct CrashReloads: Equatable, Sendable {
    /// Not twice within this time.
    public static let window: TimeInterval = 60
    /// Reloads in a row at most; a page that ran for `healthy` starts the count again.
    public static let maxInARow = 3
    public static let healthy: TimeInterval = 3600
    private var last: Date?
    private var inARow = 0

    public init() {}

    /// The process ended `now`: whether the page is loaded again.
    public mutating func reloads(at now: Date) -> Bool {
        if let last {
            let since = now.timeIntervalSince(last)
            if since <= Self.window { return false }
            if since >= Self.healthy { inARow = 0 }
        }
        guard inARow < Self.maxInARow else { return false }
        inARow += 1
        last = now
        return true
    }
}

/// A chat text with a table is drawn for its width: lined up while that fits, else as records. A table lined up can be
/// taller than its records, so the vertical scroll bar (when it takes room) would come, narrow the text, go again, and so
/// on without an end, a redraw each time.
public enum ChatTableWidth {
    /// More than a scroll bar takes (15 to 17 points): the bar going away is no reason to draw again.
    public static let growth: Double = 24

    /// Whether a text drawn for `drawn` (0: not yet) is drawn again at `width`.
    public static func redraws(drawn: Double, width: Double) -> Bool {
        width > 0 && (width <= drawn - 1 || width >= drawn + growth || drawn <= 0)
    }
}

/// An agent that a restart of cmds cut off is told to go on. One whose work restarts cmds would be told again after each
/// restart.
public enum RestartNotes {
    /// Restarts in a row after which an agent is told, without having ended a turn since.
    public static let maxInARow = 3
    public static func tells(inARow: Int) -> Bool { inARow < maxInARow }
}
