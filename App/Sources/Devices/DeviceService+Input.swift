import Foundation
import CmdsCore

/// Taps, swipes, text, keys and the element tree on a running Android emulator (#861). The iOS Simulator has no
/// supported way to take input from a tool, so these refuse it.
extension DeviceService {
    enum InputAction {
        case tap(x: Int, y: Int)
        case swipe(x1: Int, y1: Int, x2: Int, y2: Int, milliseconds: Int)
        case text(String)
        case key(String)
    }

    private func android(_ query: String) async throws -> DeviceInfo {
        let device = try await running(query)
        guard device.platform == .android else {
            throw Failure.tool("input and the element tree are for Android emulators only (the iOS Simulator offers no supported way)")
        }
        return device
    }

    func input(_ query: String, _ action: InputAction) async throws {
        let device = try await android(query)
        let args: Result<[String], AndroidInput.Problem>
        switch action {
        case .tap(let x, let y): args = AndroidInput.tap(x: x, y: y)
        case .swipe(let x1, let y1, let x2, let y2, let ms): args = AndroidInput.swipe(from: (x1, y1), to: (x2, y2), milliseconds: ms)
        case .text(let text): args = AndroidInput.text(text)
        case .key(let key): args = AndroidInput.key(key)
        }
        let checkedArgs: [String]
        switch args {
        case .success(let list): checkedArgs = list
        case .failure(let problem): throw Failure.tool(problem.description)
        }
        let (adb, s) = try adbArgs(device)
        _ = try checked(await Self.run(adb, s + checkedArgs, timeout: 30), "adb input")
    }

    /// The screen's elements (`AndroidUITree.lines`). The dump goes to a file of cmds' own in /data/local/tmp, removed
    /// after it is read; ones a slow dump left behind earlier are removed first. The raw dump is not returned: it holds
    /// password fields' text.
    func uiTree(_ query: String) async throws -> String {
        let device = try await android(query)
        let (adb, s) = try adbArgs(device)
        _ = await Self.run(adb, s + ["shell", "rm", "-f", "/data/local/tmp/cmds-ui-*.xml"], timeout: 10)
        let file = "/data/local/tmp/cmds-ui-\(UUID().uuidString.prefix(8).lowercased()).xml"
        defer {
            Task.detached { _ = await Self.run(adb, s + ["shell", "rm", "-f", file], timeout: 10) }
        }
        _ = try checked(await Self.run(adb, s + ["shell", "uiautomator", "dump", file], timeout: 60), "uiautomator dump")
        let limit = 16 << 20
        let out = await Self.run(adb, s + ["exec-out", "cat", file], timeout: 30, limit: limit)
        _ = try checked(Output(status: out.status, stdout: Data(), stderr: out.stderr, timedOut: out.timedOut), "reading the dump")
        guard out.stdout.count < limit else { throw Failure.tool("the element tree is larger than 16 MB") }
        guard let nodes = AndroidUITree.parse(out.stdout) else {
            throw Failure.tool("uiautomator gave no element tree (the screen may be changing; try again)")
        }
        let lines = AndroidUITree.lines(nodes)
        return lines.isEmpty ? "(no elements with text, a description, an id, or a click action)" : lines.joined(separator: "\n")
    }
}
