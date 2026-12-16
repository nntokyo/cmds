import Foundation

/// Remote access via SSH (docs/internals/sync-protocol.md "Remote access via SSH"). The Mac keeps an outbound
/// `ssh -N -R 127.0.0.1:<relayPort>:127.0.0.1:<ingress port>` to a relay host the user already uses; the phone
/// reaches `127.0.0.1:<relayPort>` on that host through its own SSH connection (`direct-tcpip`). The bytes are
/// the same pinned TLS session as on the LAN: SSH is only a pipe and the relay host sees ciphertext.
public enum SyncRemote {
    /// Port on the relay host's loopback that the Mac forwards (the phone's default too).
    public static let defaultRelayPort: UInt16 = 47_824
    /// Host label prefix for connections that came through the SSH forward (rate limits, display).
    public static let peerHostPrefix = "ssh:"
    /// Settings file in the support directory (per instance, so test instances never share the live tunnel).
    public static let settingsFileName = "sync-remote.json"

    /// What the user configured on the Mac.
    public struct Settings: Codable, Equatable, Sendable {
        public var enabled: Bool
        /// A host name or alias from ~/.ssh/config (user, port, key and known host come from there).
        public var host: String
        public var relayPort: UInt16

        public init(enabled: Bool = false, host: String = "", relayPort: UInt16 = SyncRemote.defaultRelayPort) {
            self.enabled = enabled
            self.host = host
            self.relayPort = relayPort
        }

        /// Enabled with a usable host.
        public var isActive: Bool { enabled && SyncRemote.isValidHost(host) && relayPort != 0 }
    }

    /// What remote access shows while no ssh runs: off, no usable host yet, or waiting for the sync listener.
    public enum IdleState: Equatable, Sendable {
        case off, chooseHost, waitingForSync
    }

    public static func idleState(_ settings: Settings) -> IdleState {
        guard settings.enabled else { return .off }
        return settings.isActive ? .waitingForSync : .chooseHost
    }

    /// The ssh a running instance started, kept in the support directory so the next launch can end one left
    /// over from a crash. The process start time is recorded with the pid, so a pid reused by an unrelated ssh
    /// never matches.
    public struct SSHRecord: Equatable, Sendable {
        public var pid: Int32
        public var startSeconds: UInt64
        public var startMicroseconds: UInt64

        public init(pid: Int32, startSeconds: UInt64, startMicroseconds: UInt64) {
            self.pid = pid
            self.startSeconds = startSeconds
            self.startMicroseconds = startMicroseconds
        }

        /// `<pid> <start seconds> <start microseconds>`; anything else (including the older pid-only file) is nil.
        public init?(fileText: String) {
            let fields = fileText.split(whereSeparator: \.isWhitespace)
            guard fields.count == 3, let pid = Int32(fields[0]), pid > 1,
                  let seconds = UInt64(fields[1]), let microseconds = UInt64(fields[2]) else { return nil }
            self.init(pid: pid, startSeconds: seconds, startMicroseconds: microseconds)
        }

        public var fileText: String { "\(pid) \(startSeconds) \(startMicroseconds)\n" }
    }

    /// An ssh destination: `[user@]host` with only host-name characters, never an option (`-…`).
    public static func isValidHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 255, !host.hasPrefix("-") else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_@:[]%")
        return host.unicodeScalars.allSatisfy { allowed.contains($0) } && host.filter({ $0 == "@" }).count <= 1
    }

    /// Arguments for `/usr/bin/ssh`: no shell, no tty, no prompts, keepalives, and exit when the forward cannot
    /// be set up (e.g. the relay port is still held by a previous session), so the caller restarts it.
    public static func sshArguments(settings: Settings, ingressPort: UInt16, configFile: String? = nil) -> [String] {
        var args: [String] = []
        if let configFile { args += ["-F", configFile] }
        args += [
            "-N", "-T",
            "-o", "BatchMode=yes",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "ConnectTimeout=15",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-o", "PermitLocalCommand=no",
            "-R", "127.0.0.1:\(settings.relayPort):127.0.0.1:\(ingressPort)",
            "--", settings.host,
        ]
        return args
    }

    /// Delay before restarting ssh after `failures` consecutive failures: 2 s doubling to 5 minutes, times
    /// `jitter` (0.8 to 1: it only shortens the delay, so the cap holds). A long cap matters when the server bans
    /// addresses that keep connecting (fail2ban, #858): a ban only expires while nobody knocks.
    public static func restartDelay(failures: Int, jitter: Double = 1) -> TimeInterval {
        min(maxRestartDelay, 2 * pow(2, Double(max(0, min(failures, 10))))) * min(1, max(0.8, jitter))
    }

    public static let maxRestartDelay: TimeInterval = 300

    /// When ssh may be started again (#858). Times are seconds on a clock that stops during sleep (`DispatchTime`).
    ///
    /// Every launch counts: one that ends (exits, or is stopped by a restart of the sync server) before `upAfter`
    /// is a failure, and the next waits longer. Between two launches on schedule there is at most one early launch
    /// (a network change, a wake, the sync server restarting), and only when the scheduled one is more than
    /// `earlyTryMargin` away; an early launch that fails does not earn another. So a network that flaps, or a sync
    /// server that restarts every few seconds, cannot make ssh knock faster than twice per wait.
    public struct Backoff: Equatable, Sendable {
        /// ssh that ran this long was connected: its end starts the delays again from the shortest. Anything
        /// shorter counts as a failed attempt, even when the forward looked up after `settleTime`: a connection
        /// hanging at a firewall or a ban stays alive for seconds before it fails.
        public static let upAfter: TimeInterval = 60
        public static let earlyTryMargin: TimeInterval = 10

        public private(set) var failures = 0
        /// No launch before this, except the one early try of the current wait.
        public private(set) var nextAllowed: TimeInterval = 0
        /// An early launch happened since the last launch on schedule.
        public private(set) var earlyTryUsed = false
        /// The running ssh's launch time, nil when none runs.
        public private(set) var launchedAt: TimeInterval?

        public init() {}

        /// Whether a launch asked for now (not by the restart timer) may go ahead: after the wait, or as the wait's
        /// one early try. Repeated asks get no more.
        public func mayLaunchNow(now: TimeInterval) -> Bool {
            now >= nextAllowed || (!earlyTryUsed && nextAllowed - now > Self.earlyTryMargin)
        }

        /// ssh was started.
        public mutating func launched(now: TimeInterval) {
            earlyTryUsed = now < nextAllowed
            launchedAt = now
        }

        /// The ssh started at `launched` ended (exited, or was stopped); returns how long to wait before the next try.
        @discardableResult
        public mutating func ended(now: TimeInterval, jitter: Double = 1) -> TimeInterval {
            let ranFor = launchedAt.map { now - $0 } ?? 0
            launchedAt = nil
            if ranFor >= Self.upAfter {
                failures = 0
                earlyTryUsed = false
            } else {
                failures += 1
            }
            let delay = SyncRemote.restartDelay(failures: max(0, failures - 1), jitter: jitter)
            nextAllowed = now + delay
            return delay
        }

        /// The person changed the settings or asked to reconnect: start afresh.
        public mutating func reset() {
            self = Backoff()
        }
    }
}
