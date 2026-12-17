import XCTest
@testable import CmdsCore

final class TagHandoverTests: XCTestCase {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    func testAResumedConversationTakesItsLostPanesTag() {
        var records: [TagHandover.Record] = []
        TagHandover.note(tag: "t11111111", sessionID: "s-a", now: now.addingTimeInterval(-600), in: &records)
        TagHandover.note(tag: "t22222222", sessionID: "s-b", now: now.addingTimeInterval(-600), in: &records)
        // t1's pane is gone; s-a is resumed in a new pane.
        XCTAssertEqual(TagHandover.tag(for: ["s-a"], records: records, liveTags: ["t22222222"], now: now), "t11111111")
        // Its pane is still open: the tag stays there.
        XCTAssertNil(TagHandover.tag(for: ["s-a"], records: records, liveTags: ["t11111111"], now: now))
        // Another conversation takes nothing.
        XCTAssertNil(TagHandover.tag(for: ["s-c"], records: records, liveTags: [], now: now))
    }

    func testTheCopyAConversationWasResumedFromCounts() {
        var records: [TagHandover.Record] = []
        TagHandover.note(tag: "t11111111", sessionID: "s-old", now: now, in: &records)
        XCTAssertEqual(TagHandover.tag(for: ["s-new", "s-old"], records: records, liveTags: [], now: now), "t11111111")
    }

    func testOneRecordPerTagAndPerSession() {
        var records: [TagHandover.Record] = []
        TagHandover.note(tag: "t11111111", sessionID: "s-a", now: now, in: &records)
        TagHandover.note(tag: "t11111111", sessionID: "s-b", now: now, in: &records)  // another conversation in the pane
        TagHandover.note(tag: "t22222222", sessionID: "s-b", now: now, in: &records)  // s-b moved to another tagged pane
        XCTAssertEqual(records, [TagHandover.Record(tag: "t22222222", sessionID: "s-b", seenAt: now)])
    }

    func testOldRecordsAreForgotten() {
        var records = [TagHandover.Record(tag: "t11111111", sessionID: "s-a", seenAt: now.addingTimeInterval(-TagHandover.keepFor))]
        XCTAssertNil(TagHandover.tag(for: ["s-a"], records: records, liveTags: [], now: now))
        TagHandover.prune(&records, now: now)
        XCTAssertTrue(records.isEmpty)
    }
}
