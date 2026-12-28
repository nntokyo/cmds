import Foundation
import XCTest
@testable import CmdsCore

/// #1362: what cmds keeps is written off the main thread, and nothing of it is lost.
final class SaveQueueTests: XCTestCase {
    /// What was written, and how the disk answers.
    private final class Disk: @unchecked Sendable {
        private let lock = NSLock()
        private var _writes: [String] = [], _failures: [String] = [], _isFull = false, _kept = 0
        /// The next write waits for it.
        let gate = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0)
        var writes: [String] { lock.withLock { _writes } }
        var failures: [String] { lock.withLock { _failures } }
        var kept: Int { lock.withLock { _kept } }
        var isFull: Bool { get { lock.withLock { _isFull } } set { lock.withLock { _isFull = newValue } } }

        func content(_ text: String, waits: Bool = false) -> SaveQueue.Content {
            SaveQueue.Content(encode: { Data(text.utf8) }, write: { [self] data in
                if waits { started.signal(); gate.wait() }
                if isFull { throw POSIXError(.ENOSPC) }
                lock.withLock { _writes.append(String(decoding: data, as: UTF8.self)) }
            }, unchanged: { [self] in
                if isFull { throw POSIXError(.ENOENT) }
                lock.withLock { _kept += 1 }
            })
        }

