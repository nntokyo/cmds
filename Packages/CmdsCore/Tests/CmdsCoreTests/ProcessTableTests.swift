import XCTest
@testable import CmdsCore

/// The process scan's table read and per-process cache (#1172).
final class ProcessTableTests: XCTestCase {
    private typealias Key = ProcessOrigins.Key

    /// A cache lookup that records which reads it made.
    private struct Lookup {
        var cache = ProcessFactsCache<String>()
        var nameReads = 0
        var factReads = 0

        mutating func callAsFunction(_ pid: Int32, start: UInt64, short: String, name: String?,
                                     facts: String) -> (name: String, facts: String)? {
            var nameReads = nameReads
            var factReads = factReads
            defer {
                self.nameReads = nameReads
                self.factReads = factReads
            }
            return cache.lookup(Key(pid: pid, start: start), shortName: ProcessShortName(short),
                                readName: { nameReads += 1; return name },
                                readFacts: { factReads += 1; return facts })
        }
    }

    func testShortNameKeepsSixteenBytesAndSeesCutNames() {
        XCTAssertEqual(ProcessShortName("zsh"), ProcessShortName("zsh"))
        XCTAssertNotEqual(ProcessShortName("zsh"), ProcessShortName("bash"))
        XCTAssertFalse(ProcessShortName("fifteen-chars-x").mayBeCut)
        XCTAssertTrue(ProcessShortName("sixteen-chars-xx").mayBeCut)
        XCTAssertEqual(ProcessShortName("sixteen-chars-xx-and-more"), ProcessShortName("sixteen-chars-xx"))
        let bytes: [UInt8] = Array("node".utf8) + [0, 65, 66]
        XCTAssertEqual(bytes.withUnsafeBytes { ProcessShortName($0) }, ProcessShortName("node"))
    }

    func testSameProgramIsReadOnce() {
        var lookup = Lookup()
        lookup.cache.beginScan()
        XCTAssertEqual(lookup(10, start: 1, short: "zsh", name: "zsh", facts: "shell")?.facts, "shell")
        lookup.cache.endScan()
        for _ in 0..<3 {
            lookup.cache.beginScan()
            let found = lookup(10, start: 1, short: "zsh", name: "zsh", facts: "other")
            XCTAssertEqual(found?.name, "zsh")
            XCTAssertEqual(found?.facts, "shell")
            lookup.cache.endScan()
        }
        XCTAssertEqual(lookup.nameReads, 1)
        XCTAssertEqual(lookup.factReads, 1)
    }

    func testPidReusedWithAnotherStartTimeIsANewProcess() {
        var lookup = Lookup()
        lookup.cache.beginScan()
        _ = lookup(10, start: 1, short: "zsh", name: "zsh", facts: "first")
        lookup.cache.endScan()
        lookup.cache.beginScan()
        XCTAssertEqual(lookup(10, start: 2, short: "zsh", name: "zsh", facts: "second")?.facts, "second")
        XCTAssertTrue(lookup.cache.contains(Key(pid: 10, start: 2)))
        XCTAssertFalse(lookup.cache.contains(Key(pid: 10, start: 1)))
        lookup.cache.endScan()
        XCTAssertEqual(lookup.cache.count, 1)
        XCTAssertEqual(lookup.factReads, 2)
    }

    func testExecIntoAnotherProgramReadsAgain() {
        var lookup = Lookup()
        lookup.cache.beginScan()
        _ = lookup(10, start: 1, short: "zsh", name: "zsh", facts: "shell")
        lookup.cache.endScan()
        lookup.cache.beginScan()
        let found = lookup(10, start: 1, short: "python3", name: "python3", facts: "script")
        XCTAssertEqual(found?.name, "python3")
        XCTAssertEqual(found?.facts, "script")
        XCTAssertEqual(lookup.factReads, 2)
    }

    func testCutShortNameAsksForTheFullNameEveryScan() {
        var lookup = Lookup()
        let short = "Google Chrome He"
        lookup.cache.beginScan()
        _ = lookup(10, start: 1, short: short, name: "Google Chrome Helper", facts: "helper")
        lookup.cache.endScan()
        lookup.cache.beginScan()
        // Same program: the full name is asked, the facts are kept.
        XCTAssertEqual(lookup(10, start: 1, short: short, name: "Google Chrome Helper", facts: "x")?.facts, "helper")
        lookup.cache.endScan()
        XCTAssertEqual(lookup.nameReads, 2)
        XCTAssertEqual(lookup.factReads, 1)
        // Another program with the same first 16 bytes: read again.
        lookup.cache.beginScan()
        let other = lookup(10, start: 1, short: short, name: "Google Chrome Helper (GPU)", facts: "gpu")
        XCTAssertEqual(other?.name, "Google Chrome Helper (GPU)")
        XCTAssertEqual(other?.facts, "gpu")
        XCTAssertEqual(lookup.factReads, 2)
    }

