import Foundation

/// A process's short name as the kernel keeps it (`p_comm`: the first 16 bytes at most of its program's file
/// name), compared without making a `String`.
@frozen
public struct ProcessShortName: Hashable, Sendable {
    /// The longest short name: a name this long may have been cut.
    public static let capacity = 16
    @usableFromInline var low: UInt64
    @usableFromInline var high: UInt64

    /// The bytes before the first NUL, at most `capacity`.
    public init(_ bytes: UnsafeRawBufferPointer) {
        var low: UInt64 = 0
        var high: UInt64 = 0
        for index in 0..<min(bytes.count, Self.capacity) {
            let byte = bytes[index]
            if byte == 0 { break }
            if index < 8 {
                low |= UInt64(byte) << (8 * UInt64(index))
            } else {
                high |= UInt64(byte) << (8 * UInt64(index - 8))
            }
        }
        self.low = low
        self.high = high
    }

    public init(_ string: String) {
        let bytes = Array(string.utf8.prefix(Self.capacity))
        self = bytes.withUnsafeBytes { ProcessShortName($0) }
    }

    /// All 16 bytes used: the program's file name may be longer, so the full name (`pbi_name`, up to 32 bytes) can
    /// differ while this one stays the same.
    @inlinable
    public var mayBeCut: Bool { high >> 56 != 0 }

    @inlinable
    public static func == (a: ProcessShortName, b: ProcessShortName) -> Bool { a.low == b.low && a.high == b.high }
}

/// Facts about each process read once per program it runs (`ProcessScanner`, #1172): the process's full name and
/// whatever `readFacts` returns, kept per pid + start time and read again only when the process may run another
/// program. The kernel sets both names on every exec from the program's file name, so a short name under 16 bytes that
/// did not change means the full name did not either; a 16-byte one (possibly cut) asks for the full name every time.
/// A pid reused by a new process has another start time, hence another key. As before #1172, facts are read again
/// when the full name changed.
public struct ProcessFactsCache<Facts> {
    // Inlinable: the app's scan specializes it for its facts (generic code across the module boundary is slow).
    @usableFromInline
    struct Entry {
        @usableFromInline var shortName: ProcessShortName
        @usableFromInline var name: String
        @usableFromInline var facts: Facts
        @usableFromInline var scan: UInt

        @inlinable
        init(shortName: ProcessShortName, name: String, facts: Facts, scan: UInt) {
            self.shortName = shortName
            self.name = name
            self.facts = facts
            self.scan = scan
        }
    }

    @usableFromInline var entries: [ProcessOrigins.Key: Entry] = [:]
    @usableFromInline var scan: UInt = 0
    /// Entries looked up in this scan.
    @usableFromInline var seen = 0

    public init() {}

    /// Starts a scan: processes not looked up again before `endScan` are forgotten then.
    @inlinable
    public mutating func beginScan() {
        scan &+= 1
        seen = 0
    }

    /// The full name and facts of `key`. `readName` asks the kernel for the full name (nil: the process is gone, and it
    /// is skipped like before #1172); `readFacts` reads the facts of the program it runs now.
    @inlinable
    public mutating func lookup(_ key: ProcessOrigins.Key, shortName: ProcessShortName,
                                readName: () -> String?, readFacts: () -> Facts) -> (name: String, facts: Facts)? {
        let index = entries.index(forKey: key)
        if let index {
            let entry = entries.values[index]
            if entry.shortName == shortName, !shortName.mayBeCut {
                if entry.scan != scan {
                    seen += 1
                    entries.values[index].scan = scan
                }
                return (entry.name, entry.facts)
            }
        }
        guard let name = readName() else { return nil }
        let previous = index.map { entries.values[$0] }
        let facts: Facts
        if let previous, previous.name == name {
            facts = previous.facts
        } else {
            facts = readFacts()
        }
        if previous?.scan != scan { seen += 1 }
        entries[key] = Entry(shortName: shortName, name: name, facts: facts, scan: scan)
        return (name, facts)
    }

