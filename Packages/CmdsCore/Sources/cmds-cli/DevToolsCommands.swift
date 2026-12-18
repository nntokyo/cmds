import CmdsCore
import Foundation

// `cmds browser console|tree|click|fill|wait-for`: DevTools for agents in browser panes (#167, docs/reference/cli.md).
extension CLI {
    /// A browser.* request; an app without the method says to update.
    static func devToolsCall(_ ctx: Context, _ method: String, _ params: [String: JSONValue?], timeout: TimeInterval = 60) throws -> JSONValue {
        try callNewMethod(ctx, method, browserTarget(ctx).merging(params) { $1 }, timeout: timeout)
    }

    /// The folder `browser.upload_folder` handed out for large files (#1041): its id and path.
    static func uploadFolder(_ result: JSONValue) throws -> (id: String, path: String) {
        guard let id = result["id"]?.stringValue, let path = result["path"]?.stringValue else {
            throw BrowserUpload.Invalid(description: "cmds did not hand out a folder for the files")
        }
        return (id, path)
    }

    static let consoleCommand = Command(
        name: "browser console",
        usage: "browser console [--pane P] [--level L] [--limit N] [--clear] [--follow] [--show|--hide]",
        summary: "Print a browser pane's console messages, uncaught errors and unhandled promise rejections.",
        details: """
            cmds records them from the start of every page (the last \(ConsoleBuffer.defaultCapacity), also before you
            ask). --level debug|log|info|warn|error keeps that level and more severe ones; --limit the newest N; --clear
            empties the record after printing; --follow keeps printing new ones until interrupted; --show / --hide open
            or close the console drawer at the bottom of the pane. Only the main frame (no iframes; in the responsive
            view, the first frame).
            \(browserPaneNote)
            """,
        options: ["pane", "level", "limit"], flags: ["clear", "follow", "show", "hide"]
    ) { ctx in
        try ctx.args.expectPositionals(0...0, usage: "cmds browser console [--pane P] [--level L] [--limit N] [--clear] [--follow] [--show|--hide]")
        if ctx.args.has("show"), ctx.args.has("hide") { throw CLIError.usage("give --show or --hide, not both") }
        var params: [String: JSONValue] = [:]
        if let level = ctx.args[option: "level"] { params["level"] = .string(level) }
        if let limit = try ctx.args.int("limit") { params["limit"] = .number(Double(limit)) }
        if ctx.args.has("clear") { params["clear"] = .bool(true) }
        var request = try usageError { try BrowserConsoleRequest(params: .object(params)) }
        var first = request.params
        if ctx.args.has("show") || ctx.args.has("hide") { first["show"] = .bool(ctx.args.has("show")) }
        var result = try devToolsCall(ctx, "browser.console", first)
        func show(_ result: JSONValue) {
            if ctx.json { return ctx.printJSON(result, compact: ctx.args.has("follow")) }
            let entries = (try? result["entries"]?.decode([ConsoleEntry].self)) ?? []
            for entry in entries { print(entry.line()) }
        }
        show(result)
        if !ctx.json, !ctx.args.has("follow"), let dropped = result["dropped"]?.intValue, dropped > 0 {
            printError("(\(dropped) older messages were dropped)")
        }
        guard ctx.args.has("follow") else { return }
        request.clear = false
        request.limit = nil
        while true {
            fflush(stdout)
            Thread.sleep(forTimeInterval: 0.5)
            request.since = result["last"]?.intValue ?? request.since
            result = try devToolsCall(ctx, "browser.console", request.params)
            show(result)
        }
    }

    static let treeCommand = Command(
        name: "browser tree",
        usage: "browser tree [--pane P] [--selector S] [--max N]",
        summary: "Print a browser pane's page as a tree of roles and names, with refs for click / fill.",
        details: """
            One line per element an agent can read or act on: links, buttons, form fields, headings, images, landmarks
            and lists, e.g. `- button "Sign in" [ref=e3]`. Refs stay valid until the page changes or navigates.
            --selector starts at that element; --max caps the nodes (\(PageScripts.maxNodes) at most). --json gives the
            nodes as JSON.
            \(browserPaneNote)
            """,
        options: ["pane", "selector", "max"]
    ) { ctx in
        try ctx.args.expectPositionals(0...0, usage: "cmds browser tree [--pane P] [--selector S] [--max N]")
        var params: [String: JSONValue] = [:]
        if let selector = ctx.args[option: "selector"] { params["selector"] = .string(selector) }
        if let max = try ctx.args.int("max") { params["maxNodes"] = .number(Double(max)) }
        let action = try usageError { try BrowserPageAction(method: "browser.snapshot_tree", params: .object(params)) }
        let result = try devToolsCall(ctx, action.method, action.params, timeout: 120)
        if ctx.json { return ctx.printJSON(result) }
        print(result["text"]?.stringValue ?? "", terminator: "")
        if result["truncated"]?.boolValue == true { printError("(cut at \(result["count"]?.intValue ?? 0) nodes; use --selector)") }
    }

