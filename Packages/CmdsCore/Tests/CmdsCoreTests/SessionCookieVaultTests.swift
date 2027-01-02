import XCTest
@testable import CmdsCore

final class SessionCookieVaultTests: XCTestCase {
    /// A Keychain in memory that can refuse.
    private final class Keychain: SessionCookieKeychain, @unchecked Sendable {
        var items: [String: [String: Data]] = [:]
        var refusesWrites = false, refusesDeletes = false, unreadable = false
        /// Services whose item another program made: it can be written but not read.
        var foreign: Set<String> = []
        var onRead: (() -> Void)?, onWrite: (() -> Void)?

        func read(_ service: String, _ account: String) -> SessionCookieKeychainAnswer {
            onRead?()
            return unreadable || foreign.contains(service) ? .unreadable : items[service]?[account].map { .found($0) } ?? .missing
        }

        func write(_ service: String, _ account: String, _ data: Data) -> Bool {
            if refusesWrites { return false }
            items[service, default: [:]][account] = data
            onWrite?()
            return true
        }

        func delete(_ service: String, _ account: String) -> Bool {
            if refusesDeletes { return false }
            items[service]?[account] = nil
            return true
        }

        func deleteAll(_ service: String) -> Bool {
            if refusesDeletes { return false }
            items[service] = nil
            foreign.remove(service)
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
        XCTAssertEqual(vault.take(build: "1") { .always }.map(\.identity.name), ["sid"])
        XCTAssertFalse(vault.hasCopy)
        XCTAssertEqual(keychain.keys, 0)
        try old.write(to: file)
        XCTAssertEqual(vault.take(build: "1") { .always }, [], "an old file put back has no key any more")
        XCTAssertFalse(vault.hasCopy)
    }

    private func copy(value: String?) -> SessionCookieCopy {
        SessionCookieCopy(header: .init(reason: .quit, build: "1"),
                          found: value.map { [(.init(store: nil, name: "sid", domain: "example.com", path: "/"), Data($0.utf8))] } ?? [], earlier: [:])
    }

    private var newFile: URL { directory.appendingPathComponent("copy.new") }

    /// At a logout the copy is made once more after the administrator dialog (#1463).
    func testASecondCopyOfOneQuitTakesThePlaceOfTheFirst() throws {
        vault.write(copy(value: "first"))
        vault.write(copy(value: "renewed"), replacing: true)
        XCTAssertEqual(keychain.keys, 1)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["copy"])
        XCTAssertEqual(vault.take(build: "1") { .always }.map(\.properties), [Data("renewed".utf8)])
        XCTAssertFalse(vault.hasCopy)
        XCTAssertEqual(keychain.keys, 0)
    }

