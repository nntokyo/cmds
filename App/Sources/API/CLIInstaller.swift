import AppKit
import CmdsCore

/// The `cmds` CLI shipped at `cmds.app/Contents/Resources/bin/cmds` (copied there by a build phase, see project.yml).
enum BundledCLI {
    static var binDirectory: String? { Bundle.main.resourceURL?.appendingPathComponent("bin", isDirectory: true).path }

    static var executablePath: String? {
        guard let path = binDirectory.map({ ($0 as NSString).appendingPathComponent("cmds") }),
              FileManager.default.isExecutableFile(atPath: path) else { return nil }
        return path
    }

    /// `PATH` for spawned terminals: the bundled bin directory first, then the app's own `PATH`.
    /// Login shells run `path_helper`, which keeps these entries (after the system ones).
    static var terminalPATH: String? {
        guard let bin = binDirectory else { return nil }
        let inherited = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let rest = inherited.split(separator: ":").filter { $0 != bin }.joined(separator: ":")
        return rest.isEmpty ? bin : "\(bin):\(rest)"
    }
}

/// "Install Command Line Tool…": symlinks /usr/local/bin/cmds to the bundled CLI, asking for admin rights if needed.
@MainActor
final class CLIInstaller: NSObject, NSMenuItemValidation {
    static let shared = CLIInstaller()
    static let linkPath = "/usr/local/bin/cmds"

    /// Its administrator dialog is open: cmds goes on meanwhile (#1360).
    private var script: AdministratorScript?

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { script == nil }

    /// At quit: nobody is left to say how it ended.
    func stop() { script?.cancel() }

    @objc func installCommandLineTool(_ sender: Any?) {
        guard script == nil else { return }
        guard let target = BundledCLI.executablePath else {
            return show(String(localized: "The command line tool is missing from this build of cmds."), style: .warning)
        }
        let fileManager = FileManager.default
        let existing = try? fileManager.destinationOfSymbolicLink(atPath: Self.linkPath)
        if existing == target {
            return show(String(localized: "The command line tool is already installed at \(Self.linkPath)."), style: .informational)
        }

        let alert = NSAlert()
        alert.messageText = String(localized: "Install the cmds command line tool?")
        var info = String(localized: "This creates a symbolic link\n\(Self.linkPath) → \(target)\n\nso `cmds` works in any terminal.")
        if fileManager.fileExists(atPath: Self.linkPath) || existing != nil {
            info += " " + String(localized: "The existing \(Self.linkPath) will be replaced.")
        }
        info += " " + String(localized: "You may be asked for an administrator password.")
        alert.informativeText = info
        alert.addButton(withTitle: String(localized: "Install"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            try installDirectly(target: target)
        } catch {
            return installWithAdministratorPrivileges(target: target)
        }
        showInstalled()
    }

    private func showInstalled() {
        show(String(localized: "Installed. Run `cmds --help` in a new terminal."), style: .informational)
    }

    private func installDirectly(target: String) throws {
        let fileManager = FileManager.default
        let directory = (Self.linkPath as NSString).deletingLastPathComponent
        try fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
        if (try? fileManager.destinationOfSymbolicLink(atPath: Self.linkPath)) != nil || fileManager.fileExists(atPath: Self.linkPath) {
            try fileManager.removeItem(atPath: Self.linkPath)
        }
        try fileManager.createSymbolicLink(atPath: Self.linkPath, withDestinationPath: target)
    }

    private func installWithAdministratorPrivileges(target: String) {
        let literal = AdministratorScript.literal
        let directory = (Self.linkPath as NSString).deletingLastPathComponent
        // Only while this cmds runs: its dialog may outlive it.
        let script = AdministratorScript(source: """
            do shell script "/bin/kill -0 \(getpid()) && mkdir -p " & quoted form of \(literal(directory)) & " && ln -sfn " & quoted form of \(literal(target)) & " " & quoted form of \(literal(Self.linkPath)) with prompt \(literal("cmds wants to install its command line tool at \(Self.linkPath).")) with administrator privileges
            """)
        self.script = script
        script.whenEnded { [self] outcome in
            self.script = nil
            switch outcome {
            case .done: showInstalled()
            case .cancelled, .stopped: break
            case .failed(let message): show(String(localized: "Could not install the command line tool: \(message)"), style: .warning)
            }
        }
    }

    private func show(_ message: String, style: NSAlert.Style) {
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = message
        alert.runModal()
    }
}
