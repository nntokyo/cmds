import CmdsCore
import XCTest

/// Network shares mounted for files panes (#499 part 1).
final class NetworkShareTests: XCTestCase {
    func testAddressesAreCheckedAndPasswordsRefused() throws {
        XCTAssertEqual(try NetworkShare.parse(" smb://nas.local/Projects ").absoluteString, "smb://nas.local/Projects")
        XCTAssertEqual(try NetworkShare.parse("SMB://me@nas/Share").absoluteString, "smb://me@nas/Share")
        XCTAssertEqual(try NetworkShare.parse("https://cloud.example.com/remote.php/dav/files/me/").scheme, "https")
        XCTAssertEqual(try NetworkShare.parse("afp://mac.local/Public").scheme, "afp")
        for bad in ["ftp://host/x", "smb://", "smb:///share", "smb://me:secret@nas/Share", "https://h/x?y=1",
                    "smb://nas/a\nb", "nas/share", "ssh://host/x"] {
            XCTAssertThrowsError(try NetworkShare.parse(bad), bad)
        }
        XCTAssertThrowsError(try NetworkShare.parse("smb://me:pw@nas/S")) { error in
            XCTAssertTrue("\(error)".contains("Keychain"), "says where the password goes")
        }
    }

    func testShareURLsAreNotSSHHosts() {
        XCTAssertTrue(NetworkShare.looksLikeShare("smb://nas/share"))
        XCTAssertTrue(NetworkShare.looksLikeShare("HTTPS://h/dav"))
        XCTAssertFalse(NetworkShare.looksLikeShare("host:/path"))
        XCTAssertFalse(NetworkShare.looksLikeShare("ssh://host/x"))
        XCTAssertThrowsError(try FileLocation.parse("smb://nas/share"))
        XCTAssertEqual(try FileLocation.parse("host:/tmp"), .remote(host: "host", path: "/tmp"))
    }

    func testMountURLAndSubpath() throws {
        let deep = try NetworkShare.parse("smb://nas/Projects/web/src")
        XCTAssertEqual(NetworkShare.mountURL(deep).absoluteString, "smb://nas/Projects")
        XCTAssertEqual(NetworkShare.subpath(of: deep), "web/src")
        let dav = try NetworkShare.parse("https://h/dav/files/")
        XCTAssertEqual(NetworkShare.mountURL(dav), dav)
        XCTAssertEqual(NetworkShare.subpath(of: dav), "")
    }

    func testRecentServersHaveNoDuplicatesAndAreCapped() throws {
        var list: [String] = []
        for index in 0..<12 { list = NetworkShare.recent(list, adding: try NetworkShare.parse("smb://nas\(index)/S")) }
        XCTAssertEqual(list.count, NetworkShare.maxRecent)
        XCTAssertEqual(list.first, "smb://nas11/S")
        list = NetworkShare.recent(list, adding: try NetworkShare.parse("smb://me@nas5/S"))
        XCTAssertEqual(list.first, "smb://me@nas5/S")
        XCTAssertEqual(list.filter { $0.contains("nas5") }.count, 1, "same server, another user: one entry")
        XCTAssertEqual(NetworkShare.displayName(try NetworkShare.parse("smb://me@nas/S")), "smb://nas/S")
    }

    /// From the security review: no way out of the share, no password in the user name, no echo of what was typed.
    func testNoEscapesOrHiddenPasswords() throws {
        for bad in ["smb://nas/share/../..", "smb://nas/share/%2e%2e/%2e%2e/etc", "smb://nas/../x", "https://h/./dav",
                    "smb://user%3Apw@nas/S"] {
            XCTAssertThrowsError(try NetworkShare.parse(bad), bad)
        }
        XCTAssertEqual(NetworkShare.serverName("smb://u:secret@nas/S"), "smb://nas")
        XCTAssertThrowsError(try FileLocation.parse("smb://u:secret@nas/S")) { error in
            XCTAssertFalse("\(error)".contains("secret"))
        }
        XCTAssertTrue(NetworkShare.isUnencrypted(try NetworkShare.parse("http://nas.local/dav")))
        XCTAssertFalse(NetworkShare.isUnencrypted(try NetworkShare.parse("https://h/dav")))
    }

    func testMountedSharesMatchByServerPortAndPath() throws {
        let share = try NetworkShare.parse("smb://NAS.local/Projects")
        XCTAssertTrue(NetworkShare.sameShare(URL(string: "smb://me@nas.local:445/projects")!, share), "SMB shares: any case, default port")
        XCTAssertFalse(NetworkShare.sameShare(URL(string: "smb://nas.local/Other")!, share))
        XCTAssertFalse(NetworkShare.sameShare(URL(string: "smb://nas.local:1445/Projects")!, share))
        let dav = try NetworkShare.parse("https://h/A/")
        XCTAssertFalse(NetworkShare.sameShare(URL(string: "https://h/a/")!, dav), "WebDAV paths are case-sensitive")
        XCTAssertTrue(NetworkShare.sameShare(URL(string: "https://h:443/A")!, dav))
    }
}
