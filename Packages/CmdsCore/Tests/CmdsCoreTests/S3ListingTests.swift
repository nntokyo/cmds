import CmdsCore
import XCTest

/// ListObjectsV2 pages and S3 errors (#499 part 2).
final class S3ListingTests: XCTestCase {
    func testAPageWithFoldersObjectsAndAContinuation() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
          <Name>bucket</Name><Prefix>photos/</Prefix><KeyCount>3</KeyCount><MaxKeys>2</MaxKeys><Delimiter>/</Delimiter>
          <IsTruncated>true</IsTruncated><NextContinuationToken>1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=</NextContinuationToken>
          <Contents><Key>photos/a b.jpg</Key><LastModified>2026-12-01T10:20:30.000Z</LastModified>
            <ETag>&quot;9b2cf535f27731c974343645a3985328&quot;</ETag><Size>434234</Size><StorageClass>STANDARD</StorageClass></Contents>
          <Contents><Key>photos/&lt;odd&gt; &amp; name.txt</Key><LastModified>2026-12-02T00:00:00Z</LastModified><Size>0</Size></Contents>
          <CommonPrefixes><Prefix>photos/2025/</Prefix></CommonPrefixes>
          <CommonPrefixes><Prefix>photos/2026/</Prefix></CommonPrefixes>
        </ListBucketResult>
        """
        let page = try S3ListPage.parse(Data(xml.utf8))
        XCTAssertEqual(page.prefixes, ["photos/2025/", "photos/2026/"])
        XCTAssertEqual(page.objects.map(\.key), ["photos/a b.jpg", "photos/<odd> & name.txt"])
        XCTAssertEqual(page.objects.first?.size, 434234)
        XCTAssertEqual(page.objects.first?.etag, "9b2cf535f27731c974343645a3985328")
        XCTAssertEqual(page.objects.first?.modified, ISO8601DateFormatter().date(from: "2026-12-01T10:20:30Z"))
        XCTAssertNotNil(page.objects.last?.modified, "dates without fractions")
        XCTAssertTrue(page.isTruncated)
        XCTAssertEqual(page.nextContinuationToken, "1ueGcxLPRx1Tr/XYExHnhbYLgveDs2J/wm36Hy4vbOwM=")
    }

    func testErrorsAndJunk() {
        let denied = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <Error><Code>AccessDenied</Code><Message>Access Denied</Message><RequestId>X</RequestId></Error>
        """.utf8)
        XCTAssertThrowsError(try S3ListPage.parse(denied)) { error in
            XCTAssertEqual((error as? S3Error)?.description.hasPrefix("AccessDenied: Access Denied"), true)
        }
        XCTAssertEqual(S3Error.parse(denied, status: 403), .service(code: "AccessDenied", message: "Access Denied", status: 403))
        XCTAssertNil(S3Error.parse(Data("<html>nope</html>".utf8), status: 500))
        XCTAssertThrowsError(try S3ListPage.parse(Data("not xml".utf8)))
        XCTAssertThrowsError(try S3ListPage.parse(Data("<Other/>".utf8)))
        // No external entities (XXE).
        let xxe = Data("""
        <?xml version="1.0"?><!DOCTYPE r [<!ENTITY x SYSTEM "file:///etc/passwd">]>
        <ListBucketResult><Contents><Key>&x;</Key><Size>1</Size></Contents></ListBucketResult>
        """.utf8)
        if let page = try? S3ListPage.parse(xxe) { XCTAssertFalse(page.objects.contains { $0.key.contains("root:") }) }
    }
}
