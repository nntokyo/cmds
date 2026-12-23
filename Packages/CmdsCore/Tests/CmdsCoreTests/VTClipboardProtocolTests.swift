@testable import CmdsCore
import XCTest

/// Kitty's clipboard protocol (OSC 5522), after the tests of libghostty's kitty/clipboard*.zig and stream_terminal.zig.
final class VTClipboardProtocolTests: XCTestCase {
    private var terminal = VTTerminal(rows: 5, columns: 10)

    override func setUp() { terminal = VTTerminal(rows: 5, columns: 10) }

    private func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    /// A packet; `~` in answers is ESC.
    private func send(_ packet: String, end: String = "\u{1B}\\") -> [VTEvent] {
        terminal.feed(Array("\u{1B}]5522;\(packet)\(end)".utf8))
    }

    private func answer(_ events: [VTEvent]) -> String {
        events.map { event in
            guard case .reply(let bytes) = event else { return "event" }
            return text(bytes)
        }.joined()
    }

    private func text(_ bytes: [UInt8]) -> String { String(decoding: bytes, as: UTF8.self).replacingOccurrences(of: "\u{1B}", with: "~") }

    private func read(_ packet: String, end: String = "\u{1B}\\") -> VTClipboardRead? {
        guard case .clipboardDataRead(let read)? = send(packet, end: end).first else { return nil }
        return read
    }

    private func written(_ events: [VTEvent]) -> [String]? {
        guard case .clipboardDataWrite(let write)? = events.first else { return nil }
        return write.contents.map { "\($0.type)=\(String(decoding: $0.data, as: UTF8.self))" }
    }

    /// A write of these packets, and its end.
    private func write(_ packets: String..., id: String = "") -> [VTEvent] {
        var events = send("type=write" + id)
        for packet in packets { events += send(packet) }
        return events + send("type=wdata")
    }

    private func data(_ type: String, _ payload: String) -> String { "type=wdata:mime=\(base64(type));\(payload)" }

    // MARK: Reading

    func testReading() throws {
        let request = try XCTUnwrap(read("type=read:id=a/b-1:x=y;" + base64("text/html . \n image/png")))
        XCTAssertEqual(request.types, ["text/html", "image/png"])
        XCTAssertTrue(request.lists)
        XCTAssertFalse(request.isGranted)
        let html = base64("text/html")
        XCTAssertEqual(text(request.reply([.init(type: "text/html", data: Data("hi".utf8))], available: ["text/html", "text/plain"])),
                       "~]5522;type=read:status=OK:id=ab-1~\\"
                           + "~]5522;type=read:status=DATA:id=ab-1:mime=Lg==;\(base64("text/html text/plain\n"))~\\"
                           + "~]5522;type=read:status=DATA:id=ab-1:mime=\(html);aGk=~\\~]5522;type=read:status=DONE:id=ab-1~\\")
        XCTAssertEqual(text(request.refusal(.notAllowed)), "~]5522;type=read:status=EPERM:id=ab-1~\\")
        // The list is told also when it is empty, and only when asked for. The end of the answer is that of the request.
        XCTAssertEqual(text(request.reply([], available: [])),
                       "~]5522;type=read:status=OK:id=ab-1~\\~]5522;type=read:status=DATA:id=ab-1:mime=Lg==~\\"
                           + "~]5522;type=read:status=DONE:id=ab-1~\\")
        let bell = try XCTUnwrap(read("type=read;" + base64("text/plain"), end: "\u{07}"))
        XCTAssertEqual(text(bell.reply([], available: ["text/plain"])), "~]5522;type=read:status=OK\u{07}~]5522;type=read:status=DONE\u{07}")
    }

    func testReadingInParts() throws {
        let request = try XCTUnwrap(read("type=read;" + base64("a/b")))
        let bytes = Data((0..<8193).map { UInt8($0 & 0xFF) })
        let packets = text(request.reply([.init(type: "a/b", data: bytes)], available: [])).components(separatedBy: "~\\")
        XCTAssertEqual(packets.count, 6)
        let parts = packets[1...3].map { Data(base64Encoded: $0.components(separatedBy: ";")[2])! }
        XCTAssertEqual(parts.map(\.count), [4096, 4096, 1])
        XCTAssertEqual(parts.reduce(Data(), +), bytes)
    }

