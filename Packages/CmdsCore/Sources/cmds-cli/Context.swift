import CmdsCore
import Foundation

/// Per-invocation state handed to a command: parsed arguments, environment and the socket connection.
struct Context {
    let args: Arguments
    let environment: [String: String]

    var json: Bool { args.has("json") }

    var socketPath: String {
        if let path = args[option: "socket"], !path.isEmpty { return (path as NSString).expandingTildeInPath }
        return CmdsEnv.defaultSocketPath(environment: environment)
    }

    /// `CMDS_PANE_ID` of the terminal we run in (nil outside cmds).
    var envPane: String? { nonEmpty(environment[CmdsEnv.paneID]) }
    var envWorkspace: String? { nonEmpty(environment[CmdsEnv.workspaceID]) }

    /// `--pane` if given, else the pane we run in.
    var pane: String? { args[option: "pane"] ?? envPane }
    /// `--workspace` if given, else the workspace we run in now (`currentWorkspace`).
    func workspace() -> String? { args[option: "workspace"] ?? currentWorkspace() }

    /// The workspace the pane we run in is in now. `CMDS_WORKSPACE_ID` names the one it started in, and a pane can be
    /// moved to another (#218), so this asks the app (`workspace.list`); CMDS_WORKSPACE_ID when it cannot tell.
    func currentWorkspace() -> String? {
        currentWorkspaceID(pane: envPane, started: envWorkspace) { try call("workspace.list").decode([WorkspaceInfo].self) }
    }

    func connect(timeout: TimeInterval? = 60) throws -> CmdsClient {
        do {
            return try CmdsClient(socketPath: socketPath, timeout: timeout)
        } catch let error as CmdsClient.ClientError {
            throw CLIError(message: error.description, code: .unavailable)
        }
    }

    /// One request on a fresh connection. API errors become exit code 1.
    @discardableResult
    func call(_ method: String, _ params: [String: JSONValue?] = [:], timeout: TimeInterval? = 60) throws -> JSONValue {
        let client = try connect(timeout: timeout)
        defer { client.close() }
        return try perform { try client.call(method, params: object(params)) }
    }

    /// Prints `result` as JSON with --json, else its string field `key` ("" when missing).
    func printResult(_ result: JSONValue, field key: String) {
        if json { return printJSON(result) }
        print(result[key]?.stringValue ?? "")
    }

    /// Prints `value` as JSON (pretty unless `compact`).
    func printJSON(_ value: JSONValue, compact: Bool = false) {
        print(encodeJSON(value, pretty: !compact))
    }
}

/// Maps client/API errors to CLI errors.
func perform<T>(_ body: () throws -> T) throws -> T {
    do {
        return try body()
    } catch let error as RPCError {
        throw CLIError(message: error.message, code: error.message.hasPrefix(PaneSendGate.messageStart) ? .refused : .failure)
    } catch let error as CmdsClient.ClientError {
        if case .notRunning = error { throw CLIError(message: error.description, code: .unavailable) }
        throw CLIError.failure(error.description)
    }
}

/// Builds a params object, dropping nil values.
func object(_ pairs: [String: JSONValue?]) -> JSONValue? {
    let values = pairs.compactMapValues { $0 }
    return values.isEmpty ? nil : .object(values)
}

/// The workspace that has `pane` among its panes.
func workspaceID(containing pane: String, in workspaces: [WorkspaceInfo]) -> String? {
    workspaces.first { $0.panes.contains { $0.id == pane } }?.id
}

/// The workspace `pane` (CMDS_PANE_ID) is in now (#218): `started` (CMDS_WORKSPACE_ID) names the one it started in,
/// and a pane can be moved to another. `started` without a pane, when `workspaces` (only called with a pane) throws,
/// or when no workspace has the pane. One lookup for the CLI and `cmds mcp`.
func currentWorkspaceID(pane: String?, started: String?, workspaces: () throws -> [WorkspaceInfo]) -> String? {
    guard let pane, let list = try? workspaces() else { return started }
    return workspaceID(containing: pane, in: list) ?? started
}

/// Workspace id → title (the first one wins for duplicate ids).
func workspaceTitles(_ workspaces: [WorkspaceInfo]) -> [String: String] {
    Dictionary(workspaces.map { ($0.id, $0.title) }) { first, _ in first }
}

func nonEmpty(_ value: String?) -> String? {
    guard let value, !value.isEmpty else { return nil }
    return value
}

func encodeJSON(_ value: JSONValue, pretty: Bool) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value) else { return "null" }
    return String(decoding: data, as: UTF8.self)
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data("cmds: \(message)\n".utf8))
}

/// Reads all of stdin as UTF-8.
/// `--level` of `cmds notify` / `cmds status`, checked here (an older app would ignore an unknown one); nil when absent.
func levelOption(_ ctx: Context) throws -> String? {
    guard let raw = ctx.args[option: "level"] else { return nil }
    do { return try NotificationLevel.parse(raw).rawValue } catch let error as NotificationLevel.Invalid {
        throw CLIError.usage(error.description)
    }
}

func readStandardInput() -> String {
    String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
}

extension Optional where Wrapped == String {
    var json: JSONValue? { map { .string($0) } }
}
