import Foundation

/// A place in a file as programs print it: `src/a.ts:42:7` (#1359).
public struct FileReference: Equatable, Sendable {
    public var path: String
    public var line: Int?
    public var column: Int?

    public init(path: String, line: Int? = nil, column: Int? = nil) {
        self.path = path
        self.line = line
        self.column = column
    }

    /// The file meant by `text`, an absolute path: the file of just that name when there is one, else without `:line[:column]`.
    /// nil: no such file.
    public static func existing(_ text: String, isFile: (String) -> Bool = Self.isFile) -> FileReference? {
        if isFile(text) { return FileReference(path: text) }
        // The shorter ending first: a file's own name may end with ":12".
        var path = Substring(text), numbers: [Int] = []
        if path.hasSuffix(":") { path.removeLast() }
        while numbers.count < 2, let match = path.wholeMatch(of: #/(.+):([0-9]{1,9})/#), let number = Int(match.2) {
            path = match.1
            numbers.insert(number, at: 0)
            guard isFile(String(path)) else { continue }
            // Line 0 is no line: only the file.
            guard numbers[0] > 0 else { return FileReference(path: String(path)) }
            return FileReference(path: String(path), line: numbers[0], column: numbers.count > 1 && numbers[1] > 0 ? numbers[1] : nil)
        }
        return nil
    }

    public static func isFile(_ path: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
    }
}

/// An editor cmds can open a file in, at a line (Settings › General, #1359). Each is started by its own tool with a list of arguments,
/// never through a shell line, so nothing in a file's name is a command.
public struct TextEditorApp: Equatable, Sendable, Identifiable {
    enum Arguments: Equatable, Sendable {
        /// `[--goto] path:line:column`
        case place(option: String?)
        /// `option line path`
        case line(option: String)
        /// `+line path`
        case plusLine
    }

    /// Its bundle identifier.
    public let id: String
    public let name: String
    /// Inside the app; absolute: a tool of macOS.
    let tool: String
    let arguments: Arguments

    public static let all: [TextEditorApp] = [
        .init(id: "com.microsoft.VSCode", name: "Visual Studio Code", tool: "Contents/Resources/app/bin/code", arguments: .place(option: "--goto")),
        .init(id: "com.todesktop.230313mzl4w4u92", name: "Cursor", tool: "Contents/Resources/app/bin/cursor", arguments: .place(option: "--goto")),
        .init(id: "com.vscodium", name: "VSCodium", tool: "Contents/Resources/app/bin/codium", arguments: .place(option: "--goto")),
        .init(id: "dev.zed.Zed", name: "Zed", tool: "Contents/MacOS/cli", arguments: .place(option: nil)),
        .init(id: "com.sublimetext.4", name: "Sublime Text", tool: "Contents/SharedSupport/bin/subl", arguments: .place(option: nil)),
        .init(id: "com.apple.dt.Xcode", name: "Xcode", tool: "/usr/bin/xed", arguments: .line(option: "--line")),
        .init(id: "com.macromates.TextMate", name: "TextMate", tool: "Contents/MacOS/mate", arguments: .line(option: "--line")),
        .init(id: "com.barebones.bbedit", name: "BBEdit", tool: "Contents/Helpers/bbedit_tool", arguments: .plusLine),
    ]

    public func toolPath(app: String) -> String { tool.hasPrefix("/") ? tool : (app as NSString).appendingPathComponent(tool) }

    /// `file.path` is absolute, so it is never taken for an option.
    public func arguments(for file: FileReference) -> [String] {
        guard let line = file.line else { return [file.path] }
        switch arguments {
        case .place(let option): return (option.map { [$0] } ?? []) + ["\(file.path):\(line)" + (file.column.map { ":\($0)" } ?? "")]
        case .line(let option): return [option, String(line), file.path]
        case .plusLine: return ["+\(line)", file.path]
        }
    }
}