    func testTextHasSeveralNames() throws {
        let request = try XCTUnwrap(read("type=read;" + base64("UTF8_STRING text/html STRING a/b c/d")))
        XCTAssertEqual(request.types, ["UTF8_STRING", "text/html", "STRING", "a/b"], "four at most")
        let answer = text(request.reply([.init(type: "text/plain", data: Data("x".utf8))], available: []))
        XCTAssertTrue(answer.contains("mime=\(base64("UTF8_STRING"));eA=="))
        XCTAssertTrue(answer.contains("mime=\(base64("STRING"));eA=="))
        XCTAssertFalse(answer.contains(base64("text/html")))
    }

    func testRequestsThatMakeNoSense() {
        for packet in ["", ";", "type=read:", "type", "type=what;", "id=1;", "type=read;%%%", "type=read;YQ", "type=read;/w==",
                       "type=read:mime=%;", "type=read:name=/w==;", "type=read:mime=\(base64(String(repeating: "a", count: 257)));",
                       "type=wdata", "type=wdata:mime=YQ==;YQ==", "type=walias:mime=YQ==;YQ=="] {
            XCTAssertEqual(send(packet), [], packet)
        }
        // The last one of a key counts.
        XCTAssertEqual(read("type=write:type=read;")?.types, [])
        XCTAssertEqual(answer(send("type=read:loc=primary:id=1;")), "~]5522;type=read:status=ENOSYS:id=1~\\")
        XCTAssertNotNil(read("type=read:loc=elsewhere;"))
        XCTAssertEqual(read("type=read:id=\(String(repeating: "a", count: 600));")?.id.count, 512)
    }

    // MARK: Writing

    func testWriting() {
        // One text in base64 cut anywhere; another one after the padding.
        let events = write(data("text/plain", "aG"), data("text/plain", "k="), data("text/plain", "IQ=="), data("a/b", "eA=="))
        XCTAssertEqual(written(events), ["text/plain=hi!", "a/b=x"])
        guard case .clipboardDataWrite(let request)? = write(id: ":id=7").first else { return XCTFail() }
        XCTAssertEqual(request.contents, [])
        XCTAssertEqual(text(request.reply(.done)), "~]5522;type=write:status=DONE:id=7~\\")
        XCTAssertEqual(send("type=wdata"), [], "it is over")
        // A type begun again; a write begun again.
        XCTAssertEqual(written(write(data("a/b", "eA=="), data("c/d", "eQ=="), data("a/b", "eg=="))), ["a/b=z", "c/d=y"])
        XCTAssertEqual(written(write(data("a/b", "eA=="), "type=write", data("c/d", "eQ=="))), ["c/d=y"])
        XCTAssertEqual(answer(write(data("a/b", "eA=="), id: ":id=7:loc=primary")), "~]5522;type=write:status=ENOSYS:id=7~\\")
    }

    func testOtherNames() {
        func alias(_ type: String, _ names: String) -> String { "type=walias:mime=\(base64(type));\(base64(names))" }
        XCTAssertEqual(written(write(alias("a", "b c"), data("a", "eA=="), alias("c", "d"), alias("none", "e"))), ["a=x", "b=x", "c=x", "d=x"])
        // The last one of a name, also in place of a type that is there.
        XCTAssertEqual(written(write(data("a", "eA=="), data("b", "eQ=="), alias("a", "c b"), alias("b", "c"))), ["a=x", "b=y", "c=y"].map {
            $0 == "b=y" ? "b=x" : $0
        })
        XCTAssertEqual(answer(write("type=walias;YQ==")), "~]5522;type=write:status=EINVAL~\\")
        XCTAssertEqual(answer(write("type=walias:mime=YQ==;/w==")), "~]5522;type=write:status=EINVAL~\\")
    }