    static let clickCommand = Command(
        name: "browser click",
        usage: "browser click [--pane P] <ref|selector>",
        summary: "Click an element of a browser pane's page, by ref (from `cmds browser tree`) or CSS selector.",
        details: "Scrolls it into view and sends pointer and mouse events, then a click.\n" + browserPaneNote,
        options: ["pane"]
    ) { ctx in
        try ctx.args.expectPositionals(1...1, usage: "cmds browser click [--pane P] <ref|selector>")
        let target = try usageError { try ElementTarget.parse(ctx.args.positionals[0]) }
        let result = try devToolsCall(ctx, "browser.click", BrowserPageAction.click(target).params)
        if ctx.json { return ctx.printJSON(result) }
        print("clicked \(result["ref"]?.stringValue ?? target.description)")
        if result["fileDialog"]?.boolValue == true {
            print("it opened a file dialog, which cmds closed: give files with `cmds browser upload --via chooser`")
        }
    }

    static let fillCommand = Command(
        name: "browser fill",
        usage: "browser fill [--pane P] <ref|selector> <value|->",
        summary: "Fill a text field, select or checkbox of a browser pane's page, as typing would.",
        details: """
            Sets the value and sends `input` and `change` events, so frameworks such as React see it. A select takes an
            option's value or text; a checkbox or radio button true/false. `-` reads the value from stdin.
            \(browserPaneNote)
            """,
        options: ["pane"]
    ) { ctx in
        try ctx.args.expectPositionals(2...2, usage: "cmds browser fill [--pane P] <ref|selector> <value|->")
        let target = try usageError { try ElementTarget.parse(ctx.args.positionals[0]) }
        var value = ctx.args.positionals[1]
        if value == "-" {
            value = readStandardInput()
            if value.hasSuffix("\n") { value.removeLast() }
        }
        let action = try usageError {
            try BrowserPageAction(method: "browser.fill", params: .object(target.params.compactMapValues { $0 }.merging(["value": .string(value)]) { $1 }))
        }
        let result = try devToolsCall(ctx, action.method, action.params)
        if ctx.json { return ctx.printJSON(result) }
        print("filled \(result["ref"]?.stringValue ?? target.description)")
    }

    static let uploadCommand = Command(
        name: "browser upload",
        usage: "browser upload [--pane P] [--via auto|chooser|drop] <ref|selector> <file…>",
        summary: "Give files to a browser pane's page: chosen in its file dialog, or dropped on a drop zone.",
        details: """
            An <input type=file> (also a hidden one) or its <label>: cmds clicks it and answers the page's file dialog
            with the files, as a person choosing them would (when no dialog opens, the field is set directly). Any other
            element gets them dropped (`dragenter`, `dragover`, `drop`). --via chooser: click this element (an "Upload"
            button) and answer the dialog it opens; --via drop: drop even on a file field. The files are read here, with
            your rights, and sent to cmds: at most \(BrowserUpload.maxFiles), \(BrowserUpload.describe(BrowserUpload.maxStagedBytes)) together.
            Over \(BrowserUpload.describe(BrowserUpload.maxBytes)) together they are copied into a private folder cmds hands out
            and go only through the page's file dialog (a file field, its label, or --via chooser), not dropped.
            \(browserPaneNote)
            """,
        options: ["pane", "via"]
    ) { ctx in
        let usage = "cmds browser upload [--pane P] [--via auto|chooser|drop] <ref|selector> <file…>"
        guard ctx.args.positionals.count >= 2 else { throw CLIError.usage("usage: " + usage) }
        // Files go only to a browser pane this terminal opened (the app checks it).
        guard let opener = ctx.envPane else { throw CLIError(message: "run it in a cmds terminal: files go only to a browser pane it opened", code: .failure) }
        let target = try usageError { try ElementTarget.parse(ctx.args.positionals[0]) }
        let files: [BrowserUpload.File]
        do {
            let drops = ctx.args[option: "via"] == BrowserUpload.Via.drop.rawValue
            files = try BrowserUpload.prepare(paths: Array(ctx.args.positionals.dropFirst())) {
                guard !drops else { throw BrowserUpload.Invalid(description: BrowserUpload.largeDropRefusal) }
                return try uploadFolder(devToolsCall(ctx, "browser.upload_folder", ["openedBy": .string(opener)]))
            }
        } catch let error as BrowserUpload.Invalid {
            throw CLIError(message: error.description, code: .failure)
        }
        let action = try usageError {
            var params = target.params.compactMapValues { $0 }.merging(["files": BrowserUpload.json(files)]) { $1 }
            if let via = ctx.args[option: "via"] { params["via"] = .string(via) }
            return try BrowserPageAction(method: "browser.upload", params: .object(params))
        }
        var params = action.params
        params["openedBy"] = .string(opener)
        let result = try devToolsCall(ctx, action.method, params)
        if ctx.json { return ctx.printJSON(result) }
        let mode = ["drop": "dropped", "chooser": "chose"][result["mode"]?.stringValue ?? ""] ?? "put"
        print("\(mode) \(result["files"]?.intValue ?? files.count) file(s) on \(result["ref"]?.stringValue ?? target.description)")
    }

