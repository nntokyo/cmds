import Foundation

/// Where an S3-compatible bucket is (#499 part 2): the service endpoint (AWS `https://s3.REGION.amazonaws.com`,
/// Cloudflare R2 `https://ACCOUNT.r2.cloudflarestorage.com`, MinIO `http://host:9000`, …), its signing region (`auto`
/// for R2) and whether buckets go in the path (MinIO and most self-hosted servers) or the host name (AWS).
public struct S3Endpoint: Codable, Hashable, Sendable {
    public var url: URL
    public var region: String
    public var pathStyle: Bool

    public init(url: URL, region: String, pathStyle: Bool) {
        self.url = url
        self.region = region
        self.pathStyle = pathStyle
    }

    public struct Invalid: Error, CustomStringConvertible {
        public let description: String
    }

    /// Checks an endpoint as typed: http(s), a host, no path, query, user or password (keys go in the Keychain).
    /// Plain http only for this Mac and the local network names (`localhost`, `*.local`, private addresses): keys and
    /// files would otherwise travel readable.
    public static func validated(_ text: String, region: String, pathStyle: Bool) throws -> S3Endpoint {
        guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty else {
            throw Invalid(description: "the endpoint must be an https:// address with a server name")
        }
        guard components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              components.path.isEmpty || components.path == "/" else {
            throw Invalid(description: "the endpoint is only scheme, server and port (no path, user or query)")
        }
        if scheme == "http", !isLocal(host) {
            throw Invalid(description: "plain http only for this Mac or the local network; use https")
        }
        let region = region.trimmingCharacters(in: .whitespaces)
        guard !region.isEmpty, region.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            throw Invalid(description: "the region is like us-east-1 (auto for Cloudflare R2)")
        }
        var clean = components
        clean.scheme = scheme
        clean.path = ""
        return S3Endpoint(url: clean.url!, region: region, pathStyle: pathStyle)
    }

    static func isLocal(_ host: String) -> Bool {
        let host = host.lowercased()
        if host == "localhost" || host.hasSuffix(".local") || host == "127.0.0.1" || host == "::1" { return true }
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        return parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168)
    }

    /// The URL of `key` in `bucket` (key percent-encoded once, `/` kept), with `query`.
    public func url(bucket: String, key: String = "", query: [URLQueryItem] = []) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let encodedKey = S3Signer.encode(key, keepSlash: true)
        if pathStyle {
            components.percentEncodedPath = "/" + S3Signer.encode(bucket) + "/" + encodedKey
        } else {
            components.host = "\(bucket).\(components.host ?? "")"
            components.percentEncodedPath = "/" + encodedKey
        }
        if !query.isEmpty {
            components.percentEncodedQueryItems = query.map {
                URLQueryItem(name: S3Signer.encode($0.name), value: $0.value.map { S3Signer.encode($0) })
            }
        }
        return components.url!
    }
}

/// A bucket name as S3 allows it (3–63 lowercase letters, digits, dots and hyphens).
public enum S3Bucket {
    public static func validated(_ name: String) throws -> String {
        func allowed(_ c: Character) -> Bool { c.isASCII && (c.isLowercase || c.isNumber || c == "-" || c == ".") }
        func edge(_ c: Character?) -> Bool { c.map { $0.isASCII && ($0.isLowercase || $0.isNumber) } ?? false }
        guard (3...63).contains(name.count), name.allSatisfy(allowed), edge(name.first), edge(name.last) else {
            throw S3Endpoint.Invalid(description: "a bucket name has 3–63 lowercase letters, digits, dots or hyphens")
        }
        return name
    }
}

/// Requests to one bucket (#499 part 2): list a "folder", head, download to a file, upload from a file, delete, copy.
/// Signed with SigV4 (`S3Signer`); the credentials stay in memory only. Single-part uploads (S3 takes up to 5 GB in
/// one PUT; larger files are refused with a clear error for now).
public final class S3Client: @unchecked Sendable {
    public let endpoint: S3Endpoint
    public let bucket: String
    private let credentials: S3Credentials
    private let session: URLSession
    public static let maxSinglePut: Int64 = 5 * 1024 * 1024 * 1024

    public init(endpoint: S3Endpoint, bucket: String, credentials: S3Credentials, session: URLSession = .shared) {
        self.endpoint = endpoint
        self.bucket = bucket
        self.credentials = credentials
        self.session = session
    }

