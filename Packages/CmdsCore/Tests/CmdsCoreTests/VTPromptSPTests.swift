@testable import CmdsCore
import XCTest

/// zsh's PROMPT_SP after output that ended with a newline: the mark and the spaces fill the row exactly, the carriage
/// return keeps the cursor on that row, and the prompt overwrites the mark.
final class VTPromptSPTests: XCTestCase {
    func testMarkIsOverwritten() {
        var terminal = VTTerminal(rows: 5, columns: 20)
        let bytes = "hi\r\n\u{1B}[1m\u{1B}[7m%\u{1B}[27m\u{1B}[1m\u{1B}[0m" + String(repeating: " ", count: 19)
            + "\r \r\r\u{1B}[0m\u{1B}[27m\u{1B}[24m\u{1B}[JP> \u{1B}[K"
        _ = terminal.feed(Array(bytes.utf8))
        XCTAssertEqual(Array(terminal.screen.text.components(separatedBy: "\n").prefix(2)), ["hi", "P>"])
    }
}
