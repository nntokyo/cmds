@testable import CmdsCore
import XCTest

/// SigV4 for S3 (#499 part 2) against the examples in AWS's S3 API reference ("Authenticating Requests: Using the
/// Authorization Header", example credentials, 2013-05-24, us-east-1).
final class S3SignerTests: XCTestCase {
    private let credentials = S3Credentials(accessKeyID: "AKIAIOSFODNN7EXAMPLE",
                                            secretAccessKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY")
    private let date = Date(timeIntervalSince1970: 1_369_353_600)  // 2013-05-24T00:00:00Z

    private func authorization(_ method: String, _ url: String, _ headers: [String: String] = [:],
                               payload: String = S3Signer.emptyPayloadHash) -> String {
        S3Signer.sign(method: method, url: URL(string: url)!, headers: headers, payloadHash: payload,
                      credentials: credentials, region: "us-east-1", date: date)["Authorization"] ?? ""
    }

    func testGetObjectExample() {
        let auth = authorization("GET", "https://examplebucket.s3.amazonaws.com/test.txt", ["Range": "bytes=0-9"])
        XCTAssertTrue(auth.contains("Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request"), auth)
        XCTAssertTrue(auth.contains("SignedHeaders=host;range;x-amz-content-sha256;x-amz-date"), auth)
        XCTAssertTrue(auth.hasSuffix("Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"), auth)
    }

    func testListObjectsExampleSortsTheQuery() {
        let auth = authorization("GET", "https://examplebucket.s3.amazonaws.com/?max-keys=2&prefix=J")
        XCTAssertTrue(auth.hasSuffix("Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7"), auth)
        // The same request with the parameters the other way round signs the same.
        XCTAssertEqual(auth, authorization("GET", "https://examplebucket.s3.amazonaws.com/?prefix=J&max-keys=2"))
    }

    func testHeadersAndEncoding() {
        let headers = S3Signer.sign(method: "GET", url: URL(string: "http://localhost:9000/b/k")!, headers: [:],
                                    payloadHash: S3Signer.emptyPayloadHash,
                                    credentials: S3Credentials(accessKeyID: "a", secretAccessKey: "s", sessionToken: "t"),
                                    region: "auto", date: date)
        XCTAssertEqual(headers["x-amz-date"], "20130524T000000Z")
        XCTAssertEqual(headers["x-amz-security-token"], "t")
        XCTAssertNil(headers["host"], "URLSession sets Host itself")
        XCTAssertTrue(headers["Authorization"]?.contains("host;x-amz-content-sha256;x-amz-date;x-amz-security-token") == true)
        XCTAssertEqual(S3Signer.hostHeader(URL(string: "http://localhost:9000/x")!), "localhost:9000")
        XCTAssertEqual(S3Signer.encode("a b/ü+*"), "a%20b%2F%C3%BC%2B%2A")
        XCTAssertEqual(S3Signer.encode("dir/a b", keepSlash: true), "dir/a%20b")
    }
}
