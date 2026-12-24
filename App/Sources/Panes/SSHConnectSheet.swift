import AppKit
import CmdsCore

/// "New SSH Workspace…": host (completion from `~/.ssh/config` `Host` entries, read only), remote directory, title.
@MainActor
enum SSHConnectSheet {
    private static let lastHostKey = "SSHConnectLastHost"

    static func present(in window: NSWindow?, controller: AppController) {
        let alert = NSAlert()
        alert.messageText = String(localized: "New SSH Workspace")
        alert.informativeText = String(localized: "Runs your ssh (with ~/.ssh/config) and forwards this pane's cmds socket to the server, so cmds-remote.sh there can notify and report agent usage. Nothing is installed on the server.")
        alert.addButton(withTitle: String(localized: "Connect"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        let host = NSComboBox()
        host.completes = true
        host.usesDataSource = false
        host.addItems(withObjectValues: SSHConfigHosts.load())
        host.placeholderString = String(localized: "host, user@host or ~/.ssh/config alias")
        host.stringValue = AppSettings.shared.defaults.string(forKey: lastHostKey) ?? ""
        let directory = NSTextField()
        directory.placeholderString = String(localized: "remote directory (optional, e.g. ~/src/app)")
        let title = NSTextField()
        title.placeholderString = String(localized: "workspace title (optional)")

        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Host:")), host],
            [NSTextField(labelWithString: String(localized: "Directory:")), directory],
            [NSTextField(labelWithString: String(localized: "Title:")), title],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for field in [host, directory, title] as [NSView] {
            field.widthAnchor.constraint(equalToConstant: 280).isActive = true
        }
        grid.frame = NSRect(x: 0, y: 0, width: 360, height: 84)
        alert.accessoryView = grid
        alert.window.initialFirstResponder = host

        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            do {
                let launch = try SSHLaunch(host: host.stringValue, remoteCwd: directory.stringValue)
                AppSettings.shared.defaults.set(launch.host, forKey: lastHostKey)
                let name = title.stringValue.trimmingCharacters(in: .whitespaces)
                try controller.createSSHWorkspace(launch, title: name.isEmpty ? nil : name)
            } catch {
                let failure = NSAlert()
                failure.messageText = String(localized: "Cannot open the SSH workspace")
                failure.informativeText = (error as? SSHLaunch.InvalidInput)?.localizedText
                    ?? (error as? RPCError)?.message ?? error.localizedDescription
                failure.runModal()
            }
        }
        alert.present(in: window, then: handle)
    }
}

/// "New Remote Files Pane…": a folder on an SSH host (docs/guide/files.md "Folders on SSH hosts"), split to the right
/// of the focused pane. Host completion as for SSH workspaces; nothing is asked for but the host and folder (cmds
/// uses the keys and agent of your ssh, never a password).
@MainActor
enum RemoteFilesSheet {
    private static let lastHostKey = "RemoteFilesLastHost"

    static func present(in window: NSWindow?, controller: AppController) {
        let alert = NSAlert()
        alert.messageText = String(localized: "New Remote Files Pane")
        alert.informativeText = String(localized: "Lists a folder on an SSH host over SFTP with your ssh (~/.ssh/config, keys, agent). cmds never asks for or stores passwords, and only connects to hosts whose key is already in known_hosts.")
            + "\n\n" + String(localized: "For an S3 bucket (AWS, Cloudflare R2, MinIO…), type s3://bucket or s3://profile@bucket: the keys come from that AWS CLI profile (~/.aws).", comment: "New Remote Files Pane")
        alert.addButton(withTitle: String(localized: "Open"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let host = NSComboBox()
        host.completes = true
        host.usesDataSource = false
        host.addItems(withObjectValues: CmdsEnv.filesSSHConfig() == nil ? SSHConfigHosts.load() : [])
        host.placeholderString = String(localized: "host, user@host, ~/.ssh/config alias or s3://bucket")
        host.stringValue = AppSettings.shared.defaults.string(forKey: lastHostKey)
            ?? controller.focusedPane?.ssh?.launch.host ?? ""
        let directory = NSTextField()
        directory.placeholderString = String(localized: "folder (optional, e.g. ~/src/app; default: home)")
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: String(localized: "Host:")), host],
            [NSTextField(labelWithString: String(localized: "Folder:")), directory],
        ])
        grid.rowSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        for field in [host, directory] as [NSView] {
            field.widthAnchor.constraint(equalToConstant: 280).isActive = true
        }
        grid.frame = NSRect(x: 0, y: 0, width: 360, height: 54)
        alert.accessoryView = grid
        alert.window.initialFirstResponder = host
        alert.present(in: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            do {
                if controller.focusedPane == nil { controller.createWorkspace() }
                let info = try controller.openFolder(path: directory.stringValue.trimmingCharacters(in: .whitespaces),
                                                     host: host.stringValue.trimmingCharacters(in: .whitespaces))
                if let pane = controller.pane(id: info.id), let files = pane.files { AppSettings.shared.defaults.set(files.host, forKey: lastHostKey) }
            } catch {
                let failure = NSAlert()
                failure.messageText = String(localized: "Cannot open the remote folder")
                failure.informativeText = (error as? RPCError)?.message ?? error.localizedDescription
                failure.runModal()
            }
        }
    }
}

/// "Install Remote Helper…": types a one-line installer into the focused SSH pane's remote shell, only after the
/// user confirms. Installs `~/.local/bin/cmds-remote.sh` and, when the server has no `cmds`, a `cmds` link to it
/// (so the same Claude Code hook lines work there).
@MainActor
enum RemoteHelperInstaller {
    static func confirmAndInstall(pane: Pane, window: NSWindow?) {
        guard let ssh = pane.ssh, ssh.connected, let terminal = pane.terminal else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Install the remote helper on \(ssh.launch.host)?")
        alert.informativeText = String(localized: """
            cmds will type one command into this pane's remote shell. It writes ~/.local/bin/cmds-remote.sh \
            (a small sh script; needs python3, socat or nc there) and, if the server has no `cmds` command, \
            ~/.local/bin/cmds linking to it. Nothing else changes.

            Make sure the pane shows a shell prompt (no program running) before you continue.
            """)
        alert.addButton(withTitle: String(localized: "Install"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn, ssh.connected, pane.terminal === terminal else { return }
            terminal.sendText(RemoteHelperScript.installCommand() + "\n")
        }
        alert.present(in: window, then: handle)
    }
}

private extension NSAlert {
    /// As a sheet on `window`, or app-modal without one; `handle` gets the response either way.
    func present(in window: NSWindow?, then handle: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window { beginSheetModal(for: window, completionHandler: handle) } else { handle(runModal()) }
    }
}

