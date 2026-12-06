import CryptoKit
import Foundation

/// AWS Signature Version 4 for S3-compatible storage (#499 part 2): AWS S3, Cloudflare R2, MinIO, Backblaze B2,
/// Wasabi… Requests are signed with the access key; the secret key never leaves this process (it is read from the
/// AWS CLI's profile and only used here to derive the signing key). Pure, tested against AWS's published examples.
/// Its description never shows the secret or token.
public struct S3Credentials: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String { "S3Credentials(\(accessKeyID), secret hidden)" }
    public var debugDescription: String { description }

    public var accessKeyID: String
    public var secretAccessKey: String
    /// Temporary credentials (STS) add a session token.
    public var sessionToken: String?

    public init(accessKeyID: String, secretAccessKey: String, sessionToken: String? = nil) {
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.sessionToken = sessionToken
    }
}

public enum S3Signer {
    /// SHA-256 of an empty body (GET, HEAD, DELETE).
    public static let emptyPayloadHash = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    /// For bodies sent without hashing them first (uploads streamed from a file).
    public static let unsignedPayload = "UNSIGNED-PAYLOAD"

    /// The headers to add to `request` (method, URL and the headers already set): `x-amz-date`,
    /// `x-amz-content-sha256`, `x-amz-security-token` when there is one, and `Authorization`.
    public static func sign(method: String, url: URL, headers: [String: String], payloadHash: String,
                            credentials: S3Credentials, region: String, date: Date = Date(),
                            service: String = "s3") -> [String: String] {
        let amzDate = Self.amzDate(date)
        let day = String(amzDate.prefix(8))
        var all = headers
        all["x-amz-date"] = amzDate
        all["x-amz-content-sha256"] = payloadHash
        if let token = credentials.sessionToken { all["x-amz-security-token"] = token }
        if all.keys.first(where: { $0.lowercased() == "host" }) == nil { all["host"] = hostHeader(url) }

        let canonical = canonicalRequest(method: method, url: url, headers: all, payloadHash: payloadHash)
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amzDate, scope, hex(SHA256.hash(data: Data(canonical.request.utf8)))]
            .joined(separator: "\n")
        let key = signingKey(secret: credentials.secretAccessKey, day: day, region: region, service: service)
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(toSign.utf8), using: key))
        var result = all.filter { $0.key.lowercased() != "host" }
        result["Authorization"] = "AWS4-HMAC-SHA256 Credential=\(credentials.accessKeyID)/\(scope), "
            + "SignedHeaders=\(canonical.signedHeaders), Signature=\(signature)"
        return result
    }

    /// The canonical request and its signed header names.
    static func canonicalRequest(method: String, url: URL, headers: [String: String],
                                 payloadHash: String) -> (request: String, signedHeaders: String) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        // The path as sent (already percent-encoded once by `S3Request`); S3 does not normalize or double-encode it.
        let path = components?.percentEncodedPath.isEmpty == false ? components!.percentEncodedPath : "/"
        var pairs: [(name: String, value: String)] = []
        for item in components?.queryItems ?? [] { pairs.append((encode(item.name), encode(item.value ?? ""))) }
        pairs.sort { lhs, rhs in lhs.name == rhs.name ? lhs.value < rhs.value : lhs.name < rhs.name }
        let query = pairs.map { "\($0.name)=\($0.value)" }.joined(separator: "&")
        var normalized: [String: String] = [:]
        for (key, value) in headers {
            let name = key.lowercased()
            guard normalized[name] == nil else { continue }
            normalized[name] = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "  ", with: " ")
        }
        let names = normalized.keys.sorted()
        let canonicalHeaders = names.map { "\($0):\(normalized[$0]!)\n" }.joined()
        let signed = names.joined(separator: ";")
        return ([method, path, query, canonicalHeaders, signed, payloadHash].joined(separator: "\n"), signed)
    }

    static func signingKey(secret: String, day: String, region: String, service: String) -> SymmetricKey {
        func hmac(_ key: SymmetricKey, _ text: String) -> SymmetricKey {
            SymmetricKey(data: HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
        }
        let date = hmac(SymmetricKey(data: Data("AWS4\(secret)".utf8)), day)
        return hmac(hmac(hmac(date, region), service), "aws4_request")
    }

    /// RFC 3986 unreserved characters stay; everything else is percent-encoded (S3's rule for keys and query values).
    public static func encode(_ text: String, keepSlash: Bool = false) -> String {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if keepSlash { allowed.insert("/") }
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    public static func sha256Hex(_ data: Data) -> String { hex(SHA256.hash(data: data)) }

    static func hostHeader(_ url: URL) -> String {
        guard let host = url.host else { return "" }
        if let port = url.port, !(url.scheme == "https" && port == 443) && !(url.scheme == "http" && port == 80) {
            return "\(host):\(port)"
        }
        return host
    }

    static func amzDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.string(from: date)
    }

    private static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
