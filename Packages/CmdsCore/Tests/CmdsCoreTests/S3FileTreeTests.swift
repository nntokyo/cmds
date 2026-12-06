@testable import CmdsCore
import XCTest

/// An in-memory S3 behind URLSession (path style, http://fake/bucket/key): list (with/without delimiter), HEAD, GET,
/// PUT (also copy), DELETE. Signatures are not checked here (S3SignerTests does that).
final class FakeS3: URLProtocol {
    nonisolated(unsafe) static var objects: [String: (data: Data, modified: Date)] = [:]
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "fake" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let parts = components.path.dropFirst().split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let key = parts.count > 1 ? String(parts[1]) : ""
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        func reply(_ status: Int, _ body: Data = Data(), _ headers: [String: String] = [:]) {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        let notFound = Data("<Error><Code>NoSuchKey</Code><Message>The specified key does not exist.</Message></Error>".utf8)
        switch request.httpMethod ?? "GET" {
        case "GET" where query["list-type"] == "2":
            let prefix = query["prefix"] ?? ""
            let delimiter = query["delimiter"]
            var prefixes = Set<String>()
            var contents: [String] = []
            for name in Self.objects.keys.sorted() where name.hasPrefix(prefix) {
                let rest = name.dropFirst(prefix.count)
                if let delimiter, let cut = rest.range(of: delimiter) {
                    prefixes.insert(prefix + rest[..<cut.upperBound])
                } else {
                    contents.append("<Contents><Key>\(name)</Key><Size>\(Self.objects[name]!.data.count)</Size><LastModified>2026-12-07T00:00:00.000Z</LastModified></Contents>")
                }
            }
            let xml = "<ListBucketResult><IsTruncated>false</IsTruncated>" + contents.joined()
                + prefixes.sorted().map { "<CommonPrefixes><Prefix>\($0)</Prefix></CommonPrefixes>" }.joined() + "</ListBucketResult>"
            reply(200, Data(xml.utf8))
        case "HEAD":
            guard let object = Self.objects[key] else { return reply(404) }
            reply(200, Data(), ["Content-Length": String(object.data.count), "Last-Modified": "Mon, 07 Dec 2026 00:00:00 GMT"])
        case "GET":
            guard let object = Self.objects[key] else { return reply(404, notFound) }
            reply(200, object.data)
        case "PUT":
            if let source = request.value(forHTTPHeaderField: "x-amz-copy-source") {
                let sourceKey = String(source.dropFirst().split(separator: "/", maxSplits: 1).last ?? "").removingPercentEncoding ?? ""
                guard let object = Self.objects[sourceKey] else { return reply(404, notFound) }
                Self.objects[key] = (object.data, Date())
                return reply(200, Data("<CopyObjectResult/>".utf8))
            }
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 65536)
                while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(buffer, count: n) }
                stream.close()
            }
            Self.objects[key] = (body, Date())
            reply(200)
        case "DELETE":
            Self.objects[key] = nil
            reply(204)
        default:
            reply(405)
        }
    }

    override func stopLoading() {}
}

/// `S3FileTree` (#499 part 2) against `FakeS3`.
final class S3FileTreeTests: XCTestCase {
    private var tree: S3FileTree!

