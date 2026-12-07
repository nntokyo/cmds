import CmdsCore
import XCTest

/// The AWS CLI's profiles for S3 files panes (#499 part 2).
final class AWSProfilesTests: XCTestCase {
    private let config = """
    [default]
    region = ap-northeast-1

    [profile r2]
    region = auto
    endpoint_url = https://acct.r2.cloudflarestorage.com

    [profile minio]
    region = us-east-1
    s3 =
      endpoint_url = http://localhost:9000
      addressing_style = path

    [profile sso]
    sso_session = corp
    region = us-west-2
    """
    private let credentials = """
    [default]
    aws_access_key_id = AKIADEFAULT
    aws_secret_access_key = secretdefault
    # comment
    [r2]
    aws_access_key_id = r2key
    aws_secret_access_key = r2secret
    [minio]
    aws_access_key_id=minio
    aws_secret_access_key=minio123
    aws_session_token=tok
    """

    func testProfilesWithRegionsAndEndpoints() throws {
        let aws = try AWSProfiles.profile("default", config: config, credentials: credentials)
        XCTAssertEqual(aws.credentials.accessKeyID, "AKIADEFAULT")
        XCTAssertEqual(aws.endpoint.url.absoluteString, "https://s3.ap-northeast-1.amazonaws.com")
        XCTAssertFalse(aws.endpoint.pathStyle)
        let r2 = try AWSProfiles.profile("r2", config: config, credentials: credentials)
        XCTAssertEqual(r2.endpoint.region, "auto")
        XCTAssertTrue(r2.endpoint.pathStyle, "a custom endpoint defaults to path style")
        let minio = try AWSProfiles.profile("minio", config: config, credentials: credentials)
        XCTAssertEqual(minio.endpoint.url.absoluteString, "http://localhost:9000")
        XCTAssertEqual(minio.credentials.sessionToken, "tok")
        XCTAssertEqual(AWSProfiles.names(config: config, credentials: credentials), ["default", "minio", "r2"])
    }

    func testUnsupportedAndMissingProfilesSayWhy() {
        XCTAssertThrowsError(try AWSProfiles.profile("sso", config: config, credentials: credentials)) { error in
            XCTAssertTrue("\(error)".contains("sso_session"), "\(error)")
        }
        XCTAssertThrowsError(try AWSProfiles.profile("nope", config: config, credentials: credentials))
        let insecure = "[profile x]\nendpoint_url = http://s3.example.com\naws_access_key_id = a\naws_secret_access_key = b"
        XCTAssertThrowsError(try AWSProfiles.profile("x", config: insecure, credentials: "")) { error in
            XCTAssertTrue("\(error)".contains("http"), "plain http to a public host is refused")
        }
    }
}
