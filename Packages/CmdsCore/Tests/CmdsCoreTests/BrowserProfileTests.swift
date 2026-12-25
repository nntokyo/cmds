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

    func testTemporaryNamesAreToldFromProfiles() throws {
        let name = BrowserProfile.newTemporaryName()
        XCTAssertTrue(BrowserProfile.isTemporary(name))
        XCTAssertNotEqual(name, BrowserProfile.newTemporaryName())
        XCTAssertEqual(try BrowserProfile.change(name), name, "carried like any name: tabs, the saved session")
        for other in [nil, "", "temporary", "temporary:", "temporary:work", "temporary:1234567", "temporary:123456789",
                      "temporary:1234567G", "Temporary:12345678", "x temporary:12345678"] {
            XCTAssertFalse(BrowserProfile.isTemporary(other), other ?? "nil")
        }
        XCTAssertThrowsError(try BrowserProfile.checkCanBeKept(name))
        XCTAssertNoThrow(try BrowserProfile.checkCanBeKept("temporary"))
    }

    func testAnUnknownNameMakesAProfileOnlyWhenWanted() throws {
        func ask(_ raw: String?, temporary: Bool = false, newProfile: Bool? = nil) throws -> String?? {
            try BrowserProfile.requested(raw, temporary: temporary, newProfile: newProfile) { $0 == "work" }
        }
        XCTAssertEqual(try ask(nil), .none)
        XCTAssertEqual(try ask(nil, newProfile: false), .none)
        XCTAssertEqual(try ask("", newProfile: false), .some(nil))
        XCTAssertEqual(try ask(" work ", newProfile: false), .some("work"))
        XCTAssertEqual(try ask("new"), .some("new"), "scripts and older clients go on as before")
        XCTAssertEqual(try ask("new", newProfile: true), .some("new"))
        XCTAssertThrowsError(try ask("new", newProfile: false)) { error in
            let message = (error as? RPCError)?.message ?? ""
            XCTAssertTrue(message.contains("temporary: true") && message.contains("newProfile: true"), message)
            XCTAssertFalse(message.contains("work"), "which profiles exist is not told here")
        }
        let temporary = try XCTUnwrap(try XCTUnwrap(try ask(nil, temporary: true, newProfile: false)))
        XCTAssertTrue(BrowserProfile.isTemporary(temporary))
        XCTAssertEqual(try ask(temporary, newProfile: false), .some(temporary), "a second page with the same data")
        XCTAssertThrowsError(try ask("work", temporary: true))
        XCTAssertThrowsError(try ask("", temporary: true))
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
        try catalog.rename("work", to: "client")
        XCTAssertEqual(catalog.names, ["client"])
        XCTAssertEqual(catalog.store(for: "client"), work, "renaming keeps the sign-ins")
        let again = catalog.store(for: "work")
        XCTAssertNotEqual(again, work, "a new profile with the old name never gets the renamed one's sign-ins")

        // Read back from the map (and the names list older versions keep).
        XCTAssertEqual(BrowserProfileCatalog(map: catalog.stores, names: catalog.names), catalog)

        XCTAssertThrowsError(try catalog.rename("client", to: "work"), "the name is taken")
        XCTAssertThrowsError(try catalog.rename("nope", to: "x"))
        XCTAssertEqual(catalog.remove("client"), work)
        XCTAssertFalse(catalog.contains("client"))
    }

    func testReadingBackNeverSharesAStore() {
        let work = BrowserProfile.identifier(for: "work")
        // A map that lost the old name's new store, with the names file still listing it: "work" must not get
        // "client"'s store (the renamed profile's sign-ins).
        let lost = BrowserProfileCatalog(map: ["client": work], names: ["client", "work"])
        XCTAssertEqual(lost.stores["client"], work)
        XCTAssertNotEqual(lost.stores["work"], work)
        // A map with one store twice: only one name keeps it.
        let twice = BrowserProfileCatalog(map: ["a": work, "b": work])
        XCTAssertEqual(Set(twice.stores.values).count, 2)
        // Names from an older version (no map) keep their identifiers.
        XCTAssertEqual(BrowserProfileCatalog(names: ["x"]).stores["x"], BrowserProfile.identifier(for: "x"))
    }
}
