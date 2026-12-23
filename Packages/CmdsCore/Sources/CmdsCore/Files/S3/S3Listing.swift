import Foundation

/// One page of `ListObjectsV2` with a delimiter (#499 part 2): the "folders" (common prefixes) and objects directly
/// under a prefix. S3 has no folders; a key prefix ending in `/` shows as one, as the AWS console does.
public struct S3ListPage: Equatable, Sendable {
    public struct Object: Equatable, Sendable {
        public var key: String
        public var size: Int64
        public var modified: Date?
        public var etag: String?
    }

    public var prefixes: [String] = []
    public var objects: [Object] = []
    public var isTruncated = false
    public var nextContinuationToken: String?

    /// Parses the XML body; throws `S3Error` for an `<Error>` document or XML that is not a listing.
    public static func parse(_ data: Data) throws -> S3ListPage {
        let parser = ListParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.shouldProcessNamespaces = false
        xml.shouldResolveExternalEntities = false
        guard xml.parse() else { throw S3Error.malformed("the listing is not valid XML") }
        if let error = parser.error { throw error }
        guard parser.sawListing else { throw S3Error.malformed("the server did not send a listing") }
        return parser.page
    }
}

/// What S3 answered instead of what was asked.
public enum S3Error: Error, Equatable, CustomStringConvertible, Sendable {
    /// An `<Error>` document: its code and message (e.g. AccessDenied, NoSuchBucket, SignatureDoesNotMatch).
    case service(code: String, message: String, status: Int)
    case malformed(String)

    public var description: String {
        switch self {
        case .service(let code, let message, let status):
            return message.isEmpty ? "\(code) (HTTP \(status))" : "\(code): \(message) (HTTP \(status))"
        case .malformed(let text): return text
        }
    }

    /// The `<Error>` document in `data`, if it is one.
    public static func parse(_ data: Data, status: Int) -> S3Error? {
        let parser = ListParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        xml.shouldResolveExternalEntities = false
        _ = xml.parse()
        guard case .service(let code, let message, _)? = parser.error else { return nil }
        return .service(code: code, message: message, status: status)
    }
}

private final class ListParser: NSObject, XMLParserDelegate {
    var page = S3ListPage()
    var error: S3Error?
    var sawListing = false
    private var path: [String] = []
    private var text = ""
    private var object = S3ListPage.Object(key: "", size: 0)
    private var errorCode = ""
    private var errorMessage = ""

    private static let dates: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        path.append(name)
        text = ""
        if name == "ListBucketResult" { sawListing = true }
        if name == "Contents" { object = S3ListPage.Object(key: "", size: 0) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let parent = path.dropLast().last
        switch (parent, name) {
        case ("Contents", "Key"): object.key = text
        case ("Contents", "Size"): object.size = Int64(text) ?? 0
        case ("Contents", "LastModified"):
            object.modified = Self.dates.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        case ("Contents", "ETag"): object.etag = text.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        case (_, "Contents"): page.objects.append(object)
        case ("CommonPrefixes", "Prefix"): page.prefixes.append(text)
        case ("ListBucketResult", "IsTruncated"): page.isTruncated = text == "true"
        case ("ListBucketResult", "NextContinuationToken"): page.nextContinuationToken = text
        case ("Error", "Code"): errorCode = text
        case ("Error", "Message"): errorMessage = text
        case (_, "Error"): error = .service(code: errorCode, message: errorMessage, status: 0)
        default: break
        }
        path.removeLast()
        text = ""
    }
}

/// The pages of one listing: a server that gives the same continuation token again, or empty pages without an end, would
/// be asked for ever (#1232).
struct S3Pages {
    static let maxEmptyInARow = 1000
    private var seen: Set<String> = []
    private var empty = 0

    /// The token of the page after `page`; nil: it was the last.
    mutating func next(after page: S3ListPage) throws -> String? {
        guard page.isTruncated, let token = page.nextContinuationToken else { return nil }
        guard seen.insert(token).inserted else { throw S3Error.malformed("the server repeats a page of its list") }
        empty = page.objects.isEmpty && page.prefixes.isEmpty ? empty + 1 : 0
        guard empty < Self.maxEmptyInARow else { throw S3Error.malformed("the server's list goes on without items") }
        return token
    }
}
