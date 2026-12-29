import AppKit
import CmdsCore
import os

private let hangLog = Logger(subsystem: "tokyo.n-n.cmds", category: "hang")

/// Watches the main thread (`HangWatchdogPolicy`, `MainThreadStalls`).
///
/// From inside: observers of the main run loop time each of its passes. One of 0.5 s or more gets a line in
/// `<support dir>/hangs/hangs.log` when it is over, and every hour with cmds in front gets a line with their number (#1353).
///
/// From outside: a beat is sent to the main queue every second from a background queue. When it has not run for 5 s,
/// `/usr/bin/sample` records every thread of cmds, once for that hang; `system.ping` is answered from the socket's thread as busy
/// (APIServer), so a script or an agent can tell a hung cmds from one that is not running.
final class HangWatchdog: @unchecked Sendable {
    static let shared = HangWatchdog()

    private let queue = DispatchQueue(label: "tokyo.n-n.cmds.hang-watchdog", qos: .utility)
    /// Hands on the priority of whoever waits: the main thread takes it at each pass of its loop, and the queue has a low one.
    private let lock = OSAllocatedUnfairLock()
    private var timer: DispatchSourceTimer?
    private var directory: URL?
    /// A beat posted to the main queue that has not run yet, since then (`now`, which stops while the Mac sleeps).
    private var pendingSince: UInt64?
    /// When the pass of the main run loop began; nil while the loop waits. A dialog opened from a block of the main queue holds the beat
    /// back, but its own loop goes round and answers the person: no hang.
    private var passSince: UInt64?
    /// The sample of this hang, and whether it is of a hang already (30 s) or still of a stall.
    private var sampleOfThisHang: URL?
    private var recordedThisHang = false
    private var lastRecordAt: Date?
    private var lastSampleAt: Date?
    private var lastReport: String?
    /// cmds itself waits on the main thread for a person (macOS's administrator password dialog): not a hang.
    private var waitingForPerson = 0
    private var inFront = false
    private var hour = MainThreadStalls.Hour(at: Date())
    private var hourCountedAt: UInt64 = 0
    private var agents = 0

    /// Main thread only.
    private nonisolated(unsafe) var clock = MainThreadStalls.Clock()
    private nonisolated(unsafe) var beats = 0
    private nonisolated(unsafe) var observers: [CFRunLoopObserver] = []

