import Foundation
import XCTest
@testable import CmdsCore

/// Workspace profiles and the shared-sign-in warning.
final class SharedSignInTests: XCTestCase {
    func testWorkspaceProfileNames() {
        let notes = WorkspaceProfile.name(folder: "/Users/me/Source/project/NN/notes", title: "x", home: "/Users/me")
        XCTAssertTrue(notes.hasPrefix("notes · "), notes)
        XCTAssertEqual(notes, WorkspaceProfile.name(folder: "/Users/me/Source/project/NN/notes/", title: "y", home: "/Users/me"),
                       "the folder decides, not the title")
        XCTAssertNotEqual(WorkspaceProfile.name(folder: "/a/app", title: "", home: "/h"),
                          WorkspaceProfile.name(folder: "/b/app", title: "", home: "/h"), "two projects called app")
        XCTAssertTrue(WorkspaceProfile.name(folder: "/Users/me", title: "Research", home: "/Users/me").hasPrefix("Research · "))
        XCTAssertTrue(WorkspaceProfile.name(folder: nil, title: "", home: "/h").hasPrefix("workspace · "))
        let long = WorkspaceProfile.name(folder: "/p/" + String(repeating: "a", count: 200), title: "", home: "/h")
        XCTAssertLessThanOrEqual(long.count, BrowserProfile.maxLength)
        XCTAssertNoThrow(try BrowserProfile.validated(long))
    }

    func testSitesAndSignIns() throws {
        let x = try XCTUnwrap(SharedSignIn.site(forHost: "mobile.x.com"))
        XCTAssertEqual(x.name, "X")
        XCTAssertNil(SharedSignIn.site(forHost: "notx.com"))
        XCTAssertNil(SharedSignIn.site(forHost: "example.com"))
        XCTAssertTrue(SharedSignIn.isSignedIn(x, cookies: [("guest_id", ".x.com"), ("auth_token", ".x.com")]))
        XCTAssertFalse(SharedSignIn.isSignedIn(x, cookies: [("guest_id", ".x.com")]), "a visitor's cookies only")
        XCTAssertFalse(SharedSignIn.isSignedIn(x, cookies: [("auth_token", ".example.com")]), "another site's cookie")
        let amazon = try XCTUnwrap(SharedSignIn.site(forHost: "www.amazon.co.jp"))
        XCTAssertTrue(SharedSignIn.isSignedIn(amazon, cookies: [("at-acbjp", ".amazon.co.jp")]))
    }

    /// The names that signed-out visits set on 2026-12-26 (home and login page, new data): none may count as a sign-in (#1335).
    func testAVisitorIsSignedInNowhere() {
        let visits: [(host: String, cookies: [String])] = [
            ("x.com", ["__cf_bm", "ct0", "gt", "guest_id", "guest_id_ads", "guest_id_marketing", "personalization_id"]),
            ("www.amazon.co.jp", ["session-id", "session-id-time", "session-token", "sst-acbjp", "ubid-acbjp", "lc-acbjp", "i18n-prefs"]),
            ("www.amazon.com", ["session-id", "session-id-time", "session-token", "sst-main", "ubid-main", "lc-main", "i18n-prefs"]),
            ("www.amazon.co.uk", ["session-id", "session-id-time", "lc-acbuk", "i18n-prefs", "sp-cdn"]),
            ("www.amazon.de", ["session-id", "session-id-time", "session-token", "ubid-acbde", "lc-acbde", "i18n-prefs", "sp-cdn"]),
            ("github.com", ["_gh_sess", "_octo", "logged_in", "preferred_color_mode", "tz"]),
            ("www.google.com", ["AEC", "NID", "SEARCH_SAMESITE", "__Secure-STRP", "__Host-GAPS", "OTZ"]),
            ("www.youtube.com", ["GPS", "PREF", "VISITOR_INFO1_LIVE", "VISITOR_PRIVACY_METADATA", "YSC", "__Secure-ROLLOUT_TOKEN", "__Secure-YNID"]),
            ("note.com", ["_note_session_v5", "note_gql_auth_token", "note_web_visitor_id", "fp", "_vid_v1", "_vid_v2"]),
            ("www.facebook.com", ["datr", "fr", "sb", "wd"]),
            ("www.instagram.com", ["csrftoken", "datr", "ig_did", "mid", "wd"]),
            ("www.linkedin.com", ["JSESSIONID", "bcookie", "bscookie", "lang", "lidc", "sdui_ver"]),
        ]
        var checked: Set<String> = []
        for visit in visits {
            guard let site = SharedSignIn.site(forHost: visit.host) else {
                XCTAssertEqual(visit.host, "note.com", "no site for \(visit.host)")
                continue
            }
            checked.insert(site.name)
            for name in visit.cookies {
                XCTAssertFalse(SharedSignIn.isSignedIn(site, cookies: [(name, ".\(visit.host)")]), "\(site.name): \(name)")
            }
        }
        XCTAssertEqual(checked, Set(SharedSignIn.sites.map(\.name)), "every site needs the names of a signed-out visit")
    }

    func testAnAgentIsToldToAskAndNotToSwitch() {
        let warning = SharedSignIn.warning(signedOut: "X", shared: nil)
        XCTAssertEqual(warning, "X seems to be signed out in this pane's login profile. If the task needs an account, do not switch "
            + "the profile yourself: ask the user which login profile to use.")
        XCTAssertTrue(SharedSignIn.warning(signedOut: nil, shared: "X")?.contains("shared browser sign-ins") == true)
        XCTAssertNil(SharedSignIn.warning(signedOut: nil, shared: nil))
    }
}