    static let waitForCommand = Command(
        name: "browser wait-for",
        usage: "browser wait-for [--pane P] (--selector S | --text T) [--timeout SEC]",
        summary: "Wait until an element matching a selector, or some text, is visible in a browser pane's page.",
        details: """
            Prints the element's ref. Fails (exit 1) after --timeout seconds (default \(Int(PageScripts.defaultWaitTimeout)), at most \(Int(PageScripts.maxWaitTimeout))).
            \(browserPaneNote)
            """,
        options: ["pane", "selector", "text", "timeout"]
    ) { ctx in
        try ctx.args.expectPositionals(0...0, usage: "cmds browser wait-for [--pane P] (--selector S | --text T) [--timeout SEC]")
        var params: [String: JSONValue] = [:]
        if let selector = ctx.args[option: "selector"] { params["selector"] = .string(selector) }
        if let text = ctx.args[option: "text"] { params["text"] = .string(text) }
        if let raw = ctx.args[option: "timeout"] {
            guard let seconds = Double(raw) else { throw CLIError.usage("--timeout expects seconds") }
            params["timeout"] = .number(seconds)
        }
        let action = try usageError { try BrowserPageAction(method: "browser.wait_for", params: .object(params)) }
        let result = try devToolsCall(ctx, action.method, action.params, timeout: PageScripts.maxWaitTimeout + 30)
        if ctx.json { return ctx.printJSON(result) }
        print(result["ref"]?.stringValue ?? "")
    }

    static let pointCommand = Command(
        name: "browser point",
        usage: "browser point [--pane P] [--prompt TEXT] [--timeout SEC]",
        summary: "Ask the user to click an element of a browser pane's page and print what it is (selector, source line, box).",
        details: """
            Shows the pane (the keyboard stays where it is), lights its ring and shows --prompt (what to click) above
            the page; the element under the pointer is outlined and the click does not reach the page. Prints the
            element's facts (--json: {element, url, title, text}). Fails (exit 1) when the user cancels, or after
            --timeout seconds (default \(Int(ElementPoint.defaultAgentTimeout)), at most \(Int(ElementPoint.maxAgentTimeout))).
            \(browserPaneNote)
            """,
        options: ["pane", "prompt", "timeout"]
    ) { ctx in
        try ctx.args.expectPositionals(0...0, usage: "cmds browser point [--pane P] [--prompt TEXT] [--timeout SEC]")
        var params: [String: JSONValue] = [:]
        if let prompt = ctx.args[option: "prompt"] { params["prompt"] = .string(prompt) }
        if let raw = ctx.args[option: "timeout"] {
            guard let seconds = Double(raw) else { throw CLIError.usage("--timeout expects seconds") }
            params["timeout"] = .number(seconds)
        }
        let request = try usageError { try ElementPoint.AgentRequest(params: .object(params)) }
        let result = try devToolsCall(ctx, "browser.point", request.params, timeout: request.timeout + 30)
        if ctx.json { return ctx.printJSON(result) }
        print(result["text"]?.stringValue ?? "")
    }

    static let networkCommand = Command(
        name: "browser network",
        usage: "browser network [--pane P] [--failed] [--resources] [--since N] [--limit N] [--clear]",
        summary: "Print a browser pane's fetch and XHR requests (method, status, time, size, failure).",
        details: """
            cmds records them from the start of every page (the last \(NetworkBuffer.defaultCapacity)), as the page sees
            them: fetch and XMLHttpRequest with their status; --resources adds scripts, styles, images and the document
            from Resource Timing (no status). --failed keeps requests without an answer and 4xx/5xx ones; --since N those
            after seq N (--json gives `last`); --limit the newest N; --clear empties the record after printing. Main
            frame only. WebKit gives no network API: requests the page does not make itself (service workers, preloads
            a page script never reads) may be missing.
            \(browserPaneNote)
            """,
        options: ["pane", "since", "limit"], flags: ["failed", "resources", "clear"]
    ) { ctx in
        try ctx.args.expectPositionals(0...0, usage: "cmds browser network [--pane P] [--failed] [--resources] [--since N] [--limit N] [--clear]")
        var params: [String: JSONValue] = [:]
        if ctx.args.has("failed") { params["failed"] = .bool(true) }
        if ctx.args.has("resources") { params["resources"] = .bool(true) }
        if ctx.args.has("clear") { params["clear"] = .bool(true) }
        if let since = try ctx.args.int("since") { params["since"] = .number(Double(since)) }
        if let limit = try ctx.args.int("limit") { params["limit"] = .number(Double(limit)) }
        let request = try usageError { try BrowserNetworkRequest(params: .object(params)) }
        let result = try devToolsCall(ctx, "browser.network", request.params)
        if ctx.json { return ctx.printJSON(result) }
        let entries = (try? result["entries"]?.decode([NetworkEntry].self)) ?? []
        for entry in entries { print(entry.line()) }
    }
}
