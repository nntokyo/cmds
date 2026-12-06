import XCTest
import CmdsCore
@testable import cmds_cli

/// `cmds files SHARE-URL` (#499): bad share addresses are usage errors before cmds is asked; good ones reach the
/// (missing) app instead of being taken for an SSH host named "smb".
final class FilesShareCLITests: XCTestCase {
    private let environment = ["CMDS_SOCKET_PATH": "/nonexistent/cmds-cli-tests/cmds.sock"]

    private func exitCode(_ words: [String]) -> Int32 {
        CLI.main(words, environment: environment)
    }

    func testShareAddressesAreCheckedFirst() {
        let usage = CLIError.Code.usage.rawValue
        XCTAssertEqual(exitCode(["files", "smb://me:secret@nas/Share"]), usage, "a password in the URL")
        XCTAssertEqual(exitCode(["files", "smb://"]), usage)
        XCTAssertEqual(exitCode(["files", "https://h/dav?x=1"]), usage)
        XCTAssertEqual(exitCode(["files", "smb://nas/Share"]), CLIError.Code.unavailable.rawValue, "sent to cmds")
        XCTAssertEqual(exitCode(["files", "https://cloud.example.com/dav/"]), CLIError.Code.unavailable.rawValue)
    }
}
