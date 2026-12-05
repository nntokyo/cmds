import XCTest
@testable import CmdsCore

final class PasswordTransferTests: XCTestCase {
    func testChromeAndSafariFiles() throws {
        let chrome = "name,url,username,password,note\r\nexample.com,https://example.com/login,alice,\"p,a\"\"ss\",\r\n"
            + "dev,http://localhost:3000/,bob,secret,\n"
            + "insecure,http://example.org/,carol,x,\n"
            + "app,android://abc@com.example/,dave,y,\n"
            + "nopass,https://example.net/,erin,,\n"
        let parsed = try PasswordCSV.parse(chrome)
        XCTAssertEqual(parsed.records.map(\.site.origin), ["https://example.com", "http://localhost:3000"])
        XCTAssertEqual(parsed.records.first?.username, "alice")
        XCTAssertEqual(parsed.records.first?.password, "p,a\"ss")
        XCTAssertEqual(parsed.skipped, 3, "http on the internet, an app link and an empty password")

        let safari = "\u{FEFF}Title,URL,Username,Password,Notes,OTPAuth\n\"Ex\",https://Example.com:8443/,a@b.c,\"multi\nline\",,\n"
        let fromSafari = try PasswordCSV.parse(safari)
        XCTAssertEqual(fromSafari.records, [PasswordRecord(site: PasswordSite(scheme: "https", host: "example.com", port: 8443)!,
                                                           username: "a@b.c", password: "multi\nline")])
        let bitwarden = try PasswordCSV.parse("folder,favorite,type,name,login_uri,login_username,login_password\n,,login,x,https://x.dev,u,p\n")
        XCTAssertEqual(bitwarden.records.map(\.username), ["u"])
    }

    func testLaterDuplicateWinsAndBadFilesAreRefused() throws {
        let parsed = try PasswordCSV.parse("url,username,password\nhttps://a.dev,u,one\nhttps://a.dev/x,u,two\n")
        XCTAssertEqual(parsed.records.map(\.password), ["two"])
        let many = "url,username,password\n" + (0..<(PasswordCSV.maxRows + 5)).map { "https://s\($0).dev,u,p\n" }.joined()
        let capped = try PasswordCSV.parse(many)
        XCTAssertEqual(capped.records.count, PasswordCSV.maxRows)
        XCTAssertEqual(capped.truncated, 5)
        XCTAssertThrowsError(try PasswordCSV.parse("name,note\nx,y\n"))
        XCTAssertThrowsError(try PasswordCSV.parse(""))
    }

    func testExportReadsBack() throws {
        let records = [PasswordRecord(site: PasswordSite(scheme: "https", host: "a.dev", port: 443)!, username: "u,1", password: "=\"x\"\ny"),
                       PasswordRecord(site: PasswordSite(scheme: "http", host: "localhost", port: 3000)!, username: "", password: "p")]
        let text = PasswordCSV.export(records)
        XCTAssertTrue(text.hasPrefix("name,url,username,password,note\n"))
        XCTAssertEqual(try PasswordCSV.parse(text).records, records)
    }

    func testGeneratedPasswords() {
        var seen = Set<String>()
        for _ in 0..<200 {
            let password = PasswordGenerator.make()
            XCTAssertEqual(password.count, 20)
            let groups = password.split(separator: "-")
            XCTAssertEqual(groups.map(\.count), [6, 6, 6])
            XCTAssertTrue(password.contains(where: \.isUppercase), password)
            XCTAssertTrue(password.contains(where: \.isNumber), password)
            seen.insert(password)
        }
        XCTAssertEqual(seen.count, 200)
    }
}
