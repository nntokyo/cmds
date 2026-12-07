import Foundation
import IOKit.pwr_mgt

// cmds' privileged wake helper (#498). launchd starts it on demand (an SMAppService daemon in
// cmds.app/Contents/Library/LaunchDaemons) as root, which IOPMSchedulePowerEvent requires. It accepts connections only
// from cmds signed by the same team, keeps only wake events, only its own (tagged with its label and the user), and only within
// WakePolicy's limits, then exits when idle.

let label = Bundle.main.bundleIdentifier ?? ""
guard label.hasSuffix(WakeHelperNames.suffix), WakeHelperSigning.isSafeIdentifier(label),
      let team = WakeHelperSigning.ownTeamID(),
      let requirement = WakeHelperSigning.requirement(identifier: String(label.dropLast(WakeHelperNames.suffix.count)), team: team)
else {
    FileHandle.standardError.write(Data("cmds-wake-helper: not signed as cmds' helper; exiting\n".utf8))
    exit(78)  // EX_CONFIG
}

/// The power events this helper owns, one tag per macOS user (`<label>.uid<N>`): the daemon is shared by every
/// account, and one user's cmds must not replace or clear another's wakes. All on one serial queue.
final class WakeEvents {
    private let label: String

    init(label: String) { self.label = label }

    func tag(uid: uid_t) -> String { "\(label).uid\(uid)" }

    private func ours() -> [(tag: String, time: Date)] {
        guard let list = IOPMCopyScheduledPowerEvents()?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return list.compactMap { event in
            guard let tag = event[kIOPMPowerEventAppNameKey] as? String, tag.hasPrefix(label + ".uid"),
                  event[kIOPMPowerEventTypeKey] as? String == kIOPMAutoWake,
                  let time = event[kIOPMPowerEventTimeKey] as? Date else { return nil }
            return (tag, time)
        }
    }

    func held(uid: uid_t) -> [Date] {
        let tag = tag(uid: uid)
        return ours().filter { $0.tag == tag }.map(\.time).sorted()
    }

    /// Cancels this user's wakes that are not wanted, then schedules the missing ones (not when a cancel failed, so
    /// failures never pile wakes up, nor beyond the cap for all users). nil, or what failed.
    func replace(with wanted: [Date], uid: uid_t) -> String? {
        let tag = tag(uid: uid)
        let all = ours()
        let current = all.filter { $0.tag == tag }.map(\.time)
        let others = all.count - current.count
        let keep = Set(wanted.map(\.timeIntervalSince1970))
        var failures: [String] = []
        var remaining = 0
        for time in current {
            guard !keep.contains(time.timeIntervalSince1970.rounded(.down)) else { remaining += 1; continue }
            let result = IOPMCancelScheduledPowerEvent(time as CFDate, tag as CFString, kIOPMAutoWake as CFString)
            if result != kIOReturnSuccess {
                failures.append("cancel \(Int(time.timeIntervalSince1970)): \(result)")
                remaining += 1
            }
        }
        if !failures.isEmpty { return "the system refused: " + failures.joined(separator: ", ") }
        let have = Set(current.map { $0.timeIntervalSince1970.rounded(.down) })
        for time in wanted where !have.contains(time.timeIntervalSince1970) {
            guard others + remaining < WakePolicy.maxWakesAllUsers else {
                failures.append("too many wakes held for all users")
                break
            }
            let result = IOPMSchedulePowerEvent(time as CFDate, tag as CFString, kIOPMAutoWake as CFString)
            if result == kIOReturnSuccess { remaining += 1 } else {
                failures.append("schedule \(Int(time.timeIntervalSince1970)): \(result)")
            }
        }
        return failures.isEmpty ? nil : "the system refused: " + failures.joined(separator: ", ")
    }
}

/// One client connection: requests act on its user's wakes only.
final class Session: NSObject, WakeHelperProtocol {
    private let helper: Helper
    private let uid: uid_t

    init(helper: Helper, uid: uid_t) {
        self.helper = helper
        self.uid = uid
    }

    func replaceWakes(_ seconds: [NSNumber], reply: @escaping (String?) -> Void) {
        helper.replaceWakes(seconds, uid: uid, reply: reply)
    }

    func scheduledWakes(reply: @escaping ([NSNumber]) -> Void) {
        helper.scheduledWakes(uid: uid, reply: reply)
    }
}

final class Helper: NSObject, NSXPCListenerDelegate {
    private static let maxConnections = 8
    private let queue = DispatchQueue(label: "wake-helper")
    private let events: WakeEvents
    private let requirement: String
    private var connections = 0
    private var idleExit: DispatchWorkItem?

    init(label: String, requirement: String) {
        events = WakeEvents(label: label)
        self.requirement = requirement
        super.init()
        queue.async { self.armIdleExit() }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Also on the connection (the listener's requirement already applies): every message is checked.
        connection.setCodeSigningRequirement(requirement)
        let accepted: Bool = queue.sync {
            guard connections < Self.maxConnections else { return false }
            connections += 1
            idleExit?.cancel()
            return true
        }
        guard accepted else { return false }
        connection.exportedInterface = WakeHelperNames.interface()
        connection.exportedObject = Session(helper: self, uid: connection.effectiveUserIdentifier)
        connection.invalidationHandler = { [weak self] in
            guard let self else { return }
            self.queue.async {
                self.connections -= 1
                self.armIdleExit()
            }
        }
        connection.resume()
        return true
    }

    func replaceWakes(_ seconds: [NSNumber], uid: uid_t, reply: @escaping (String?) -> Void) {
        queue.async {
            do {
                let wanted = try WakePolicy.validate(seconds.map(\.doubleValue), now: Date())
                reply(self.events.replace(with: wanted, uid: uid))
            } catch {
                reply("refused: \(error)")
            }
        }
    }

    func scheduledWakes(uid: uid_t, reply: @escaping ([NSNumber]) -> Void) {
        queue.async { reply(self.events.held(uid: uid).map { NSNumber(value: $0.timeIntervalSince1970) }) }
    }

    /// Exits a minute after the last connection closes; launchd starts it again for the next request.
    private func armIdleExit() {
        idleExit?.cancel()
        guard connections <= 0 else { return }
        let work = DispatchWorkItem { [weak self] in if (self?.connections ?? 0) <= 0 { exit(0) } }
        idleExit = work
        queue.asyncAfter(deadline: .now() + 60, execute: work)
    }
}

let helper = Helper(label: label, requirement: requirement)
let listener = NSXPCListener(machServiceName: label)
listener.setConnectionCodeSigningRequirement(requirement)
listener.delegate = helper
listener.resume()
dispatchMain()
