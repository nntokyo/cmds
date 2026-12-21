import XCTest
@testable import CmdsCore

final class ClaudeAccountLookupTests: XCTestCase {
    func testLooksAgainOnlyWhenSomethingChanged() {
        var lookup = ClaudeAccountLookup()
        var calls = 0
        let find: (String, [ClaudeAccount]) -> String? = { dir, accounts in
            calls += 1
            return accounts.first { $0.configDir == dir }?.name
        }
        var accounts = [ClaudeAccount(name: "work", configDir: "/tmp/work")]
        XCTAssertEqual(lookup.name(forConfigDir: "/tmp/work", in: accounts, now: 100, find: find), "work")
        XCTAssertEqual(lookup.name(forConfigDir: "/tmp/work", in: accounts, now: 101, find: find), "work")
        XCTAssertEqual(calls, 1)
        // Another directory, a renamed account, an account moved to another folder, a new account.
        XCTAssertNil(lookup.name(forConfigDir: "", in: accounts, now: 102, find: find))
        XCTAssertEqual(calls, 2)
        accounts[0].name = "job"
        XCTAssertNil(lookup.name(forConfigDir: "", in: accounts, now: 103, find: find))
        XCTAssertEqual(calls, 3)
        accounts[0].configDir = ""
        XCTAssertEqual(lookup.name(forConfigDir: "", in: accounts, now: 104, find: find), "job")
        accounts.append(ClaudeAccount(name: "home", configDir: "/tmp/home"))
        XCTAssertEqual(lookup.name(forConfigDir: "", in: accounts, now: 105, find: find), "job")
        XCTAssertEqual(calls, 5)
        // An account's limit (or anything but its name and folder) changing is no reason to look again.
        accounts[1].limit = nil
        XCTAssertEqual(lookup.name(forConfigDir: "", in: accounts, now: 106, find: find), "job")
        XCTAssertEqual(calls, 5)
        // After `keptFor` (a symbolic link may have changed on disk), or a clock that went back.
        let later = 105 + ClaudeAccountLookup.keptFor
        XCTAssertEqual(lookup.name(forConfigDir: "", in: accounts, now: later, find: find), "job")
        XCTAssertEqual(calls, 6)
        XCTAssertEqual(lookup.name(forConfigDir: "", in: accounts, now: 1, find: find), "job")
        XCTAssertEqual(calls, 7)
    }

    func testExpandedPathIsKeptForTheSameFolder() {
        var lookup = ClaudeAccountLookup()
        var calls = 0
        let expand: (String) -> String = { calls += 1; return "/home/" + $0 }
        XCTAssertEqual(lookup.expandedPath("a", now: 10, expand: expand), "/home/a")
        XCTAssertEqual(lookup.expandedPath("a", now: 11, expand: expand), "/home/a")
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(lookup.expandedPath("b", now: 12, expand: expand), "/home/b")
        XCTAssertEqual(lookup.expandedPath("b", now: 12 + ClaudeAccountLookup.keptFor, expand: expand), "/home/b")
        XCTAssertEqual(calls, 3)
        // The default: `ClaudeAccounts.expandedPath`.
        XCTAssertEqual(lookup.expandedPath("~/x", now: 100), ClaudeAccounts.expandedPath("~/x"))
    }
}