    func testGoneProcessIsSkippedAndForgotten() {
        var lookup = Lookup()
        lookup.cache.beginScan()
        _ = lookup(10, start: 1, short: "sixteen-chars-xx", name: "sixteen-chars-xx-long", facts: "a")
        _ = lookup(11, start: 1, short: "zsh", name: "zsh", facts: "b")
        lookup.cache.endScan()
        lookup.cache.beginScan()
        // Exited between the table read and the name read: skipped, as when proc_pidinfo failed before #1172.
        XCTAssertNil(lookup(10, start: 1, short: "sixteen-chars-xx", name: nil, facts: "a"))
        XCTAssertFalse(lookup.cache.contains(Key(pid: 10, start: 1)))
        XCTAssertFalse(lookup.cache.contains(Key(pid: 11, start: 1)))
        lookup.cache.endScan()
        XCTAssertEqual(lookup.cache.count, 0)
    }

    func testEndScanKeepsOnlyProcessesSeen() {
        var lookup = Lookup()
        lookup.cache.beginScan()
        for pid in Int32(1)...5 { _ = lookup(pid, start: 1, short: "p\(pid)", name: "p\(pid)", facts: "f") }
        lookup.cache.endScan()
        XCTAssertEqual(lookup.cache.count, 5)
        lookup.cache.beginScan()
        for pid in Int32(2)...4 { _ = lookup(pid, start: 1, short: "p\(pid)", name: "p\(pid)", facts: "f") }
        _ = lookup(9, start: 1, short: "new", name: "new", facts: "f")
        XCTAssertTrue(lookup.cache.contains(Key(pid: 9, start: 1)))
        XCTAssertFalse(lookup.cache.contains(Key(pid: 1, start: 1)))
        lookup.cache.endScan()
        XCTAssertEqual(lookup.cache.count, 4)
        XCTAssertEqual(lookup.nameReads, 6)
    }

    func testOriginsKeepWhere() {
        var origins = ProcessOrigins()
        _ = origins.resolve(Key(pid: 1, start: 1), workspace: "w", pane: nil)
        _ = origins.resolve(Key(pid: 2, start: 1), workspace: "w", pane: nil)
        origins.keep { $0.pid == 2 }
        XCTAssertEqual(origins.count, 1)
        XCTAssertNotNil(origins.resolve(Key(pid: 2, start: 1), workspace: nil, pane: nil))
        XCTAssertNil(origins.resolve(Key(pid: 1, start: 1), workspace: nil, pane: nil))
    }

    #if os(macOS)
    /// The table says what `proc_pidinfo` says, for this process and a child.
    func testTableMatchesProcPidinfo() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        let table = try XCTUnwrap(ProcessTable().read())
        XCTAssertGreaterThan(table.count, 2)
        for pid in [getpid(), child.processIdentifier] {
            let entry = try XCTUnwrap(table.first { $0.pid == pid })
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            XCTAssertEqual(proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size), size)
            XCTAssertEqual(entry.parentPID, Int32(bitPattern: info.pbi_ppid))
            XCTAssertEqual(entry.uid, info.pbi_uid)
            XCTAssertEqual(entry.startMicroseconds, info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec)
            let hasTTY = info.e_tdev != UInt32.max && info.e_tdev != 0
            XCTAssertEqual(entry.tty, hasTTY ? info.e_tdev : nil)
            XCTAssertEqual(entry.ttyForegroundGroup, hasTTY ? Int32(bitPattern: info.e_tpgid) : nil)
            var comm = info.pbi_comm
            let short = withUnsafeBytes(of: &comm) { ProcessShortName($0) }
            var name = info.pbi_name
            let full = withUnsafeBytes(of: &name) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            // pbi_comm keeps 15 bytes, the table's p_comm 16: both start the full name.
            XCTAssertEqual(ProcessShortName(String(full.prefix(15))), short)
            XCTAssertEqual(entry.shortName, ProcessShortName(full))
            XCTAssertFalse(entry.isZombie)
        }
        XCTAssertEqual(table.first { $0.pid == child.processIdentifier }?.parentPID, getpid())
    }
    #endif
}
