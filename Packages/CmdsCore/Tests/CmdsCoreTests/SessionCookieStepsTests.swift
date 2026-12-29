@testable import CmdsCore
import XCTest

final class SessionCookieStepsTests: XCTestCase {
    private var directory: URL!
    private var file: URL { directory.appendingPathComponent(SessionCookieSteps.fileName) }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("steps-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: directory) }

    /// The cmds a person uses has no variable, and an isolated one without the test's choice is no test of this either.
    func testNothingIsRecordedOutsideATest() {
        let choice = SessionCookieSteps.testVariable, folder = "CMDS_SUPPORT_DIR"
        for environment in [[:], [choice: "always"], [folder: directory.path], [folder: "", choice: "always"], [folder: directory.path, choice: "yes"]] {
            XCTAssertNil(SessionCookieSteps(environment: environment), "\(environment.keys.sorted())")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// The steps by name with their time, in order, and nothing else.
    func testATestsStepsAreNamesAndTimes() throws {
        let steps = try XCTUnwrap(SessionCookieSteps(environment: ["CMDS_SUPPORT_DIR": directory.path, SessionCookieSteps.testVariable: "afterUpdates"]))
        for step in SessionCookieSteps.Step.allCases { steps.mark(step) }
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ") }
        XCTAssertEqual(lines.map { String($0[1]) }, SessionCookieSteps.Step.allCases.map(\.rawValue))
        let times = lines.compactMap { Double($0[0]) }
        XCTAssertEqual(times.count, lines.count)
        XCTAssertEqual(times, times.sorted())
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
    }
}
