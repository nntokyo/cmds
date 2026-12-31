import CmdsCore
import ImageIO
import XCTest
@testable import cmds_cli

private extension ConsoleBuffer {
    static var sample: ConsoleBuffer {
        var buffer = ConsoleBuffer()
        buffer.append(ConsoleEntry(level: .error, source: .rejection, text: "Error: boom", time: 0))
        return buffer
    }
}

/// `cmds mcp` (#76): the JSON-RPC handling and the tools, with the app API replaced by a recorder.
final class MCPServerTests: XCTestCase {
    private struct Request { let method: String; let params: [String: JSONValue?] }

    private var requests: [Request] = []
    private var replies: [String: JSONValue] = [:]
    private var failure: CLIError?
    /// Panes the stub app no longer has: requests to them fail like the app's "pane not found".
    private var closedPanes: Set<String> = []
    /// The stub app's `Pane.openedBy`: pane id → the terminal pane it was opened from.
    private var openers: [String: String] = [:]
    /// The stub app's panes of w1 for pane.list: id → kind.
    private var paneKinds: [String: PaneKind] = ["p1": .terminal]

    private func server(inside: Bool = true, directory: String? = nil) -> MCPServer {
        let environment = inside ? ["CMDS_PANE_ID": "p1", "CMDS_WORKSPACE_ID": "w1"] : [:]
        return MCPServer(environment: environment, call: { [unowned self] method, params, _ in
            self.requests.append(Request(method: method, params: params))
            if let failure = self.failure { throw failure }
            if let pane = params["pane"]??.stringValue, self.closedPanes.contains(pane) {
                throw CLIError.failure("pane not found: \(pane)")
            }
            if method == "pane.close", let pane = params["pane"]??.stringValue {
                if let openedBy = params["openedBy"]??.stringValue, self.openers[pane] != openedBy {
                    throw CLIError.failure("pane \(pane) was not opened from pane \(openedBy)")
                }
                self.closedPanes.insert(pane)
            }
            if method == "pane.split" {
                // As the app does for a split naming its source pane (#165, #171).
                let id = self.replies[method]?["id"]?.stringValue ?? "p9"
                self.paneKinds[id] = PaneKind(rawValue: params["kind"]??.stringValue ?? "terminal") ?? .terminal
                self.openers[id] = params["pane"]??.stringValue
            }
            if method == "pane.read_text" || method == "pane.send_text", let pane = params["pane"]??.stringValue,
               let openedBy = params["openedBy"]??.stringValue, self.openers[pane] != openedBy {
                throw CLIError.failure("pane \(pane) was not opened from pane \(openedBy)")
            }
            if method == "pane.list" {
                return .array(self.paneKinds.keys.sorted().map { id in
                    .object(["id": .string(id), "kind": .string(self.paneKinds[id]!.rawValue), "title": .string("t-\(id)"),
                             "focused": .bool(id == "p1"), "attention": false,
                             "openedBy": self.openers[id].map(JSONValue.string) ?? .null])
                })
            }
            return self.replies[method] ?? .object([:])
        }, directory: directory)
    }

