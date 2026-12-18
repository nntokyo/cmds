import Foundation
import XCTest
@testable import CmdsCore

/// Files for a page (`browser.upload`).
final class BrowserUploadTests: XCTestCase {
    func testRequestRoundTripAndChecks() throws {
        let file = BrowserUpload.File(name: "header.png", type: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))
        let action = BrowserPageAction.upload(.selector("input[type=file]"), files: [file], via: .auto)
        let parsed = try BrowserPageAction(method: action.method, params: .object(action.params.compactMapValues { $0 }))
        XCTAssertEqual(parsed, action)
        XCTAssertNil(action.params["via"] ?? nil, "auto is the default and not sent")
        for via in BrowserUpload.Via.allCases {
            let given = BrowserPageAction.upload(.ref("e3"), files: [file], via: via)
            XCTAssertEqual(try BrowserPageAction(method: given.method, params: .object(given.params.compactMapValues { $0 })), given)
        }
        XCTAssertThrowsError(try BrowserPageAction(method: "browser.upload",
                                                   params: ["selector": "x", "via": "paste", "files": [["name": "a", "data": "AA=="]]]))

        let bad: [JSONValue] = [
            ["selector": "x"],
            ["selector": "x", "files": []],
            ["selector": "x", "files": [["name": "../etc/passwd", "data": "AA=="]]],
            ["selector": "x", "files": [["name": "a.png", "data": "not base64!"]]],
            ["selector": "x", "files": .array(Array(repeating: ["name": "a", "data": "AA=="], count: BrowserUpload.maxFiles + 1))],
        ]
        for params in bad { XCTAssertThrowsError(try BrowserPageAction(method: "browser.upload", params: params), "\(params)") }
        let typed = try BrowserUpload.files(params: ["files": [["name": "notes.pdf", "data": "AA=="]]])
        XCTAssertEqual(typed.first?.type, "application/pdf", "a missing type comes from the name")
    }

    func testReadingFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-upload-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("a.txt").path
        try Data("hi".utf8).write(to: URL(fileURLWithPath: path))
        let file = try BrowserUpload.read(path: path)
        XCTAssertEqual(file.name, "a.txt")
        XCTAssertEqual(file.data, Data("hi".utf8))
        XCTAssertThrowsError(try BrowserUpload.read(path: folder.path), "a folder")
        XCTAssertThrowsError(try BrowserUpload.read(path: "/dev/zero"), "not a plain file")
        XCTAssertThrowsError(try BrowserUpload.read(path: folder.appendingPathComponent("none").path))
    }

    func testSecretPathsAreRefused() {
        let home = "/Users/me"
        let refused = [
            "/Users/me/.ssh/config", "/Users/me/.aws/config", "/Users/me/.config/gcloud/application_default_credentials.json",
            "/Users/me/.gemini/oauth_creds.json", "/Users/me/.claude/settings.json", "/Users/me/.claude-work/.credentials.json",
            "/Users/me/Library/Keychains/login.keychain-db", "/Users/me/src/app/.env", "/Users/me/src/app/.env.production",
            "/Users/me/Downloads/aws-credentials.csv", "/Users/me/certs/server.pem", "/Users/me/certs/tls.KEY",
            "/Users/me/Desktop/id_ed25519.pub", "/Users/me/src/app/.git/config", "/tmp/x/.git/objects/ab/cd",
        ]
        for path in refused { XCTAssertNotNil(BrowserUpload.refusal(realPath: path, home: home), path) }
        let allowed = ["/Users/me/Desktop/header.png", "/Users/me/src/app/.gitignore", "/Users/me/.config/other/a.json",
                       "/Users/me/src/app/environment.md", "/Users/me/keynote.txt", "/tmp/claude/out.png"]
        for path in allowed { XCTAssertNil(BrowserUpload.refusal(realPath: path, home: home), path) }
    }

    func testSymbolicLinksAreJudgedByTheirTarget() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cmds-upload-link-\(UUID().uuidString)").resolvingSymlinksInPath()
        let home = root.appendingPathComponent("home")
        try fm.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let secret = home.appendingPathComponent(".ssh/key-copy")
        try Data("secret".utf8).write(to: secret)
        let innocent = root.appendingPathComponent("photo.png")
        try fm.createSymbolicLink(at: innocent, withDestinationURL: secret)
        XCTAssertThrowsError(try BrowserUpload.read(path: innocent.path, home: home.path), "a link named photo.png into ~/.ssh")
        XCTAssertThrowsError(try BrowserUpload.read(path: secret.path, home: home.path))
    }

    /// Large files (#1041): up to 20 MB together in the request; above that copied into the folder the app hands out,
    /// sent as names and sizes only; more than 1 GB refused.
    func testLargeFilesAreStaged() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("cmds-upload-large-\(UUID().uuidString)").resolvingSymlinksInPath()
        let staging = root.appendingPathComponent("staging")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let small = root.appendingPathComponent("small.txt")
        try Data("hi".utf8).write(to: small)
        var asked = 0
        let inline = try BrowserUpload.prepare(paths: [small.path], home: root.appendingPathComponent("home").path) {
            asked += 1
            return ("x", staging.path)
        }
        XCTAssertEqual(asked, 0, "no folder for small files")
        XCTAssertEqual(inline.first?.data, Data("hi".utf8))
        XCTAssertNil(inline.first?.staging)

        // A sparse file over 20 MB: no disk used, its size is what counts.
        let big = root.appendingPathComponent("video.mp4")
        XCTAssertTrue(fm.createFile(atPath: big.path, contents: nil))
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(BrowserUpload.maxBytes + 1))
        try handle.close()
        let id = UUID().uuidString
        let staged = try BrowserUpload.prepare(paths: [small.path, big.path], home: root.appendingPathComponent("home").path) {
            asked += 1
            return (id, staging.path)
        }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(staged.map(\.name), ["small.txt", "video.mp4"])
        XCTAssertEqual(staged.map(\.size), [2, BrowserUpload.maxBytes + 1])
        XCTAssertTrue(staged.allSatisfy { $0.staging == id && $0.data.isEmpty }, "no bytes in the request")
        XCTAssertEqual(try Data(contentsOf: staging.appendingPathComponent("0/small.txt")), Data("hi".utf8))
        let copied = try fm.attributesOfItem(atPath: staging.appendingPathComponent("1/video.mp4").path)
        XCTAssertEqual(copied[.size] as? Int, BrowserUpload.maxBytes + 1)
        XCTAssertEqual((copied[.posixPermissions] as? Int).map { $0 & 0o777 }, 0o600)

        // The request: names and sizes, parsed back the same.
        let action = BrowserPageAction.upload(.selector("input[type=file]"), files: staged, via: .chooser)
        let params = action.params.compactMapValues { $0 }
        guard case .array(let sent)? = params["files"] else { return XCTFail("no files") }
        XCTAssertTrue(sent.allSatisfy { $0["data"] == nil && $0["size"] != nil }, "names and sizes only")
        XCTAssertEqual(try BrowserPageAction(method: action.method, params: .object(params)), action)

        // Over 1 GB together: refused before any folder is asked for.
        let huge = root.appendingPathComponent("huge.bin")
        XCTAssertTrue(fm.createFile(atPath: huge.path, contents: nil))
        let hugeHandle = try FileHandle(forWritingTo: huge)
        try hugeHandle.truncate(atOffset: UInt64(BrowserUpload.maxStagedBytes))
        try hugeHandle.close()
        XCTAssertThrowsError(try BrowserUpload.prepare(paths: [huge.path, small.path], home: root.appendingPathComponent("home").path) {
            asked += 1
            return (UUID().uuidString, staging.path)
        })
        XCTAssertEqual(asked, 1)
    }

    func testStagedRequestChecks() {
        let id = UUID().uuidString
        let bad: [JSONValue] = [
            ["selector": "x", "files": [["name": "a", "size": 3, "staging": "not-a-uuid"]]],
            ["selector": "x", "files": [["name": "a", "staging": .string(id)]]],
            ["selector": "x", "files": [["name": "a", "size": -1, "staging": .string(id)]]],
            ["selector": "x", "files": [["name": "a", "size": 1e300, "staging": .string(id)]]],
            ["selector": "x", "files": [["name": "a", "size": 3, "staging": .string(id), "data": "AA=="]]],
            ["selector": "x", "files": [["name": "a", "size": 3, "staging": .string(id)], ["name": "b", "data": "AA=="]]],
            ["selector": "x", "files": [["name": "a", "size": 3, "staging": .string(id)], ["name": "b", "size": 3, "staging": .string(UUID().uuidString)]]],
            ["selector": "x", "files": [["name": "a", "size": 2.5, "staging": .string(id)]]],
            ["selector": "x", "files": [["name": "a\nforged line", "data": "AA=="]]],
            ["selector": "x", "files": [["name": .string(String(repeating: "é", count: 200)), "data": "AA=="]]],
            ["selector": "x", "files": [["name": "a", "size": .number(Double(BrowserUpload.maxStagedBytes)), "staging": .string(id)],
                                        ["name": "b", "size": 1, "staging": .string(id)]]],
        ]
        for params in bad { XCTAssertThrowsError(try BrowserPageAction(method: "browser.upload", params: params), "\(params)") }
    }
}
