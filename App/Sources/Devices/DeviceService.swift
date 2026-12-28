import Darwin
import Foundation
import CmdsCore
import os

let deviceLog = Logger(subsystem: "tokyo.n-n.cmds", category: "devices")

/// The iOS Simulator and the Android Emulator for people and agents (#861): `xcrun simctl`, the SDK's `emulator`
/// and `adb`, each run as a process with its arguments in an array (never a shell) and a timeout. Simulators and
/// emulators only (`DeviceList` drops physical devices). Devices start without their own windows; the ones cmds
/// started stop when cmds quits, the person's own are left alone.
@MainActor
final class DeviceService {
    static let shared = DeviceService()
    /// Devices being recorded now (`record`), one recording each.
    var recording: Set<String> = []
    /// Which pane used which device last, for the team board (#861).
    private(set) var users = DeviceUsers()
    /// The device each query resolved to last, so a use is credited to the device the call acted on (#861).
    private var resolved: [String: DeviceInfo] = [:]
    /// When the last listing finished, and whether one runs now (`refreshUsersIfStale`).
    private var listedAt = Date.distantPast
    private var listing = false

    enum Failure: Error, CustomStringConvertible {
        case toolMissing(String)
        case notFound(String)
        case ambiguous(String, [DeviceInfo])
        case memoryLow(needed: UInt64, available: UInt64)
        case tooMany(Int)
        case notBooted(String)
        case input(DeviceInput.Problem)
        case tool(String)

        var description: String {
            switch self {
            case .toolMissing(let what): "\(what) is not installed"
            case .notFound(let query): "no simulator or emulator matches “\(query)” (cmds device list shows them)"
            case .ambiguous(let query, let devices):
                "“\(query)” matches several devices: " + devices.map { "\($0.name) (\($0.id))" }.joined(separator: ", ")
            case .memoryLow(let needed, let available):
                "only \(available >> 30) GB of memory is free and the device needs about \(needed >> 30) GB; quit something or start it anyway with --force"
            case .tooMany(let count): "\(count) devices cmds started are running; stop one first, or use --force"
            case .notBooted(let name): "\(name) is not running (cmds device boot starts it)"
            case .input(let problem): problem.description
            case .tool(let message): message
            }
        }
    }

    /// Devices cmds started, kept on disk so a crash leaves none running for long: iOS by UDID; Android with the
    /// emulator's pid and start time, so only that process is ended.
    struct Started: Codable, Equatable {
        var ios: [String] = []
        var android: [AndroidChild] = []
        struct AndroidChild: Codable, Equatable {
            var avd: String
            var serial: String
            var pid: Int32
            var startSeconds: UInt64
        }
    }

    private var started = Started()
    /// Energy saver (#1097): when each device was last used by a device command (by device id).
    private var lastUse: [String: Date] = [:]
    /// Energy saver: when this run first saw each device cmds started (the idle time counts from it at the latest).
    private var trackedSince: [String: Date] = [:]
    private var failedShutdowns = FailedShutdowns()
    private var idleTimer: Timer?
    /// When the idle timer last fired: a longer gap means the Mac slept.
    private var lastIdleTick: Date?
    private var children: [String: Process] = [:]
    /// Boots under way (they count towards the limit before they are recorded).
    private var booting = 0
    /// Screens shown in preview panes, by pane (`show`).
    var live: [String: Task<Void, Never>] = [:]
    /// The device each running live view shows, by pane (Flutter hot reload finds its `flutter run` by it, #861).
    var liveDevices: [String: DeviceInfo] = [:]
    /// The last tap or swipe sent from each live view: the next waits for it, so they reach the device in order.
    var pointerTail: [String: Task<Void, Never>] = [:]
    /// The last `flutterPane` look for the menu's and title bar's validation (refreshed at most once a second).
    var flutterLook: (paneID: String, at: Date, found: Bool)?
    /// Preview panes whose live view is being resumed now (`resume`).
    var resuming: Set<String> = []
    private let startedURL = CmdsEnv.supportDirectoryURL().appendingPathComponent("devices-started.json")

    private init() {
        if let data = try? Data(contentsOf: startedURL), let saved = try? JSONDecoder().decode(Started.self, from: data) {
            started = saved
        }
        // Devices a previous run started and left running are watched as well (they get their full idle time).
        startIdleTimer()
    }

    // MARK: Tools

    nonisolated static let xcrun = "/usr/bin/xcrun"

