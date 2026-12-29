/// The rows of the open Leftover Processes popover. While it is open no row changes its place: the list is ordered by memory, and a row that
/// moved under the pointer would make a click stop another process (#1155). Ended processes stay, marked. New ones wait until the popover
/// is opened again: it opens upwards from the sidebar's footer, so one more row would move all the others.
public struct LeftoverRows: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var process: ProcessEntry
        public var ended = false
        /// It runs, but is no leftover any more: its pane or workspace is open again.
        public var inUse = false
        /// When Stop was last clicked: the latest scan then, and the time in seconds.
        struct Click: Equatable, Sendable { var scan: Int, at: Double }
        var signalled: Click?
        /// The next click sends SIGKILL.
        public fileprivate(set) var force = false
        /// Off after a click, until it is known that the process goes on.
        public var canStop: Bool { !ended && !inUse && signalled == nil }
    }

    public private(set) var rows: [Row]

    /// `processes`: heaviest first, as the popover opens.
    public init(_ processes: [ProcessEntry], limit: Int = 30) {
        rows = processes.prefix(limit).map { Row(process: $0) }
    }

    /// Takes the processes of the scan number `scan`; also called again with the same scan. A process that still runs two scans
    /// and two seconds after a click on Stop gets Force Stop: the next scan may have begun before the signal, two scans may come right after
    /// each other, and the second click of a double click must not kill. `now`: seconds of a clock that only goes on.
    /// `isRunning`: whether the scan has the process with this pid and start time at all, as a leftover or not.
    public mutating func update(_ processes: [ProcessEntry], scan: Int, now: Double,
                                isRunning: (_ pid: Int32, _ started: Double) -> Bool = { _, _ in false }) {
        for index in rows.indices {
            // The system gives a pid again: the start time tells two processes apart.
            let shown = rows[index].process
            if let running = processes.first(where: { $0.pid == shown.pid && $0.started == shown.started }) {
                rows[index].process = running
                (rows[index].ended, rows[index].inUse) = (false, false)
                if let sent = rows[index].signalled, scan >= sent.scan + 2, now - sent.at >= 2 { (rows[index].signalled, rows[index].force) = (nil, true) }
            } else {
                rows[index].inUse = isRunning(shown.pid, shown.started)
                rows[index].ended = !rows[index].inUse
            }
        }
    }

    /// Stop was clicked while `scan` was the latest one.
    public mutating func signalled(pid: Int32, started: Double, scan: Int, now: Double) {
        guard let index = rows.firstIndex(where: { $0.process.pid == pid && $0.process.started == started }) else { return }
        rows[index].signalled = Row.Click(scan: scan, at: now)
    }

    /// Whether some of `total` running processes have no row.
    public func leavesOut(of total: Int) -> Bool { total > rows.count { !$0.ended && !$0.inUse } }
}
