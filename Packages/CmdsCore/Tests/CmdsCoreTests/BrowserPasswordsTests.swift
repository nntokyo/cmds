import XCTest
@testable import CmdsCore

final class BrowserPasswordsTests: XCTestCase {
    private func site(_ string: String) -> PasswordSite? { PasswordSite(url: URL(string: string)) }

    func testOnlyHTTPSAndLoopbackHTTP() {
        XCTAssertEqual(site("https://Example.com/login")?.origin, "https://example.com")
        XCTAssertEqual(site("https://example.com:8443/")?.origin, "https://example.com:8443")
        XCTAssertEqual(site("http://localhost:3000/a")?.display, "localhost:3000")
        XCTAssertEqual(site("http://127.0.0.1/")?.origin, "http://127.0.0.1")
        XCTAssertEqual(site("http://[::1]:8080/")?.origin, "http://[::1]:8080")
        XCTAssertNil(site("http://example.com/login"), "never for a page that sends the password unencrypted")
        XCTAssertNil(site("http://192.168.1.2/"), "a LAN address is not this Mac")
        XCTAssertNil(site("file:///tmp/a.html"))
        XCTAssertNil(site("about:blank"))
        XCTAssertNil(PasswordSite(url: nil))
    }

    func testSitesAreExactOrigins() {
        XCTAssertEqual(site("https://example.com/a"), site("https://example.com:443/b?c"))
        XCTAssertNotEqual(site("https://example.com/"), site("https://www.example.com/"))
        XCTAssertNotEqual(site("https://example.com/"), site("https://example.com:8443/"))
        XCTAssertNotEqual(site("https://example.com.evil.test/"), site("https://example.com/"))
        XCTAssertEqual(site("https://example.com/")?.port, 443)
    }

    func testCapturedPasswordIsChecked() throws {
        let site = try XCTUnwrap(site("https://example.com"))
        XCTAssertEqual(CapturedPassword(site: site, username: "  me@example.com \n", password: "pw")?.username, "me@example.com")
        XCTAssertNil(CapturedPassword(site: site, username: "me", password: ""))
        XCTAssertNil(CapturedPassword(site: site, username: "me", password: String(repeating: "x", count: 4097)))
        XCTAssertNil(CapturedPassword(site: site, username: String(repeating: "u", count: 513), password: "pw"))
        XCTAssertNil(CapturedPassword(site: site, username: "me", password: "a\0b"))
        XCTAssertNotNil(CapturedPassword(site: site, username: "", password: "pw"), "a password without a user name")
    }

    func testOffer() throws {
        let captured = try XCTUnwrap(CapturedPassword(site: try XCTUnwrap(site("https://example.com")), username: "me", password: "new"))
        XCTAssertEqual(BrowserPasswords.offer(captured, savedPassword: nil), .save)
        XCTAssertEqual(BrowserPasswords.offer(captured, savedPassword: "old"), .update)
        XCTAssertEqual(BrowserPasswords.offer(captured, savedPassword: "new"), .nothing)
    }

    func testTwoStepUsername() throws {
        let site = try XCTUnwrap(site("https://example.com"))
        let other = try XCTUnwrap(self.site("https://other.test"))
        let now = Date()
        let remembered = (site: site, name: "me", at: now.addingTimeInterval(-60))
        XCTAssertEqual(BrowserPasswords.username("", remembered: remembered, site: site, now: now), "me")
        XCTAssertEqual(BrowserPasswords.username("typed", remembered: remembered, site: site, now: now), "typed")
        XCTAssertEqual(BrowserPasswords.username("", remembered: remembered, site: other, now: now), "", "only the same site")
        XCTAssertEqual(BrowserPasswords.username("", remembered: (site, "me", now.addingTimeInterval(-601)), site: site, now: now), "")
    }

    func testScriptsOnlyTrustUserEventsUnlessTesting() {
        XCTAssertTrue(BrowserPasswords.captureScript().contains("e.isTrusted || false"))
        XCTAssertTrue(BrowserPasswords.captureScript(trustScripted: true).contains("e.isTrusted || true"))
        XCTAssertTrue(BrowserPasswords.fillScript.hasPrefix("if (location.origin !== origin) return { wrongSite: true };"))
    }
}
