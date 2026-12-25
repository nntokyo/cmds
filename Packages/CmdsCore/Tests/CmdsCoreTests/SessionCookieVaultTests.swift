import XCTest
@testable import CmdsCore

final class SessionCookieVaultTests: XCTestCase {
    /// A Keychain in memory that can refuse.
    private final class Keychain: SessionCookieKeychain, @unchecked Sendable {
        var items: [String: [String: Data]] = [:]
        var refusesWrites = false, refusesDeletes = false, unreadable = false

        func read(_ service: String, _ account: String) -> SessionCookieKeychainAnswer {
            unreadable ? .unreadable : items[service]?[account].map { .found($0) } ?? .missing
        }

        func write(_ service: String, _ account: String, _ data: Data) -> Bool {
            if refusesWrites { return false }
            items[service, default: [:]][account] = data
            return true
        }

        func deleteAll(_ service: String) -> Bool {
            if refusesDeletes { return false }
            items[service] = nil
            return true
        }

        var keys: Int { items.filter { $0.key.contains("sign-in copy") }.reduce(0) { $0 + $1.value.count } }
    }

    private var directory: URL!
    private var keychain: Keychain!
    private var vault: SessionCookieVault!
    private var file: URL { directory.appendingPathComponent("copy") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("vault-\(UUID().uuidString)")
        keychain = Keychain()
        vault = SessionCookieVault(directory: directory, namespace: "test", keychain: keychain)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    private func copy(_ reason: SessionCookieCopy.Reason = .quit) -> SessionCookieCopy {
        SessionCookieCopy(header: .init(reason: reason, build: "1"),
                          found: [(.init(store: nil, name: "sid", domain: "example.com", path: "/"), Data("secret".utf8))], earlier: [:])
    }

    func testACopyIsUsedOnceAndLeavesNothing() throws {
        vault.write(copy())
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(keychain.keys, 1)
        let old = try Data(contentsOf: file)
        XCTAssertEqual(vault.take(build: "1", choice: .always).map(\.identity.name), ["sid"])
        XCTAssertFalse(vault.hasCopy)
        XCTAssertEqual(keychain.keys, 0)
        try old.write(to: file)
        XCTAssertEqual(vault.take(build: "1", choice: .always), [], "an old file put back has no key any more")
        XCTAssertFalse(vault.hasCopy)
    }

    func testNothingIsGivenWhenTheCopyCannotBeDeleted() {
        vault.write(copy())
        keychain.refusesDeletes = true
        XCTAssertEqual(vault.take(build: "1", choice: .always), [])
    }

    func testACopyThatMayNotBeUsedIsDeletedToo() {
        for choice in [SessionCookieVault.Choice.never, .afterUpdates, nil] {
            vault.write(copy())
            XCTAssertEqual(vault.take(build: "1", choice: choice), [])
            XCTAssertFalse(vault.hasCopy)
            XCTAssertEqual(keychain.keys, 0)
        }
        vault.write(copy(.update))
        XCTAssertEqual(vault.take(build: "2", choice: .afterUpdates).count, 1, "another build after an update")
    }

    func testAFailedWriteLeavesNoFileAndNoKey() throws {
        keychain.refusesWrites = true
        vault.write(copy())
        XCTAssertFalse(vault.hasCopy)
        keychain.refusesWrites = false
        // A file in the place of the folder: the copy cannot be written.
        try? FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        vault.write(copy())
        XCTAssertEqual(keychain.keys, 0)
    }

    func testTheChoice() {
        XCTAssertEqual(vault.choice(), .afterUpdates, "nobody chose")
        XCTAssertTrue(vault.setChoice(.never))
        XCTAssertEqual(vault.choice(), .never)
        keychain.refusesWrites = true
        XCTAssertFalse(vault.setChoice(.afterUpdates))
        XCTAssertEqual(vault.choice(), .never, "a choice that was not saved changes nothing")
        keychain.refusesWrites = false
        keychain.unreadable = true
        XCTAssertNil(vault.choice(), "unreadable is no choice, not the usual one")
    }

    func testTurningItOffEndsACopy() {
        vault.write(copy())
        XCTAssertTrue(vault.setChoice(.never))
        XCTAssertFalse(vault.hasCopy)
        XCTAssertEqual(keychain.keys, 0)
        keychain.refusesDeletes = true
        XCTAssertFalse(vault.setChoice(.afterUpdates), "a copy that may still be there")
        XCTAssertEqual(vault.choice(), .never)
    }
}
