import Foundation

/// Time spent in named sections of main-thread and periodic work, and the main thread's busy time (#689), read with
/// `debug.perf` to compare a change before and after under the same load. DEBUG builds only; release builds keep the
/// calls for the names in the record of stalls (`HangWatchdog.work`, #1353).
enum PerfProbe {
    #if DEBUG
    struct Section {
        var count = 0
        var nanoseconds: UInt64 = 0
        var maxNanoseconds: UInt64 = 0
    }

    private nonisolated(unsafe) static var sections: [String: Section] = [:]
    private nonisolated(unsafe) static var busyNanoseconds: UInt64 = 0
    private nonisolated(unsafe) static var wokeAt: UInt64 = 0
    private nonisolated(unsafe) static var since = DispatchTime.now().uptimeNanoseconds
    private static let lock = NSLock()
    private nonisolated(unsafe) static var observer: CFRunLoopObserver?
    #endif

    /// Runs `body`, adding its time to `name` (any thread). On the main thread a stall in it is recorded under this name, so the
    /// name is written in the code and never made from what a page, a file or a client says.
    @discardableResult
    static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        try HangWatchdog.work(name) { try measure(unrecorded: "\(name)", body) }
    }

    /// The same without the name in the record of stalls: `name` may hold anything.
    @discardableResult
    static func measure<T>(unrecorded name: @autoclosure () -> String, _ body: () throws -> T) rethrows -> T {
        #if DEBUG
        let name = name()
        let start = DispatchTime.now().uptimeNanoseconds
        defer {
            let spent = DispatchTime.now().uptimeNanoseconds - start
            lock.lock()
            var section = sections[name] ?? Section()
            section.count += 1
            section.nanoseconds += spent
            section.maxNanoseconds = max(section.maxNanoseconds, spent)
            sections[name] = section
            lock.unlock()
        }
        #endif
        return try body()
    }

    /// Adds a time measured elsewhere (a background pass in parts).
    static func add(_ name: String, nanoseconds: UInt64) {
        #if DEBUG
        lock.lock()
        var section = sections[name] ?? Section()
        section.count += 1
        section.nanoseconds += nanoseconds
        section.maxNanoseconds = max(section.maxNanoseconds, nanoseconds)
        sections[name] = section
        lock.unlock()
        #endif
    }

    /// Counts an event without timing it.
    static func count(_ name: String) {
        #if DEBUG
        lock.lock()
        sections[name, default: Section()].count += 1
        lock.unlock()
        #endif
    }

    #if DEBUG
    /// Main-thread busy time: from each wake of the main run loop to its next wait.
    @MainActor static func startMainObserver() {
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let created = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { _, activity in
            let now = DispatchTime.now().uptimeNanoseconds
            if activity == .afterWaiting {
                wokeAt = now
            } else if wokeAt != 0, now > wokeAt {
                lock.lock()
                busyNanoseconds += now - wokeAt
                lock.unlock()
                wokeAt = 0
            }
        }
        observer = created
        CFRunLoopAddObserver(CFRunLoopGetMain(), created, .commonModes)
    }

    struct Report: Encodable {
        struct Entry: Encodable {
            let count: Int
            let ms: Double
            let max_ms: Double
        }
        let sections: [String: Entry]
        let main_busy_ms: Double
        let elapsed_s: Double
    }

    /// Everything since the last reset: per section count, total and longest ms; main busy ms; elapsed seconds.
    static func report(reset: Bool) -> Report {
        lock.lock()
        let now = DispatchTime.now().uptimeNanoseconds
        defer {
            if reset {
                sections = [:]
                busyNanoseconds = 0
                since = DispatchTime.now().uptimeNanoseconds
            }
            lock.unlock()
        }
        return Report(sections: sections.mapValues {
            Report.Entry(count: $0.count, ms: Double($0.nanoseconds) / 1e6, max_ms: Double($0.maxNanoseconds) / 1e6)
        }, main_busy_ms: Double(busyNanoseconds) / 1e6,
           elapsed_s: Double(now > since ? now - since : 0) / 1e9)
    }
    #endif
}