    /// The request for `method` on `key`, signed.
    public func request(_ method: String, key: String = "", query: [URLQueryItem] = [], headers: [String: String] = [:],
                        payloadHash: String = S3Signer.emptyPayloadHash, date: Date = Date()) -> URLRequest {
        let url = endpoint.url(bucket: bucket, key: key, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        let signed = S3Signer.sign(method: method, url: url, headers: headers, payloadHash: payloadHash,
                                   credentials: credentials, region: endpoint.region, date: date)
        for (name, value) in signed { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// Everything directly under `prefix` ("" or ending in `/`): its folders and objects, all pages.
    public func list(prefix: String, limit: Int = 100_000) async throws -> S3ListPage {
        var all = S3ListPage()
        var token: String?
        repeat {
            var query = [URLQueryItem(name: "list-type", value: "2"), URLQueryItem(name: "delimiter", value: "/"),
                         URLQueryItem(name: "prefix", value: prefix)]
            if let token { query.append(URLQueryItem(name: "continuation-token", value: token)) }
            if limit < 1000 { query.append(URLQueryItem(name: "max-keys", value: String(limit + 1))) }
            let (data, response) = try await session.data(for: request("GET", query: query))
            try check(response, data)
            let page = try S3ListPage.parse(data)
            all.prefixes += page.prefixes
            all.objects += page.objects.filter { $0.key != prefix }  // a "folder marker" object for the prefix itself
            token = page.isTruncated ? page.nextContinuationToken : nil
        } while token != nil && all.objects.count + all.prefixes.count < limit
        return all
    }

    /// Size and date of the object `key`, or nil when there is none.
    public func head(key: String) async throws -> (size: Int64, modified: Date?)? {
        let (data, response) = try await session.data(for: request("HEAD", key: key))
        guard let http = response as? HTTPURLResponse else { throw S3Error.malformed("no HTTP answer") }
        if http.statusCode == 404 { return nil }
        try check(response, data)
        let size = Int64(http.value(forHTTPHeaderField: "Content-Length") ?? "") ?? 0
        let modified = http.value(forHTTPHeaderField: "Last-Modified").flatMap(Self.httpDate)
        return (size, modified)
    }

    /// Every key under `prefix`, at any depth (for moving a folder).
    public func listAll(prefix: String) async throws -> [String] {
        var keys: [String] = []
        var token: String?
        repeat {
            var query = [URLQueryItem(name: "list-type", value: "2"), URLQueryItem(name: "prefix", value: prefix)]
            if let token { query.append(URLQueryItem(name: "continuation-token", value: token)) }
            let (data, response) = try await session.data(for: request("GET", query: query))
            try check(response, data)
            let page = try S3ListPage.parse(data)
            keys += page.objects.map(\.key)
            token = page.isTruncated ? page.nextContinuationToken : nil
        } while token != nil
        return keys
    }

    static func httpDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: text)
    }

    public func download(key: String, to destination: URL) async throws {
        let (temporary, response) = try await session.download(for: request("GET", key: key))
        try check(response, (try? Data(contentsOf: temporary)) ?? Data())
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    public func upload(file: URL, key: String) async throws {
        let size = (try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard size <= Self.maxSinglePut else { throw S3Error.malformed("files over 5 GB cannot be uploaded to S3 yet") }
        var request = request("PUT", key: key, headers: ["Content-Length": String(size)], payloadHash: S3Signer.unsignedPayload)
        request.setValue(String(size), forHTTPHeaderField: "Content-Length")
        let (data, response) = try await session.upload(for: request, fromFile: file)
        try check(response, data)
    }

    /// A "folder": an empty object named `prefix/`, as the AWS console makes one.
    public func makeFolder(prefix: String) async throws {
        let (data, response) = try await session.upload(for: request("PUT", key: prefix, headers: ["Content-Length": "0"]),
                                                        from: Data())
        try check(response, data)
    }

    public func delete(key: String) async throws {
        let (data, response) = try await session.data(for: request("DELETE", key: key))
        try check(response, data)
    }

    /// Server-side copy (rename is copy + delete in S3).
    public func copy(from source: String, to key: String) async throws {
        let copySource = "/" + S3Signer.encode(bucket) + "/" + S3Signer.encode(source, keepSlash: true)
        let (data, response) = try await session.data(for: request("PUT", key: key, headers: ["x-amz-copy-source": copySource]))
        try check(response, data)
        // A 200 can still carry an <Error> for a copy.
        if let error = S3Error.parse(data, status: 200) { throw error }
    }

    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw S3Error.malformed("no HTTP answer") }
        guard (200..<300).contains(http.statusCode) else {
            throw S3Error.parse(data, status: http.statusCode) ?? .service(code: "HTTP \(http.statusCode)", message: "", status: http.statusCode)
        }
    }
}
