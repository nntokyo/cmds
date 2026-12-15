import XCTest
@testable import CmdsCore

/// The folder trust question after an account switch (#775): which screen it is, and which accounts trust a folder.
final class ClaudeFolderTrustTests: XCTestCase {
    /// Claude Code 2.1's question, as drawn in a pane.
    private let screen = """
    ────────────────────────────────────────────────
     Accessing workspace:

     /Users/me/Source/app

     Quick safety check: Is this a project you created or one you trust? (Like your own code, a well-known open
     source project, or work from your team). If not, take a moment to review what's in this folder first.

     Claude Code'll be able to read, edit, and execute files here.

     ❯ 1. Yes, I trust this folder
       2. No, exit

     Enter to confirm · Esc to cancel
    """

    func testQuestionAndFolder() {
        XCTAssertEqual(ClaudeFolderTrust.question(screen: screen), "/Users/me/Source/app")
        XCTAssertTrue(ClaudeFolderTrust.names("/Users/me/Source/app", folder: "/Users/me/Source/app/", home: "/Users/me"))
        XCTAssertTrue(ClaudeFolderTrust.names("~/Source/app", folder: "/Users/me/Source/app", home: "/Users/me"))
        XCTAssertFalse(ClaudeFolderTrust.names("/Users/me/Source/app", folder: "/Users/me/Source/other", home: "/Users/me"))
    }

    /// A long path wraps in a narrow pane; a path under the home folder may be shown with `~`.
    func testWrappedAndHomePaths() {
        let wrapped = screen.replacingOccurrences(of: " /Users/me/Source/app\n", with: " /Users/me/Source/a-very-lo\n ng-name/app\n")
        XCTAssertEqual(ClaudeFolderTrust.question(screen: wrapped), "/Users/me/Source/a-very-long-name/app")
        let tilde = screen.replacingOccurrences(of: " /Users/me/Source/app\n", with: " ~/Source/app\n")
        XCTAssertEqual(ClaudeFolderTrust.question(screen: tilde), "~/Source/app")
        // The title scrolled off: not the question.
        XCTAssertNil(ClaudeFolderTrust.question(screen: screen.replacingOccurrences(of: "Accessing workspace:", with: "")))
    }

    /// "No" selected, another question, or a permission prompt: not the trust question to answer.
    func testOtherScreensAreNotTheQuestion() {
        XCTAssertNil(ClaudeFolderTrust.question(screen: screen.replacingOccurrences(of: "❯ 1. Yes", with: "  1. Yes")
            .replacingOccurrences(of: "  2. No", with: "❯ 2. No")))
        XCTAssertNil(ClaudeFolderTrust.question(screen: """
         Do you want to make this edit to app.swift?
         ❯ 1. Yes
           2. Yes, allow all edits during this session
           3. No
        """))
        XCTAssertNil(ClaudeFolderTrust.question(screen: "❯ 1. Yes, I trust this folder"))
    }

    func testTrustUnderAccounts() throws {
        let home = NSTemporaryDirectory() + "trust-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        let fm = FileManager.default
        try fm.createDirectory(atPath: home + "/.claude-a", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/.claude-b", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/.claude", withIntermediateDirectories: true)
        func write(_ file: String, _ projects: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: ["projects": projects]).write(to: URL(fileURLWithPath: file))
        }
        try write(home + "/.claude-a/.claude.json", [home + "/Source": ["hasTrustDialogAccepted": true],
                                                     home + "/Other": ["hasTrustDialogAccepted": false]])
        try write(home + "/.claude-b/.claude.json", [home + "/Source/app": ["hasTrustDialogAccepted": false]])
        // The default account's file of a plain `claude` is ~/.claude.json.
        try write(home + "/.claude.json", [home + "/Plain": ["hasTrustDialogAccepted": true]])

        // A trusted folder trusts the folders inside it; not its neighbours, nor one only listed.
        XCTAssertTrue(ClaudeFolderTrust.trusts(folder: home + "/Source/app", configDir: "~/.claude-a", home: home))
        XCTAssertFalse(ClaudeFolderTrust.trusts(folder: home + "/Sourcery", configDir: "~/.claude-a", home: home))
        XCTAssertFalse(ClaudeFolderTrust.trusts(folder: home + "/Other", configDir: "~/.claude-a", home: home))
        XCTAssertFalse(ClaudeFolderTrust.trusts(folder: home + "/Source/app", configDir: "~/.claude-b", home: home))
        XCTAssertTrue(ClaudeFolderTrust.trusts(folder: home + "/Plain/x", configDir: "~/.claude", home: home))
        // A plain `claude` reads ~/.claude.json, never ~/.claude/.claude.json.
        try write(home + "/.claude/.claude.json", [home + "/Stale": ["hasTrustDialogAccepted": true]])
        XCTAssertFalse(ClaudeFolderTrust.trusts(folder: home + "/Stale", configDir: "~/.claude", home: home))
        // A missing file trusts nothing.
        XCTAssertFalse(ClaudeFolderTrust.trusts(folder: home + "/Source", configDir: "~/.claude-none", home: home))

        let dirs = ["~/.claude-a", "~/.claude-b", "~/.claude"]
        XCTAssertTrue(ClaudeFolderTrust.trustedElsewhere(folder: home + "/Source/app", configDirs: dirs,
                                                         except: "~/.claude-b", home: home))
        // Only the account itself trusts it: nothing elsewhere.
        XCTAssertFalse(ClaudeFolderTrust.trustedElsewhere(folder: home + "/Source/app", configDirs: dirs,
                                                          except: "~/.claude-a", home: home))
        XCTAssertFalse(ClaudeFolderTrust.trustedElsewhere(folder: home + "/Unknown", configDirs: dirs,
                                                          except: "~/.claude-b", home: home))
        // The default account listed twice (as itself and as an account at ~/.claude) is still the account itself.
        XCTAssertFalse(ClaudeFolderTrust.trustedElsewhere(folder: home + "/Plain", configDirs: ["~/.claude", home + "/.claude"],
                                                          except: "~/.claude", home: home))
    }

    /// The screen Claude Code shows when it resumes a session another account started (#787).
    func testOtherAccountQuestion() {
        let screen = """
            ▔▔▔▔▔▔▔▔▔▔
              This session belongs to another account

              Started as    another account
              Logged in as  someone@example.com (Team)

              ❯ Exit Claude Code
                Change login
                Copy to someone@example.com (Team) and continue

              enter to confirm · esc to exit
            """
        XCTAssertTrue(ClaudeFolderTrust.otherAccountQuestion(screen: screen))
        XCTAssertTrue(ClaudeFolderTrust.otherAccountQuestion(screen: screen.replacingOccurrences(of: "❯ Exit", with: "  Exit")
            .replacingOccurrences(of: "  Change login", with: "❯ Change login")))
        // Only the question, not the words in a conversation or a finished choice.
        XCTAssertFalse(ClaudeFolderTrust.otherAccountQuestion(screen: "> why does it say This session belongs to another account?"))
        XCTAssertFalse(ClaudeFolderTrust.otherAccountQuestion(screen: screen.replacingOccurrences(of: "❯ ", with: "  ")))
        // The title in a quoted sentence with the option further away, as in a diff or a reply.
        XCTAssertFalse(ClaudeFolderTrust.otherAccountQuestion(screen: "+ \"This session belongs to another account\"\n" + String(repeating: "x\n", count: 12) + "❯ Exit Claude Code"))
    }
}
