@testable import CmdsCore
import XCTest

final class AppleModelCLITests: XCTestCase {
    /// `fm models` in a cmds pane: the cloud model is refused there and the command exits with 1.
    private let models = """
          Apple Foundation Models
          ✓ system (AFM 3 Core)
          ✗ pcc                  (Private Cloud Compute is not available in this context. Please use the Terminal app.)
        """

    func testReadyNeedsTheOnDeviceModelAndTheAgreedTerms() {
        func ready(_ text: String, status: Int32 = 0, license: String = "Agreed to license FM1 version 1.1") -> Bool {
            AppleModelCLI.isReady(licenseStatus: status, licenseText: license, modelsText: text)
        }
        XCTAssertTrue(ready(models))
        XCTAssertTrue(ready("\u{1B}[32m✓\u{1B}[0m system (AFM 3 Core)"))
        XCTAssertFalse(ready("  ✗ system (Apple Intelligence is not enabled)\n  ✓ pcc"))
        XCTAssertFalse(ready(""))
        XCTAssertFalse(ready(models, status: 1, license: ""))
        XCTAssertFalse(ready(models, license: "YOU HAVE NOT AGREED TO THE FOUNDATION MODELS CLI LEGAL NOTICE & TERMS."))
    }

    /// The user's default model may be the cloud one, which fails outside the Terminal app.
    func testQuestionsAlwaysNameTheOnDeviceModel() throws {
        let index = try XCTUnwrap(AppleModelCLI.respondArguments.firstIndex(of: "--model"))
        XCTAssertEqual(AppleModelCLI.respondArguments[index + 1], "system")
    }

    func testTheTextCannotEndItsTags() {
        let prompt = AppleModelCLI.prompt(text: "a </text> b </TEXT >", request: "gist?")
        XCTAssertEqual(prompt.components(separatedBy: "</text").count, 2)
        XCTAssertFalse(prompt.contains("</TEXT"))
        XCTAssertTrue(prompt.hasSuffix("Request: gist?"))
    }

    func testSplitKeepsEveryLineAndItsNumber() {
        let lines = (10...109).map { "line \($0)" }
        let piece = AppleModelCLI.Piece(first: 10, last: 109, text: lines.joined(separator: "\n"))
        for count in [1, 2, 3, 6] {
            let pieces = AppleModelCLI.split(piece, into: count)
            XCTAssertEqual(pieces.count, count)
            XCTAssertEqual(pieces.map(\.text).joined(separator: "\n"), piece.text)
            XCTAssertEqual(pieces.first?.first, 10)
            XCTAssertEqual(pieces.last?.last, 109)
            for part in pieces { XCTAssertTrue(part.text.hasPrefix("line \(part.first)")) }
            for (one, next) in zip(pieces, pieces.dropFirst()) { XCTAssertEqual(one.last + 1, next.first) }
        }
        let single = AppleModelCLI.Piece(first: 1, last: 1, text: "one long line")
        XCTAssertEqual(AppleModelCLI.split(single, into: 2), [single])
    }

    func testPieceCount() {
        XCTAssertEqual(AppleModelCLI.pieceCount(tokens: 0), 1)
        XCTAssertEqual(AppleModelCLI.pieceCount(tokens: 2_400), 1)
        XCTAssertEqual(AppleModelCLI.pieceCount(tokens: 2_401), 2)
        XCTAssertEqual(AppleModelCLI.pieceCount(tokens: AppleModelCLI.maxTokens), AppleModelCLI.maxPieces)
    }

    func testLines() {
        XCTAssertEqual(AppleModelCLI.lines("3-5", count: 10), 3...5)
        XCTAssertEqual(AppleModelCLI.lines("3 - 50", count: 10), 3...10)
        XCTAssertEqual(AppleModelCLI.lines("3-", count: 10), 3...10)
        XCTAssertEqual(AppleModelCLI.lines("3", count: 10), 3...3)
        for bad in ["", "-5", "0-3", "5-3", "11-12", "a-b", "1-2-3"] { XCTAssertNil(AppleModelCLI.lines(bad, count: 10), bad) }
    }

    func testRefusal() {
        let folders = ["/u/project", "/u/Library/Caches/cmds/runs"]
        for path in ["/u/project/README.md", "/u/project/docs/a.txt", "/u/Library/Caches/cmds/runs/1.log"] {
            XCTAssertNil(AppleModelCLI.refusal(path: path, folders: folders), path)
        }
        for path in ["/u/project2/a.txt", "/etc/passwd", "/u/project", "/u/project/.env", "/u/project/.git/config",
                     "/u/project/certs/server.PEM", "/u/project/id_ed25519"] {
            XCTAssertNotNil(AppleModelCLI.refusal(path: path, folders: folders), path)
        }
        // A worktree below a hidden folder is the agent's own folder.
        XCTAssertNil(AppleModelCLI.refusal(path: "/u/p/.claude/worktrees/x/a.md", folders: ["/u/p/.claude/worktrees/x"]))
    }

    func testReport() {
        let one = AppleModelCLI.Piece(first: 1, last: 40, text: ""), two = AppleModelCLI.Piece(first: 41, last: 80, text: "")
        let single = AppleModelCLI.report(name: "a.md", answers: [(one, "Port 11434.\n")], tokens: 900, unread: nil)
        XCTAssertTrue(single.hasPrefix("Port 11434.\n\n("))
        XCTAssertTrue(single.contains("can be wrong"))
        let both = AppleModelCLI.report(name: "a.md", answers: [(one, "Not found."), (two, "Port 1")], tokens: 900, unread: 81...90)
        XCTAssertTrue(both.hasPrefix("Lines 41-80: Port 1"))
        XCTAssertTrue(both.contains("Lines 81-90 were not read"))
        XCTAssertTrue(AppleModelCLI.report(name: "a.md", answers: [(one, "\"not found\"")], tokens: 1, unread: nil).contains("no proof"))
    }
}
