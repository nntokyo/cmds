import CmdsCore
import Foundation

extension MCPServer {
    /// `profile`, `temporary` and `newProfile` of browser_open and browser_profile. A name no profile has is refused by the
    /// app unless `newProfile` is true (#1331): agents made one for every check. An older app ignores that and makes it.
    /// Returns whether temporary data was asked for.
    private func addProfile(_ arguments: JSONValue, to params: inout [String: JSONValue?]) throws -> Bool {
        let temporary = try flag("temporary", in: arguments)
        let newProfile = try flag("newProfile", in: arguments)
        if let profile = arguments["profile"]?.stringValue {
            guard !temporary || profile.isEmpty else { throw ToolError(message: "give either profile or temporary, not both") }
            if !temporary {
                params["profile"] = .string(try toolArguments { try BrowserProfile.change(profile) ?? "" })
                params["newProfile"] = .bool(newProfile)
            }
        }
        if temporary { params["temporary"] = .bool(true) }
        return temporary
    }

    /// A `"true"` in quotes read as no would open a page meant to be temporary in the sign-ins that are kept.
    private func flag(_ key: String, in arguments: JSONValue) throws -> Bool {
        switch arguments[key] {
        case nil, .null?: return false
        case .bool(let value)?: return value
        default: throw ToolError(message: "\(key) must be true or false")
        }
    }