    func testWritesThatFail() {
        let invalid = "~]5522;type=write:status=EINVAL:id=7~\\"
        for packets in [[data("a", "%")], [data("a", "eA=")], [data("a", "eA"), data("b", "eA==")], [data("a", "eA==eA==")], [data("a", "eA==e")],
                        ["type=wdata:mime=%;"], ["type=walias:mime=%;"]] {
            XCTAssertEqual(answer(send("type=write:id=7") + packets.flatMap { send($0) } + send("type=wdata")), invalid, "\(packets)")
        }
        // A request that makes no sense leaves a write alone.
        XCTAssertEqual(written(write("type=read:mime=%;", "type=what", data("a", "eA=="))), ["a=x"])
        // One packet too long for the terminal came in part only.
        let long = String(repeating: "A", count: VTParser.maxStringLength)
        XCTAssertEqual(answer(write(data("a", long))), "~]5522;type=write:status=EFBIG~\\")
        // As a whole.
        let part = data("a", String(repeating: "A", count: 1 << 19)), size = (1 << 19) / 4 * 3
        XCTAssertEqual(send("type=write"), [])
        for _ in 0..<VTClipboardProtocol.maxWrite / size { XCTAssertEqual(send(part), []) }
        XCTAssertEqual(answer(send(part)), "~]5522;type=write:status=EFBIG~\\")
        XCTAssertEqual(send(part), [])
    }

    func testManyTypes() {
        _ = send("type=write")
        for number in 0..<70 { XCTAssertEqual(send(data("a/\(number)", "eA==")), []) }
        for number in 0..<70 { XCTAssertEqual(send("type=walias:mime=\(base64("a/1"));\(base64("b/\(number)"))"), []) }
        XCTAssertEqual(written(send("type=wdata"))?.count, 128)
    }

    // MARK: Pastes

    /// The password in a paste event.
    private func password(_ event: [UInt8]) throws -> String {
        let field = try XCTUnwrap(text(event).components(separatedBy: "~\\")[0].components(separatedBy: ":pw=").last)
        return field
    }

    func testPastes() throws {
        XCTAssertEqual(answer(terminal.feed(Array("\u{1B}[?5522$p".utf8))), "~[?5522;2$y")
        _ = terminal.feed(Array("\u{1B}[?5522h".utf8))
        XCTAssertEqual(answer(terminal.feed(Array("\u{1B}[?5522$p".utf8))), "~[?5522;1$y")
        XCTAssertTrue(terminal.clipboard.reportsPastes)
        let event = terminal.clipboard.pasteEvent((0..<20).map { "a/\($0)" }), pw = try password(event)
        XCTAssertEqual(Data(base64Encoded: pw)?.count, 22)
        XCTAssertEqual(text(event), "~]5522;type=read:status=OK:pw=\(pw)~\\"
            + "~]5522;type=read:status=DATA:mime=Lg==:pw=\(pw);\(base64((0..<16).map { "a/\($0)" }.joined(separator: " ") + "\n"))~\\"
            + "~]5522;type=read:status=DONE:pw=\(pw)~\\")
        // Only with a name, and once; asking for the types does not use it up.
        let name = ":name=" + base64("app"), wanted = ";" + base64("a/1")
        XCTAssertEqual(read("type=read:pw=\(pw)\(wanted)")?.isGranted, false)
        XCTAssertEqual(read("type=read:pw=\(base64("other"))\(name)\(wanted)")?.isGranted, false)
        XCTAssertEqual(read("type=read:pw=\(pw)\(name);" + base64("."))?.isGranted, false)
        XCTAssertEqual(read("type=read:pw=\(pw)\(name)\(wanted)")?.isGranted, true)
        XCTAssertEqual(read("type=read:pw=\(pw)\(name)\(wanted)")?.isGranted, false)
        // One that is too long is none, not an error.
        XCTAssertEqual(read("type=read:pw=\(base64(String(repeating: "a", count: 200)))\(name)\(wanted)")?.isGranted, false)
        // A write uses it up. A reset forgets all.
        let second = try password(terminal.clipboard.pasteEvent([]))
        XCTAssertNotEqual(second, pw)
        _ = write(id: ":pw=\(second)\(name)")
        XCTAssertEqual(terminal.clipboard.passwords, [])
        for _ in 0..<40 { _ = terminal.clipboard.pasteEvent([]) }
        XCTAssertEqual(terminal.clipboard.passwords.count, 32)
        _ = send("type=write")
        _ = terminal.feed(Array("\u{1B}c".utf8))
        XCTAssertEqual(terminal.clipboard.passwords, [])
        XCTAssertFalse(terminal.clipboard.reportsPastes)
        XCTAssertEqual(send("type=wdata"), [])
    }
}