    func testTheFirstCopyStaysWhenTheSecondFailsOrIsEmpty() throws {
        let first = [Data("first".utf8)]
        vault.write(copy(value: "first"))
        keychain.refusesWrites = true
        vault.write(copy(value: "renewed"), replacing: true)
        keychain.refusesWrites = false
        XCTAssertEqual(vault.take(build: "1") { .always }.map(\.properties), first, "the key was refused")

        vault.write(copy(value: "first"))
        vault.write(copy(value: nil), replacing: true)
        XCTAssertEqual(vault.take(build: "1") { .always }.map(\.properties), first, "no cookies")

        vault.write(copy(value: "first"))
        let newFile = newFile
        keychain.onWrite = { try? Data("other".utf8).write(to: newFile) }
        vault.write(copy(value: "renewed"), replacing: true)
        keychain.onWrite = nil
        XCTAssertEqual(keychain.keys, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: newFile.path))
        XCTAssertEqual(vault.take(build: "1") { .always }.map(\.properties), first, "the file was not written")
    }

    /// cmds is ended while the second copy is written: its key and a part of its file are there.
    func testAnUnfinishedSecondCopyIsDeletedAndNotUsed() throws {
        vault.write(copy(value: "first"))
        keychain.items[try XCTUnwrap(keychain.items.keys.first)]?["second"] = Data("key".utf8)
        try Data("part".utf8).write(to: newFile)
        XCTAssertEqual(vault.take(build: "1") { .always }.map(\.properties), [Data("first".utf8)])
        XCTAssertFalse(vault.hasCopy)
        XCTAssertEqual(keychain.keys, 0)

        try Data("part".utf8).write(to: newFile)
        XCTAssertTrue(vault.hasCopy, "the launch looks for it")
        vault.discardFile()
        XCTAssertFalse(vault.hasCopy)
    }

    func testNothingIsGivenWhenTheCopyCannotBeDeleted() {
        vault.write(copy())
        keychain.refusesDeletes = true
        XCTAssertEqual(vault.take(build: "1") { .always }, [])
    }

    func testACopyThatMayNotBeUsedIsDeletedToo() {
        for choice in [SessionCookieVault.Choice.never, .afterUpdates, nil] {
            vault.write(copy())
            XCTAssertEqual(vault.take(build: "1") { choice }, [])
            XCTAssertFalse(vault.hasCopy)
            XCTAssertEqual(keychain.keys, 0)
        }
        vault.write(copy(.update))
        XCTAssertEqual(vault.take(build: "2") { .afterUpdates }.count, 1, "another build after an update")
    }

    func testAFailedWriteLeavesNoFileAndNoKey() throws {
        keychain.refusesWrites = true
        vault.write(copy())
        XCTAssertFalse(vault.hasCopy)
        keychain.refusesWrites = false
        // Something lies in the place of the copy once the key is saved: the copy is never written over it.
        let file = file
        keychain.onWrite = { try? Data("other".utf8).write(to: file) }
        vault.write(copy())
        XCTAssertEqual(keychain.keys, 0)
        XCTAssertFalse(vault.hasCopy)
    }

    func testTheFileIsGoneBeforeTheKeychainIsAsked() {
        vault.write(copy())
        let vault = vault!
        var asked = 0
        keychain.onRead = {
            asked += 1
            XCTAssertFalse(vault.hasCopy, "a Keychain that never answers leaves no copy")
        }
        XCTAssertEqual(vault.take(build: "1") { XCTAssertFalse(vault.hasCopy); return .always }.count, 1)
        XCTAssertEqual(asked, 1)
    }

    func testAChoiceThatIsGoneIsNotTheUsualOne() {
        XCTAssertTrue(vault.setChoice(.never))
        keychain.items = [:]
        XCTAssertNil(vault.choice(), "deleted by another program")
        XCTAssertTrue(vault.setChoice(.afterUpdates))
        XCTAssertEqual(vault.choice(), .afterUpdates)
    }

    func testChoosingAgainReplacesAnotherProgramsItem() {
        XCTAssertTrue(vault.setChoice(.never))
        keychain.foreign = Set(keychain.items.keys)
        XCTAssertNil(vault.choice())
        XCTAssertTrue(vault.setChoice(.afterUpdates))
        XCTAssertEqual(vault.choice(), .afterUpdates)
        keychain.foreign = Set(keychain.items.keys)
        keychain.refusesDeletes = true
        XCTAssertFalse(vault.setChoice(.always), "a choice cmds cannot read is not saved")
        XCTAssertNil(vault.choice())
    }

    func testADiscardedFileIsNotUsed() {
        vault.write(copy())
        vault.discardFile()
        XCTAssertFalse(vault.hasCopy)
        XCTAssertEqual(vault.take(build: "1") { .always }, [])
        XCTAssertEqual(keychain.keys, 0)
    }

    func testOnlyOneHoldsTheFolder() throws {
        let first = try XCTUnwrap(vault.lock())
        XCTAssertNil(vault.lock())
        close(first)
        let again = try XCTUnwrap(vault.lock())
        close(again)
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