    private func callTool(_ server: MCPServer, _ name: String, _ arguments: String = "{}") -> JSONValue? {
        server.handle(line: #"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"\#(name)","arguments":\#(arguments)}}"#)?["result"]
    }

    private func text(_ result: JSONValue?) -> String? {
        result?["content"]?.arrayValue?.first?["text"]?.stringValue
    }

    func testInitializeNegotiatesTheVersionAndGivesInstructions() throws {
        let response = try XCTUnwrap(server().handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#))
        XCTAssertEqual(response["id"], .number(1))
        XCTAssertEqual(response["result"]?["protocolVersion"]?.stringValue, "2025-03-26")
        XCTAssertEqual(response["result"]?["serverInfo"]?["name"]?.stringValue, "cmds")
        XCTAssertNotNil(response["result"]?["capabilities"]?["tools"])
        XCTAssertTrue(response["result"]?["instructions"]?.stringValue?.contains("instead of Chrome") == true)

        let unknown = server().handle(line: #"{"jsonrpc":"2.0","id":"a","method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        XCTAssertEqual(unknown?["id"], .string("a"))
        XCTAssertEqual(unknown?["result"]?["protocolVersion"]?.stringValue, MCPServer.protocolVersions[0])
    }

    /// Claude Code cuts longer instructions: with every skill on and the on-device model there, the last skill is still in.
    func testInstructionsFitTheLimit() throws {
        let model = OnDeviceModelAccess(isReady: { true }, countTokens: { _ in 0 }, answer: { _, _ in "" })
        let names = SkillCatalog.all.map { JSONValue.string($0.name) }
        let server = MCPServer(environment: ["CMDS_PANE_ID": "p1"], call: { method, _, _ in
            guard method == "skills.list" else { throw CLIError.failure("unexpected: \(method)") }
            return .object(["enabled": .array(names)])
        }, onDeviceModel: model)
        let initialize = server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)?["result"]
        let instructions = try XCTUnwrap(initialize?["instructions"]?.stringValue)
        XCTAssertTrue(instructions.contains("ask_on_device"))
        XCTAssertTrue(instructions.contains("- \(try XCTUnwrap(SkillCatalog.all.last).name): "))
        XCTAssertLessThanOrEqual(instructions.utf16.count, MCPServer.instructionsLimit)
    }

    func testSkillsThatAreOnAreListedReadAndOfferedAsPrompts() throws {
        replies["skills.list"] = .object(["enabled": .array(["web-check", "seo-check", "unknown"])])
        let initialize = server().handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)?["result"]
        XCTAssertNotNil(initialize?["capabilities"]?["prompts"])
        let instructions = try XCTUnwrap(initialize?["instructions"]?.stringValue)
        XCTAssertTrue(instructions.contains("- web-check: "))
        XCTAssertTrue(instructions.contains("- seo-check: "))
        XCTAssertFalse(instructions.contains("- test-run: "), "only the skills that are on")

        let read = text(callTool(server(), "skill", #"{"name":"web-check"}"#))
        XCTAssertTrue(read?.hasPrefix("# Skill: web-check") == true)
        let off = callTool(server(), "skill", #"{"name":"test-run"}"#)
        XCTAssertEqual(off?["isError"], .bool(true))
        XCTAssertTrue(text(off)?.contains("turned off") == true)
        XCTAssertTrue(text(callTool(server(), "skill", #"{"name":"../etc"}"#))?.contains("No cmds skill") == true)

        let prompts = server().handle(line: #"{"jsonrpc":"2.0","id":2,"method":"prompts/list"}"#)?["result"]?["prompts"]?.arrayValue ?? []
        XCTAssertEqual(prompts.compactMap { $0["name"]?.stringValue }, ["web-check", "seo-check"])
        let prompt = server().handle(line: #"{"jsonrpc":"2.0","id":3,"method":"prompts/get","params":{"name":"seo-check","arguments":{"task":"the top page"}}}"#)?["result"]
        let message = try XCTUnwrap(prompt?["messages"]?.arrayValue?.first?["content"]?["text"]?.stringValue)
        XCTAssertTrue(message.contains("# Skill: seo-check"))
        XCTAssertTrue(message.hasSuffix("## Task\n\nthe top page"))
        XCTAssertEqual(server().handle(line: #"{"jsonrpc":"2.0","id":4,"method":"prompts/get","params":{"name":"test-run"}}"#)?["error"]?["code"], .number(-32602))

        // Outside cmds, and with an app that cannot tell: no skills.
        XCTAssertEqual(server(inside: false).handle(line: #"{"jsonrpc":"2.0","id":5,"method":"prompts/list"}"#)?["result"]?["prompts"], .array([]))
        failure = CLIError.failure("unknown method")
        let failing = server()
        XCTAssertEqual(failing.handle(line: #"{"jsonrpc":"2.0","id":6,"method":"initialize","params":{}}"#)?["result"]?["instructions"]?.stringValue,
                       MCPServer.instructions)
        let unavailable = callTool(failing, "skill", #"{"name":"web-check"}"#)
        XCTAssertEqual(unavailable?["isError"], .bool(true))
        XCTAssertEqual(text(unavailable), MCPServer.skillsUnavailable, "not \"turned off\"")
        // A failed app is not asked again at once.
        let asked = requests.filter { $0.method == "skills.list" }.count
        _ = failing.handle(line: #"{"jsonrpc":"2.0","id":7,"method":"prompts/list"}"#)
        XCTAssertEqual(requests.filter { $0.method == "skills.list" }.count, asked)
    }

    /// Every `snake_case` tool a skill names in backticks is one of ours, and every skill it points to exists, so a
    /// renamed tool cannot leave a guide pointing at nothing.
    func testSkillsNameOnlyToolsAndSkillsThatExist() throws {
        let tools = Set(MCPServer.tools.map(\.name))
        let names = Set(SkillCatalog.all.map(\.name))
        let code = try NSRegularExpression(pattern: "`([a-z0-9_-]+)`")
        for skill in SkillCatalog.all {
            let text = skill.description + "\n" + skill.body
            for match in code.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let word = String(text[Range(match.range(at: 1), in: text)!])
                if word.contains("_"), word.hasPrefix("browser") || word.hasPrefix("terminal") || word.hasPrefix("list")
                    || ["open_file", "system_stats", "close_pane", "set_status"].contains(word) {
                    XCTAssertTrue(tools.contains(word), "\(skill.name) names the unknown tool \(word)")
                }
            }
            for match in try NSRegularExpression(pattern: "skill `([a-z0-9-]+)`").matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let other = String(text[Range(match.range(at: 1), in: text)!])
                XCTAssertTrue(names.contains(other), "\(skill.name) points to the unknown skill \(other)")
            }
        }
        // Plain mentions of browser_sign_in etc. in descriptions (without backticks) are tools too.
        for skill in SkillCatalog.all {
            for word in skill.description.split(whereSeparator: { !$0.isLetter && $0 != "_" }) where word.contains("_") {
                XCTAssertTrue(tools.contains(String(word)), "\(skill.name): \(word)")
            }
        }
    }

    func testNotificationsGetNoResponseAndUnknownMethodsAnError() {
        let server = server()
        XCTAssertNil(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#))
        XCTAssertEqual(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"resources/list"}"#)?["error"]?["code"], .number(-32601))
        XCTAssertEqual(server.handle(line: "not json")?["error"]?["code"], .number(-32700))
        XCTAssertEqual(server.handle(line: "[]")?["error"]?["code"], .number(-32600))
        XCTAssertEqual(server.handle(line: #"{"jsonrpc":"2.0","id":3,"method":"ping"}"#)?["result"], .object([:]))
        XCTAssertEqual(server.handle(line: #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"nope"}}"#)?["error"]?["code"], .number(-32602))
    }

    func testToolsAreListedOnlyInsideCmds() {
        let inside = server().handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?["result"]?["tools"]?.arrayValue ?? []
        XCTAssertEqual(inside.compactMap { $0["name"]?.stringValue },
                       ["browser_open", "browser_profile", "browser_navigate", "browser_url", "browser_eval", "browser_snapshot", "browser_set_viewport",
                        "browser_console", "browser_source", "browser_seo", "browser_snapshot_tree", "browser_click", "browser_fill", "browser_upload", "browser_sign_in", "browser_wait_for",
                        "browser_network", "browser_point", "browser_responsive", "browser_watch", "open_file", "device_list", "device_boot", "device_shutdown", "device_show", "device_install", "device_launch", "device_terminate",
                        "device_open_url", "device_screenshot", "device_record", "device_tap", "device_swipe", "device_type", "device_key", "device_ui", "device_logs", "video_info", "video_frames", "video_edit", "video_status", "terminal_split", "terminal_read", "terminal_send", "terminal_wait", "list_panes",
                        "list_ports", "system_stats", "list_processes", "close_pane", "set_status", "list_agents", "team_status", "notify_user",
                        "list_schedules", "propose_schedule", "request_schedule_run", "list_workspaces", "create_workspace",
                        "set_workspace_group", "move_workspace", "rename_workspace", "track_issue", "skill", "local_llm", "local_llm_chat"])
        XCTAssertEqual(server(inside: false).handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?["result"]?["tools"], .array([]))

        let result = callTool(server(inside: false), "browser_open", #"{"url":"http://localhost:3000"}"#)
        XCTAssertEqual(result?["isError"], .bool(true))
        XCTAssertTrue(requests.isEmpty)
    }

    func testBrowserProfileShowsAndSetsTheTerminalsOrAPanesProfile() {
        let server = server()
        replies["browser.profile"] = .object(["pane": "p1", "profiles": .array([])])
        XCTAssertEqual(text(callTool(server, "browser_profile")),
                       "Pages opened from your terminal use the login profile shared (default).\nNo named profiles yet.")
        XCTAssertEqual(requests.last?.method, "browser.profile")
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p1"))
        XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, .string("p1"))
        XCTAssertNil(requests.last?.params["profile"] ?? nil)  // just shows

        replies["browser.profile"] = .object(["pane": "p9", "profile": "work", "profiles": .array(["work"])])
        XCTAssertEqual(text(callTool(server, "browser_profile", #"{"profile":" work ","pane":"p9"}"#)),
                       "p9 uses the login profile \"work\".\nProfiles: \"work\"")
        XCTAssertEqual(requests.last?.params["profile"] ?? nil, .string("work"))
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p9"))

        _ = callTool(server, "browser_profile", #"{"profile":""}"#)
        XCTAssertEqual(requests.last?.params["profile"] ?? nil, .string(""))  // back to the shared data

        let count = requests.count
        let bad = callTool(server, "browser_profile", #"{"profile":"\#(String(repeating: "x", count: 65))"}"#)
        XCTAssertEqual(bad?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)  // refused before asking the app
    }

    func testBrowserOpenPassesTheProfile() {
        let server = server()
        replies["browser.open"] = .object(["id": "p9"])
        _ = callTool(server, "browser_open", #"{"url":"https://example.com","profile":"agent-a"}"#)
        XCTAssertEqual(requests.last?.params["profile"] ?? nil, .string("agent-a"))
        _ = callTool(server, "browser_open", #"{"url":"https://example.com"}"#)
        XCTAssertNil(requests.last?.params["profile"] ?? nil)  // the terminal's
        XCTAssertEqual(callTool(server, "browser_open", #"{"url":"https://example.com","profile":"   "}"#)?["isError"], .bool(true))
    }

    func testAgentsMakeAProfileOnlyOnPurposeAndCanUseTemporaryData() {
        let server = server()
        let page = #""url":"https://example.com""#
        replies["browser.open"] = .object(["id": "p9", "profile": "seo-check"])
        _ = callTool(server, "browser_open", "{\(page),\"profile\":\"seo-check\"}")
        XCTAssertEqual(requests.last?.params["newProfile"] ?? nil, .bool(false))
        replies["browser.open"] = .object(["id": "p9", "profile": "seo-check", "createdProfile": "seo-check"])
        XCTAssertTrue(text(callTool(server, "browser_open", "{\(page),\"profile\":\"seo-check\",\"newProfile\":true}"))?
            .contains("Made the login profile \"seo-check\"") == true)
        XCTAssertEqual(requests.last?.params["newProfile"] ?? nil, .bool(true))
        _ = callTool(server, "browser_open", "{\(page)}")
        XCTAssertNil(requests.last?.params["newProfile"] ?? nil)

        replies["browser.open"] = .object(["id": "p9", "profile": "temporary:0a1b2c3d"])
        XCTAssertTrue(text(callTool(server, "browser_open", "{\(page),\"temporary\":true}"))?.contains("temporary:0a1b2c3d") == true)
        XCTAssertEqual(requests.last?.params["temporary"] ?? nil, .bool(true))
        XCTAssertNil(requests.last?.params["profile"] ?? nil)
        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_open", "{\(page),\"temporary\":true,\"profile\":\"a\"}")?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)

        for bad in [#""temporary":"true""#, #""temporary":1"#, #""profile":"a","newProfile":"true""#] {
            XCTAssertEqual(callTool(server, "browser_open", "{\(page),\(bad)}")?["isError"], .bool(true), bad)
        }
        XCTAssertEqual(requests.count, count)

        // Nothing set for the terminal: not "shared", which reads as a reason to make a profile.
        replies["browser.profile"] = .object(["pane": "p1", "profiles": .array([]), "automatic": true])
        let automatic = text(callTool(server, "browser_profile", "{}"))
        XCTAssertTrue(automatic?.contains("the one of your workspace") == true && automatic?.contains("shared") == false, automatic ?? "")

        // An older app ignores `temporary`: never silently a page with kept sign-ins.
        replies["browser.open"] = .object(["id": "p9", "profile": "work"])
        XCTAssertEqual(callTool(server, "browser_open", "{\(page),\"temporary\":true}")?["isError"], .bool(true))
        replies["browser.profile"] = .object(["pane": "p1", "profiles": .array([])])
        XCTAssertEqual(callTool(server, "browser_profile", #"{"temporary":true}"#)?["isError"], .bool(true))
        replies["browser.profile"] = .object(["pane": "p1", "profile": "temporary:0a1b2c3d", "profiles": .array([])])
        XCTAssertTrue(text(callTool(server, "browser_profile", #"{"temporary":true}"#))?.contains("temporary data") == true)
    }

    func testBrowserOpenSaysWhenTheAppHasNoProfiles() {
        let server = server()
        replies["browser.open"] = .object(["id": "p9"])  // an older app: no `profile` in its answer
        let result = callTool(server, "browser_open", #"{"url":"https://example.com","profile":"agent-a"}"#)
        XCTAssertEqual(result?["isError"], .bool(true))
        XCTAssertTrue(text(result)?.contains("no login profiles") == true)
        replies["browser.open"] = .object(["id": "p9", "profile": "agent-a"])
        XCTAssertEqual(text(callTool(server, "browser_open", #"{"url":"https://example.com","profile":"agent-a"}"#)),
                       "Opened browser pane p9.")
    }

    func testBrowserOpenSplitsWithoutFocusAndLaterToolsUseThatPane() {
        let server = server()
        replies["browser.open"] = .object(["id": "p9"])
        XCTAssertEqual(text(callTool(server, "browser_open", #"{"url":"http://localhost:3000"}"#)), "Opened browser pane p9.")
        XCTAssertEqual(requests.last?.method, "browser.open")
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p1"))
        XCTAssertEqual(requests.last?.params["focus"] ?? nil, .bool(false))

        replies["browser.eval"] = .object(["value": .object(["n": 1])])
        XCTAssertEqual(text(callTool(server, "browser_eval", #"{"script":"({n: 1})"}"#)), #"{"n":1}"#)
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p9"))
        XCTAssertNil(requests.last?.params["timeout"] ?? nil)  // the app's default
        _ = callTool(server, "browser_eval", #"{"script":"1","timeout":2.5}"#)
        XCTAssertEqual(requests.last?.params["timeout"] ?? nil, .number(2.5))
        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_eval", #"{"script":"1","timeout":0}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)  // refused before anything is sent (#338)

        _ = callTool(server, "browser_url", #"{"pane":"p4"}"#)
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p4"))
    }

    /// browser_set_viewport (#168) sends `browser.set_viewport` with the same params as `cmds browser device`.
    func testSetViewport() {
        let server = server()
        replies["browser.set_viewport"] = BrowserEmulation(device: "iphone-se", size: .init(width: 667, height: 375),
                                                           userAgent: DevicePreset.iPhoneUserAgent, colorScheme: .dark).json
        let result = callTool(server, "browser_set_viewport", #"{"device":"iphone-se","rotate":true,"colorScheme":"dark","pane":"p4"}"#)
        XCTAssertEqual(result?["isError"], .bool(false))
        XCTAssertEqual(text(result), "iPhone SE 667×375 (rotated), user agent iPhone Safari, color scheme dark")
        XCTAssertEqual(requests.last?.method, "browser.set_viewport")
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p4"))
        XCTAssertEqual(requests.last?.params["device"] ?? nil, .string("iphone-se"))
        XCTAssertEqual(requests.last?.params["rotate"] ?? nil, .bool(true))
        XCTAssertEqual(requests.last?.params["colorScheme"] ?? nil, .string("dark"))

        _ = callTool(server, "browser_set_viewport", #"{"device":"500x900","userAgent":""}"#)
        XCTAssertEqual(requests.last?.params["width"] ?? nil, .number(500))
        XCTAssertEqual(requests.last?.params["height"] ?? nil, .number(900))
        XCTAssertEqual(requests.last?.params["userAgent"] ?? nil, .string(""))
        XCTAssertEqual(requests.last?.params["workspace"] ?? nil, .string("w1"))

        // Bad values are refused before anything is sent.
        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_set_viewport", #"{"device":"nokia"}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server, "browser_set_viewport", #"{"colorScheme":"sepia"}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)
        let definition = MCPServer.tools.first { $0.name == "browser_set_viewport" }?.definition
        XCTAssertTrue(definition?["description"]?.stringValue?.contains("device pixel ratio") == true)
    }

    /// browser_snapshot (#169): full page, element and several devices, one image per size after a line naming it.
    func testSnapshotVariants() {
        let server = server()
        replies["browser.snapshot"] = BrowserSnapshotImage.result([
            BrowserSnapshotImage(device: "iphone", width: 393, height: 2000, png: Data([1])),
            BrowserSnapshotImage(device: "ipad", width: 820, height: 1800, png: Data([2])),
        ])
        let result = callTool(server, "browser_snapshot", #"{"pane":"p4","fullPage":true,"devices":["iphone","ipad"]}"#)
        XCTAssertEqual(result?["isError"], .bool(false))
        let content = result?["content"]?.arrayValue ?? []
        XCTAssertEqual(content.map { $0["type"]?.stringValue ?? "" }, ["text", "image", "text", "image"])
        XCTAssertEqual(content[0]["text"]?.stringValue, "iphone, full page, 393×2000 CSS px")
        XCTAssertEqual(content[3]["data"]?.stringValue, Data([2]).base64EncodedString())
        XCTAssertEqual(requests.last?.params["fullPage"] ?? nil, .bool(true))
        XCTAssertEqual(requests.last?.params["devices"] ?? nil, .array(["iphone", "ipad"]))
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p4"))

        // A plain snapshot stays one image.
        replies["browser.snapshot"] = BrowserSnapshotImage.result([BrowserSnapshotImage(device: nil, width: 1, height: 1, png: Data([1]))])
        XCTAssertEqual(callTool(server, "browser_snapshot")?["content"]?.arrayValue?.map { $0["type"]?.stringValue ?? "" }, ["image"])

        // Bad arguments are refused before anything is sent.
        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_snapshot", #"{"device":"nokia"}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)

        // An app older than #169 ignores the params and returns the visible page: say so instead of passing it off.
        replies["browser.snapshot"] = .object(["png_base64": "AQ=="])
        let old = callTool(server, "browser_snapshot", #"{"selector":"h1"}"#)
        XCTAssertEqual(old?["isError"], .bool(true))
        XCTAssertTrue(text(old)?.contains("update cmds") == true)
        XCTAssertEqual(callTool(server, "browser_snapshot")?["isError"], .bool(false))
    }

    /// browser_responsive (#170): with a url it opens a pane (recorded as ours) and turns the view on.
    func testResponsive() {
        let server = server()
        replies["browser.open"] = .object(["id": "p9"])
        replies["browser.set_responsive"] = BrowserResponsive(devices: ["iphone-se", "ipad"]).json
        let opened = callTool(server, "browser_responsive", #"{"url":"http://localhost:3000","devices":["iphone-se","ipad"]}"#)
        XCTAssertEqual(text(opened), "Opened browser pane p9: responsive view: iphone-se, ipad.")
        XCTAssertEqual(requests.map(\.method), ["browser.open", "browser.set_responsive"])
        XCTAssertEqual(requests[0].params["focus"] ?? nil, .bool(false))
        XCTAssertEqual(requests[1].params["pane"] ?? nil, .string("p9"))
        XCTAssertEqual(requests[1].params["on"] ?? nil, .bool(true))
        XCTAssertEqual(requests[1].params["devices"] ?? nil, .array(["iphone-se", "ipad"]))
        XCTAssertEqual(server.openedPanes, ["p9"])

        replies["browser.set_responsive"] = BrowserResponsive.offJSON
        XCTAssertEqual(text(callTool(server, "browser_responsive", #"{"off":true}"#)), "responsive view off")
        XCTAssertEqual(requests.last?.params["on"] ?? nil, .bool(false))
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p9"), "the pane this server opened last")

        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_responsive", #"{"devices":["iphone"]}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server, "browser_responsive", #"{"url":"http://x.test","pane":"p2"}"#)?["isError"], .bool(true))
        // #203: a non-boolean off is refused, not taken as on.
        let sent = requests.count
        let refused = callTool(server, "browser_responsive", #"{"pane":"p2","off":"yes"}"#)
        XCTAssertEqual(refused?["isError"], .bool(true))
        XCTAssertEqual(text(refused), "off must be a boolean")
        XCTAssertEqual(requests.count, sent)
        XCTAssertEqual(requests.count, count)

        // A responsive pane's plain snapshot: one labelled image per frame.
        replies["browser.snapshot"] = BrowserSnapshotImage.result([
            BrowserSnapshotImage(device: "iphone", width: 393, height: 852, png: Data([1])),
            BrowserSnapshotImage(device: "ipad", width: 820, height: 1180, png: Data([2])),
        ])
        let shot = callTool(server, "browser_snapshot")?["content"]?.arrayValue ?? []
        XCTAssertEqual(shot.map { $0["type"]?.stringValue ?? "" }, ["text", "image", "text", "image"])
    }

    /// DevTools tools (#167): console lines, the tree's text, click / fill / wait_for params, bad arguments refused.
    func testDevTools() {
        let server = server()
        replies["browser.console"] = ConsoleBuffer.sample.json(level: nil, since: nil, limit: nil)
        let console = text(callTool(server, "browser_console", #"{"pane":"p4","level":"error","clear":true}"#)) ?? ""
        XCTAssertTrue(console.contains("Unhandled rejection: Error: boom"), console)
        XCTAssertEqual(requests.last?.params["level"] ?? nil, .string("error"))
        XCTAssertEqual(requests.last?.params["clear"] ?? nil, .bool(true))

        replies["browser.snapshot_tree"] = .object(["title": "Form", "url": "http://x.test/", "text": "- button \"Go\" [ref=e1]\n",
                                                    "truncated": false, "count": 1])
        XCTAssertEqual(text(callTool(server, "browser_snapshot_tree", #"{"pane":"p4"}"#)),
                       "Form — http://x.test/\n- button \"Go\" [ref=e1]\n")

        replies["browser.fill"] = .object(["ref": "e2", "value": "x"])
        XCTAssertEqual(text(callTool(server, "browser_fill", #"{"pane":"p4","ref":"e2","value":"x"}"#)), "Filled e2.")
        XCTAssertEqual(requests.last?.params["ref"] ?? nil, .string("e2"))
        XCTAssertEqual(requests.last?.params["value"] ?? nil, .string("x"))
        replies["browser.click"] = .object(["ref": "e7"])
        XCTAssertEqual(text(callTool(server, "browser_click", ##"{"pane":"p4","selector":"#go"}"##)), "Clicked e7.")
        XCTAssertEqual(requests.last?.params["selector"] ?? nil, .string("#go"))

        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_click", #"{"pane":"p4"}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server, "browser_wait_for", #"{"pane":"p4","timeout":5}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server, "browser_console", #"{"level":"loud"}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)

        // The app's timeout error reaches the agent as a tool error.
        failure = CLIError.failure("timed out after 1 s waiting for text \"Saved\"")
        let timedOut = callTool(server, "browser_wait_for", #"{"pane":"p4","text":"Saved","timeout":1}"#)
        XCTAssertEqual(timedOut?["isError"], .bool(true))
        XCTAssertTrue(text(timedOut)?.contains("timed out") == true)
        failure = CLIError.failure("method not found: browser.console")
        XCTAssertEqual(text(callTool(server, "browser_console", #"{"pane":"p4"}"#)), "this cmds app has no browser.console; update cmds")
        failure = nil
    }

    /// browser_network: the filters reach the app; the entries come back as lines; nothing recorded says so.
    func testBrowserNetwork() {
        let server = server()
        replies["browser.network"] = .object(["entries": .array([.object([
            "seq": 3, "kind": "fetch", "method": "GET", "url": "http://x.test/api", "status": 404, "duration": 12, "time": 0,
        ])]), "dropped": 0, "last": 3])
        let text = self.text(callTool(server, "browser_network", #"{"pane":"p4","failed":true,"limit":5}"#)) ?? ""
        XCTAssertTrue(text.contains("GET   404    12 ms  fetch    http://x.test/api"), text)
        XCTAssertEqual(requests.last?.method, "browser.network")
        XCTAssertEqual(requests.last?.params["failed"] ?? nil, .bool(true))
        XCTAssertEqual(requests.last?.params["limit"] ?? nil, .number(5))
        replies["browser.network"] = .object(["entries": .array([]), "dropped": 0, "last": 0])
        XCTAssertEqual(self.text(callTool(server, "browser_network", #"{"pane":"p4","failed":true}"#)), "No failed requests.")
        XCTAssertEqual(callTool(server, "browser_network", #"{"pane":"p4","limit":-2}"#)?["isError"], .bool(true))
    }

    /// browser_point: the prompt and timeout reach the app; its facts are the answer; a cancel is a tool error.
    func testBrowserPoint() {
        let server = server()
        replies["browser.point"] = .object(["text": "Element: button \"Save\"\nSelector: #save", "element": .object([:])])
        XCTAssertEqual(text(callTool(server, "browser_point", #"{"pane":"p4","prompt":"the wrong button","timeout":30}"#)),
                       "Element: button \"Save\"\nSelector: #save")
        XCTAssertEqual(requests.last?.method, "browser.point")
        XCTAssertEqual(requests.last?.params["prompt"] ?? nil, .string("the wrong button"))
        XCTAssertEqual(requests.last?.params["timeout"] ?? nil, .number(30))

        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_point", #"{"pane":"p4","timeout":0}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server, "browser_point", #"{"pane":"p4","prompt":5}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count, "bad arguments never reach the app")

        failure = CLIError.failure("the user did not point at an element")
        let cancelled = callTool(server, "browser_point", #"{"pane":"p4"}"#)
        XCTAssertEqual(cancelled?["isError"], .bool(true))
        XCTAssertTrue(text(cancelled)?.contains("did not point") == true)
        XCTAssertEqual(requests.last?.params["timeout"] ?? nil, .number(ElementPoint.defaultAgentTimeout))
        failure = nil
    }

    /// Web development tools: the page source (cut to maxChars) and the SEO report's text.
    func testSourceAndSEO() {
        let server = server()
        replies["browser.source"] = .object(["url": "https://x.test/", "source": .string(String(repeating: "a", count: 50)),
                                             "rendered": false, "truncated": false, "length": 50, "status": 200])
        let source = text(callTool(server, "browser_source", #"{"pane":"p4","maxChars":10}"#)) ?? ""
        XCTAssertTrue(source.hasPrefix("https://x.test/ — HTML from the server, HTTP 200 (first 10 of 50 characters)"), source)
        XCTAssertTrue(source.hasSuffix("\n\n" + String(repeating: "a", count: 10)), source)
        XCTAssertNil(requests.last?.params["rendered"] ?? nil)
        _ = callTool(server, "browser_source", #"{"pane":"p4","rendered":true}"#)
        XCTAssertEqual(requests.last?.params["rendered"] ?? nil, .bool(true))
        XCTAssertNil(requests.last?.params["fetch"] ?? nil)
        replies["browser.source"] = .object(["url": "https://x.test/", "source": "<html>", "rendered": true, "notCached": true,
                                             "truncated": false, "length": 6])
        let notCached = text(callTool(server, "browser_source", #"{"pane":"p4"}"#)) ?? ""
        XCTAssertTrue(notCached.contains("not in the cache"), notCached)
        _ = callTool(server, "browser_source", #"{"pane":"p4","fetch":true}"#)
        XCTAssertEqual(requests.last?.params["fetch"] ?? nil, .bool(true))
        XCTAssertNotEqual(callTool(server, "browser_source", #"{"pane":"p4","maxChars":1e20}"#)?["isError"], .bool(true),
                          "a huge maxChars is clamped, not a crash")
        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_source", #"{"pane":"p4","maxChars":0}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)

        let report = SEOReport(facts: PageFacts(url: "https://x.test/", title: "Hello"))
        var value = (try? JSONValue.from(report)) ?? .null
        if case .object(var object) = value { object["text"] = .string(report.text); value = .object(object) }
        replies["browser.seo"] = value
        let seo = text(callTool(server, "browser_seo", #"{"pane":"p4","open":true}"#)) ?? ""
        XCTAssertTrue(seo.hasPrefix("SEO "), seo)
        XCTAssertTrue(seo.contains("✗ h1: no <h1>"), seo)
        XCTAssertEqual(requests.last?.params["open"] ?? nil, .bool(true))
    }

    /// browser_watch (#252): on unless off, a relative dir is refused before anything is sent.
    func testWatch() {
        let server = server()
        replies["browser.watch"] = BrowserWatch.json(BrowserWatch(folder: "/p"), active: true)
        XCTAssertEqual(text(callTool(server, "browser_watch", #"{"pane":"p2"}"#)), "watching /p")
        XCTAssertEqual(requests.last?.params["on"] ?? nil, .bool(true))
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p2"))
        replies["browser.watch"] = BrowserWatch.json(nil)
        XCTAssertEqual(text(callTool(server, "browser_watch", #"{"pane":"p2","off":true}"#)), "off")
        XCTAssertEqual(requests.last?.params["off"] ?? nil, .bool(true))
        XCTAssertNil(requests.last?.params["on"] ?? nil)
        let count = requests.count
        XCTAssertEqual(callTool(server, "browser_watch", #"{"pane":"p2","dir":"site"}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)
    }

    func testBrowserToolsWithoutAnOpenedPaneTargetTheWorkspace() {
        _ = callTool(server(), "browser_url")
        XCTAssertNil(requests.last?.params["pane"] ?? nil)
        XCTAssertEqual(requests.last?.params["workspace"] ?? nil, .string("w1"))
    }

    func testAClosedLastPaneFallsBackToTheWorkspace() {
        let server = server()
        replies["browser.open"] = .object(["id": "p9"])
        _ = callTool(server, "browser_open", #"{"url":"https://example.com"}"#)
        closedPanes = ["p9"]  // the user closed it

        XCTAssertEqual(callTool(server, "browser_url")?["isError"], .bool(false))
        XCTAssertNil(requests.last?.params["pane"] ?? nil)
        XCTAssertEqual(requests.last?.params["workspace"] ?? nil, .string("w1"))
        XCTAssertEqual(server.openedPanes, [])

        // An explicit pane is not replaced: its error is the answer.
        XCTAssertEqual(callTool(server, "browser_url", #"{"pane":"p9"}"#)?["isError"], .bool(true))
    }

    func testSnapshotReturnsAnImage() throws {
        replies["browser.snapshot"] = .object(["png_base64": "iVBORw0K"])
        let content = try XCTUnwrap(callTool(server(), "browser_snapshot")?["content"]?.arrayValue?.first)
        XCTAssertEqual(content["type"]?.stringValue, "image")
        XCTAssertEqual(content["mimeType"]?.stringValue, "image/png")
        XCTAssertEqual(content["data"]?.stringValue, "iVBORw0K")
    }

    func testClosePaneClosesAPaneTheServerOpened() {
        let server = server()
        replies["browser.open"] = .object(["id": "p9"])
        _ = callTool(server, "browser_open", #"{"url":"https://example.com"}"#)
        XCTAssertEqual(callTool(server, "close_pane", #"{"pane":"p9"}"#)?["isError"], .bool(false))
        XCTAssertEqual(requests.last?.method, "pane.close")
        XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, nil)
        XCTAssertEqual(server.openedPanes, [])
        XCTAssertEqual(callTool(server, "close_pane", #"{"pane":"p9"}"#)?["isError"], .bool(true))  // gone
    }

    /// #165: a pane opened from the same terminal with the CLI, or by an earlier server (MCP restart).
    func testClosePaneClosesAPaneOpenedFromTheSameTerminal() {
        openers["p9"] = "p1"
        let server = server()  // a new server that never opened p9
        XCTAssertEqual(text(callTool(server, "close_pane", #"{"pane":"p9"}"#)), "Closed p9.")
        XCTAssertEqual(requests.last?.method, "pane.close")
        XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, .string("p1"))
        XCTAssertTrue(closedPanes.contains("p9"))
    }

    func testClosePaneRefusesPanesFromAnotherTerminalOrWithoutOpener() throws {
        openers["p8"] = "p2"
        let server = server()
        for pane in ["p8", "p7", "p1"] {  // another terminal's pane, one the user opened, our own terminal
            let refused = callTool(server, "close_pane", #"{"pane":"\#(pane)"}"#)
            XCTAssertEqual(refused?["isError"], .bool(true))
            let message = try XCTUnwrap(text(refused))
            XCTAssertTrue(message.contains("was not opened from your terminal (p1)"), message)
            XCTAssertTrue(message.contains("`cmds close-pane \(pane)`"), message)
            XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, .string("p1"))
        }
        XCTAssertTrue(closedPanes.isEmpty)
    }

    // MARK: Terminal tools (#171)

    func testTerminalSplitOpensATerminalWithoutFocusAndTypesTheCommand() throws {
        let server = server()
        replies["pane.split"] = .object(["id": "p9", "kind": "terminal"])
        let result = callTool(server, "terminal_split", #"{"command":"npm run dev","direction":"down","cwd":"/tmp"}"#)
        XCTAssertEqual(result?["isError"], .bool(false))
        XCTAssertEqual(text(result), "Opened terminal pane p9 running: npm run dev")
        let split = try XCTUnwrap(requests.first { $0.method == "pane.split" })
        XCTAssertEqual(split.params["pane"] ?? nil, .string("p1"))
        XCTAssertEqual(split.params["kind"] ?? nil, .string("terminal"))
        XCTAssertEqual(split.params["direction"] ?? nil, .string("down"))
        XCTAssertEqual(split.params["focus"] ?? nil, .bool(false))
        XCTAssertNil(split.params["command"] ?? nil)  // typed into the shell instead, so the pane outlives it
        XCTAssertEqual(requests.last?.method, "pane.send_text")
        XCTAssertEqual(requests.last?.params["text"] ?? nil, .string("npm run dev\n"))
        XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, .string("p1"))
        XCTAssertEqual(server.openedPanes, ["p9"])

        XCTAssertEqual(callTool(server, "terminal_split", #"{"direction":"left"}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server, "terminal_split", #"{"cwd":"/nonexistent/cmds-mcp"}"#)?["isError"], .bool(true))
        requests.removeAll()
        XCTAssertEqual(text(callTool(server, "terminal_split")), "Opened terminal pane p9.")
        XCTAssertEqual(requests.map(\.method), ["pane.split"])
    }

    func testTerminalReadAndSendReachPanesOpenedFromTheTerminal() throws {
        openers["p9"] = "p1"  // e.g. `cmds split` in our terminal, or an earlier server
        paneKinds["p9"] = .terminal
        replies["pane.read_text"] = .object(["text": "ready on :3000"])
        let server = server()
        XCTAssertEqual(text(callTool(server, "terminal_read", #"{"pane":"p9"}"#)), "ready on :3000")
        XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, .string("p1"))
        XCTAssertNil(requests.last?.params["scrollback"] ?? nil)
        _ = callTool(server, "terminal_read", #"{"pane":"p9","lines":999999}"#)
        XCTAssertEqual(requests.last?.params["scrollback"] ?? nil, .number(Double(MCPServer.maxReadLines)))
        XCTAssertEqual(callTool(server, "terminal_read", #"{"pane":"p9","lines":0}"#)?["isError"], .bool(true))

        XCTAssertEqual(text(callTool(server, "terminal_send", #"{"pane":"p9","text":"q"}"#)), "Typed into p9.")
        XCTAssertEqual(requests.last?.params["text"] ?? nil, .string("q"))
        _ = callTool(server, "terminal_send", #"{"pane":"p9","text":"ls","enter":true}"#)
        XCTAssertEqual(requests.last?.params["text"] ?? nil, .string("ls\n"))
        XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, .string("p1"))
        _ = callTool(server, "terminal_send", #"{"pane":"p9","text":"","enter":true}"#)  // just Return
        XCTAssertEqual(requests.last?.params["text"] ?? nil, .string("\n"))
        XCTAssertEqual(callTool(server, "terminal_send", #"{"pane":"p9","text":""}"#)?["isError"], .bool(true))
        XCTAssertTrue(text(callTool(server, "terminal_send", #"{"pane":"p9","text":""}"#))?.contains("enter: true") ?? false)  // #748
        requests.removeAll()
        _ = callTool(server, "terminal_send", #"{"pane":"p9","enter":true}"#)  // no text: just Return (#760)
        XCTAssertEqual(requests.last?.params["text"] ?? nil, .string("\n"))
        XCTAssertEqual(callTool(server, "terminal_send", #"{"pane":"p9"}"#)?["isError"], .bool(true))  // nothing to type
        requests.removeAll()
        _ = callTool(server, "terminal_send", #"{"pane":"p9","text":null,"enter":true}"#)
        XCTAssertEqual(requests.last?.params["text"] ?? nil, .string("\n"))
    }

    /// #1305: an app that does not know `if_empty` would type all the same, so nothing is sent to it.
    func testTerminalSendIfEmpty() throws {
        openers["p9"] = "p1"
        paneKinds["p9"] = .terminal
        replies["pane.read_text"] = .object(["text": "~ %"])
        let server = server()
        XCTAssertEqual(callTool(server, "terminal_send", #"{"pane":"p9","text":"ls","if_empty":true}"#)?["isError"], .bool(true))
        XCTAssertFalse(requests.contains { $0.method == "pane.send_text" })
        XCTAssertEqual(callTool(server, "terminal_send", #"{"pane":"p9","text":"ls","if_empty":"true"}"#)?["isError"], .bool(true))
        XCTAssertThrowsError(try cmds_cli.perform { throw RPCError(code: 409, message: PaneSendGate.Refusal.question.message) }) {
            XCTAssertEqual(($0 as? CLIError)?.code, .refused)
        }
        XCTAssertThrowsError(try cmds_cli.perform { throw RPCError(code: 409, message: "busy") }) { XCTAssertEqual(($0 as? CLIError)?.code, .failure) }
        replies["pane.read_text"] = .object(["text": "~ %", "input": .object(["state": "empty"])])
        XCTAssertEqual(text(callTool(server, "terminal_send", #"{"pane":"p9","text":"ls","if_empty":true}"#)), "Typed into p9.")
        XCTAssertEqual(requests.last?.params["ifEmpty"] ?? nil, .bool(true))
        _ = callTool(server, "terminal_send", #"{"pane":"p9","text":"ls"}"#)
        XCTAssertNil(requests.last?.params["ifEmpty"] ?? nil)
    }

    func testTerminalWaitWaitsForTheCommandTypedLast() throws {
        openers["p9"] = "p1"
        paneKinds["p9"] = .terminal
        replies["pane.send_text"] = .object(["commandSeq": .number(4)])
        replies["pane.read_text"] = .object(["text": "PASS 12 tests"])
        replies["pane.wait_command"] = .object(["seq": .number(5), "exitCode": .number(1), "seconds": .number(12.34),
                                                "finishedAt": .number(0)])
        let server = server()
        _ = callTool(server, "terminal_send", #"{"pane":"p9","text":"npm test","enter":true}"#)
        let done = try XCTUnwrap(text(callTool(server, "terminal_wait", #"{"pane":"p9","lines":5}"#)))
        XCTAssertEqual(done, "The command finished: exit 1 after 12.3 s. Last lines:\nPASS 12 tests")
        let wait = try XCTUnwrap(requests.first { $0.method == "pane.wait_command" })
        XCTAssertEqual(wait.params["after"] ?? nil, .number(4), "the command typed after 4 had finished, even if it is over")
        XCTAssertEqual(wait.params["openedBy"] ?? nil, .string("p1"))
        XCTAssertEqual(wait.params["timeout"] ?? nil, .number(MCPServer.terminalWaitDefault))
        XCTAssertEqual(requests.last?.params["scrollback"] ?? nil, .number(5))

        requests.removeAll()
        replies["pane.wait_command"] = .object(["timedOut": .bool(true), "seq": .number(5)])
        let running = try XCTUnwrap(text(callTool(server, "terminal_wait", #"{"pane":"p9","timeout":99999}"#)))
        XCTAssertTrue(running.hasPrefix("Still running after 600 s"), running)
        XCTAssertEqual(requests.first { $0.method == "pane.wait_command" }?.params["after"] ?? nil, .number(5),
                       "the next one after the one reported")
        XCTAssertEqual(callTool(server, "terminal_wait", #"{"pane":"p1"}"#)?["isError"], .bool(true), "its own terminal")
    }

    func testTerminalReadAndSendRefuseOtherPanesAndTheirOwn() throws {
        openers["p8"] = "p2"  // another terminal's pane
        paneKinds["p8"] = .terminal
        paneKinds["p7"] = .terminal  // the user's own split, no opener
        openers["p6"] = "p1"  // a browser opened from us: not a terminal
        paneKinds["p6"] = .browser
        let server = server()
        for tool in ["terminal_read", "terminal_send"] {
            for pane in ["p8", "p7", "p5"] {  // other terminal's, the user's, unknown
                let refused = callTool(server, tool, #"{"pane":"\#(pane)","text":"rm -rf ~"}"#)
                XCTAssertEqual(refused?["isError"], .bool(true))
                let message = try XCTUnwrap(text(refused))
                XCTAssertTrue(message.contains("\(pane) was not opened from your terminal (p1)"), message)
            }
            let own = callTool(server, tool, #"{"pane":"p1","text":"x"}"#)
            XCTAssertEqual(own?["isError"], .bool(true))
            XCTAssertTrue(text(own)?.contains("your own terminal") == true, text(own) ?? "")
            let browser = callTool(server, tool, #"{"pane":"p6","text":"x"}"#)
            XCTAssertEqual(browser?["isError"], .bool(true))
            XCTAssertTrue(text(browser)?.contains("not a terminal") == true, text(browser) ?? "")
        }
        XCTAssertFalse(requests.contains { $0.method == "pane.read_text" || $0.method == "pane.send_text" })
        XCTAssertEqual(callTool(server, "terminal_read")?["isError"], .bool(true))  // missing pane
    }

    /// The refusals name the tool and what it would have done.
    func testTerminalRefusalsNameTheToolAndAction() {
        let server = server()
        XCTAssertEqual(text(callTool(server, "terminal_read", #"{"pane":"p1"}"#)),
                       "p1 is your own terminal; terminal_read acts only on panes opened from it (terminal_split).")
        XCTAssertEqual(text(callTool(server, "terminal_send", #"{"pane":"p1","text":"x"}"#)),
                       "p1 is your own terminal; terminal_send acts only on panes opened from it (terminal_split).")
        XCTAssertTrue(text(callTool(server, "terminal_read", #"{"pane":"p5"}"#))?
            .hasPrefix("p5 was not opened from your terminal (p1), so you may not read it: ") == true)
        XCTAssertTrue(text(callTool(server, "terminal_send", #"{"pane":"p5","text":"x"}"#))?
            .hasPrefix("p5 was not opened from your terminal (p1), so you may not type into it: ") == true)
        replies["workspace.list"] = .string("?")
        XCTAssertEqual(text(callTool(server, "list_ports")), "the app returned an unexpected workspace list")
    }

    /// The app checks the opener too (it may have changed since the list): its refusal reaches the agent.
    func testTheAppsRefusalIsAToolError() {
        let server = MCPServer(environment: ["CMDS_PANE_ID": "p1", "CMDS_WORKSPACE_ID": "w1"]) { method, _, _ in
            if method == "pane.list" {
                return .array([.object(["id": "p9", "kind": "terminal", "title": "t", "focused": false, "attention": false,
                                        "openedBy": "p1"])])
            }
            throw CLIError.failure("pane p9 was not opened from pane p1")
        }
        let result = callTool(server, "terminal_send", #"{"pane":"p9","text":"x"}"#)
        XCTAssertEqual(result?["isError"], .bool(true))
        XCTAssertEqual(text(result), "pane p9 was not opened from pane p1")
    }

    func testListPanesMarksOursAndOpenedOnes() throws {
        openers["p9"] = "p1"
        paneKinds["p9"] = .terminal
        paneKinds["p7"] = .browser
        let listing = try XCTUnwrap(text(callTool(server(), "list_panes")))
        XCTAssertEqual(requests.last?.params["workspace"] ?? nil, .string("w1"))
        let lines = listing.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].hasPrefix("p1  terminal") && lines[0].contains("[yours, focused]"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("p7  browser") && !lines[1].contains("["), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("p9  terminal") && lines[2].contains("[opened from your terminal]"), lines[2])
    }

    /// #543: the workspace's sidebar group and its other workspaces come first; ports show each workspace's group.
    func testListPanesAndPortsNameTheGroup() throws {
        replies["workspace.list"] = .array([
            .object(["id": "w1", "title": "app", "selected": true, "attention": false, "panes": .array([]), "ports": [3000],
                     "group": "Shop"]),
            .object(["id": "w2", "title": "api", "selected": false, "attention": false, "panes": .array([]), "ports": .array([]),
                     "group": "Shop"]),
            .object(["id": "w3", "title": "blog", "selected": false, "attention": false, "panes": .array([]), "ports": .array([])]),
        ])
        let listing = try XCTUnwrap(text(callTool(server(), "list_panes")))
        XCTAssertEqual(listing.split(separator: "\n").first.map(String.init), "Workspace app is in the group Shop with: w2 api")
        XCTAssertEqual(text(callTool(server(), "list_ports")), "http://localhost:3000  w1 app  {Shop} (your workspace)")
    }

    /// #545: track_issue is always listed (clients keep the list) but runs only while the issue-tracking skill is on.
    func testTrackIssueNeedsTheSkill() {
        replies["skills.list"] = .object(["enabled": .array(["web-check"])])
        let result = callTool(server(), "track_issue", #"{"action":"list"}"#)
        XCTAssertEqual(result?["isError"], .bool(true))
        XCTAssertTrue(text(result)?.contains("Issue tracking is turned off") == true, text(result) ?? "")
    }

    func testListPorts() throws {
        replies["workspace.list"] = .array([
            .object(["id": "w1", "title": "app", "selected": true, "attention": false, "panes": .array([]), "ports": [3000, 5173]]),
            .object(["id": "w2", "title": "api", "selected": false, "attention": false, "panes": .array([]), "ports": [8080]]),
        ])
        XCTAssertEqual(text(callTool(server(), "list_ports")), """
            http://localhost:3000  w1 app (your workspace)
            http://localhost:5173  w1 app (your workspace)
            http://localhost:8080  w2 api
            """)
        replies["workspace.list"] = .array([])
        XCTAssertEqual(text(callTool(server(), "list_ports")), "No listening ports.")
    }

    /// `cmds ports` (#171): one line per port in workspace order, * the current workspace.
    func testCLIPortsFormat() {
        let workspaces = [WorkspaceInfo(id: "w1", title: "app", selected: true, ports: [3000, 5173]),
                          WorkspaceInfo(id: "w2", title: "api", selected: false, ports: [8080])]
        XCTAssertEqual(Format.ports(workspaces, currentWorkspace: "w2"), """
              http://localhost:3000  w1  app
              http://localhost:5173  w1  app
            * http://localhost:8080  w2  api

            """)
        XCTAssertEqual(Format.ports([], currentWorkspace: nil), "no listening ports\n")
    }

    func testClosePaneClosesATerminalPaneTheServerSplit() {
        let server = server()
        replies["pane.split"] = .object(["id": "p9", "kind": "terminal"])
        _ = callTool(server, "terminal_split")
        XCTAssertEqual(text(callTool(server, "close_pane", #"{"pane":"p9"}"#)), "Closed p9.")
        XCTAssertTrue(closedPanes.contains("p9"))
    }

    func testOpenFileChecksThePathAndOpensWithoutFocus() throws {
        let server = server()
        XCTAssertEqual(callTool(server, "open_file", #"{"path":"/nonexistent/cmds-mcp-test.md"}"#)?["isError"], .bool(true))
        XCTAssertTrue(requests.isEmpty)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cmds-mcp-test-\(UUID().uuidString).diff")
        try Data("--- a\n+++ b\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        replies["pane.open_file"] = .object(["id": "p5"])
        let result = callTool(server, "open_file", #"{"path":"\#(file.path)","diff":true}"#)
        XCTAssertEqual(result?["isError"], .bool(false))
        XCTAssertEqual(requests.last?.params["focus"] ?? nil, .bool(false))
        XCTAssertEqual(requests.last?.params["format"] ?? nil, .string("diff"))
        XCTAssertEqual(server.openedPanes, ["p5"])
    }

    func testOpenFileShowsAFolderAsATreeAndReusesItsPane() throws {
        let server = server()
        let folder = FileManager.default.temporaryDirectory.path
        XCTAssertEqual(callTool(server, "open_file", #"{"path":"\#(folder)","diff":true}"#)?["isError"], .bool(true))
        XCTAssertTrue(requests.isEmpty)

        replies["files.open"] = .object(["id": "f1", "kind": "files"])
        XCTAssertEqual(callTool(server, "open_file", #"{"path":"\#(folder)"}"#)?["isError"], .bool(false))
        XCTAssertEqual(requests.last?.method, "files.open")
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p1"))
        XCTAssertEqual(requests.last?.params["tree"] ?? nil, .bool(true))
        XCTAssertEqual(requests.last?.params["focus"] ?? nil, .bool(false))
        XCTAssertEqual(server.openedPanes, ["f1"])

        // The next folder goes to the same files pane; once the user closed it, a new one is split off.
        _ = callTool(server, "open_file", #"{"path":"/"}"#)
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("f1"))
        closedPanes.insert("f1")
        replies["files.open"] = .object(["id": "f2", "kind": "files"])
        XCTAssertEqual(callTool(server, "open_file", #"{"path":"/"}"#)?["isError"], .bool(false))
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p1"))
        XCTAssertEqual(server.openedPanes, ["f1", "f2"])
    }

    /// #510: the request names this terminal as `openedBy` (the app allows only panes it opened) and waits for the user;
    /// the answer never carries a password.
    func testSignInAsksTheAppForThisTerminalsPane() {
        let server = server()
        replies["browser.sign_in"] = .object(["site": "https://example.com", "submitted": true])
        let result = callTool(server, "browser_sign_in", #"{"pane":"p7"}"#)
        XCTAssertEqual(result?["isError"], .bool(false))
        XCTAssertEqual(requests.last?.method, "browser.sign_in")
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p7"))
        XCTAssertEqual(requests.last?.params["openedBy"] ?? nil, .string("p1"))
        XCTAssertTrue(text(result)?.hasPrefix("Signed in at https://example.com") == true)

        replies["browser.sign_in"] = .object(["site": "https://example.com", "submitted": false])
        XCTAssertTrue(text(callTool(server, "browser_sign_in", #"{"pane":"p7"}"#))?.contains("found no button") == true)
        failure = CLIError.failure("the user did not allow the sign-in")
        let refused = callTool(server, "browser_sign_in", #"{"pane":"p7"}"#)
        XCTAssertEqual(refused?["isError"], .bool(true))
        XCTAssertEqual(text(refused), "the user did not allow the sign-in")
    }

    // MARK: #551

    func testListAgentsReadsTheOverviewAndMarksYours() throws {
        replies["workspace.list"] = .array([.object(["id": "w1", "title": "API", "selected": true, "ports": [],
                                                     "attention": false, "panes": .array([.object(["id": "p1", "kind": "terminal", "title": "zsh", "focused": true, "attention": false])])])])
        let since = Date().timeIntervalSince1970 - 300
        replies["agent.overview"] = .object(["workspaces": .array([
            .object(["id": "w2", "title": "Web\nApp", "state": "needsUser", "agent": "Claude Code", "topic": "Fix login",
                     "notification": "Allow edit?", "waitingSince": .number(since), "group": "Shop", "panes": ["p5"]]),
            .object(["id": "w1", "title": "API", "state": "working", "panes": ["p1"]]),
        ])])
        let output = try XCTUnwrap(text(callTool(server(), "list_agents")))
        XCTAssertEqual(output, """
            w2 Web App {Shop}  needs the user (5 min)  Claude Code — Fix login  · "Allow edit?"  [panes p5]
            w1 API (yours)  working  [panes p1]
            """)
        replies["agent.overview"] = .object(["workspaces": .array([])])
        XCTAssertEqual(text(callTool(server(), "list_agents")), "No agents in cmds.")
    }

    func testNotifyUserSendsToTheAppAndSaysWhetherItIsReadOut() throws {
        replies["agent.notify_user"] = .object(["spoken": "queued"])
        let said = try XCTUnwrap(text(callTool(server(), "notify_user", #"{"text":" Tests passed. ","title":"Tests","level":"success"}"#)))
        XCTAssertTrue(said.contains("reads it out"), said)
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(request.method, "agent.notify_user")
        XCTAssertEqual(request.params["pane"] ?? nil, .string("p1"))
        XCTAssertEqual(request.params["body"] ?? nil, .string("Tests passed."))
        XCTAssertEqual(request.params["level"] ?? nil, .string("success"))
        XCTAssertEqual(request.params["speak"] ?? nil, .bool(true))
        replies["agent.notify_user"] = .object(["spoken": "tooSoon"])
        XCTAssertTrue(text(callTool(server(), "notify_user", #"{"text":"again","speak":false}"#))?.contains("30 s") == true)
        XCTAssertEqual(requests.last?.params["speak"] ?? nil, .bool(false))
        let long = String(repeating: "a", count: MCPServer.notifyUserLimit + 1)
        XCTAssertEqual(callTool(server(), "notify_user", #"{"text":"\#(long)"}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server(), "notify_user", #"{"text":"   "}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server(), "notify_user", #"{"text":"x","level":"loud"}"#)?["isError"], .bool(true))
    }

    /// notify_user with `show_pane` (#1385): the app says which pane a click shows; an older app says nothing.
    func testNotifyUserPointsToAnotherPane() throws {
        replies["agent.notify_user"] = .object(["spoken": "off", "notification": "posted", "shows": "p9"])
        let told = try XCTUnwrap(text(callTool(server(), "notify_user", #"{"text":"Please check","show_pane":" t1a2b3c4d "}"#)))
        XCTAssertEqual(requests.last?.params["show"] ?? nil, .string("t1a2b3c4d"))
        XCTAssertEqual(requests.last?.params["pane"] ?? nil, .string("p1"))
        XCTAssertTrue(told.contains("a click on it shows p9"), told)
        // An older app ignored it: never "shows p9".
        replies["agent.notify_user"] = .object(["spoken": "off", "notification": "posted"])
        let old = try XCTUnwrap(text(callTool(server(), "notify_user", #"{"text":"Please check","show_pane":"p9"}"#)))
        XCTAssertTrue(old.contains("older version") && old.contains("opens your pane, not p9"), old)
        // It posted no notification: no word of a click on one.
        for quiet in ["off", "notNeeded"] {
            let reply = MCPServer.pointerReply(wanted: "p9", shows: nil, spoken: "off", notification: quiet)
            XCTAssertTrue(reply.contains("older version") && reply.contains("p9") && !reply.contains("click"), reply)
        }
        // Without it nothing is sent, and a wrong type is an error, not a notification that opens the wrong pane.
        _ = callTool(server(), "notify_user", #"{"text":"x"}"#)
        XCTAssertNil(requests.last?.params["show"] ?? nil)
        let count = requests.count
        XCTAssertEqual(callTool(server(), "notify_user", #"{"text":"x","show_pane":9}"#)?["isError"], .bool(true))
        XCTAssertEqual(requests.count, count)
        let off = MCPServer.pointerReply(wanted: "p9", shows: "p9", spoken: "off", notification: "off")
        XCTAssertTrue(off.contains("no notification appeared") && !off.contains("click"), off)
        XCTAssertTrue(MCPServer.pointerReply(wanted: "p9", shows: "p9", spoken: nil, notification: "notNeeded").contains("already"))
    }

    func testProposeScheduleSendsADraftAndNeverAdds() throws {
        let result = callTool(server(), "propose_schedule",
                              #"{"options":["--name","Nightly","--every","weekdays","--time","02:00","--send","make test","--to","shell","--pane","p1"]}"#)
        XCTAssertEqual(result?["isError"], .bool(false), "\(String(describing: result))")
        XCTAssertTrue(text(result)?.contains("only when") == true)
        XCTAssertFalse(requests.contains { $0.method == "schedule.add" })
        let request = try XCTUnwrap(requests.last)
        XCTAssertEqual(request.method, "schedule.propose")
        XCTAssertEqual(request.params["pane"] ?? nil, .string("p1"))
        let draft = try XCTUnwrap(request.params["schedule"] ?? nil)
        XCTAssertEqual(draft["name"]?.stringValue, "Nightly")
        XCTAssertEqual(draft["trigger"]?["type"]?.stringValue, "weekly")
        XCTAssertEqual(draft["action"]?["type"]?.stringValue, "sendText")

        // Bad options are the tool's error; nothing is sent.
        requests = []
        for bad in [#"{"options":[]}"#, #"{"options":["--name","x"]}"#, #"{"options":["--name","x","--in","1h"]}"#,
                    #"{"options":["--name","x","--in","1h","--send","-"]}"#, #"{"options":["stray","--name","x"]}"#,
                    #"{"options":[1]}"#] {
            XCTAssertEqual(callTool(server(), "propose_schedule", bad)?["isError"], .bool(true), bad)
        }
        XCTAssertFalse(requests.contains { $0.method.hasPrefix("schedule.") })
    }

    func testRequestScheduleRunOnlyAsks() {
        XCTAssertTrue(text(callTool(server(), "request_schedule_run", #"{"id":"s1"}"#))?.contains("Run Now") == true)
        XCTAssertEqual(requests.last?.method, "schedule.request_run")
        XCTAssertEqual(requests.last?.params["id"] ?? nil, .string("s1"))
        XCTAssertFalse(requests.contains { $0.method == "schedule.run" })
        XCTAssertEqual(callTool(server(), "request_schedule_run")?["isError"], .bool(true))
    }

    func testCreateWorkspaceInTheBackgroundAndGroupIt() throws {
        replies["workspace.create"] = .object(["id": "w7", "title": "tmp", "selected": false, "ports": [], "attention": false, "panes": []])
        let folder = NSTemporaryDirectory()
        let said = try XCTUnwrap(text(callTool(server(), "create_workspace", #"{"folder":"\#(folder)","group":"Shop"}"#)))
        XCTAssertTrue(said.contains("w7") && said.contains("Shop"), said)
        let create = try XCTUnwrap(requests.first { $0.method == "workspace.create" })
        XCTAssertEqual(create.params["select"] ?? nil, .bool(false))
        XCTAssertNil(create.params["command"] ?? nil)
        let group = try XCTUnwrap(requests.last)
        XCTAssertEqual(group.method, "workspace.set_group")
        XCTAssertEqual(group.params["workspaces"] ?? nil, .array(["w7"]))
        XCTAssertEqual(callTool(server(), "create_workspace", #"{"folder":"/no/such/folder/551"}"#)?["isError"], .bool(true))
        // A bad group or title is refused before anything is made.
        requests = []
        let longGroup = String(repeating: "g", count: 61)
        XCTAssertEqual(callTool(server(), "create_workspace", #"{"folder":"\#(folder)","group":"\#(longGroup)"}"#)?["isError"], .bool(true))
        XCTAssertEqual(callTool(server(), "create_workspace", #"{"folder":"\#(folder)","title":"a\u202Eb"}"#)?["isError"], .bool(true))
        XCTAssertFalse(requests.contains { $0.method == "workspace.create" })
    }

    func testSetWorkspaceGroupDefaultsToYoursAndEmptyTakesItOut() throws {
        replies["workspace.list"] = .array([.object(["id": "w1", "title": "API", "selected": true, "ports": [], "attention": false,
                                                     "panes": .array([.object(["id": "p1", "kind": "terminal", "title": "zsh", "focused": true, "attention": false])])])])
        XCTAssertEqual(text(callTool(server(), "set_workspace_group", #"{"group":"Shop"}"#)), "Put w1 in the group Shop.")
        XCTAssertEqual(requests.last?.params["workspaces"] ?? nil, .array(["w1"]))
        XCTAssertEqual(text(callTool(server(), "set_workspace_group", #"{"group":"","workspace":"w2"}"#)), "Took w2 out of its group.")
        XCTAssertEqual(requests.last?.params["group"] ?? nil, .null)
    }

    func testSetStatusAcceptsEmptyTextToClear() {
        XCTAssertEqual(text(callTool(server(), "set_status", #"{"text":""}"#)), "Cleared the status.")
        XCTAssertEqual(requests.last?.params["workspace"] ?? nil, .string("w1"))
        XCTAssertEqual(callTool(server(), "set_status")?["isError"], .bool(true))
    }

    func testSystemStatsAdvisesWaitingUnderPressure() throws {
        func stats(_ level: Int, swap: Bool = true) -> JSONValue {
            var system: [String: JSONValue] = ["cpuPercent": 23.4, "memoryUsedBytes": 12_025_908_428,
                                               "memoryTotalBytes": 17_179_869_184, "memoryPressure": .number(Double(level))]
            if swap {
                system["swapUsedBytes"] = 4_187_593_113
                system["swapTotalBytes"] = 5_368_709_120
            }
            return .object(["system": .object(system), "workspaces": .array([])])
        }
        replies["system.stats"] = stats(2)
        let wait = try XCTUnwrap(text(callTool(server(), "system_stats")))
        XCTAssertTrue(wait.hasPrefix("advice: wait"), wait)
        XCTAssertEqual(wait, """
            advice: wait (memory pressure is warning: do not start another build, test run or dev server; wait until it is normal, or run one at a time)
            memory pressure: warning
            memory: 11.2 / 16 GB used
            swap: 3.9 / 5 GB used
            CPU: 23% of all cores
            """)
        XCTAssertTrue(wait.contains("memory pressure: warning"), wait)
        XCTAssertTrue(wait.contains("memory: 11.2 / 16 GB used"), wait)
        XCTAssertTrue(wait.contains("swap: 3.9 / 5 GB used"), wait)
        XCTAssertEqual(requests.last?.method, "system.stats")

        // An app from before #193 sends no swap.
        replies["system.stats"] = stats(1, swap: false)
        let ok = try XCTUnwrap(text(callTool(server(), "system_stats")))
        XCTAssertTrue(ok.hasPrefix("advice: ok"), ok)
        XCTAssertFalse(ok.contains("swap"), ok)

        replies["system.stats"] = .object(["workspaces": .array([])])
        XCTAssertEqual(text(callTool(server(), "system_stats")), "cmds is still measuring; try again in a second.")
    }

    func testListProcessesShowsOwnPanesAndLeftovers() throws {
        paneKinds = ["p1": .terminal, "p9": .terminal, "p4": .terminal]
        openers = ["p9": "p1"]
        func entry(_ pid: Int, _ pane: String, memory: Double, leftover: Bool = false) -> JSONValue {
            var object: [String: JSONValue] = ["pid": .number(Double(pid)), "name": "node", "command": .string("node \(pid).js"),
                                               "pane": .string(pane), "workspace": "w1", "memoryBytes": .number(memory),
                                               "started": 1_800_000_000]
            if leftover { object["leftover"] = true }
            return .object(object)
        }
        replies["system.processes"] = .object(["processes": .array([
            entry(30, "p7", memory: 3_221_225_472, leftover: true),
            entry(20, "p9", memory: 104_857_600),
            entry(40, "p4", memory: 52_428_800),   // another terminal's pane: not shown
            entry(10, "p1", memory: 1_048_576),
        ]), "total": 4, "totalMemoryBytes": 3_379_560_448])
        let lines = try XCTUnwrap(text(callTool(server(), "list_processes"))).split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3, "\(lines)")
        XCTAssertEqual(lines, ["30  3.0 GB  pane p7  [leftover: its pane or workspace was closed]  node 30.js",
                               "20  100 MB  pane p9  node 20.js", "10  1.0 MB  pane p1 (yours)  node 10.js"])
        XCTAssertTrue(lines[0].hasPrefix("30  3.0 GB  pane p7  [leftover") && lines[0].hasSuffix("node 30.js"), lines[0])
        XCTAssertTrue(lines[1].hasPrefix("20  100 MB  pane p9  node 20.js"), lines[1])
        XCTAssertTrue(lines[2].hasPrefix("10  1.0 MB  pane p1 (yours)"), lines[2])
        XCTAssertEqual(requests.last?.params["limit"] ?? nil, .number(Double(ProcessListRequest.maxLimit)))

        replies["system.processes"] = .object(["processes": .array([entry(40, "p4", memory: 1)]), "total": 1, "totalMemoryBytes": 1])
        XCTAssertEqual(text(callTool(server(), "list_processes")), "No processes in your panes and no leftovers.")
    }

    func testListProcessesOnAnOlderAppSaysUpdate() {
        let server = MCPServer(environment: ["CMDS_PANE_ID": "p1", "CMDS_WORKSPACE_ID": "w1"]) { method, _, _ in
            if method == "system.processes" { throw CLIError.failure("method not found: system.processes") }
            return .array([])
        }
        let result = callTool(server, "list_processes")
        XCTAssertEqual(result?["isError"], .bool(true))
        XCTAssertEqual(text(result), "this cmds app has no system.processes; update cmds")
    }

    func testSystemStatsAndListProcessesRejectUnexpectedReplies() {
        replies["system.stats"] = .string("x")
        XCTAssertEqual(text(callTool(server(), "system_stats")), "the app returned unexpected stats")
        paneKinds = ["p1": .terminal]
        replies["system.processes"] = .string("x")
        XCTAssertEqual(text(callTool(server(), "list_processes")), "the app returned an unexpected process list")
        // Other app errors pass through unchanged.
        let server = MCPServer(environment: ["CMDS_PANE_ID": "p1", "CMDS_WORKSPACE_ID": "w1"]) { method, _, _ in
            if method == "system.processes" { throw CLIError.failure("pid 3 is not a process") }
            return .array([])
        }
        XCTAssertEqual(text(callTool(server, "list_processes")), "pid 3 is not a process")
    }

    func testAppErrorsBecomeToolErrors() {
        failure = CLIError.failure("no browser pane in workspace w1")
        let result = callTool(server(), "browser_eval", #"{"script":"1"}"#)
        XCTAssertEqual(result?["isError"], .bool(true))
        XCTAssertEqual(text(result), "no browser pane in workspace w1")
        XCTAssertEqual(callTool(server(), "browser_eval")?["isError"], .bool(true))  // missing script
    }

    /// #562: video_edit resolves relative paths against the agent's folder, checks the edit before sending it, waits
    /// and shows the result; a render still running answers with how to follow it.
    func testVideoEditRendersAndShowsTheResult() throws {
        replies["video.render"] = .object(["id": "v1", "state": "done", "progress": 1, "output": "/work/out.mp4",
                                           "duration": 3.5])
        replies["pane.open_file"] = .object(["id": "p5"])
        let edit = #"{"edit":{"clips":[{"source":"in.mov","end":3.5}],"output":{"path":"out.mp4"}},"wait":10}"#
        let done = text(callTool(server(directory: "/work"), "video_edit", edit))
        XCTAssertEqual(done, "v1 done: /work/out.mp4 (3.5 s). Showing it in preview pane p5.")
        let render = try XCTUnwrap(requests.first { $0.method == "video.render" })
        XCTAssertEqual(render.params["edit"]??["clips"]?.arrayValue?.first?["source"]?.stringValue, "/work/in.mov")
        XCTAssertEqual(render.params["wait"]??.doubleValue, 10)
        XCTAssertEqual(requests.last?.method, "pane.open_file")

        // Refused before anything is sent: a URL source, the output over an input.
        requests = []
        let url = callTool(server(directory: "/work"), "video_edit", #"{"edit":{"clips":[{"source":"https://x.test/a.mp4"}],"output":{"path":"o.mp4"}}}"#)
        XCTAssertEqual(url?["isError"], true)
        XCTAssertTrue(text(url)?.contains("not a URL") == true)
        let same = callTool(server(directory: "/work"), "video_edit", #"{"edit":{"clips":[{"source":"a.mov"}],"output":{"path":"/work/a.mov"}}}"#)
        XCTAssertTrue(text(same)?.contains("must not be one of the files") == true)
        XCTAssertTrue(requests.isEmpty)

        replies["video.render"] = .object(["id": "v2", "state": "rendering", "progress": 0.5, "output": "/work/out.mp4"])
        let running = text(callTool(server(directory: "/work"), "video_edit", edit))
        XCTAssertTrue(running?.contains("video_status (job v2") == true)
        replies["video.cancel"] = .object(["id": "v2", "state": "cancelled", "progress": 0.5, "output": "/work/out.mp4"])
        XCTAssertEqual(text(callTool(server(), "video_status", #"{"job":"v2","cancel":true}"#)), "v2 cancelled: /work/out.mp4")
    }

}

/// #745: a screenshot too large for an agent is sent as a JPEG under the limit; a small one stays a PNG.
final class MCPImageTests: XCTestCase {
    private func noisePNG(width: Int, height: Int) throws -> Data {
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in pixels.indices where index % 4 != 3 { pixels[index] = UInt8.random(in: 0...255, using: &generator) }
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: space,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testLargePNGIsSentAsJPEGUnderTheLimit() throws {
        let png = try noisePNG(width: 1800, height: 1200)
        XCTAssertGreaterThan(png.count, MCPImage.maxBytes)
        let content = MCPImage.content(png: png)
        XCTAssertEqual(content.json["mimeType"]?.stringValue, "image/jpeg")
        let data = try XCTUnwrap(Data(base64Encoded: content.json["data"]?.stringValue ?? ""))
        XCTAssertLessThanOrEqual(data.count, MCPImage.maxBytes)
        XCTAssertNotNil(content.note)
    }

    func testTallImageIsScaledUnderTheSideLimit() throws {
        let png = try noisePNG(width: 20, height: 9000)
        let content = MCPImage.content(png: png)
        XCTAssertEqual(content.json["mimeType"]?.stringValue, "image/jpeg")
        let data = try XCTUnwrap(Data(base64Encoded: content.json["data"]?.stringValue ?? ""))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertLessThanOrEqual(max(image.width, image.height), MCPImage.maxSide)
        XCTAssertTrue(content.note?.contains("9000") ?? false)
    }

    func testSmallPNGStaysAsItIs() throws {
        let png = try noisePNG(width: 40, height: 30)
        let content = MCPImage.content(png: png)
        XCTAssertEqual(content.json["mimeType"]?.stringValue, "image/png")
        XCTAssertEqual(content.json["data"]?.stringValue, png.base64EncodedString())
        XCTAssertNil(content.note)
    }

    /// #1434: a page captured at 2× goes out at one pixel per CSS pixel; never enlarged.
    func testImageIsScaledToCSSPixels() throws {
        let png = try noisePNG(width: 80, height: 60)
        XCTAssertEqual(try size(MCPImage.content(png: png, cssWidth: 40).json), [40, 30])
        XCTAssertEqual(MCPImage.content(png: png, cssWidth: 40).json["mimeType"]?.stringValue, "image/png")
        XCTAssertNil(MCPImage.content(png: png, cssWidth: 40).note)
        for width in [80, 200, 0] {
            XCTAssertEqual(MCPImage.content(png: png, cssWidth: width).json["data"]?.stringValue, png.base64EncodedString())
        }
    }

    func testSnapshotResolutionAndPathOnly() throws {
        let png = try noisePNG(width: 80, height: 60)
        let images = [BrowserSnapshotImage(device: nil, width: 40, height: 30, png: png)]
        var fullSetting = false
        var sent: [String: JSONValue?] = [:]
        let server = MCPServer(environment: ["CMDS_PANE_ID": "p1", "CMDS_WORKSPACE_ID": "w1"], call: { method, params, _ in
            guard method == "browser.snapshot" else { return .object([:]) }
            sent = params
            return BrowserSnapshotImage.result(images, fullResolution: fullSetting)
        }, directory: nil)
        func shot(_ arguments: String) throws -> [JSONValue] {
            let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"browser_snapshot","arguments":\#(arguments)}}"#
            let result = try XCTUnwrap(server.handle(line: line)?["result"])
            XCTAssertEqual(result["isError"], .bool(false))
            return result["content"]?.arrayValue ?? []
        }
        XCTAssertEqual(try size(try XCTUnwrap(shot("{}").last)), [40, 30])
        XCTAssertEqual(try size(try XCTUnwrap(shot(#"{"selector":"h1"}"#).last)), [40, 30])
        XCTAssertEqual(try size(try XCTUnwrap(shot(#"{"fullResolution":true}"#).last)), [80, 60])
        XCTAssertNil(sent["fullResolution"] ?? nil, "an app refuses params it does not know")
        fullSetting = true
        XCTAssertEqual(try size(try XCTUnwrap(shot("{}").last)), [80, 60])

        let saved = try shot(#"{"pathOnly":true}"#)
        XCTAssertNil(sent["pathOnly"] ?? nil)
        XCTAssertEqual(saved.map { $0["type"]?.stringValue }, ["text"])
        let path = try XCTUnwrap(saved.first?["text"]?.stringValue?.components(separatedBy: "CSS px: ").last)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(FileManager.default.contents(atPath: path), png)
    }

    /// A link in place of the folder is refused: nothing is written or removed where it leads.
    func testSnapshotFolderIsNotALink() throws {
        let files = FileManager.default
        let base = files.temporaryDirectory.appendingPathComponent("cmds-test-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? files.removeItem(at: base) }
        let other = base.appendingPathComponent("other", isDirectory: true)
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        let old = other.appendingPathComponent("old.png")
        XCTAssertTrue(files.createFile(atPath: old.path, contents: Data([1]),
                                       attributes: [.modificationDate: Date(timeIntervalSinceNow: -200_000)]))
        let link = base.appendingPathComponent("link", isDirectory: true)
        try files.createSymbolicLink(at: link, withDestinationURL: other)
        XCTAssertThrowsError(try MCPServer.saveSnapshot(Data([2]), in: link))
        XCTAssertEqual(try files.contentsOfDirectory(atPath: other.path), ["old.png"])

        // The folder itself: the new file is written, the old one goes.
        let path = try MCPServer.saveSnapshot(Data([2]), in: other)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: other.path), [(path as NSString).lastPathComponent])
    }

    private func size(_ content: JSONValue) throws -> [Int] {
        let data = try XCTUnwrap(Data(base64Encoded: content["data"]?.stringValue ?? ""))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return [image.width, image.height]
    }

    func testSeveralImagesAreNotSentTwice() {
        let one = BrowserSnapshotImage(device: nil, width: 1, height: 1, png: Data([1]))
        XCTAssertNotNil(BrowserSnapshotImage.result([one])["png_base64"])
        XCTAssertNil(BrowserSnapshotImage.result([one, one])["png_base64"])
        XCTAssertEqual(BrowserSnapshotImage.images(from: BrowserSnapshotImage.result([one, one]))?.count, 2)
    }

    /// propose_schedule at the limit of schedules on tells the agent it is saved off unless the user makes room (#782).
    func testProposeReplyAtLimit() {
        XCTAssertFalse(MCPServer.proposeReply(atLimit: false).contains("50"))
        XCTAssertTrue(MCPServer.proposeReply(atLimit: true).contains("saved turned off"))
        XCTAssertTrue(MCPServer.proposeReply(atLimit: true).hasPrefix(MCPServer.proposeReply(atLimit: false)))
    }

    /// notify_user tells the agent when macOS showed no notification (#919); an older app keeps the old wording.
    func testNotifyReplySaysWhenNoNotificationAppeared() {
        XCTAssertEqual(MCPServer.notifyReply(spoken: nil, notification: nil), "Told the user (sidebar, notification).")
        XCTAssertEqual(MCPServer.notifyReply(spoken: "queued", notification: "posted"),
                       "Told the user (sidebar, notification) and the assistant reads it out.")
        let off = MCPServer.notifyReply(spoken: "off", notification: "off")
        XCTAssertTrue(off.contains("no notification banner appeared"))
        XCTAssertTrue(off.hasSuffix("."))
        XCTAssertTrue(MCPServer.notifyReply(spoken: "tooSoon", notification: "notNeeded").contains("not read out"))
        XCTAssertFalse(MCPServer.notifyReply(spoken: nil, notification: "notNeeded").contains("notification)"))
    }
}
