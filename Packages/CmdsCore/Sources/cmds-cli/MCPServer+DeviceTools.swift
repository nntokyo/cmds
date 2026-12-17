import CmdsCore
import Foundation

extension MCPServer {
    /// A whole number of device pixels, 0 to `AndroidInput.maxCoordinate`.
    private func pixel(_ arguments: JSONValue, _ key: String) throws -> JSONValue {
        guard case .number(let value)? = arguments[key], value == value.rounded(),
              (0...Double(AndroidInput.maxCoordinate)).contains(value) else {
            throw ToolError(message: "\(key) must be a whole number of pixels, 0 to \(AndroidInput.maxCoordinate)")
        }
        return .number(value)
    }

    /// A `device.*` call naming our pane (`from`) for the team board (#861).
    private func deviceCall(_ method: String, _ params: [String: JSONValue?], _ timeout: TimeInterval) throws -> JSONValue {
        var params = params
        if let pane = envPane { params["from"] = .string(pane) }
        return try call(method, params, timeout)
    }

    /// The device_* (simulators, emulators) and video_* tools; nil for another tool.
    func runDeviceOrVideoTool(_ name: String, _ arguments: JSONValue) throws -> [JSONValue]? {
        switch name {
        case "device_list":
            struct List: Decodable { var devices: [DeviceInfo] }
            let devices = try deviceCall("device.list", [:], 60).decode(List.self).devices
            return [Self.text(devices.isEmpty ? "No simulators or emulators on this Mac." : devices.map(CLI.deviceLine).joined(separator: "\n"))]
        case "device_boot":
            let device = try deviceCall("device.boot", ["device": .string(try argument(arguments, "device")),
                                                  "force": .bool(arguments["force"]?.boolValue == true)], 420).decode(DeviceInfo.self)
            return [Self.text("Running: " + CLI.deviceLine(device))]
        case "device_shutdown":
            let device = try deviceCall("device.shutdown", ["device": .string(try argument(arguments, "device"))], 90).decode(DeviceInfo.self)
            return [Self.text("Stopped: " + CLI.deviceLine(device))]
        case "device_show":
            let opened = try deviceCall("device.show", ["device": .string(try argument(arguments, "device")), "pane": envPane.json], 60)
            let id = try recordOpenedPane(opened)
            return [Self.text("Showing the device's screen in preview pane \(id).")]
        case "device_install":
            _ = try deviceCall("device.install", ["device": .string(try argument(arguments, "device")),
                                            "path": .string(absolutePath(try argument(arguments, "path")))], 360)
            return [Self.text("Installed.")]
        case "device_launch":
            var params: [String: JSONValue] = ["device": .string(try argument(arguments, "device")), "app": .string(try argument(arguments, "app"))]
            if let raw = arguments["arguments"], raw != .null { params["arguments"] = raw }
            let result = try deviceCall("device.launch", params, 90)
            return [Self.text(result["result"]?.stringValue ?? "Started.")]
        case "device_terminate":
            _ = try deviceCall("device.terminate", ["device": .string(try argument(arguments, "device")), "app": .string(try argument(arguments, "app"))], 60)
            return [Self.text("Stopped.")]
        case "device_open_url":
            _ = try deviceCall("device.open_url", ["device": .string(try argument(arguments, "device")), "url": .string(try argument(arguments, "url"))], 60)
            return [Self.text("Opened.")]
        case "device_screenshot":
            let path = try deviceCall("device.screenshot", ["device": .string(try argument(arguments, "device"))], 60)["path"]?.stringValue ?? ""
            var note = "Screenshot: \(path)"
            if arguments["show"]?.boolValue == true,
               let opened = try? call("pane.open_file", ["pane": envPane.json, "path": .string(path), "focus": .bool(false)], Self.requestTimeout),
               let pane = try? recordOpenedPane(opened) {
                note += " (showing it in preview pane \(pane))"
            }
            guard let png = FileManager.default.contents(atPath: path) else { return [Self.text(note)] }
            let image = MCPImage.content(png: png)
            return [Self.text(note + (image.note.map { " " + $0 } ?? "")), image.json]
        case "device_record":
            var seconds = 10
            if let given = arguments["seconds"] {
                guard case .number(let value) = given, value == value.rounded(), (1...180).contains(value) else {
                    throw ToolError(message: "seconds must be a whole number from 1 to 180")
                }
                seconds = Int(value)
            }
            let path = try deviceCall("device.record", ["device": .string(try argument(arguments, "device")), "seconds": .number(Double(seconds))],
                                TimeInterval(seconds + 270))["path"]?.stringValue ?? ""
            return [Self.text("Recording (\(seconds) s): \(path)")]
        case "device_tap":
            _ = try deviceCall("device.tap", ["device": .string(try argument(arguments, "device")),
                                        "x": try pixel(arguments, "x"), "y": try pixel(arguments, "y")], 60)
            return [Self.text("Tapped.")]
        case "device_swipe":
            var params: [String: JSONValue] = ["device": .string(try argument(arguments, "device"))]
            for key in ["x1", "y1", "x2", "y2"] { params[key] = try pixel(arguments, key) }
            if let raw = arguments["ms"], raw != .null {
                guard case .number(let ms) = raw, ms == ms.rounded(), (1...Double(AndroidInput.maxSwipeMilliseconds)).contains(ms) else {
                    throw ToolError(message: "ms must be a whole number from 1 to \(AndroidInput.maxSwipeMilliseconds)")
                }
                params["ms"] = .number(ms)
            }
            _ = try deviceCall("device.swipe", params, 60)
            return [Self.text("Swiped.")]
        case "device_type":
            guard let text = arguments["text"]?.stringValue else { throw ToolError(message: "missing argument: text") }
            _ = try deviceCall("device.type", ["device": .string(try argument(arguments, "device")), "text": .string(text)], 60)
            return [Self.text("Typed.")]
        case "device_key":
            _ = try deviceCall("device.key", ["device": .string(try argument(arguments, "device")), "key": .string(try argument(arguments, "key"))], 60)
            return [Self.text("Pressed.")]
        case "device_ui":
            let text = try deviceCall("device.ui", ["device": .string(try argument(arguments, "device"))], 120)["text"]?.stringValue ?? ""
            return [Self.text(text)]
        case "device_logs":
            var params: [String: JSONValue] = ["device": .string(try argument(arguments, "device"))]
            if let app = arguments["app"]?.stringValue, !app.isEmpty { params["app"] = .string(app) }
            if let lines = arguments["lines"]?.doubleValue { params["lines"] = .number(lines.rounded()) }
            let text = try deviceCall("device.logs", params, 120)["text"]?.stringValue ?? ""
            return [Self.text(text.isEmpty ? "(no log lines)" : text)]
        case "video_info":
            let path = absolutePath(try argument(arguments, "path"))
            let info = try call("video.info", ["path": .string(path)], Self.requestTimeout).decode(VideoInfo.self)
            return [Self.text(Format.videoInfo(info) + "\n" + (path))]
        case "video_frames":
            let path = absolutePath(try argument(arguments, "path"))
            var params: [String: JSONValue] = ["path": .string(path)]
            if let raw = arguments["count"], raw != .null {
                guard let count = raw.doubleValue else { throw ToolError(message: "count must be a number, 1 to \(VideoFrames.maxCount)") }
                guard (1...Double(VideoFrames.maxCount)).contains(count) else {
                    throw ToolError(message: "count 1 to \(VideoFrames.maxCount)")
                }
                params["count"] = .number(count.rounded())
            }
            if let raw = arguments["times"], raw != .null {
                guard params["count"] == nil else { throw ToolError(message: "count or times, not both") }
                guard case .array(let items) = raw, (1...VideoFrames.maxCount).contains(items.count),
                      let times = Optional(items.compactMap(\.doubleValue)), times.count == items.count else {
                    throw ToolError(message: "times: 1 to \(VideoFrames.maxCount) numbers (seconds)")
                }
                params["times"] = .array(times.map { .number($0) })
            }
            let sheet = try call("video.frames", params, 120).decode(VideoFrameSheet.self)
            var note = "\(sheet.times.count) frames of \((path as NSString).lastPathComponent) at "
                + sheet.times.map { String(format: "%.1f s", $0) }.joined(separator: ", ") + " (\(sheet.path))."
            if arguments["show"]?.boolValue == true,
               let opened = try? call("pane.open_file", ["pane": envPane.json, "path": .string(sheet.path), "focus": .bool(false)],
                                      Self.requestTimeout),
               let pane = try? recordOpenedPane(opened) {
                note += " Showing it in preview pane \(pane)."
            }
            guard let png = FileManager.default.contents(atPath: sheet.path) else { return [Self.text(note)] }
            return [Self.text(note), .object(["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/jpeg"])]
        case "video_edit":
            guard let raw = arguments["edit"], raw != .null else { throw ToolError(message: "missing argument: edit") }
            var editJSON = raw
            if case .string(let text) = raw { editJSON = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) ?? raw }
            let edit: VideoEdit
            do {
                edit = try editJSON.decode(VideoEdit.self).resolvingPaths(against: issueDirectory())
            } catch {
                throw ToolError(message: "edit is not a video edit (\(error)). Format:\n\(CLI.videoEditFormat)")
            }
            do { try edit.validate() } catch let error as VideoEditError { throw ToolError(message: error.message) }
            let wait = min(max(arguments["wait"]?.doubleValue ?? 120, 0), VideoJobLimits.maxWait)
            let status = try call("video.render", ["edit": try JSONValue.from(edit), "wait": .number(wait)],
                                  wait + Self.requestTimeout).decode(VideoJobStatus.self)
            return try videoResult(status, show: arguments["show"]?.boolValue ?? true)
        case "video_status":
            guard let job = nonEmpty(arguments["job"]?.stringValue) else {
                let list = try call("video.list", [:], Self.requestTimeout).decode([VideoJobStatus].self)
                return [Self.text(list.isEmpty ? "No renders in the last hour." : list.map(\.summary).joined(separator: "\n"))]
            }
            if arguments["cancel"]?.boolValue == true {
                let status = try call("video.cancel", ["job": .string(job)], Self.requestTimeout).decode(VideoJobStatus.self)
                return [Self.text(status.summary)]
            }
            let wait = min(max(arguments["wait"]?.doubleValue ?? 0, 0), VideoJobLimits.maxWait)
            let status = try call("video.status", ["job": .string(job), "wait": .number(wait)], wait + Self.requestTimeout)
                .decode(VideoJobStatus.self)
            return try videoResult(status, show: false)
        default:
            return nil
        }
    }
}
