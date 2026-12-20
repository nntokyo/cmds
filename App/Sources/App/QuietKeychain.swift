import Security

/// Keychain calls that never put a dialog on the screen (#1135): for reads nobody asked for (at launch, on a settings
/// change, while drawing Settings), an item cmds may not read without the user's say counts as there-but-locked
/// (`errSecInteractionNotAllowed`) instead of asking.
enum QuietKeychain {
    /// Runs `body` with the file-based keychain's dialogs off (they return errSecInteractionNotAllowed), as
    /// `kSecUseAuthenticationUIFail` alone does not promise that for an item's access list.
    static func run<T>(_ body: () -> T) -> T {
        var allowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&allowed)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        return body()
    }
}