    override func setUp() {
        FakeS3.objects = [:]
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeS3.self]
        let endpoint = S3Endpoint(url: URL(string: "http://fake")!, region: "us-east-1", pathStyle: true)
        tree = S3FileTree(client: S3Client(endpoint: endpoint, bucket: "bucket",
                                           credentials: S3Credentials(accessKeyID: "a", secretAccessKey: "s"),
                                           session: URLSession(configuration: configuration)))
    }

    /// S3FileTree blocks its thread and refuses the main thread (as in the app): run a test body on another one.
    private func offMain(_ body: @escaping () throws -> Void) throws {
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var failure: Error?
        DispatchQueue.global().async {
            do { try body() } catch { failure = error }
            done.signal()
        }
        done.wait()
        if let failure { throw failure }
    }

    private func write(_ path: String, _ text: String) throws {
        let writer = try tree.createFile(path, permissions: nil)
        try writer.write(Data(text.utf8))
        try writer.finish()
    }

    private func read(_ path: String) throws -> String {
        let reader = try tree.openForReading(path)
        defer { reader.close() }
        var data = Data()
        while true { let chunk = try reader.read(); if chunk.isEmpty { break }; data += chunk }
        return String(decoding: data, as: UTF8.self)
    }

    func testFoldersFilesAndListing() throws {
        try offMain { [self] in
            try tree.makeFolder("/docs", permissions: nil)
            XCTAssertNotNil(FakeS3.objects["docs/"], "a folder marker, as the console makes")
            XCTAssertEqual(try tree.item(at: "/docs")?.kind, .folder)
            try write("/docs/a.txt", "hello")
            try write("/top.txt", "x")
            XCTAssertEqual(try read("/docs/a.txt"), "hello")
            XCTAssertEqual(try tree.item(at: "/docs/a.txt"), FileItem(name: "a.txt", kind: .file, size: 5), "no date: S3 cannot keep one")
            XCTAssertNil(try tree.list("/docs").first?.modified, "compared by size")
            XCTAssertNotNil(try tree.listWithDates("/docs").first?.modified, "upload dates for showing")
            XCTAssertEqual(try tree.list("/").map(\.name).sorted(), ["docs", "top.txt"])
            XCTAssertEqual(try tree.list("/docs").map(\.name), ["a.txt"], "the folder's own marker is left out")
            XCTAssertNil(try tree.item(at: "/nope"))
            XCTAssertThrowsError(try tree.list("/nope"))
            XCTAssertThrowsError(try tree.createFile("/top.txt", permissions: nil), "never overwrites")
            XCTAssertThrowsError(try tree.makeFolder("/docs", permissions: nil))
            XCTAssertThrowsError(try tree.readLink("/top.txt"))
        }
    }

    func testRenameAndTrashNeverDelete() throws {
        try offMain { [self] in
            try write("/a/one.txt", "1")
            try write("/a/sub/two.txt", "2")
            try write("/b.txt", "b")
            try tree.rename("/b.txt", to: "/c.txt")
            XCTAssertNil(FakeS3.objects["b.txt"])
            XCTAssertEqual(try read("/c.txt"), "b")
            XCTAssertThrowsError(try tree.rename("/c.txt", to: "/a/one.txt"), "refuses an existing target")
            try tree.rename("/a", to: "/z")
            XCTAssertEqual(Set(FakeS3.objects.keys), ["z/one.txt", "z/sub/two.txt", "c.txt"])
    
            try tree.trash("/z/sub")
            let trashed = FakeS3.objects.keys.filter { $0.hasPrefix(".cmds-trash/") }
            XCTAssertEqual(trashed.count, 1)
            XCTAssertTrue(trashed[0].hasSuffix("/sub/two.txt"), trashed[0])
            XCTAssertEqual(FakeS3.objects[trashed[0]]?.data, Data("2".utf8), "kept, only moved")
            XCTAssertThrowsError(try tree.trash("/" + trashed[0]), "nothing leaves the trash folder by trashing")
            XCTAssertThrowsError(try tree.removePart("/c.txt"), "only a transfer's own part files")
        }
    }

    func testErrorsMapToTheTransferErrors() throws {
        try offMain { [self] in
            XCTAssertThrowsError(try tree.openForReading("/missing")) { error in
                XCTAssertEqual((error as? SFTPError)?.statusCode, .noSuchFile)
            }
            XCTAssertEqual(S3FileTree.mapped(URLError(.notConnectedToInternet)) as? SFTPError,
                           .disconnected(URLError(.notConnectedToInternet).localizedDescription))
        }
    }

    func testLocationsAndArguments() throws {
        XCTAssertEqual(try S3Location.parse(host: "s3://my-bucket"), S3Location(profile: "default", bucket: "my-bucket"))
        XCTAssertEqual(try S3Location.parse(host: "s3://r2@photos").host, "s3://r2@photos")
        XCTAssertThrowsError(try S3Location.parse(host: "s3://Bad_Bucket"))
        XCTAssertThrowsError(try S3Location.parse(host: "s3://a b@bucket"))
        let parsed = try S3Location.parseArgument("s3://r2@photos/2026/dec")
        XCTAssertEqual(parsed.host, "s3://r2@photos")
        XCTAssertEqual(parsed.path, "/2026/dec")
        XCTAssertEqual(try S3Location.parseArgument("s3://photos").path, "/")
        XCTAssertThrowsError(try S3Location.parseArgument("s3://photos/../x"))
    }
}
