import AppKit
import ServiceManagement
import CmdsCore

/// Settings › Agents › Wake the Mac for scheduled runs (#498): the privileged helper (`cmds-wake-helper`, an
/// `SMAppService` daemon) that schedules a wake `WakePolicy.lead` before each scheduled run, so a Mac asleep runs it on
/// time. Off unless the user turns it on; macOS then asks them to allow it once in System Settings › General › Login
/// Items & Extensions (cmds never opens an administrator prompt itself). An isolated instance (`CMDS_SUPPORT_DIR`) never
/// registers or talks to the helper: the choice stays in memory, so tests change nothing on the Mac.
@MainActor
final class WakeHelper {
    static let shared = WakeHelper()
    /// Posted when `problem` changes (Settings shows it). Not AppSettings.didChange: that makes the runner send again.
    static let didChange = Notification.Name("WakeHelperDidChange")

    enum Status: Equatable {
        case off
        /// Registered, but not allowed in System Settings yet.
        case needsApproval
        case on
        /// This copy cannot install it (not in the Applications folder).
        case unavailable(String)
    }

    private var isolatedOn = false
    /// What the helper was last told (nil: not told since launch, or it failed).
    private var sent: [Date]?
    /// The last failure to reach or update the helper (English), shown in Settings.
    private(set) var problem: String?
    private var connection: NSXPCConnection?
    /// The last firing times asked about, sent again when cmds becomes active (after the user allowed the helper in
    /// System Settings, or after a failure).
    private var lastFireTimes: [Date] = []
    private var activeObserver: NSObjectProtocol?

    private init() {
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let helper = WakeHelper.shared
                helper.cachedEnabled = nil
                helper.update(fireTimes: helper.lastFireTimes)
                NotificationCenter.default.post(name: Self.didChange, object: nil)
            }
        }
    }

    private var isIsolated: Bool { CmdsEnv.supportDirectoryOverride() != nil }
    private var appID: String { Bundle.main.bundleIdentifier ?? "tokyo.n-n.cmds" }
    private var service: SMAppService { .daemon(plistName: WakeHelperNames.plistName(appID: appID)) }

    /// macOS's answer for the daemon, cached: asking is a synchronous call to the system, and the runner updates on
    /// every settings change. Refreshed when cmds becomes active (after System Settings) and when it is turned on or off.
    private var cachedEnabled: Bool?

    private var isEnabled: Bool {
        if let cachedEnabled { return cachedEnabled }
        let enabled = service.status == .enabled
        cachedEnabled = enabled
        return enabled
    }

    var status: Status {
        if isIsolated { return isolatedOn ? .on : .off }
        let status = service.status
        cachedEnabled = status == .enabled
        switch status {
        case .enabled: return .on
        case .requiresApproval: return .needsApproval
        case .notRegistered: return LoginItem.unavailableReason.map(Status.unavailable) ?? .off
        case .notFound: return LoginItem.unavailableReason.map(Status.unavailable) ?? .off
        @unknown default: return .off
        }
    }

    /// Turns it on (registers the daemon; macOS asks for approval in System Settings) or off (clears its wakes first,
    /// then unregisters). Throws an English message.
    func set(_ on: Bool) throws {
        defer { cachedEnabled = nil }
        if isIsolated {
            isolatedOn = on
            return
        }
        if on {
            if let reason = LoginItem.unavailableReason { throw RPCError.invalidParams(reason) }
            guard service.status != .enabled else { return }
            do {
                try service.register()
            } catch {
                if service.status == .requiresApproval { return }
                throw RPCError.invalidParams("could not add cmds' wake helper: \(error.localizedDescription)")
            }
        } else {
            guard service.status == .enabled || service.status == .requiresApproval else { return }
            // Its wakes go first: once it is removed nothing could clear them (up to 8 days ahead).
            if service.status == .enabled, !clearNow(timeout: 5) {
                throw RPCError.invalidParams("cmds could not clear the wakes its helper holds, so it is left on: \(problem ?? "no answer"). Try again in a moment.")
            }
            connection?.invalidate()
            connection = nil
            sent = nil
            do {
                try service.unregister()
            } catch {
                throw RPCError.invalidParams("could not remove cmds' wake helper: \(error.localizedDescription)")
            }
        }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// The wakes for these firing times, sent when they differ from what the helper holds. Nothing while it is off.
    func update(fireTimes: [Date], now: Date = Date()) {
        lastFireTimes = fireTimes
        guard !isIsolated, isEnabled else {
            sent = nil
            return
        }
        let wakes = WakePolicy.wakeTimes(fireTimes: fireTimes, now: now)
        guard wakes != sent else { return }
        sent = wakes
        send(wakes) { [weak self] error in
            guard let self else { return }
            if error != nil { self.sent = nil }  // tried again at the next change of the schedules
            guard self.problem != error else { return }
            self.problem = error
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    /// Clears every wake the helper holds for this user, waiting up to `timeout` for its answer (at quit: the wakes
    /// are for runs only a running cmds starts). True when it confirmed, or when there is nothing to clear.
    @discardableResult
    func clearNow(timeout: TimeInterval = 1) -> Bool {
        guard !isIsolated, isEnabled, sent != [] else { return true }
        final class Outcome: @unchecked Sendable {
            let done = DispatchSemaphore(value: 0)
            var error: String? = "no answer"
        }
        let outcome = Outcome()
        guard let proxy = proxy(onError: { error in
            outcome.error = error
            outcome.done.signal()
        }) else { return false }
        proxy.replaceWakes([]) { error in
            outcome.error = error
            outcome.done.signal()
        }
        let answered = outcome.done.wait(timeout: .now() + timeout) == .success
        guard answered, outcome.error == nil else {
            problem = answered ? outcome.error : "no answer"
            return false
        }
        sent = []
        return true
    }

    private func send(_ wakes: [Date], completion: @escaping @MainActor (String?) -> Void) {
        let seconds = wakes.map { NSNumber(value: $0.timeIntervalSince1970) }
        let finish: @Sendable (String?) -> Void = { error in
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(error) } }
        }
        guard let proxy = proxy(onError: { finish("cmds could not reach its wake helper: \($0)") }) else {
            finish("cmds could not check its wake helper's signature")
            return
        }
        proxy.replaceWakes(seconds) { finish($0) }
    }

    /// A proxy on a connection that only talks to the helper signed by our team as `<app id>.wakehelper`.
    private func proxy(onError: @escaping @Sendable (String) -> Void) -> WakeHelperProtocol? {
        let label = WakeHelperNames.label(appID: appID)
        if connection == nil {
            guard let team = WakeHelperSigning.ownTeamID(),
                  let requirement = WakeHelperSigning.requirement(identifier: label, team: team) else { return nil }
            let connection = NSXPCConnection(machServiceName: label, options: .privileged)
            connection.remoteObjectInterface = WakeHelperNames.interface()
            connection.setCodeSigningRequirement(requirement)
            connection.invalidationHandler = { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.connection = nil } }
            }
            connection.resume()
            self.connection = connection
        }
        return connection?.remoteObjectProxyWithErrorHandler { onError($0.localizedDescription) } as? WakeHelperProtocol
    }
}
