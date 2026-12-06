import CmdsCore
import XCTest

/// S3 endpoints, bucket names and request URLs (#499 part 2). No network.
final class S3ClientTests: XCTestCase {
    func testEndpointsAreChecked() throws {
        let aws = try S3Endpoint.validated("https://s3.ap-northeast-1.amazonaws.com", region: "ap-northeast-1", pathStyle: false)
        XCTAssertEqual(aws.url.absoluteString, "https://s3.ap-northeast-1.amazonaws.com")
        XCTAssertNoThrow(try S3Endpoint.validated("http://localhost:9000", region: "us-east-1", pathStyle: true))
        XCTAssertNoThrow(try S3Endpoint.validated("http://192.168.1.20:9000/", region: "us-east-1", pathStyle: true))
        XCTAssertNoThrow(try S3Endpoint.validated("https://acct.r2.cloudflarestorage.com", region: "auto", pathStyle: true))
        for (url, region) in [("http://s3.example.com", "us-east-1"), ("ftp://h", "x"), ("https://k:s@h", "x"),
                              ("https://h/bucket", "x"), ("https://h?x=1", "x"), ("https://h", ""), ("https://h", "us east")] {
            XCTAssertThrowsError(try S3Endpoint.validated(url, region: region, pathStyle: true), url)
        }
    }

    func testBucketNames() {
        XCTAssertNoThrow(try S3Bucket.validated("my-bucket.2026"))
        for bad in ["ab", "My-Bucket", "-bucket", "bucket-", "buck_et", String(repeating: "a", count: 64), "bück"] {
            XCTAssertThrowsError(try S3Bucket.validated(bad), bad)
        }
    }

    func testURLsForBothStyles() throws {
        let virtual = S3Endpoint(url: URL(string: "https://s3.us-east-1.amazonaws.com")!, region: "us-east-1", pathStyle: false)
        XCTAssertEqual(virtual.url(bucket: "b", key: "dir/a b+c.txt").absoluteString,
                       "https://b.s3.us-east-1.amazonaws.com/dir/a%20b%2Bc.txt")
        let path = S3Endpoint(url: URL(string: "http://localhost:9000")!, region: "us-east-1", pathStyle: true)
        XCTAssertEqual(path.url(bucket: "b", key: "x/ü").absoluteString, "http://localhost:9000/b/x/%C3%BC")
        let listing = path.url(bucket: "b", query: [URLQueryItem(name: "prefix", value: "a b/"), URLQueryItem(name: "list-type", value: "2")])
        XCTAssertEqual(listing.absoluteString, "http://localhost:9000/b/?prefix=a%20b%2F&list-type=2")

        let client = S3Client(endpoint: path, bucket: "b", credentials: S3Credentials(accessKeyID: "a", secretAccessKey: "s"))
        let request = client.request("GET", key: "k")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256 Credential=a/") == true)
        XCTAssertFalse(request.allHTTPHeaderFields?.values.contains { $0.contains("s3cr") || $0 == "s" } == true, "the secret is never sent")
    }

    /// From the security review: local means numbers or local names, dotted buckets use path style, secrets never print.
    func testReviewFindings() throws {
        for local in ["http://localhost:9000", "http://[::1]:9000", "http://127.0.0.2", "http://10.0.0.5", "http://nas.local:9000"] {
            XCTAssertNoThrow(try S3Endpoint.validated(local, region: "us-east-1", pathStyle: true), local)
        }
        for remote in ["http://10.1.2.3.evil.com", "http://192.168.0.1.nip.io", "http://localhost.evil.com", "http://0x7f000001",
                       "http://300.1.1.1"] {
            XCTAssertThrowsError(try S3Endpoint.validated(remote, region: "us-east-1", pathStyle: true), remote)
        }
        for bad in ["a..b", "192.168.1.1"] { XCTAssertThrowsError(try S3Bucket.validated(bad), bad) }
        let virtual = S3Endpoint(url: URL(string: "https://s3.us-east-1.amazonaws.com")!, region: "us-east-1", pathStyle: false)
        XCTAssertEqual(virtual.url(bucket: "my.bucket", key: "k").absoluteString, "https://s3.us-east-1.amazonaws.com/my.bucket/k")
        let credentials = S3Credentials(accessKeyID: "AKIA", secretAccessKey: "topsecret", sessionToken: "tok")
        XCTAssertFalse("\(credentials)".contains("topsecret"))
        XCTAssertFalse(String(reflecting: credentials).contains("tok"))
    }
}
