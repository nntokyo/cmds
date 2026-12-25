#if os(macOS)
import Darwin
import Foundation

/// What macOS' process record (`kinfo_proc`) says about a program: also about another user's, such as the `login` that
/// starts a terminal's shell, which `proc_pidinfo` does not tell.
public struct ProcessRecord: Equatable, Sendable {
    public var pid: pid_t
    public var parent: pid_t
    public var group: pid_t
    /// Its controlling terminal; `noTerminal`: none.
    public var tty: dev_t
    /// The short name (`login`, `zsh`), at most 16 bytes.
    public var name: String
    public var startedAt: Date
    public var isZombie: Bool

    public static let noTerminal: dev_t = -1

    public init(pid: pid_t, parent: pid_t, group: pid_t, tty: dev_t, name: String, startedAt: Date, isZombie: Bool) {
        (self.pid, self.parent, self.group, self.tty) = (pid, parent, group, tty)
        (self.name, self.startedAt, self.isZombie) = (name, startedAt, isZombie)
    }

    init(_ info: kinfo_proc) {
        let start = info.kp_proc.p_un.__p_starttime
        self.init(pid: info.kp_proc.p_pid, parent: info.kp_eproc.e_ppid, group: info.kp_eproc.e_pgid, tty: info.kp_eproc.e_tdev,
                  name: withUnsafeBytes(of: info.kp_proc.p_comm) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) },
                  startedAt: Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000),
                  isZombie: Int32(info.kp_proc.p_stat) == SZOMB)
    }
}

/// Reads process records. On the main thread for at most `limit` (`BoundedRead`): on a Mac under heavy load macOS once
/// took 45 seconds for such an answer (#1291, #1301). Elsewhere it takes as long as macOS does.
/// Every question on the main thread has the limit, also one answered at once a moment ago (`trust`): they are few.
/// Late is always told apart from "no such program", and no answer is kept.
public final class ProcessRecords: Sendable {
    public enum Question: Hashable, Sendable {
        case program(pid_t)
        /// Every program on a terminal, of any user: one question instead of one for each program on the Mac.
        case terminal(dev_t)
    }

    public enum Answer: Equatable, Sendable {
        case found(ProcessRecord)
        /// There is no such program.
        case none
        case late
    }

    private let bounded: BoundedRead<Question, [ProcessRecord]?>
    private let read: @Sendable (Question) -> [ProcessRecord]?

    /// `read`: asks macOS; nil when it gives no answer, which counts as late.
    public init(limit: TimeInterval = 0.5, read: @escaping @Sendable (Question) -> [ProcessRecord]? = ProcessRecords.ask) {
        bounded = BoundedRead(label: "tokyo.n-n.cmds.process-records", limit: limit, trust: 0)
        self.read = read
    }

    public func program(_ pid: pid_t) -> Answer {
        guard pid > 0 else { return .none }
        guard let records = answer(.program(pid)) else { return .late }
        return records.first.map(Answer.found) ?? .none
    }

    /// The programs on the terminal `tty`; nil: late.
    public func onTerminal(_ tty: dev_t) -> [ProcessRecord]? {
        tty == ProcessRecord.noTerminal ? [] : answer(.terminal(tty))
    }

    private func answer(_ question: Question) -> [ProcessRecord]? {
        guard Thread.isMainThread else { return read(question) }
        return bounded(question) { [read] in read(question) } ?? nil
    }

    /// Asks macOS now, however long it takes.
    public static func ask(_ question: Question) -> [ProcessRecord]? {
        let stride = MemoryLayout<kinfo_proc>.stride
        switch question {
        case .program(let pid):
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            var info = kinfo_proc()
            var size = stride
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
            return size > 0 ? [ProcessRecord(info)] : [] // no such program: no error, but nothing told
        case .terminal(let tty):
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_TTY, tty]
            // Asked for the size, macOS names room for every program on the Mac. A terminal has a few: more room only
            // when it says that they do not fit.
            for room in [64, 512, 4096] {
                var size = room * stride
                var error: Int32 = 0
                let records = [kinfo_proc](unsafeUninitializedCapacity: room) { buffer, count in
                    error = sysctl(&mib, 4, buffer.baseAddress, &size, nil, 0) == 0 ? 0 : errno
                    count = error == 0 ? size / stride : 0
                }
                if error == 0 { return records.map(ProcessRecord.init) }
                guard error == ENOMEM else { return nil }
            }
            return nil
        }
    }
}
#endif