    /// Where `pathOnly` screenshots go. Not the temporary folder: an agent whose sandbox can write there could put a link
    /// in its place, and this server, outside the sandbox, would write and tidy up wherever it leads.
    static var snapshotFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cmds/snapshots", isDirectory: true)
    }

    /// Writes a screenshot, as captured, into cmds' own folder (never a path the agent names: the tool only looks at a
    /// page) and returns its path. Files older than a day go at the next one.
    static func saveSnapshot(_ png: Data, in folder: URL = snapshotFolder) throws -> String {
        let files = FileManager.default
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Does not follow a link at the end of the path.
            let own = try files.attributesOfItem(atPath: folder.path)
            guard own[.type] as? FileAttributeType == .typeDirectory,
                  (own[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
                throw ToolError(message: "\(folder.path) is not a folder of cmds' own: nothing was saved")
            }
        } catch let error as ToolError {
            throw error
        } catch {
            throw ToolError(message: "cannot create \(folder.path): \(error.localizedDescription)")
        }
        let old = Date().addingTimeInterval(-86_400)
        for file in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where file.pathExtension == "png" {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < old { try? files.removeItem(at: file) }
        }
        let file = folder.appendingPathComponent("page-\(UUID().uuidString.prefix(8)).png")
        guard files.createFile(atPath: file.path, contents: png, attributes: [.posixPermissions: 0o600]) else {
            throw ToolError(message: "cannot write \(file.path)")
        }
        return file.path
    }

    private static func createdProfileNote(_ result: JSONValue) -> String {
        guard let name = result["createdProfile"]?.stringValue else { return "" }
        return " Made the login profile \"\(name)\"; it is kept until the user removes it."
    }

    /// The browser_* tools; nil for another tool.
    func runBrowserTool(_ name: String, _ arguments: JSONValue) throws -> [JSONValue]? {
        switch name {
        case "browser_open":
            var params: [String: JSONValue?] = ["pane": envPane.json, "url": .string(try argument(arguments, "url")),
                                                "focus": .bool(false), "reuse": .bool(true)]
            let temporary = try addProfile(arguments, to: &params)
            let result = try call("browser.open", params, Self.requestTimeout)
            let id = try recordOpenedPane(result)
            lastBrowserPane = id
            if temporary {
                guard let name = result["profile"]?.stringValue, BrowserProfile.isTemporary(name) else {
                    throw ToolError(message: "Opened browser pane \(id), but this cmds app has no temporary data (update cmds): "
                                    + "the page may use sign-ins that are kept. Close it with close_pane if it must not.")
                }
                return [Self.text("Opened browser pane \(id) with temporary data, signed in nowhere. It is gone when its last pane "
                                  + "closes. To open another page with the same data, pass profile \"\(name)\".")]
            }
            if case .string(let wanted)?? = params["profile"], !wanted.isEmpty, result["profile"]?.stringValue != wanted {
                throw ToolError(message: "Opened browser pane \(id), but this cmds app has no login profiles (update cmds): "
                                + "the page uses the shared data.")
            }
            return [Self.text("Opened browser pane \(id)." + Self.createdProfileNote(result))]
        case "browser_profile":
            guard let envPane else { throw ToolError(message: "CMDS_PANE_ID is not set") }
            let target = nonEmpty(arguments["pane"]?.stringValue) ?? envPane
            var params: [String: JSONValue?] = ["pane": .string(target), "openedBy": .string(envPane)]
            let temporary = try addProfile(arguments, to: &params)
            let result = try newMethod("browser.profile") { try call("browser.profile", params, Self.requestTimeout) }
            let state = try decode(result, as: BrowserProfileState.self, what: "profile")
            if temporary, !BrowserProfile.isTemporary(state.profile) {
                throw ToolError(message: "This cmds app has no temporary data (update cmds): nothing was changed.")
            }
            let whose = target == envPane ? "Pages opened from your terminal use" : "\(target) uses"
            var lines = [state.automatic == true
                ? "No login profile is set for your terminal: pages you open use the one of your workspace. Nothing needs to be set."
                : BrowserProfile.isTemporary(state.profile)
                ? "\(whose) temporary data (\(BrowserProfile.label(state.profile))), gone when its last pane closes."
                : "\(whose) the login profile \(BrowserProfile.label(state.profile))." + Self.createdProfileNote(result)]
            lines.append(state.profiles.isEmpty ? "No named profiles yet."
                         : "Profiles: " + state.profiles.map { "\"\($0)\"" }.joined(separator: ", "))
            return [Self.text(lines.joined(separator: "\n"))]
        case "browser_navigate":
            let url = try argument(arguments, "url")
            let result = try browserCall("browser.navigate", arguments, ["url": .string(url)], timeout: Self.requestTimeout)
            // An older cmds answers at once, without `loaded`.
            guard let loaded = result["loaded"]?.boolValue else { return [Self.text("Loading \(url).")] }
            let shown = nonEmpty(result["url"]?.stringValue) ?? url
            let title = nonEmpty(result["title"]?.stringValue).map { " — " + $0 } ?? ""
            if loaded { return [Self.text("Loaded \(shown)\(title).")] }
            return [Self.text("Not loaded (\(result["problem"]?.stringValue ?? "still loading")): \(shown)\(title).")]
        case "browser_url":
            let result = try browserCall("browser.get_url", arguments, timeout: Self.requestTimeout)
            var lines = [result["url"]?.stringValue ?? ""]
            if let title = nonEmpty(result["title"]?.stringValue) { lines.append(title) }
            if let warning = result["warning"]?.stringValue { lines.append("Warning: " + warning) }
            return [Self.text(lines.joined(separator: "\n"))]
        case "browser_eval":
            let script = try argument(arguments, "script")
            let timeout = try toolArguments { try BrowserEval.timeout(params: arguments) }
            var params: [String: JSONValue?] = ["script": .string(script)]
            if case .number = arguments["timeout"] { params["timeout"] = .number(timeout) }
            let result = try browserCall("browser.eval", arguments, params, timeout: timeout + BrowserEval.clientMargin)
            let value = result["value"] ?? .null
            if case .string(let string) = value { return [Self.text(string)] }
            return [Self.text(encodeJSON(value, pretty: false))]
        case "browser_snapshot":
            // For this tool only: the app refuses params it does not know.
            let pathOnly = try flag("pathOnly", in: arguments), askedFull = try flag("fullResolution", in: arguments)
            var asked = arguments
            if case .object(var object) = asked {
                object["pathOnly"] = nil
                object["fullResolution"] = nil
                asked = .object(object)
            }
            let request = try toolArguments { try BrowserSnapshotRequest(params: asked) }
            let result = try browserCall("browser.snapshot", arguments, request.params,
                                         timeout: request.targets.isEmpty ? Self.pageTimeout : Self.devicesTimeout)
            guard let images = BrowserSnapshotImage.images(from: result) else {
                guard request.isPlain else { throw ToolError(message: BrowserSnapshotImage.unsupportedMessage) }
                guard let base64 = result["png_base64"]?.stringValue, !base64.isEmpty else {
                    throw ToolError(message: "the snapshot returned no image")
                }
                guard let png = Data(base64Encoded: base64) else { throw ToolError(message: "the snapshot returned no image") }
                if pathOnly { return [Self.text(try Self.saveSnapshot(png))] }
                return [MCPImage.content(png: png).json]  // older app
            }
            guard !images.isEmpty else { throw ToolError(message: "the snapshot returned no image") }
            // Settings › Agents › full resolution, or this call's argument (#1434).
            let full = askedFull || result["fullResolution"]?.boolValue == true
            if request.isPlain, images.count == 1, !pathOnly {  // else: a responsive view's frames
                let content = MCPImage.content(png: images[0].png, cssWidth: full ? nil : images[0].width)
                return content.note.map { [Self.text($0), content.json] } ?? [content.json]
            }
            return try images.flatMap { image -> [JSONValue] in
                let what = request.selector.map { "element \($0)" } ?? (request.fullPage ? "full page" : "visible page")
                let size = image.device.map { "\($0), " } ?? ""
                if pathOnly {
                    return [Self.text("\(size)\(what), \(image.width)×\(image.height) CSS px: \(try Self.saveSnapshot(image.png))")]
                }
                let content = MCPImage.content(png: image.png, cssWidth: full ? nil : image.width)
                let note = content.note.map { " " + $0 } ?? ""
                return [Self.text("\(size)\(what), \(image.width)×\(image.height) CSS px\(note)"), content.json]
            }
        case "browser_set_viewport":
            let change = try toolArguments { try BrowserViewportChange(params: arguments) }
            let result = try browserCall("browser.set_viewport", arguments, change.params, timeout: Self.requestTimeout)
            return [Self.text(BrowserEmulation(json: result).summary)]
        case "browser_console":
            let request = try toolArguments { try BrowserConsoleRequest(params: arguments) }
            var params = request.params
            if let show = arguments["show"]?.boolValue { params["show"] = .bool(show) }
            let result = try devToolsCall("browser.console", arguments, params)
            let entries = (try? result["entries"]?.decode([ConsoleEntry].self)) ?? []
            var lines = entries.map { $0.line() }
            if let dropped = result["dropped"]?.intValue, dropped > 0 { lines.insert("(\(dropped) older messages dropped)", at: 0) }
            return [Self.text(lines.isEmpty ? "No console messages." : lines.joined(separator: "\n"))]
        case "browser_source":
            let rendered = arguments["rendered"]?.boolValue ?? false
            let limit = try toolArguments { () -> Int in
                guard let raw = arguments["maxChars"], raw != .null else { return Self.defaultSourceChars }
                guard case .number(let value) = raw, value.isFinite, value >= 1 else {
                    throw RPCError.invalidParams("maxChars must be a positive integer")
                }
                return Int(min(value.rounded(.down), Double(Self.maxSourceChars)))
            }
            let result = try devToolsCall("browser.source", arguments, ["rendered": rendered ? true : nil,
                                                                        "fetch": arguments["fetch"]?.boolValue == true ? true : nil])
            let source = result["source"]?.stringValue ?? ""
            let cut = source.count > limit
            let notCached = result["notCached"]?.boolValue == true
            var header = "\(result["url"]?.stringValue ?? "") — \(rendered ? "rendered DOM" : notCached ? "DOM (the HTML is not in the cache; fetch: true asks the server)" : "HTML from the server")"
            if let status = result["status"]?.intValue { header += ", HTTP \(status)" }
            if cut || result["truncated"]?.boolValue == true {
                header += " (first \(min(limit, source.count)) of \(source.count)\(result["truncated"]?.boolValue == true ? "+" : "") characters)"
            }
            return [Self.text(header + "\n\n" + String(source.prefix(limit)))]
        case "browser_seo":
            let crawl = try toolArguments { () -> Int? in
                guard let raw = arguments["crawl"], raw != .null else { return nil }
                guard case .number(let value) = raw, value.isFinite, value >= 1, value <= Double(SEOAudit.maxCrawl) else {
                    throw RPCError.invalidParams("crawl must be 1 to \(SEOAudit.maxCrawl)")
                }
                return Int(value)
            }
            let result = try newMethod("browser.seo") {
                try browserCall("browser.seo", arguments, ["open": arguments["open"]?.boolValue == true ? true : nil,
                                                           "crawl": crawl.map { .number(Double($0)) }],
                                timeout: crawl == nil ? Self.pageTimeout : 200)
            }
            return [Self.text(result["text"]?.stringValue ?? "No result.")]
        case "browser_snapshot_tree", "browser_click", "browser_fill", "browser_wait_for":
            let method = "browser." + name.dropFirst("browser_".count)
            let action = try toolArguments { try BrowserPageAction(method: method, params: arguments) }
            let result = try devToolsCall(method, arguments, action.params)
            // The page uses the shared sign-ins of a site (`SharedSignIn`): said first, whatever the tool.
            let warned = { (content: [JSONValue]) -> [JSONValue] in
                guard let warning = result["warning"]?.stringValue else { return content }
                return [Self.text("Warning: " + warning)] + content
            }
            return warned(pageActionContent(action, result))
        case "browser_upload":
            guard case .array(let rawPaths)? = arguments["paths"], !rawPaths.isEmpty else { throw ToolError(message: "paths must list files") }
            var params = arguments
            guard let envPane else { throw ToolError(message: "CMDS_PANE_ID is not set") }
            do {
                let paths = try rawPaths.map { value -> String in
                    guard let path = value.stringValue else { throw BrowserUpload.Invalid(description: "paths must be strings") }
                    return path
                }
                // Large files (#1041): copied into a folder the app hands out, for the browser pane this tool aims at.
                let drops = arguments["via"]?.stringValue == BrowserUpload.Via.drop.rawValue
                let files = try BrowserUpload.prepare(paths: paths) {
                    guard !drops else { throw BrowserUpload.Invalid(description: BrowserUpload.largeDropRefusal) }
                    return try CLI.uploadFolder(devToolsCall("browser.upload_folder", arguments, ["openedBy": .string(envPane)]))
                }
                if case .object(var object) = params {
                    object["files"] = BrowserUpload.json(files)
                    object["paths"] = nil
                    params = .object(object)
                }
            } catch let error as BrowserUpload.Invalid {
                throw ToolError(message: error.description)
            }
            let action = try toolArguments { try BrowserPageAction(method: "browser.upload", params: params) }
            var uploadParams = action.params
            uploadParams["openedBy"] = .string(envPane)  // only into a browser pane this terminal opened (the app checks)
            let result = try devToolsCall("browser.upload", arguments, uploadParams)
            let count = result["files"]?.intValue ?? 0, ref = result["ref"]?.stringValue ?? "the element"
            switch result["mode"]?.stringValue {
            case "chooser": return [Self.text("Chose \(count) file(s) in the file dialog \(ref) opened.")]
            case "drop": return [Self.text("Dropped \(count) file(s) on \(ref).")]
            default: return [Self.text("Put \(count) file(s) on \(ref) (no file dialog opened; the field was set directly).")]
            }
        case "browser_sign_in":
            guard let envPane else { throw ToolError(message: "CMDS_PANE_ID is not set") }
            // Only in a browser pane this terminal opened (the app checks `openedBy`); waits for the user's answer.
            let result = try newMethod("browser.sign_in") {
                try browserCall("browser.sign_in", arguments, ["openedBy": .string(envPane)], timeout: Self.signInTimeout)
            }
            let site = result["site"]?.stringValue ?? "the site"
            switch result["standing"]?.stringValue {
            case "done":
                return [Self.text("cmds sent the saved password at \(site) on a page of its own, as the user allowed, and the page the user allowed does not ask any more. Load the pane again (browser_navigate): "
                    + "agents that use this login profile are past the site's password question now, so do only what the user's task needs.")]
            case "sent":
                return [Self.text("cmds sent the saved password at \(site) on a page of its own, as the user allowed. The site does not ask any more, but went on to another page, so "
                    + "it is not known whether it got through. Load the pane again (browser_navigate) and look. If it still asks for the password there, ask the user.")]
            case "notNeeded":
                return [Self.text("\(site) did not ask for the password on cmds' own page, so nothing was filled in. Load the pane again (browser_navigate). "
                    + "If it still asks for the password there, ask the user.")]
            default: break
            }
            // Absent from older apps.
            if result["emptied"]?.boolValue == true {
                return [Self.text("cmds filled in the saved password at \(site) and sent the form, but the page did not move on, so cmds took "
                    + "the password out of its field again. Look at the page (browser_snapshot). Do not try again if it says that the "
                    + "sign-in failed, or asks for a code or a picture test: tell the user.")]
            }
            return [Self.text(result["submitted"]?.boolValue == true
                ? "Signed in at \(site): cmds filled in the saved password and sent the form. Check the page (browser_url, browser_snapshot)."
                : "Filled in the saved password at \(site), but found no button to send the form: click the page's sign-in button.")]
        case "browser_network":
            let request = try toolArguments { try BrowserNetworkRequest(params: arguments) }
            let result = try devToolsCall("browser.network", arguments, request.params)
            let entries = (try? result["entries"]?.decode([NetworkEntry].self)) ?? []
            if entries.isEmpty { return [Self.text(request.failed ? "No failed requests." : "No requests recorded.")] }
            var text = entries.map { $0.line() }.joined(separator: "\n")
            if let dropped = result["dropped"]?.intValue, dropped > 0 { text += "\n(\(dropped) older requests dropped)" }
            return [Self.text(text)]
        case "browser_point":
            let request = try toolArguments { try ElementPoint.AgentRequest(params: arguments) }
            let result = try newMethod("browser.point") {
                try browserCall("browser.point", arguments, request.params, timeout: request.timeout + 30)
            }
            return [Self.text(result["text"]?.stringValue ?? "No element.")]
        case "browser_watch":
            var change = try toolArguments { try BrowserWatchChange(params: arguments) }
            if !change.off { change.turnsOn = true }
            let result = try newMethod("browser.watch") {
                try browserCall("browser.watch", arguments, change.params, timeout: Self.requestTimeout)
            }
            return [Self.text(BrowserWatch.summary(result))]
        case "browser_responsive":
            var request = arguments
            if case .object(var object) = arguments, let off = object["off"], off != .null {
                guard case .bool(let isOff) = off else { throw ToolError(message: "off must be a boolean") }  // #203
                if isOff { object["on"] = .bool(false) }
                object["off"] = nil
                request = .object(object)
            }
            let change = try toolArguments { try BrowserResponsiveChange(params: request) }
            var params = change.params
            if change.on == nil { params["on"] = .bool(true) }
            if let url = nonEmpty(arguments["url"]?.stringValue) {
                guard nonEmpty(arguments["pane"]?.stringValue) == nil else { throw ToolError(message: "give either url or pane") }
                guard change.on != false else { throw ToolError(message: "off needs a pane, not a url") }
                let opened = try call("browser.open", ["pane": envPane.json, "url": .string(url), "focus": .bool(false)],
                                      Self.requestTimeout)
                let id = try recordOpenedPane(opened)
                lastBrowserPane = id
                let result = try call("browser.set_responsive", params.merging(["pane": .string(id)]) { $1 },
                                      Self.requestTimeout)
                return [Self.text("Opened browser pane \(id): \(BrowserResponsive.summary(result)).")]
            }
            let result = try browserCall("browser.set_responsive", arguments, params, timeout: Self.requestTimeout)
            return [Self.text(BrowserResponsive.summary(result))]
        default:
            return nil
        }
    }
}
