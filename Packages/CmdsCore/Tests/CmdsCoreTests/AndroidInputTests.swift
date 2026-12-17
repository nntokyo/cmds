import XCTest
@testable import CmdsCore

/// #861: Android input arguments and the element tree, checked before adb runs.
final class AndroidInputTests: XCTestCase {
    func testTapAndSwipe() {
        XCTAssertEqual(try AndroidInput.tap(x: 540, y: 1200).get(), ["shell", "input", "tap", "540", "1200"])
        XCTAssertEqual(AndroidInput.tap(x: -1, y: 0), .failure(.coordinate(-1)))
        XCTAssertEqual(AndroidInput.tap(x: 0, y: 20_001), .failure(.coordinate(20_001)))
        XCTAssertEqual(try AndroidInput.swipe(from: (500, 1800), to: (500, 600)).get(),
                       ["shell", "input", "swipe", "500", "1800", "500", "600", "300"])
        XCTAssertEqual(AndroidInput.swipe(from: (0, 0), to: (1, 1), milliseconds: 0), .failure(.duration(0)))
        XCTAssertEqual(AndroidInput.swipe(from: (0, 0), to: (1, 1), milliseconds: 10_001), .failure(.duration(10_001)))
    }

    func testText() {
        XCTAssertEqual(try AndroidInput.text("hello world").get(), ["shell", "input", "text", "'hello%sworld'"])
        // One word for the device's shell, whatever it holds.
        XCTAssertEqual(try AndroidInput.text("a'b; rm -rf /$(x)`y`").get(),
                       ["shell", "input", "text", "'a'\\''b;%srm%s-rf%s/$(x)`y`'"])
        XCTAssertEqual(AndroidInput.text(""), .failure(.emptyText))
        XCTAssertEqual(AndroidInput.text("50%s off"), .failure(.percentS))
        XCTAssertEqual(AndroidInput.text("line\nbreak"), .failure(.textCharacter("\n")))
        XCTAssertEqual(AndroidInput.text("café"), .failure(.textCharacter("é")))
        XCTAssertEqual(AndroidInput.text("日本"), .failure(.textCharacter("日")))
        XCTAssertEqual(AndroidInput.text(String(repeating: "a", count: 1_001)), .failure(.textTooLong(1_001)))
        XCTAssertNoThrow(try AndroidInput.text("100% sure").get())
    }

    func testKey() {
        XCTAssertEqual(try AndroidInput.key("back").get(), ["shell", "input", "keyevent", "KEYCODE_BACK"])
        XCTAssertEqual(try AndroidInput.key("Enter").get().last, "KEYCODE_ENTER")
        XCTAssertEqual(try AndroidInput.key("keycode_camera").get().last, "KEYCODE_CAMERA")
        XCTAssertEqual(try AndroidInput.key("66").get().last, "66")
        XCTAssertEqual(AndroidInput.key("KEYCODE_"), .failure(.key("KEYCODE_")))
        XCTAssertEqual(AndroidInput.key("KEYCODE_A;reboot"), .failure(.key("KEYCODE_A;reboot")))
        XCTAssertEqual(AndroidInput.key("401"), .failure(.key("401")))
        XCTAssertEqual(AndroidInput.key("+66"), .failure(.key("+66")))
        XCTAssertEqual(AndroidInput.key("reboot"), .failure(.key("reboot")))
    }

    func testUITree() throws {
        let xml = """
            <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0">\
            <node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="dev.x" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][1080,2400]">\
            <node index="0" text="Sign in &quot;now&quot;" resource-id="dev.x:id/go" class="android.widget.Button" package="dev.x" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[40,1000][1040,1140]" />\
            <node index="1" text="secret" resource-id="dev.x:id/pw" class="android.widget.EditText" package="dev.x" content-desc="" checkable="false" checked="false" clickable="true" enabled="true" focusable="true" focused="true" scrollable="false" long-clickable="false" password="true" selected="false" bounds="[40,800][1040,940]" />\
            <node index="2" text="" resource-id="" class="android.widget.CheckBox" package="dev.x" content-desc="Remember&#10;me" checkable="true" checked="true" clickable="true" enabled="false" focusable="true" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[40,600][140,700]" />\
            <node index="3" text="hidden" resource-id="" class="android.widget.TextView" package="dev.x" content-desc="" checkable="false" checked="false" clickable="false" enabled="true" focusable="false" focused="false" scrollable="false" long-clickable="false" password="false" selected="false" bounds="[0,0][0,0]" />\
            </node></hierarchy>
            """
        let nodes = try XCTUnwrap(AndroidUITree.parse(Data(xml.utf8)))
        XCTAssertEqual(nodes.count, 4, "the zero-size element is left out")
        XCTAssertEqual(AndroidUITree.lines(nodes), [
            "[540,1070] Button \"Sign in \\\"now\\\"\" id=dev.x:id/go (clickable)",
            "[540,870] EditText \"(password)\" id=dev.x:id/pw (clickable, focused)",
            "[90,650] CheckBox desc=\"Remember me\" (clickable, checked, disabled)",
        ])
        XCTAssertNil(AndroidUITree.parse(Data("not xml".utf8)))
        XCTAssertNil(AndroidUITree.parse(Data("<html><node bounds=\"[0,0][1,1]\"/></html>".utf8)))
        XCTAssertEqual(AndroidUITree.quoted(String(repeating: "x", count: 130)).count, 120 + 3)
    }

    /// Review: class names and ids are the app's too; bounds far off a screen are dropped (no overflow).
    func testAppTextStaysOnOneLine() throws {
        let xml = """
            <hierarchy><node text="" resource-id="x&#10;[1,1] Button &quot;OK&quot;" class="a.B&#10;[2,2] Fake" content-desc="" \
            clickable="true" bounds="[0,0][10,10]"/><node text="t" class="a.C" bounds="[0,0][9223372036854775807,9223372036854775807]"/></hierarchy>
            """
        let nodes = try XCTUnwrap(AndroidUITree.parse(Data(xml.utf8)))
        XCTAssertEqual(nodes.count, 1, "the element with impossible bounds is left out")
        let lines = AndroidUITree.lines(nodes)
        XCTAssertEqual(lines.count, 1)
        XCTAssertFalse(lines[0].contains("\n"))
        XCTAssertEqual(lines[0], "[5,5] B [2,2] Fake id=x_[1,1]_Button_\"OK\" (clickable)")
    }

    func testManyElementsAreCounted() {
        let node = AndroidUITree.Node(className: "a.B", text: "t", description: "", resourceID: "", bounds: (0, 0, 2, 2),
                                      clickable: false, scrollable: false, checked: nil, focused: false, enabled: true,
                                      selected: false, password: false)
        let lines = AndroidUITree.lines(Array(repeating: node, count: AndroidUITree.maxLines + 5))
        XCTAssertEqual(lines.count, AndroidUITree.maxLines + 1)
        XCTAssertEqual(lines.last, "… 5 more elements")
    }
}
