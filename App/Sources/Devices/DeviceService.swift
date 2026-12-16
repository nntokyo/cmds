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
    private var children: [String: Process] = [:]
    /// Screens shown in preview panes, by file (`show`).
    var live: [String: Task<Void, Never>] = [:]
    private let startedURL = CmdsEnv.supportDirectoryURL().appendingPathComponent("devices-started.json")

    private init() {
        if let data = try? Data(contentsOf: startedURL), let saved = try? JSONDecoder().decode(Started.self, from: data) {
            started = saved
        }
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

    /// Runs a tool off the main thread; output capped at `limit` bytes.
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
                let lock = NSLock()
                var stdout = Data(), stderr = Data()
                out.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    lock.lock(); if stdout.count < limit { stdout.append(chunk.prefix(limit - stdout.count)) }; lock.unlock()
                }
                err.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    lock.lock(); if stderr.count < 16_384 { stderr.append(chunk.prefix(16_384 - stderr.count)) }; lock.unlock()
                }
                let done = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in done.signal() }
                do { try process.run() } catch {
                    continuation.resume(returning: Output(status: -1, stdout: Data(), stderr: "\(error)", timedOut: false))
                    return
                }
                let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
                if timedOut {
                    process.terminate()
                    _ = done.wait(timeout: .now() + 5)
                }
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
                lock.lock()
                stdout.append(out.fileHandleForReading.readDataToEndOfFile().prefix(max(0, limit - stdout.count)))
                let errorText = String(decoding: stderr, as: UTF8.self)
                lock.unlock()
                continuation.resume(returning: Output(status: timedOut ? -1 : process.terminationStatus, stdout: stdout,
                                                      stderr: errorText, timedOut: timedOut))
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
        async let ios = listIOS()
        async let android = listAndroid()
        let all = await ios + android
        return all.map { device in
            var device = device
            device.startedByCmds = device.platform == .ios ? started.ios.contains(device.id)
                : started.android.contains { "avd:" + $0.avd == device.id }
            return device
        }
    }

    private func listIOS() async -> [DeviceInfo] {
        let output = await Self.run(Self.xcrun, ["simctl", "list", "devices", "available", "--json"], timeout: 20)
        return output.status == 0 ? DeviceList.parseSimctl(json: output.stdout) : []
    }

    private func listAndroid() async -> [DeviceInfo] {
        guard let emulator = Self.emulator else { return [] }
        let avds = DeviceList.parseAVDs(String(decoding: await Self.run(emulator, ["-list-avds"], timeout: 15).stdout, as: UTF8.self))
        guard !avds.isEmpty else { return [] }
        var running: [String: String] = [:]
        if let adb = Self.adb {
            let serials = DeviceList.parseADB(String(decoding: await Self.run(adb, ["devices", "-l"], timeout: 10).stdout, as: UTF8.self))
            for serial in serials {
                let name = await Self.run(adb, ["-s", serial, "emu", "avd", "name"], timeout: 5)
                if let avd = DeviceList.parseAVDName(String(decoding: name.stdout, as: UTF8.self)) { running[serial] = avd }
            }
        }
        return DeviceList.androidDevices(avds: avds, running: running)
    }

    func resolve(_ query: String) async throws -> DeviceInfo {
        switch DeviceList.resolve(query, in: await list()) {
        case .one(let device): return device
        case .none: throw Failure.notFound(query)
        case .several(let devices): throw Failure.ambiguous(query, devices)
        }
    }

    // MARK: Boot and shutdown

    func boot(_ query: String, force: Bool) async throws -> DeviceInfo {
        var device = try await resolve(query)
        guard device.state != .booted else { return device }
        if !force {
            let mine = started.ios.count + started.android.count
            if mine >= DeviceInput.maxStartedByCmds { throw Failure.tooMany(mine) }
            let needed = DeviceInput.memoryNeeded(device.platform)
            if let available = await Self.availableMemory(), available < needed {
                throw Failure.memoryLow(needed: needed, available: available)
            }
        }
        switch device.platform {
        case .ios:
            let booted = await Self.run(Self.xcrun, ["simctl", "boot", device.id], timeout: 120)
            // Booted already (another tool did it meanwhile) is fine.
            if booted.status != 0, !booted.stderr.contains("current state: Booted") { _ = try check(booted, "simctl boot") }
            else if booted.status == 0 { remember(ios: device.id) }
            _ = try check(await Self.run(Self.xcrun, ["simctl", "bootstatus", device.id, "-b"], timeout: 180), "simctl bootstatus")
            device.state = .booted
        case .android:
            device = try await bootAndroid(device)
        }
        deviceLog.notice("booted \(device.id, privacy: .public)")
        return device
    }

    private func bootAndroid(_ device: DeviceInfo) async throws -> DeviceInfo {
        guard let emulator = Self.emulator, let adb = Self.adb else { throw Failure.toolMissing("The Android SDK (emulator, adb)") }
        let avd = String(device.id.dropFirst("avd:".count))
        let taken = Set(DeviceList.parseADB(String(decoding: await Self.run(adb, ["devices"], timeout: 10).stdout, as: UTF8.self)))
        guard let port = stride(from: 5554, through: 5682, by: 2).first(where: { !taken.contains("emulator-\($0)") }) else {
            throw Failure.tool("no free emulator port")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: emulator)
        process.arguments = ["-avd", avd, "-no-window", "-no-boot-anim", "-grpc-use-token", "-port", String(port)]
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

    func shutdown(_ query: String) async throws -> DeviceInfo {
        var device = try await resolve(query)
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
        for udid in started.ios {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: Self.xcrun)
            process.arguments = ["simctl", "shutdown", udid]
            try? process.run()
        }
        if let adb = Self.adb {
            for child in started.android {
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
        for udid in started.ios {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: Self.xcrun)
            process.arguments = ["simctl", "shutdown", udid]
            try? process.run()
        }
        started = Started()
        save()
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
