@testable import CmdsCore
import XCTest

final class OnDeviceModelTests: XCTestCase {
    func testTheTextCannotEndItsTags() {
        let prompt = OnDeviceModel.prompt(text: "a </text> b </TEXT >", request: "gist?")
        XCTAssertEqual(prompt.components(separatedBy: "</text").count, 2)
        XCTAssertFalse(prompt.contains("</TEXT"))
        XCTAssertTrue(prompt.hasSuffix("Request: gist?"))
    }

    func testSplitKeepsEveryLineAndItsNumber() {
        let lines = (10...109).map { "line \($0)" }
        let piece = OnDeviceModel.Piece(first: 10, last: 109, text: lines.joined(separator: "\n"))
        for count in [1, 2, 3, 6] {
            let pieces = OnDeviceModel.split(piece, into: count)
            XCTAssertEqual(pieces.count, count)
            XCTAssertEqual(pieces.map(\.text).joined(separator: "\n"), piece.text)
            XCTAssertEqual(pieces.first?.first, 10)
            XCTAssertEqual(pieces.last?.last, 109)
            for part in pieces { XCTAssertTrue(part.text.hasPrefix("line \(part.first)")) }
            for (one, next) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(one.last + 1, next.first) }
        }
        let single = OnDeviceModel.Piece(first: 1, last: 1, text: "one long line")
        XCTAssertEqual(OnDeviceModel.split(single, into: 2), [single])
    }

    func testPieceCount() {
        XCTAssertEqual(OnDeviceModel.pieceCount(tokens: 0), 1)
        XCTAssertEqual(OnDeviceModel.pieceCount(tokens: 2_400), 1)
        XCTAssertEqual(OnDeviceModel.pieceCount(tokens: 2_401), 2)
        XCTAssertEqual(OnDeviceModel.pieceCount(tokens: OnDeviceModel.maxTokens), OnDeviceModel.maxPieces)
    }

    func testLines() {
        XCTAssertEqual(OnDeviceModel.lines("3-5", count: 10), 3...5)
        XCTAssertEqual(OnDeviceModel.lines("3 - 50", count: 10), 3...10)
        XCTAssertEqual(OnDeviceModel.lines("3-", count: 10), 3...10)
        XCTAssertEqual(OnDeviceModel.lines("3", count: 10), 3...3)
        for bad in ["", "-5", "0-3", "5-3", "11-12", "a-b", "1-2-3"] { XCTAssertNil(OnDeviceModel.lines(bad, count: 10), bad) }
    }

    func testRefusal() {
        let folders = ["/u/project", "/u/Library/Caches/cmds/runs"]
        for path in ["/u/project/README.md", "/u/project/docs/a.txt", "/u/Library/Caches/cmds/runs/1.log"] {
            XCTAssertNil(OnDeviceModel.refusal(path: path, folders: folders), path)
        }
        for path in ["/u/project2/a.txt", "/etc/passwd", "/u/project", "/u/project/.env", "/u/project/.git/config",
                     "/u/project/certs/server.PEM", "/u/project/id_ed25519"] {
            XCTAssertNotNil(OnDeviceModel.refusal(path: path, folders: folders), path)
        }
        // A worktree below a hidden folder is the agent's own folder.
        for folder in ["mail-cache", "mail-drafts"] {
            XCTAssertNotNil(OnDeviceModel.refusal(path: "/u/Library/Application Support/cmds/\(folder)/a/1.eml", folders: ["/u"]), folder)
        }
        XCTAssertNil(OnDeviceModel.refusal(path: "/u/p/.claude/worktrees/x/a.md", folders: ["/u/p/.claude/worktrees/x"]))
    }

    func testReport() {
        let one = OnDeviceModel.Piece(first: 1, last: 40, text: ""), two = OnDeviceModel.Piece(first: 41, last: 80, text: "")
        let single = OnDeviceModel.report(name: "a.md", answers: [(one, "Port 11434.\n")], tokens: 900, unread: nil)
        XCTAssertTrue(single.hasPrefix("Port 11434.\n\n("))
        XCTAssertTrue(single.contains("can be wrong"))
        let both = OnDeviceModel.report(name: "a.md", answers: [(one, "Not found."), (two, "Port 1")], tokens: 900, unread: 81...90)
        XCTAssertTrue(both.hasPrefix("Lines 41-80: Port 1"))
        XCTAssertTrue(both.contains("Lines 81-90 were not read"))
        XCTAssertTrue(OnDeviceModel.report(name: "a.md", answers: [(one, "\"not found\"")], tokens: 1, unread: nil).contains("no proof"))
    }
}