        func queue() -> SaveQueue {
            SaveQueue(label: "test") { [self] name, _ in lock.withLock { _failures.append(name) } }
        }
    }

    func testTheCallerDoesNotWaitAndTheNewestIsWritten() {
        let disk = Disk(), queue = disk.queue()
        queue.save("a", disk.content("1", waits: true))
        disk.started.wait()
        // The first write hangs: these return at once.
        for n in 2...5 { queue.save("a", disk.content("\(n)")) }
        queue.save("b", disk.content("b"))
        XCTAssertEqual(queue.unsaved, ["a", "b"])
        XCTAssertEqual(disk.writes, [])
        disk.gate.signal()
        XCTAssertEqual(queue.finish(), [])
        XCTAssertEqual(disk.writes, ["1", "5", "b"], "2 to 4 were old by then")
    }

    /// Quit during a write: the last turn is there after the next start.
    func testQuitDuringAWrite() throws {
        let url = AgentTurnLogStore.url(supportDirectory: try folder()), disk = Disk(), queue = disk.queue()
        queue.save("slow", disk.content("slow", waits: true))
        disk.started.wait()
        var log = AgentTurnLog()
        log.append(AgentTurn(agent: .claude, startedAt: Date(timeIntervalSince1970: 1), endedAt: Date(timeIntervalSince1970: 2), workspace: "w", pane: "p", paneID: "1"))
        queue.save("turns", AgentTurnLogStore.content(log, to: url))
        log.append(AgentTurn(agent: .claude, startedAt: Date(timeIntervalSince1970: 3), endedAt: Date(timeIntervalSince1970: 4), workspace: "last", pane: "p", paneID: "1"))
        queue.save("turns", AgentTurnLogStore.content(log, to: url))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { disk.gate.signal() }
        XCTAssertEqual(queue.finish(), [])
        XCTAssertEqual(AgentTurnLogStore.load(from: url).log, log)
    }

    func testUnchangedContentIsNotWrittenAgain() {
        let disk = Disk(), queue = disk.queue()
        for _ in 0..<3 {
            queue.save("session", disk.content("same"))
            queue.save("turns", disk.content("turns"))
            queue.finish()
        }
        XCTAssertEqual(disk.writes, ["same", "turns"])
        XCTAssertEqual(disk.kept, 4, "told each time, for the file's date")
        for text in ["other", "same"] {
            queue.save("session", disk.content(text))
            queue.finish()
        }
        XCTAssertEqual(disk.writes, ["same", "turns", "other", "same"])
        // The file is gone: written anew.
        let count = disk.writes.count
        disk.isFull = true
        queue.save("session", disk.content("same"))
        XCTAssertEqual(queue.finish(), ["session"])
        disk.isFull = false
        XCTAssertEqual(queue.finish(), [])
        XCTAssertEqual(disk.writes.count, count + 1)
    }

    /// The old content is being written while a newer one comes, and fails.
    func testAFailedOldContentDoesNotComeBack() {
        let disk = Disk(), queue = disk.queue()
        disk.isFull = true
        queue.save("a", disk.content("old", waits: true))
        disk.started.wait()
        queue.save("a", disk.content("new"))
        for _ in 0..<1000 { disk.gate.signal() } // enough for "old" to come again: a mistake fails here instead of waiting forever
        XCTAssertEqual(queue.finish(), ["a"])
        disk.isFull = false
        XCTAssertEqual(queue.finish(), [])
        XCTAssertEqual(disk.writes, ["new"])
    }

    /// The version before opens the files: written as it wrote them.
    func testTheFilesAreAsBefore() throws {
        let url = URL(fileURLWithPath: "/nowhere")
        var log = AgentTurnLog()
        log.append(AgentTurn(agent: .claude, startedAt: Date(timeIntervalSince1970: 1), endedAt: Date(timeIntervalSince1970: 2), workspace: "w/1", pane: "p", paneID: "1", costUSD: 0.5))
        XCTAssertEqual(String(decoding: try AgentTurnLogStore.content(log, to: url).encode(), as: UTF8.self), #"{"turns":[{"agent":"claude","costUSD":0.5,"endedAt":-978307198,"id":"\#(log.turns[0].id.uuidString)","pane":"p","paneID":"1","startedAt":-978307199,"workspace":"w/1"}],"version":1}"#)
        var history = AgentSessionHistory()
        history.record(AgentSession(agent: .claude, sessionID: "00000000-0000-4000-8000-000000000001", cwd: "/a", lastSeen: Date(timeIntervalSince1970: 1)))
        XCTAssertEqual(String(decoding: try AgentSessionHistoryStore.content(history, to: url).encode(), as: UTF8.self), """
            {
              "sessions" : [
                {
                  "agent" : "claude",
                  "cwd" : "/a",
                  "lastSeen" : 1,
                  "sessionID" : "00000000-0000-4000-8000-000000000001"
                }
              ],
              "version" : 1
            }
            """)
    }

    func testAFullDiskIsTriedAgainAndToldOnce() {
        let disk = Disk(), queue = disk.queue()
        queue.save("a", disk.content("1"))
        queue.finish()
        disk.isFull = true
        queue.save("a", disk.content("2"))
        XCTAssertEqual(queue.finish(), ["a"])
        XCTAssertEqual(queue.finish(), ["a"])
        XCTAssertEqual(disk.failures, ["a"])
        disk.isFull = false
        // The save of another file takes it along.
        queue.save("b", disk.content("b"))
        XCTAssertEqual(queue.finish(), [])
        XCTAssertEqual(Set(disk.writes), ["1", "2", "b"])
        XCTAssertEqual(disk.writes.count, 3)
        disk.isFull = true
        queue.save("a", disk.content("3"))
        queue.finish()
        XCTAssertEqual(disk.failures, ["a", "a"], "a new failure is told again")
        // A newer one takes the place of the one that failed.
        disk.isFull = false
        queue.save("a", disk.content("4"))
        queue.finish()
        XCTAssertEqual(disk.writes.last, "4")
        XCTAssertFalse(disk.writes.contains("3"))
    }

    func testAFolderThatCannotBeWritten() throws {
        let folder = try folder(), url = AgentSessionHistoryStore.url(supportDirectory: folder), disk = Disk(), queue = disk.queue()
        var history = AgentSessionHistory()
        history.record(AgentSession(agent: .claude, sessionID: "00000000-0000-4000-8000-000000000001", cwd: "/a", lastSeen: Date(timeIntervalSince1970: 1)))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        queue.save("history", AgentSessionHistoryStore.content(history, to: url))
        XCTAssertEqual(queue.finish(), ["history"])
        XCTAssertEqual(disk.failures, ["history"])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertEqual(queue.finish(), [])
        XCTAssertEqual(AgentSessionHistoryStore.load(from: url).history, history)
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("save-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }
}
