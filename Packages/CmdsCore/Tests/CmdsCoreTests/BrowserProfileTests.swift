import XCTest
@testable import CmdsCore

final class BrowserProfileTests: XCTestCase {
    func testNamesAreTrimmedAndEmptyMeansShared() throws {
        XCTAssertEqual(try BrowserProfile.validated("  work "), "work")
        XCTAssertEqual(try BrowserProfile.validated("エージェントA"), "エージェントA")
        XCTAssertNil(try BrowserProfile.validated(""))
        XCTAssertNil(try BrowserProfile.validated(" \n"))
        XCTAssertNil(try BrowserProfile.validated(nil))
    }

    func testLongNamesAndControlCharactersAreRefused() {
        XCTAssertNoThrow(try BrowserProfile.validated(String(repeating: "x", count: BrowserProfile.maxLength)))
        XCTAssertThrowsError(try BrowserProfile.validated(String(repeating: "x", count: BrowserProfile.maxLength + 1)))
        XCTAssertThrowsError(try BrowserProfile.validated("a\u{7}b"))
        XCTAssertThrowsError(try BrowserProfile.validated("a\nb"))
    }

    func testPaneInfoCarriesTheProfileAndOlderAnswersDecode() throws {
        let info = PaneInfo(id: "p1", kind: .browser, title: "", focused: false, attention: false, profile: "work")
        let decoded = try JSONDecoder().decode(PaneInfo.self, from: JSONEncoder().encode(info))
        XCTAssertEqual(decoded.profile, "work")
        let old = #"{"id":"p1","kind":"browser","title":"","focused":false,"attention":false}"#
        XCTAssertNil(try JSONDecoder().decode(PaneInfo.self, from: Data(old.utf8)).profile)
        XCTAssertEqual(BrowserProfile.label(nil), "shared (default)")
        XCTAssertEqual(BrowserProfile.label("work"), "\"work\"")
    }

    func testChangesTellSharedFromSpaces() throws {
        XCTAssertNil(try BrowserProfile.change(""))
        XCTAssertEqual(try BrowserProfile.change(" a "), "a")
        XCTAssertThrowsError(try BrowserProfile.change("   "))
    }

    func testIdentifiersComeFromTheNameAlone() {
        let id = BrowserProfile.identifier(for: "work")
        XCTAssertEqual(id, BrowserProfile.identifier(for: "work"))
        XCTAssertNotEqual(id, BrowserProfile.identifier(for: "Work"))
        XCTAssertEqual(id.uuidString.dropFirst(14).first, "5")  // version 5
        XCTAssertTrue("89AB".contains(id.uuidString.dropFirst(19).first!))  // RFC 4122 variant
    }
}

final class BrowserProfileCatalogTests: XCTestCase {
    func testRenameKeepsTheStoreAndAnOldNameGetsANewOne() throws {
        var catalog = BrowserProfileCatalog(names: ["work"])
        let work = catalog.store(for: "work")
        XCTAssertEqual(work, BrowserProfile.identifier(for: "work"), "existing profiles keep their data")
        XCTAssertTrue(catalog.overrides.isEmpty)
        try catalog.rename("work", to: "client")
        XCTAssertEqual(catalog.names, ["client"])
        XCTAssertEqual(catalog.store(for: "client"), work, "renaming keeps the sign-ins")
        let again = catalog.store(for: "work")
        XCTAssertNotEqual(again, work, "a new profile with the old name never gets the renamed one's sign-ins")
        XCTAssertEqual(Set(catalog.overrides.keys), ["client", "work"])

        // Read back from the two files.
        let reloaded = BrowserProfileCatalog(names: catalog.names, overrides: catalog.overrides)
        XCTAssertEqual(reloaded, catalog)

        XCTAssertThrowsError(try catalog.rename("client", to: "work"), "the name is taken")
        XCTAssertThrowsError(try catalog.rename("nope", to: "x"))
        XCTAssertEqual(catalog.remove("client"), work)
        XCTAssertFalse(catalog.contains("client"))
    }
}