    /// Whether `key` was looked up in this scan.
    @inlinable
    public func contains(_ key: ProcessOrigins.Key) -> Bool {
        entries[key]?.scan == scan
    }

    /// Forgets the processes this scan did not see.
    @inlinable
    public mutating func endScan() {
        guard entries.count > seen else { return }
        let scan = scan
        entries = entries.filter { $0.value.scan == scan }
    }

    public var count: Int { entries.count }
}

#if os(macOS)
/// One process of the kernel's process table: the `proc_bsdinfo` fields the process scan needs, for every process in
/// one `sysctl` (`KERN_PROC_ALL`) instead of one `proc_pidinfo` call per process (#1172).
public struct ProcessTableEntry: Equatable, Sendable {
    public var pid: Int32
    public var parentPID: Int32
    /// Effective user (`pbi_uid`).
    public var uid: UInt32
    /// Controlling terminal device, nil without one.
    public var tty: UInt32?
    /// Foreground process group of that terminal.
    public var ttyForegroundGroup: Int32?
    /// Start time in µs since 1970 (`pbi_start_tvsec * 1e6 + pbi_start_tvusec`).
    public var startMicroseconds: UInt64
    public var shortName: ProcessShortName
    /// Exited, not yet reaped: `proc_pidinfo` refuses it.
    public var isZombie: Bool
}

/// Reads the process table (`sysctl` `KERN_PROC_ALL`). Not thread-safe (reuses its buffer): use one queue.
public final class ProcessTable: @unchecked Sendable {
    private var buffer = [UInt8]()

    public init() {}

    /// Every process, nil when the table cannot be read.
    public func read() -> [ProcessTableEntry]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        let stride = MemoryLayout<kinfo_proc>.stride
        for _ in 0..<3 {
            // The buffer from the last read usually fits: one call, no size query (which walks the table too).
            if buffer.isEmpty {
                var needed = 0
                guard sysctl(&mib, 4, nil, &needed, nil, 0) == 0 else { return nil }
                buffer = [UInt8](repeating: 0, count: needed + 64 * stride)
            }
            var size = buffer.count
            let status = buffer.withUnsafeMutableBytes { sysctl(&mib, 4, $0.baseAddress, &size, nil, 0) }
            guard status == 0 else {
                guard errno == ENOMEM else { return nil }
                buffer = [] // grown on the next pass
                continue
            }
            let entries = buffer.withUnsafeBytes { raw in
                let count = size / stride
                var entries: [ProcessTableEntry] = []
                entries.reserveCapacity(count)
                for index in 0..<count {
                    entries.append(Self.entry(raw.load(fromByteOffset: index * stride, as: kinfo_proc.self)))
                }
                return entries
            }
            // Keep room for processes started before the next read.
            if buffer.count - size < 32 * stride { buffer = [UInt8](repeating: 0, count: size + 128 * stride) }
            return entries
        }
        return nil
    }

    private static func entry(_ process: kinfo_proc) -> ProcessTableEntry {
        let device = UInt32(bitPattern: process.kp_eproc.e_tdev)
        let hasTTY = device != UInt32.max && device != 0 // NODEV: no controlling terminal
        let start = process.kp_proc.p_starttime
        var comm = process.kp_proc.p_comm
        let shortName = withUnsafeBytes(of: &comm) { ProcessShortName($0) }
        return ProcessTableEntry(
            pid: process.kp_proc.p_pid, parentPID: process.kp_eproc.e_ppid, uid: process.kp_eproc.e_ucred.cr_uid,
            tty: hasTTY ? device : nil, ttyForegroundGroup: hasTTY ? process.kp_eproc.e_tpgid : nil,
            startMicroseconds: UInt64(start.tv_sec) &* 1_000_000 &+ UInt64(start.tv_usec), shortName: shortName,
            isZombie: process.kp_proc.p_stat == SZOMB)
    }
}
#endif