    private static var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// Runs `body`; when the pass of the run loop it is in stalls, the log names the part that took longest. Main thread; elsewhere
    /// it only runs `body`.
    static func work<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        guard Thread.isMainThread else { return try body() }
        shared.clock.workBegan(name, at: now)
        defer { shared.clock.workEnded(at: now) }
        return try body()
    }

    /// Runs `body` (on the main thread) while the watchdog records no hang: it shows a dialog that waits for a
    /// person, such as the administrator password dialog at the end of cmds.
    func whileWaitingForPerson<T>(_ body: () throws -> T) rethrows -> T {
        lock.withLockUnchecked { waitingForPerson += 1 }
        defer {
            lock.withLockUnchecked {
                waitingForPerson -= 1
                // The time spent in the dialog is not a hang: a block that goes on is timed from its end.
                if waitingForPerson == 0, pendingSince != nil { pendingSince = Self.now }
            }
            if Thread.isMainThread { clock.waitedForPerson(until: Self.now) }
        }
        return try body()
    }

    /// Starts watching; samples and the log go to `supportDirectory/hangs`. Main thread.
    @MainActor func start(supportDirectory: URL) {
        lock.withLockUnchecked {
            directory = supportDirectory.appendingPathComponent(HangWatchdogPolicy.directoryName, isDirectory: true)
            inFront = NSApp.isActive
            hourCountedAt = Self.now
        }
        observeRunLoop()
        for (name, front) in [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.setInFront(front) }
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + HangWatchdogPolicy.checkInterval, repeating: HangWatchdogPolicy.checkInterval,
                       leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in self?.check() }
        self.timer = timer
        timer.resume()
    }

    /// The hour so far is written when cmds quits.
    func stop() {
        let written = DispatchSemaphore(value: 0)
        queue.async { [self] in
            closeHour(at: Date())
            written.signal()
        }
        _ = written.wait(timeout: .now() + 1) // a sample may be running: quitting does not wait for it
    }

    /// How long the main thread has not answered (0 while it does).
    var mainBlockedFor: TimeInterval {
        lock.withLockUnchecked { pendingSince.map { Self.seconds(since: $0) } ?? 0 }
    }

    /// A dialog of cmds' own is waiting for a person (`whileWaitingForPerson`).
    var isWaitingForPerson: Bool { lock.withLockUnchecked { waitingForPerson > 0 } }

    /// The latest sample's path (nil before the first hang).
    var latestReport: String? { lock.withLockUnchecked { lastReport } }

    private static func seconds(since start: UInt64) -> TimeInterval {
        let now = now
        return now > start ? Double(now - start) / 1e9 : 0
    }

    // MARK: From inside

    @MainActor private func observeRunLoop() {
        // Drawing happens in observers before the loop waits: the end is noted after them, the start before everything.
        let begin = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeTimers.rawValue
        for (activities, order) in [(begin, CFIndex.min), (CFRunLoopActivity.beforeWaiting.rawValue, CFIndex.max)] {
            guard let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, order, { [unowned self] _, activity in
                let now = Self.now
                lock.withLockUnchecked { passSince = activity == .beforeWaiting ? nil : now }
                let stall = activity == .beforeWaiting ? clock.end(at: now) : clock.begin(at: now)
                if let stall { note(stall) }
            }) else { continue }
            observers.append(observer)
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        _ = clock.begin(at: Self.now)
        lock.withLockUnchecked { passSince = Self.now }
    }

    /// A pass of the main run loop took long and is over. (On the main thread: only what is needed of it.)
    private func note(_ stall: MainThreadStalls.Stall) {
        let ended = Date()
        let agents = MainActor.assumeIsolated { AppController.shared.panesWithAgent }
        let front: Bool = lock.withLockUnchecked {
            self.agents = agents
            hour.add(stall, inFront: inFront)
            return inFront
        }
        queue.async { [weak self] in
            let around = MainThreadStalls.Surroundings(inFront: front, agents: agents, load: Self.load())
            self?.appendLog(MainThreadStalls.logLine(stall, startedAt: ended.addingTimeInterval(-stall.duration), around))
        }
    }

    private static func load() -> Double {
        var load = [0.0]
        return getloadavg(&load, 1) == 1 ? load[0] : 0
    }

    private func setInFront(_ front: Bool) {
        lock.withLockUnchecked {
            countFrontTime()
            inFront = front
        }
    }

    /// Adds the time since the last call to the hour, while cmds is in front. Under the lock.
    private func countFrontTime() {
        let seconds = Self.seconds(since: hourCountedAt)
        hourCountedAt = Self.now
        if inFront { hour.add(front: seconds) }
    }

    /// Writes the hour and begins the next. On the queue.
    private func closeHour(at now: Date) {
        let (ended, agents): (MainThreadStalls.Hour, Int) = lock.withLockUnchecked {
            countFrontTime()
            defer { hour = MainThreadStalls.Hour(at: now) }
            return (hour, self.agents)
        }
        if let line = ended.logLine(.init(inFront: true, agents: agents, load: Self.load())) { appendLog(line) }
    }

    // MARK: From outside

    private func check() {
        let now = Date()
        enum Step { case beat, nothing, sample(TimeInterval), hang(TimeInterval) }
        let (step, hourIsOver): (Step, Bool) = lock.withLockUnchecked {
            let hourIsOver = hour.isOver(at: now)
            if !hourIsOver { countFrontTime() }
            guard let since = pendingSince else {
                pendingSince = Self.now
                return (.beat, hourIsOver)
            }
            let blocked = passSince.map { Self.seconds(since: max(since, $0)) } ?? 0
            guard waitingForPerson == 0 else { return (.nothing, hourIsOver) }
            if HangWatchdogPolicy.shouldRecord(blockedFor: blocked, recordedThisHang: recordedThisHang, lastRecordAt: lastRecordAt, now: now) {
                recordedThisHang = true
                lastRecordAt = now
                return (.hang(blocked), hourIsOver)
            }
            if HangWatchdogPolicy.shouldSampleStall(blockedFor: blocked, sampledThisHang: sampleOfThisHang != nil || recordedThisHang,
                                                    lastSampleAt: lastSampleAt, now: now) {
                return (.sample(blocked), hourIsOver)
            }
            return (.nothing, hourIsOver)
        }
        if hourIsOver { closeHour(at: now) }
        switch step {
        // A new beat: when it runs, the main thread is free.
        case .beat: DispatchQueue.main.async { [weak self] in self?.beat() }
        case .nothing: break
        case .sample(let blocked): recordSample(blockedFor: blocked, at: now, isHang: false)
        case .hang(let blocked): recordHang(blockedFor: blocked, at: now)
        }
    }

    private func beat() {
        // For the hour's line: once a minute is enough.
        let agents = beats % 60 == 0 ? MainActor.assumeIsolated { AppController.shared.panesWithAgent } : nil
        beats += 1
        lock.withLockUnchecked {
            if let agents { self.agents = agents }
            pendingSince = nil
            recordedThisHang = false
            sampleOfThisHang = nil
        }
    }

    /// 30 s: the sample taken at 5 s gets a hang's name, so short stalls never push it out; without one, it is taken now.
    private func recordHang(blockedFor: TimeInterval, at now: Date) {
        guard let sample = lock.withLockUnchecked({ sampleOfThisHang }) else { return recordSample(blockedFor: blockedFor, at: now, isHang: true) }
        hangLog.error("the main thread has not answered for \(Int(blockedFor)) s")
        let file = sample.deletingLastPathComponent().appendingPathComponent(HangWatchdogPolicy.fileName(at: now))
        guard (try? FileManager.default.moveItem(at: sample, to: file)) != nil else { return }
        lock.withLockUnchecked { lastReport = file.path }
        appendLog(HangWatchdogPolicy.logLine(startedAt: now.addingTimeInterval(-blockedFor), file: file.lastPathComponent))
        deleteOldSamples(in: file.deletingLastPathComponent())
    }

    private func recordSample(blockedFor: TimeInterval, at now: Date, isHang: Bool) {
        guard let directory = lock.withLockUnchecked({ directory }) else { return }
        let file = directory.appendingPathComponent(isHang ? HangWatchdogPolicy.fileName(at: now) : HangWatchdogPolicy.stallFileName(at: now))
        hangLog.error("the main thread has not answered for \(Int(blockedFor)) s; sampling to \(file.path, privacy: .public)")
        lock.withLockUnchecked { lastSampleAt = now }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            hangLog.error("cannot create \(directory.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return
        }
        appendLog(HangWatchdogPolicy.logLine(startedAt: now.addingTimeInterval(-blockedFor), file: file.lastPathComponent))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        process.arguments = [String(ProcessInfo.processInfo.processIdentifier), String(HangWatchdogPolicy.sampleSeconds),
                             "-file", file.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()  // on the watchdog's queue, never the main thread
        } catch {
            hangLog.error("sample did not start: \(String(describing: error), privacy: .public)")
            return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        lock.withLockUnchecked {
            lastReport = file.path
            // Over meanwhile: a later hang takes its own.
            if let pendingSince, let passSince, Self.seconds(since: max(pendingSince, passSince)) >= MainThreadStalls.sampleAfter { sampleOfThisHang = file }
        }
        deleteOldSamples(in: directory)
    }

    private func deleteOldSamples(in directory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for old in HangWatchdogPolicy.filesToDelete(names) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(old))
        }
    }

    /// On the queue.
    private func appendLog(_ line: String) {
        guard let directory = lock.withLockUnchecked({ directory }) else { return }
        let url = directory.appendingPathComponent(HangWatchdogPolicy.logName)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        guard let handle = try? FileHandle(forWritingTo: url) else {
            FileManager.default.createFile(atPath: url.path, contents: Data(line.utf8), attributes: [.posixPermissions: 0o600])
            return
        }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.write(contentsOf: Data(line.utf8))
        try? handle.close()
        if size > UInt64(MainThreadStalls.maxLogBytes), let log = try? Data(contentsOf: url), let kept = MainThreadStalls.trimmed(log) {
            try? kept.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
