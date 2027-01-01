import AppKit

/// cmds' application object.
final class CmdsApplication: NSApplication {
    /// A second quit (⌘Q pressed twice, `cmds quit`) while the first one finishes: AppKit then ends cmds at once, whatever `applicationShouldTerminate`
    /// answers, and the sign-ins being copied are lost (#1463). The first one ends cmds by itself, within a time limit.
    /// A quit by Apple event (the Dock, a logout, another app) asks the delegate first and comes here only when the copy is made: that call has to go through.
    override func terminate(_ sender: Any?) {
        guard (delegate as? AppDelegate)?.isFinishingQuit != true else { return }
        super.terminate(sender)
    }
}
