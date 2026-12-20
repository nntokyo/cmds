import Foundation
import Security

/// Keychain calls that never put a dialog on the screen (#1135): for reads nobody asked for (at launch, on a settings
/// change, while drawing Settings), an item cmds may not read without the user's say counts as there-but-locked
/// (`errSecInteractionNotAllowed`) instead of asking.
enum QuietKeychain {
    /// `SecKeychainSetUserInteractionAllowed` is one switch for the whole process: quiet sections on several threads
    /// are counted, the first turns dialogs off and the last puts back what was there before.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var depth = 0
    nonisolated(unsafe) private static var saved: DarwinBoolean = true

    /// Runs `body` with the file-based keychain's dialogs off (they return errSecInteractionNotAllowed), as
    /// `kSecUseAuthenticationUIFail` alone does not promise that for an item's access list. `body` runs outside the
    /// lock, so a quiet call never waits on another one.
    static func run<T>(_ body: () -> T) -> T {
        lock.lock()
        if depth == 0 {
            SecKeychainGetUserInteractionAllowed(&saved)
            SecKeychainSetUserInteractionAllowed(false)
        }
        depth += 1
        lock.unlock()
        defer {
            lock.lock()
            depth -= 1
            if depth == 0 { SecKeychainSetUserInteractionAllowed(saved.boolValue) }
            lock.unlock()
        }
        return body()
    }
}
