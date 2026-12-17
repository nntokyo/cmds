import Foundation
import CmdsCore

/// `device.*` API methods (#861): the CLI's `cmds device` and the MCP `device_*` tools. Off the main thread while the
/// tools run. Not for SSH-pane sockets (not in `RemoteAPIPolicy.allowedMethods`).
@MainActor
enum DeviceAPI {
    static let methods: Set<String> = ["device.list", "device.boot", "device.shutdown", "device.install", "device.launch",
                                       "device.terminate", "device.open_url", "device.screenshot", "device.record", "device.logs", "device.show",
                                       "device.tap", "device.swipe", "device.type", "device.key", "device.ui"]

    /// `caller`: the terminal pane whose program made the call (`from`, checked by the server), for the team board.
    static func perform(_ method: String, _ params: Params, caller: String? = nil) async throws -> JSONValue {
        let result = try await run(method, params)
        // A shutdown frees the device whoever asked; other calls make it the calling pane's.
        if method != "device.list", let query = try? params.string("device"), caller != nil || method == "device.shutdown" {
            DeviceService.shared.noteUse(query, pane: caller ?? "", shutdown: method == "device.shutdown")
        }
        return result
    }

    private static func run(_ method: String, _ params: Params) async throws -> JSONValue {
        let service = DeviceService.shared
        do {
            switch method {
            case "device.list":
                return try JSONValue.from(["devices": await service.list()])
            case "device.boot":
                return try JSONValue.from(await service.boot(try params.required("device"), force: try params.bool("force") ?? false))
            case "device.shutdown":
                return try JSONValue.from(await service.shutdown(try params.required("device")))
            case "device.install":
                let path = try params.required("path")
                guard path.hasPrefix("/") || path.hasPrefix("~") else { throw RPCError.invalidParams("path must be absolute") }
                return try JSONValue.from(await service.install(try params.required("device"), path: path))
            case "device.launch":
                let result = try await service.launch(try params.required("device"), app: try params.required("app"),
                                                      arguments: try params.stringArray("arguments") ?? [])
                return ["result": .string(result)]
            case "device.terminate":
                try await service.terminate(try params.required("device"), app: try params.required("app"))
                return ["ok": .bool(true)]
            case "device.open_url":
                try await service.openURL(try params.required("device"), url: try params.required("url"))
                return ["ok": .bool(true)]
            case "device.screenshot":
                let out = try params.string("out")
                if let out, !(out.hasPrefix("/") || out.hasPrefix("~")) { throw RPCError.invalidParams("out must be absolute") }
                return ["path": .string(try await service.screenshot(try params.required("device"), out: out))]
            case "device.record":
                let out = try params.string("out")
                if let out, !(out.hasPrefix("/") || out.hasPrefix("~")) { throw RPCError.invalidParams("out must be absolute") }
                let path = try await service.record(try params.required("device"), seconds: try params.int("seconds") ?? 10, out: out)
                return ["path": .string(path)]
            case "device.show":
                return try .from(await service.show(try params.required("device"), beside: try params.string("pane")))
            case "device.tap":
                try await service.input(try params.required("device"), .tap(x: try int(params, "x"), y: try int(params, "y")))
                return ["ok": .bool(true)]
            case "device.swipe":
                try await service.input(try params.required("device"),
                                        .swipe(x1: try int(params, "x1"), y1: try int(params, "y1"), x2: try int(params, "x2"),
                                               y2: try int(params, "y2"),
                                               milliseconds: try params.int("ms") ?? AndroidInput.defaultSwipeMilliseconds))
                return ["ok": .bool(true)]
            case "device.type":
                try await service.input(try params.required("device"), .text(try params.required("text")))
                return ["ok": .bool(true)]
            case "device.key":
                try await service.input(try params.required("device"), .key(try params.required("key")))
                return ["ok": .bool(true)]
            case "device.ui":
                return ["text": .string(try await service.uiTree(try params.required("device")))]
            case "device.logs":
                let text = try await service.logs(try params.required("device"), app: try params.string("app"),
                                                  lines: try params.int("lines") ?? 200)
                return ["text": .string(text)]
            default:
                throw RPCError.methodNotFound(method)
            }
        } catch let failure as DeviceService.Failure {
            throw RPCError.invalidParams(failure.description)
        }
    }

    private static func int(_ params: Params, _ key: String) throws -> Int {
        guard let value = try params.int(key) else { throw RPCError.invalidParams("missing \(key)") }
        return value
    }
}
