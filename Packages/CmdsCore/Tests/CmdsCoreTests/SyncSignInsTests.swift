import XCTest
@testable import CmdsCore

final class SyncSignInsTests: XCTestCase {
    let codec = SyncCodec()

    func testMessagesRoundTripAndCarryNoPassword() throws {
        let site = try XCTUnwrap(PasswordSite(scheme: "https", host: "example.com", port: 443))
        let passwords = SyncSignIns.passwords([(site, "ann", Date(timeIntervalSince1970: 1_700_000_000))])
        XCTAssertEqual(passwords, [SyncSavedPassword(site: "https://example.com", username: "ann", modified: Date(timeIntervalSince1970: 1_700_000_000))])
        let message = ServerMessage.signIns(.init(id: "r1", passwords: passwords,
                                                  profiles: [.init(name: nil, panes: [], chosenBy: 0), .init(name: "work", panes: ["api › Browser"], chosenBy: 1)],
                                                  workspaces: [.init(id: "w1", title: "api", choice: "work"), .init(id: "w2", title: "web", choice: nil)]))
        let data = try codec.encode(message)
        XCTAssertEqual(codec.peekType(data), "signIns")
        XCTAssertEqual(try codec.decodeServerMessage(data), message)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).lowercased().contains("password\":\""), "no password field")
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("1700000000"), "dates in seconds since 1970")

        for client in [ClientMessage.requestSignIns(.init(id: "r1")),
                       .signInAction(.init(id: "a1", action: "deletePassword", site: "https://example.com", username: "ann")),
                       .signInAction(.init(id: "a2", action: "chooseProfile", profile: "", workspace: "w1"))] {
            XCTAssertEqual(try codec.decodeClientMessage(try codec.encode(client)), client)
        }
        let result = ServerMessage.signInActionResult(.init(id: "a1", ok: false, message: "nope"))
        XCTAssertEqual(try codec.decodeServerMessage(try codec.encode(result)), result)
    }

    func testChoice() throws {
        XCTAssertNil(try SyncSignIns.choice(nil) as String??)
        XCTAssertEqual(try SyncSignIns.choice(""), .some(nil))
        XCTAssertEqual(try SyncSignIns.choice(" work "), .some("work"))
        XCTAssertThrowsError(try SyncSignIns.choice("   "))
        XCTAssertThrowsError(try SyncSignIns.choice(String(repeating: "x", count: 65)))
    }
}
