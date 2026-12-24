import XCTest
@testable import CmdsCore

final class BrowserProfileFilesTests: XCTestCase {
    private var folder: URL!
    private var stores: URL { folder.appendingPathComponent("browser-profile-stores.json") }
    private var names: URL { folder.appendingPathComponent("browser-profiles.json") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-profiles-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stores.path)
        try FileManager.default.removeItem(at: folder)
    }

    private func load() -> BrowserProfileFiles { BrowserProfileFiles(stores: stores, names: names, now: Date(timeIntervalSince1970: 0)) }
    private func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    func testARenamedProfileFindsItsStoreAgain() throws {
        XCTAssertEqual(load().catalog, BrowserProfileCatalog())
        var catalog = BrowserProfileCatalog()
        let store = catalog.store(for: "old")
        try catalog.rename("old", to: "new")
        try load().save(catalog)
        let again = load()
        XCTAssertEqual(again.catalog.stores, ["new": store])
        XCTAssertEqual(again.problems, [])
        XCTAssertEqual(try files(), ["browser-profile-stores.json", "browser-profiles.json"])
    }

    /// #1306: the damaged list used to be read as empty, and the next save wrote over it.
    func testADamagedListIsKept() throws {
        let damaged = Data(#"{"new": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "#.utf8)
        try damaged.write(to: stores)
        try Data(#"["new"]"#.utf8).write(to: names)
        let loaded = load()
        XCTAssertTrue(loaded.canSaveStores)
        XCTAssertEqual(loaded.catalog.names, ["new"])
        XCTAssertEqual(loaded.problems.count, 1)
        var catalog = loaded.catalog
        _ = catalog.store(for: "another")
        try loaded.save(catalog)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("browser-profile-stores.json.corrupt-19700101T000000Z")), damaged)
        XCTAssertEqual(load().catalog, catalog)
        XCTAssertEqual(load().problems, [])
    }

    func testADamagedNamesFileLeavesTheStores() throws {
        let store = UUID()
        try JSONEncoder().encode(["work": store]).write(to: stores)
        try Data("[".utf8).write(to: names)
        let loaded = load()
        XCTAssertEqual(loaded.catalog.stores, ["work": store])
        XCTAssertEqual(loaded.problems.count, 1)
        XCTAssertEqual(try files(), ["browser-profile-stores.json", "browser-profiles.json.corrupt-19700101T000000Z"])
    }

    /// A list that cannot be read now may be fine: nothing is written over it.
    func testAListThatCannotBeReadIsNotSavedOver() throws {
        let store = UUID()
        try JSONEncoder().encode(["work": store]).write(to: stores)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: stores.path)
        let loaded = load()
        XCTAssertFalse(loaded.canSaveStores)
        XCTAssertEqual(loaded.problems.count, 1)
        var catalog = loaded.catalog
        _ = catalog.store(for: "another")
        try loaded.save(catalog)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stores.path)
        XCTAssertEqual(load().catalog.stores["work"], store)
        XCTAssertEqual(load().catalog.names, ["another", "work"])
    }
}
