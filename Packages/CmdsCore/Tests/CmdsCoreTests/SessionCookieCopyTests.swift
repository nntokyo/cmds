import CryptoKit
import XCTest
@testable import CmdsCore

final class SessionCookieCopyTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = SymmetricKey(size: .bits256)

    private func identity(_ name: String, store: UUID? = nil) -> SessionCookieCopy.Identity {
        .init(store: store, name: name, domain: "example.com", path: "/")
    }

    private func copy(_ reason: SessionCookieCopy.Reason = .update, names: [String] = ["sid"], created: Date? = nil,
                      earlier: [SessionCookieCopy.Identity: Date] = [:]) -> SessionCookieCopy {
        SessionCookieCopy(header: .init(reason: reason, build: "205", created: created ?? start),
                          found: names.map { (identity($0), Data("secret-\($0)".utf8)) }, earlier: earlier)
    }

    private func refusal(_ body: () throws -> some Any) -> SessionCookieCopy.Refusal? {
        do { _ = try body(); return nil } catch { return error as? SessionCookieCopy.Refusal }
    }

    func testOpensWithItsKeyAndHidesNamesAndValues() throws {
        let store = UUID()
        let copy = SessionCookieCopy(header: .init(reason: .quit, build: "205", created: start),
                                     found: [(identity("sid", store: store), Data("secret".utf8))], earlier: [:])
        let file = try copy.sealed(with: key)
        XCTAssertEqual(try SessionCookieCopy(file: file, key: key), copy)
        XCTAssertEqual(try SessionCookieCopy.header(of: file), copy.header)
        for text in ["secret", "sid", "example.com", store.uuidString] {
            XCTAssertNil(file.range(of: Data(text.utf8)), "\(text) can be read in the file")
        }
    }

    func testAnotherKeyOrAnyChangedByteIsRefused() throws {
        let file = try copy().sealed(with: key)
        XCTAssertEqual(refusal { try SessionCookieCopy(file: file, key: SymmetricKey(size: .bits256)) }, .notAuthentic)
        for index in file.indices {
            var changed = file
            changed[index] ^= 1
            XCTAssertNotNil(refusal { try SessionCookieCopy(file: changed, key: key) }, "byte \(index)")
        }
        // The header of another copy, such as a later time, cannot be put before these cookies.
        let later = try copy(created: start + 5000).sealed(with: key)
        let laterEnd = try XCTUnwrap(later.range(of: Data("}\n".utf8)))
        let ownEnd = try XCTUnwrap(file.range(of: Data("}\n".utf8)))
        XCTAssertEqual(refusal { try SessionCookieCopy(file: later[..<laterEnd.upperBound] + file[ownEnd.upperBound...], key: key) }, .notAuthentic)
    }

    func testWhatIsNotACopy() {
        for file in [Data(), Data("cmds session cookies 1\n".utf8), Data("cmds session cookies 2\n{}\n".utf8), Data("x".utf8),
                     Data(count: SessionCookieCopy.maximumSize + 1)] {
            XCTAssertEqual(refusal { try SessionCookieCopy(file: file, key: key) }, .notACopy)
        }
    }

    func testAnUpdateCopyIsForAnotherBuildWithinTheHour() throws {
        let copy = copy(.update)
        XCTAssertEqual(try copy.usable(now: start + 5, build: "206", keepsAfterQuit: false).count, 1)
        XCTAssertEqual(try copy.usable(now: start + 3599, build: "204", keepsAfterQuit: false).count, 1)
        XCTAssertEqual(refusal { try copy.usable(now: start + 3600, build: "206", keepsAfterQuit: true) }, .tooOld)
        XCTAssertEqual(refusal { try copy.usable(now: start + 5, build: "205", keepsAfterQuit: true) }, .notUpdated)
        XCTAssertEqual(refusal { try copy.usable(now: start - 61, build: "206", keepsAfterQuit: true) }, .fromTheFuture)
    }

    func testAQuitCopyNeedsTheChoiceStillMade() throws {
        let copy = copy(.quit)
        XCTAssertEqual(try copy.usable(now: start + 5, build: "205", keepsAfterQuit: true).count, 1)
        XCTAssertEqual(refusal { try copy.usable(now: start + 5, build: "205", keepsAfterQuit: false) }, .notChosen)
        XCTAssertEqual(refusal { try copy.usable(now: start + 3 * 86400, build: "205", keepsAfterQuit: true) }, .tooOld)
    }

    /// However often cmds restarts, a cookie is kept for 7 days from the first copy on; another one starts anew.
    func testNoCookieIsKeptWithoutAnEnd() throws {
        var earlier: [SessionCookieCopy.Identity: Date] = [:]
        var now = start
        for day in 0..<7 {
            now = start + Double(day) * 86400
            let kept = try copy(.quit, created: now, earlier: earlier).usable(now: now + 60, build: "205", keepsAfterQuit: true)
            XCTAssertEqual(kept.map(\.firstKept), [start], "day \(day)")
            earlier = Dictionary(uniqueKeysWithValues: kept.map { ($0.identity, $0.firstKept) })
        }
        now = start + 7 * 86400
        let last = copy(.quit, names: ["sid", "new"], created: now, earlier: earlier)
        XCTAssertEqual(last.cookies.map(\.identity.name), ["new"])
        // Written just before the end, opened after it.
        let late = copy(.quit, created: now - 60, earlier: earlier)
        XCTAssertEqual(late.cookies.count, 1)
        XCTAssertEqual(try late.usable(now: now + 60, build: "205", keepsAfterQuit: true), [])
    }

    func testOnlyUndatedCookiesOfHttpsBelong() {
        XCTAssertTrue(SessionCookieCopy.belongs(isSessionOnly: true, isSecure: true))
        XCTAssertFalse(SessionCookieCopy.belongs(isSessionOnly: false, isSecure: true))
        XCTAssertFalse(SessionCookieCopy.belongs(isSessionOnly: true, isSecure: false))
    }
}
