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
    /// The end of it: reloads while nobody touched the Mac and no agent used the page.
    public static let maxUnattended = 100
    /// Reloads of a hold: the first shows the end of a build, the second what came right after it.
    public static let maxCatchUps = 2
    /// Held: this long without a change, then a reload.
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
    private var catchUps = 0
    /// The last change was refused.
    public private(set) var isHeld = false

    public init() {}

    /// Files changed and the page is due to reload `now`. A reload allowed here is counted. `personAt`: when somebody
    /// last used the keyboard or pointer of this Mac, or an agent the pane.
    public mutating func changed(at now: Date, personAt: Date? = nil) -> Decision {
        if let personAt, let lastAt, personAt > lastAt { unattended = 0 }
        reloads.removeAll { now.timeIntervalSince($0) >= Self.window || $0 > now }
        isHeld = true
        if unattended >= Self.maxUnattended { return catchUps < Self.maxCatchUps ? .later(Self.quietTime) : .drop }
        if reloads.count >= Self.maxPerWindow, let oldest = reloads.first {
            // Caught up: the next one when the rate has room again.
            return .later(catchUps > 0 ? max(Self.quietTime, Self.window - now.timeIntervalSince(oldest)) : Self.quietTime)
        }
        if let last = reloads.last, now.timeIntervalSince(last) < Self.echoTime {
            guard inARow < Self.maxInARow else { return catchUps < Self.maxCatchUps ? .later(Self.quietTime) : .drop }
            inARow += 1
        } else {
            inARow = 1
        }
        count(now)
        isHeld = false
        catchUps = 0
        return .reload
    }

    /// The reload of a hold, `later` after the last change: a build that wrote for long is shown finished.
    public mutating func catchUp(at now: Date) {
        catchUps += 1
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
    /// Changes in all since then: a page that goes on by itself in one frame would load the others for ever.
    public static let maxAlone = 100

    private struct Change: Equatable { var frame: Int; var at: Date }
    private var last: Change?
    private var turns = 0
    private var changes = 0

    public init() {}

    /// The frames do not follow each other now.
    public var isHeld: Bool { turns >= Self.maxInARow || changes >= Self.maxAlone }

    /// The URL of `frame` changed by itself (a link, a redirect): whether the other frames load it. `personAt`: when a
    /// person last clicked or typed in the pane.
    public mutating func follows(_ frame: Int, at now: Date, personAt: Date? = nil) -> Bool {
        if let last {
            if let personAt, personAt > last.at {
                turns = 0
                changes = 0
            } else if last.frame != frame, !isHeld {
                turns += 1
            }
        }
        if !isHeld { changes += 1 }
        last = Change(frame: frame, at: now)
        return !isHeld
    }
}

/// Windows, panes and tabs that pages open: a page that opens itself when it loads would go on without an end (#1230).
/// One count for a page and everything opened from it.
public struct PageWindowGuard: Equatable, Sendable {
    /// In a row without a click or key in one of these pages. A button may open several at once.
    public static let maxInARow = 10
    private var inARow = 0

    public enum Decision: Equatable, Sendable {
        case open
        /// Nothing opens. `first`: the first one since a person acted, to be told once.
        case refuse(first: Bool)
    }

    public init() {}

    /// A page asks for one more.
    public mutating func opens() -> Decision {
        guard inARow <= Self.maxInARow else { return .refuse(first: false) }
        inARow += 1
        return inARow <= Self.maxInARow ? .open : .refuse(first: true)
    }

    /// A person, or an agent for them, clicked or typed in one of the pages.
    public mutating func acted() { inARow = 0 }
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
/// restart. `inARow` is saved with the session.
public struct RestartNotes: Equatable, Sendable {
    /// Restarts in a row after which an agent is told, without having ended a turn since.
    public static let maxInARow = 3
    public private(set) var inARow: Int
    /// The turn it was told in must be this old when the agent is idle: one that only started a job in the background,
    /// which restarts cmds later, ends its turn at once.
    public static let settled: TimeInterval = 3600
    /// When it was told (nil: not since cmds started), and whether it was seen working since.
    private var toldAt: Date?
    private var worked = false

    public init(inARow: Int = 0) { self.inARow = inARow }

    /// cmds restarted and cut the agent or its jobs off: whether it is told (counted).
    public mutating func tell(at now: Date) -> Bool {
        guard inARow < Self.maxInARow else { return false }
        inARow += 1
        toldAt = now
        worked = false
        return true
    }

    /// What the agent does now. True when the count started again: it worked and is idle, and cmds still runs.
    public mutating func saw(busy: Bool, idle: Bool, at now: Date) -> Bool {
        guard inARow > 0, let toldAt else { return false }
        if busy { worked = true }
        guard idle, worked, now.timeIntervalSince(toldAt) >= Self.settled else { return false }
        self = RestartNotes()
        return true
    }
}
