import XCTest
@testable import cmds_cli

/// An unknown option names the nearest known one, or lists a short set (#821).
final class UnknownOptionTests: XCTestCase {
    func testSuggestions() {
        XCTAssertEqual(Arguments.unknownOption("nmae", known: ["name", "every", "send"]),
                       "unknown option: --nmae (did you mean --name?)")
        XCTAssertEqual(Arguments.unknownOption("rigth", known: ["right", "down", "pane"]),
                       "unknown option: --rigth (did you mean --right?)")
        XCTAssertEqual(Arguments.unknownOption("scroll", known: ["pane", "scrollback"]),
                       "unknown option: --scroll (did you mean --scrollback?)")
        XCTAssertEqual(Arguments.unknownOption("lines", known: ["pane", "scrollback"]),
                       "unknown option: --lines (options: --pane, --scrollback)")
        XCTAssertEqual(Arguments.unknownOption("x", known: []), "unknown option: --x")
        let many: Set<String> = Set((1...12).map { "option\($0)" })
        XCTAssertEqual(Arguments.unknownOption("zzzzzzzz", known: many), "unknown option: --zzzzzzzz (see --help)")
    }

    func testParserUsesIt() {
        XCTAssertThrowsError(try Arguments(["--nmae", "x"], options: ["name"])) { error in
            XCTAssertEqual((error as? CLIError)?.message, "unknown option: --nmae (did you mean --name?)")
            XCTAssertEqual((error as? CLIError)?.code, .usage)
        }
    }
}