    /// The Android SDK: ANDROID_HOME, ANDROID_SDK_ROOT, then the default place, each with the tool present.
    nonisolated static func androidTool(_ relative: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        let roots: [String?] = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"],
                                FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk").path]
        return roots.compactMap { $0 }.map { ($0 as NSString).appendingPathComponent(relative) as String }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    nonisolated static var adb: String? { androidTool("platform-tools/adb") }
    nonisolated static var emulator: String? { androidTool("emulator/emulator") }

    struct Output: Sendable {
        var status: Int32
        var stdout: Data
        var stderr: String
        var timedOut: Bool
    }

    /// One pipe read to its end on its own thread, in order, capped at `limit` bytes (the rest is read and dropped so
    /// the tool never blocks on a full pipe).
    final class Drain: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        let done = DispatchSemaphore(value: 0)

        init(_ handle: FileHandle, limit: Int) {
            Thread.detachNewThread { [self] in
                while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    lock.lock()
                    if data.count < limit { data.append(chunk.prefix(limit - data.count)) }
                    lock.unlock()
                }
                done.signal()
            }
        }

        /// What was read; `complete` false when a process still holds the pipe open (a forked server).
        func result(wait: TimeInterval) -> (Data, complete: Bool) {
            let complete = done.wait(timeout: .now() + wait) == .success
            lock.lock()
            defer { lock.unlock() }
            return (data, complete)
        }
    }

    /// Runs a tool off the main thread; output capped at `limit` bytes. On timeout: SIGTERM, then SIGKILL after 3 s.
    /// A process that left a child holding its output (adb's server) does not keep the call waiting: output is
    /// taken as read 5 s after the tool ended.
    nonisolated static func run(_ path: String, _ arguments: [String], timeout: TimeInterval,
                                limit: Int = 2 << 20) async -> Output {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                let out = Pipe(), err = Pipe()
                process.standardOutput = out
                process.standardError = err
                let exited = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in exited.signal() }
                do { try process.run() } catch {
                    continuation.resume(returning: Output(status: -1, stdout: Data(), stderr: "\(error)", timedOut: false))
                    return
                }
                // Our copies of the write ends: closed, so EOF comes when the tool (and its children) close theirs.
                try? out.fileHandleForWriting.close()
                try? err.fileHandleForWriting.close()
                let stdout = Drain(out.fileHandleForReading, limit: limit)
                let stderr = Drain(err.fileHandleForReading, limit: 16_384)
                var timedOut = false
                if exited.wait(timeout: .now() + timeout) == .timedOut {
                    timedOut = true
                    process.terminate()
                    if exited.wait(timeout: .now() + 3) == .timedOut {
                        kill(process.processIdentifier, SIGKILL)
                        _ = exited.wait(timeout: .now() + 3)
                    }
                }
                let (outData, complete) = stdout.result(wait: 5)
                let (errData, _) = stderr.result(wait: 1)
                // A tool that ended with its output cut off (a child still holds the pipe) gave an incomplete answer.
                let status: Int32 = timedOut ? -1 : (process.isRunning ? -1 : process.terminationStatus)
                continuation.resume(returning: Output(status: complete ? status : (status == 0 ? -2 : status), stdout: outData,
                                                      stderr: String(decoding: errData, as: UTF8.self), timedOut: timedOut))
            }
        }
    }

    private func check(_ output: Output, _ what: String) throws -> Output {
        if output.timedOut { throw Failure.tool("\(what) did not finish in time") }
        guard output.status == 0 else {
            let line = output.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? "exit \(output.status)"
            throw Failure.tool("\(what) failed: \(line)")
        }
        return output
    }

    // MARK: List

    func list() async -> [DeviceInfo] {
        let startedAt = Date()
        listing = true
        defer { listing = false }
        async let ios = listIOS()
        async let android = listAndroid()
        let ((iosDevices, iosAnswered), (androidDevices, androidAnswered)) = await (ios, android)
        // A simulator cmds booted that is no longer running (the person shut it down) is not cmds' any more: if they
        // boot it again themselves, cmds must not shut it down at quit (review of #861).
        if !iosDevices.isEmpty {
            let running = Set(iosDevices.filter { $0.state == .booted || $0.state == .booting }.map(\.id))
            let kept = started.ios.filter(running.contains)
            if kept != started.ios {
                started.ios = kept
                save()
            }
        }
        let devices = (iosDevices + androidDevices).map { device in
            var device = device
            device.startedByCmds = device.platform == .ios ? started.ios.contains(device.id)
                : started.android.contains { "avd:" + $0.avd == device.id }
            return device
        }
        // A platform whose tools did not answer says nothing about its devices (#861 review).
        users.apply(listing: devices, answered: Set([iosAnswered ? .ios : nil, androidAnswered ? .android : nil].compactMap { $0 }),
                    startedAt: startedAt)
        listedAt = Date()
        return devices
    }

    /// A `device.*` call from `pane` succeeded (#861): the device its query resolved to is that pane's on the team
    /// board, or no one's after `shutdown`. A pane closed during the call gets nothing.
    func noteUse(_ query: String, pane: String, shutdown: Bool) {
        guard let device = resolved[query] else { return }
        if shutdown { users.forget(device: device.id); return }
        guard AppController.shared.pane(id: pane) != nil else { return }
        users.note(device, pane: pane, at: Date())
    }

    /// The team board is read: list again in the background when a device is in use and the last listing is older
    /// than 30 s, so a device the person stopped leaves the board without another device command.
    func refreshUsersIfStale(now: Date = Date()) {
        guard !users.uses.isEmpty, !listing, now.timeIntervalSince(listedAt) > 30 else { return }
        listing = true
        Task { _ = await self.list() }
    }

    func paneClosed(_ pane: String) {
        users.forget(pane: pane)
    }

    /// `answered`: simctl listed (a failure lists nothing, which says nothing about running devices).
    private func listIOS() async -> (devices: [DeviceInfo], answered: Bool) {
        let output = await Self.run(Self.xcrun, ["simctl", "list", "devices", "available", "--json"], timeout: 20)
        return output.status == 0 ? (DeviceList.parseSimctl(json: output.stdout), true) : ([], false)
    }

    /// `answered`: adb listed its devices and named every one, so an AVD shown shut down is (#861 review).
    private func listAndroid() async -> (devices: [DeviceInfo], answered: Bool) {
        guard let emulator = Self.emulator else { return ([], false) }
        let avds = DeviceList.parseAVDs(String(decoding: await Self.run(emulator, ["-list-avds"], timeout: 15).stdout, as: UTF8.self))
        guard !avds.isEmpty else { return ([], false) }
        var running: [String: String] = [:]
        var answered = false
        if let adb = Self.adb {
            let list = await Self.run(adb, ["devices", "-l"], timeout: 10)
            answered = list.status == 0
            let serials = DeviceList.parseADB(String(decoding: list.stdout, as: UTF8.self))
            for serial in serials {
                let name = await Self.run(adb, ["-s", serial, "emu", "avd", "name"], timeout: 5)
                if let avd = DeviceList.parseAVDName(String(decoding: name.stdout, as: UTF8.self)) { running[serial] = avd } else { answered = false }
            }
        }
        // Off the main actor: an AVD folder may be on a slow volume.
        let levels = await Task.detached { Self.avdAPILevels(avds) }.value
        return (DeviceList.androidDevices(avds: avds, running: running, apiLevels: levels), answered)
    }

    /// Each AVD's API level from its `<name>.ini` in the first AVD folder that has one (#914). At most 64 KB is read
    /// (a link to a large file included).
    nonisolated static func avdAPILevels(_ avds: [String]) -> [String: String] {
        let homes = DeviceList.avdHomes(environment: ProcessInfo.processInfo.environment,
                                        home: FileManager.default.homeDirectoryForCurrentUser.path)
        var levels: [String: String] = [:]
        for avd in avds where DeviceList.isPlainAVDName(avd) {
            for home in homes {
                let url = URL(fileURLWithPath: home).appendingPathComponent(avd + ".ini")
                guard FileManager.default.fileExists(atPath: url.path),
                      let handle = try? FileHandle(forReadingFrom: url) else { continue }
                let data = (try? handle.read(upToCount: 64 * 1024)) ?? nil
                try? handle.close()
                guard let data else { break }
                if let level = DeviceList.avdTarget(ini: String(decoding: data, as: UTF8.self)) { levels[avd] = level }
                break
            }
        }
        return levels
    }

    /// `used`: false for what cmds does by itself, which starts no idle time again.
    func resolve(_ query: String, used: Bool = true) async throws -> DeviceInfo {
        switch DeviceList.resolve(query, in: await list()) {
        case .one(let device):
            if used { noteUse(device.id) }
            if resolved.count >= 64 { resolved.removeAll() }
            resolved[query] = device
            return device
        case .none: throw Failure.notFound(query)
        case .several(let devices): throw Failure.ambiguous(query, devices)
        }
    }

    // MARK: Boot and shutdown

    func boot(_ query: String, force: Bool) async throws -> DeviceInfo {
        var device = try await resolve(query)
        guard device.state != .booted else { return device }
        if !force {
            // Boots under way count: two agents asking at once must not get three devices.
            let mine = started.ios.count + started.android.count + booting
            if mine >= DeviceInput.maxStartedByCmds { throw Failure.tooMany(mine) }
            let needed = DeviceInput.memoryNeeded(device.platform, energySaver: AppSettings.shared.deviceEnergySaver)
            if let available = await Self.availableMemory(), available < needed {
                throw Failure.memoryLow(needed: needed, available: available)
            }
        }
        booting += 1
        defer { booting -= 1 }
        switch device.platform {
        case .ios:
            let booted = device.state == .booting ? Output(status: 0, stdout: Data(), stderr: "current state: Booted", timedOut: false)
                : await Self.run(Self.xcrun, ["simctl", "boot", device.id], timeout: 120)
            // Booted already (another tool did it meanwhile) is fine.
            if booted.status != 0, !booted.stderr.contains("current state: Booted") { _ = try check(booted, "simctl boot") }
            else if booted.status == 0 { remember(ios: device.id) }
            _ = try check(await Self.run(Self.xcrun, ["simctl", "bootstatus", device.id, "-b"], timeout: 180), "simctl bootstatus")
            device.state = .booted
        case .android:
            device = try await bootAndroid(device)
        }
        deviceLog.notice("booted \(device.id, privacy: .public)")
        noteUse(device.id)
        return device
    }

    private func bootAndroid(_ device: DeviceInfo) async throws -> DeviceInfo {
        guard let emulator = Self.emulator, let adb = Self.adb else { throw Failure.toolMissing("The Android SDK (emulator, adb)") }
        let avd = String(device.id.dropFirst("avd:".count))
        // Every emulator port in use, also ones still starting (offline) or unauthorized.
        let taken = Set(DeviceList.emulatorSerials(String(decoding: await Self.run(adb, ["devices"], timeout: 10).stdout, as: UTF8.self)))
        guard let port = stride(from: 5554, through: 5682, by: 2).first(where: { !taken.contains("emulator-\($0)") }) else {
            throw Failure.tool("no free emulator port")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: emulator)
        // `-no-snapshot-save`: the AVD's saved state (Quick Boot) is the person's; cmds never writes it on shutdown.
        process.arguments = ["-avd", avd, "-no-window", "-no-boot-anim", "-no-snapshot-save", "-grpc-use-token", "-port", String(port)]
            + (AppSettings.shared.deviceEnergySaver
                ? DeviceInput.energySaverEmulatorArguments(avdMemoryMB: Self.avdMemoryMB(avd)) : [])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let serial = "emulator-\(port)"
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.forget(serial: serial) } }
        }
        do { try process.run() } catch { throw Failure.tool("emulator did not start: \(error.localizedDescription)") }
        children[serial] = process
        let start = Self.startSeconds(process.processIdentifier) ?? 0
        started.android.append(.init(avd: avd, serial: serial, pid: process.processIdentifier, startSeconds: start))
        save()
        let deadline = Date().addingTimeInterval(240)
        while Date() < deadline {
            guard process.isRunning else { throw Failure.tool("the emulator exited while starting") }
            let prop = await Self.run(adb, ["-s", serial, "shell", "getprop", "sys.boot_completed"], timeout: 10)
            if String(decoding: prop.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                var device = device
                device.state = .booted
                device.serial = serial
                device.startedByCmds = true
                return device
            }
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        throw Failure.tool("the emulator did not finish starting in 4 minutes (it keeps starting; cmds device shutdown stops it)")
    }

    func shutdown(_ query: String, used: Bool = true) async throws -> DeviceInfo {
        var device = try await resolve(query, used: used)
        // An emulator cmds started that is still starting or hung lists with no serial: stopped by its process.
        if device.platform == .android, device.serial == nil,
           let mine = started.android.first(where: { "avd:" + $0.avd == device.id }) {
            if let child = children[mine.serial], child.isRunning { child.terminate() }
            else if Self.startSeconds(mine.pid) == mine.startSeconds { kill(mine.pid, SIGTERM) }
            forget(serial: mine.serial)
            return device
        }
        guard device.state == .booted || device.state == .booting else { throw Failure.notBooted(device.name) }
        switch device.platform {
        case .ios:
            _ = try check(await Self.run(Self.xcrun, ["simctl", "shutdown", device.id], timeout: 60), "simctl shutdown")
            started.ios.removeAll { $0 == device.id }
            save()
        case .android:
            guard let adb = Self.adb, let serial = device.serial else { throw Failure.notBooted(device.name) }
            _ = await Self.run(adb, ["-s", serial, "emu", "kill"], timeout: 15)
            if let child = children[serial] {
                let deadline = Date().addingTimeInterval(10)
                while child.isRunning, Date() < deadline { try? await Task.sleep(nanoseconds: 500_000_000) }
                if child.isRunning { child.terminate() }
            }
            forget(serial: serial)
        }
        device.state = .shutdown
        device.serial = nil
        return device
    }

    /// At quit: the devices cmds started, and only those.
    func shutdownForQuit() {
        // Only simulators still running (a quick look, at most 3 s): one the person shut down is not touched. Without any
        // that cmds started, Xcode is not asked: every quit waited for its answer, 0.5 s and up to 3.6 s on a busy Mac.
        let running = started.ios.isEmpty ? nil : Self.bootedSimulators()
        for udid in started.ios where running?.contains(udid) ?? false {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: Self.xcrun)
            process.arguments = ["simctl", "shutdown", udid]
            try? process.run()
        }
        if let adb = Self.adb {
            // Only emulators whose process is still the one cmds started (a serial may belong to another by now).
            for child in started.android where Self.startSeconds(child.pid) == child.startSeconds {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: adb)
                process.arguments = ["-s", child.serial, "emu", "kill"]
                try? process.run()
            }
        }
        for child in children.values where child.isRunning { child.terminate() }
        live.values.forEach { $0.cancel() }
        started = Started()
        save()
    }

    /// At launch: what a crash left running. Simulators cmds booted are shut down; an emulator only when its pid
    /// still names the same process (start time).
    func cleanUpAfterCrash() {
        guard started != Started() else { return }
        deviceLog.notice("stopping devices left from the last run")
        for child in started.android where Self.startSeconds(child.pid) == child.startSeconds { kill(child.pid, SIGTERM) }
        // Simulators are not shut down after a crash: cmds cannot tell whether the person has used one since. They
        // are only forgotten (the person stops them in Simulator or with `cmds device shutdown`).
        started = Started()
        save()
    }

    /// UDIDs of booted simulators, read synchronously (quit); nil when simctl does not answer in 3 s.
    nonisolated static func bootedSimulators() -> Set<String>? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: xcrun)
        process.arguments = ["simctl", "list", "devices", "booted", "--json"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let reader = Drain(out.fileHandleForReading, limit: 2 << 20)
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { usleep(50_000) }
        guard !process.isRunning else { process.terminate(); return nil }
        let (data, _) = reader.result(wait: 1)
        return Set(DeviceList.parseSimctl(json: data).filter { $0.state == .booted }.map(\.id))
    }

    // MARK: Energy saver (#1097)

    /// A device command used `id`: its idle time starts again.
    private func noteUse(_ id: String) {
        failedShutdowns.used(id)
        lastUse[id] = Date()
        startIdleTimer()
    }

    /// The ids of the devices cmds started (iOS by UDID, Android as `avd:<name>`).
    private var startedIDs: [String] {
        started.ios + started.android.map { "avd:" + $0.avd }
    }

    private func startIdleTimer() {
        guard idleTimer == nil, !startedIDs.isEmpty else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.idleTick() }
        }
        timer.tolerance = 10
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    /// Every minute while cmds has a device running: with the energy saver on, shuts down those idle too long.
    private func idleTick(now: Date = Date()) {
        let ids = startedIDs
        guard !ids.isEmpty else {
            idleTimer?.invalidate()
            idleTimer = nil
            lastIdleTick = nil
            return
        }
        let slept = lastIdleTick.map { now.timeIntervalSince($0) > 3 * 60 } ?? false
        lastIdleTick = now
        for id in ids where trackedSince[id] == nil { trackedSince[id] = now }
        // In use without a device command: shown in a live view or being recorded. Its idle time starts when that
        // ends. With the saver off, or after the Mac slept, every device's idle time starts again.
        var inUse = Set(liveDevices.values.map(\.id)).union(recording)
        if !AppSettings.shared.deviceEnergySaver || slept { inUse.formUnion(ids) }
        for id in ids where inUse.contains(id) { lastUse[id] = now }
        var idle = ids.filter {
            !DeviceInput.idleDevices(started: [$0], shown: inUse, lastUse: lastUse, since: trackedSince[$0] ?? now,
                                     now: now).isEmpty
        }
        // A `flutter run` / `flutter attach` in a terminal drives a device with no device command: none is stopped
        // while one runs (which device it aims at is not always known).
        if !idle.isEmpty, flutterRunning {
            for id in idle { lastUse[id] = now }
            idle = []
        }
        for id in idle {
            // Shut down only once per idle stretch: a failure waits for the next idle period, a few times.
            lastUse[id] = now
            Task { [weak self] in
                guard let self else { return }
                // Still the device cmds started? One stopped outside cmds is forgotten, never stopped later when
                // the person starts it again.
                switch await self.stillRunning(id) {
                case false?:
                    self.forgetStarted(id)
                case nil:
                    return
                case true? where !self.failedShutdowns.triesAgain(id):
                    break
                case true?:
                    deviceLog.notice("energy saver: shutting down idle \(id, privacy: .public)")
                    do { _ = try await self.shutdown(id, used: false) } catch {
                        self.failedShutdowns.failed(id)
                        deviceLog.error("energy saver: shutdown of \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    }
                }
                // A device command since then keeps its own time.
                if self.lastUse[id] == now { self.lastUse[id] = nil }
                self.trackedSince[id] = nil
            }
        }
    }

    /// Whether the device cmds started as `id` still runs: the simulator is booted, the emulator process cmds started
    /// lives. nil when that cannot be told now.
    private func stillRunning(_ id: String) async -> Bool? {
        if id.hasPrefix("avd:") {
            guard let mine = started.android.first(where: { "avd:" + $0.avd == id }) else { return false }
            if let child = children[mine.serial] { return child.isRunning }
            return Self.startSeconds(mine.pid) == mine.startSeconds
        }
        guard let booted = await Task.detached(operation: { Self.bootedSimulators() }).value else { return nil }
        return booted.contains(id)
    }

    /// Stops watching a device cmds started that stopped outside cmds.
    private func forgetStarted(_ id: String) {
        failedShutdowns.used(id)
        lastUse[id] = nil
        trackedSince[id] = nil
        if id.hasPrefix("avd:") {
            if let mine = started.android.first(where: { "avd:" + $0.avd == id }) { forget(serial: mine.serial) }
        } else {
            started.ios.removeAll { $0 == id }
            save()
        }
    }

    /// An AVD's own memory (`hw.ramSize` in its config.ini), for never giving it more with the energy saver.
    nonisolated static func avdMemoryMB(_ avd: String) -> Int? {
        let env = ProcessInfo.processInfo.environment
        let home = env["ANDROID_AVD_HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".android/avd")
        let config = home.appendingPathComponent(avd + ".avd").appendingPathComponent("config.ini")
        return (try? String(contentsOf: config, encoding: .utf8)).flatMap(DeviceInput.avdMemoryMB(configINI:))
    }

    /// Whether a local terminal runs `flutter run` or `flutter attach` in front now.
    private var flutterRunning: Bool {
        AppController.shared.workspaces.contains { workspace in
            workspace.orderedPanes.contains { pane in
                guard pane.ssh == nil, !pane.isClosing, let group = pane.terminal?.foregroundProcessGroupID else { return false }
                // Late (#1291): it may be one, and its device is in use.
                guard let arguments = PaneProcessProbe.argumentsInTime(group, max: 256) else { return true }
                return FlutterRun.parse(arguments) != nil
            }
        }
    }

    private func remember(ios udid: String) {
        guard !started.ios.contains(udid) else { return }
        started.ios.append(udid)
        save()
    }

    private func forget(serial: String) {
        children[serial] = nil
        started.android.removeAll { $0.serial == serial }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(started) else { return }
        try? data.write(to: startedURL, options: .atomic)
        chmod(startedURL.path, 0o600)
    }

    nonisolated static func startSeconds(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec
    }

    /// Free memory as the sidebar counts it (total minus used); nil when it cannot be read.
    nonisolated static func availableMemory() async -> UInt64? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let sampler = SystemSampler()
                _ = sampler.sample()
                usleep(250_000)
                guard let stats = sampler.sample()?.stats, stats.memoryTotalBytes > stats.memoryUsedBytes else {
                    return continuation.resume(returning: nil)
                }
                continuation.resume(returning: stats.memoryTotalBytes - stats.memoryUsedBytes)
            }
        }
    }
}
