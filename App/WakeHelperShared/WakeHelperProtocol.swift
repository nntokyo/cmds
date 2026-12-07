import Foundation
import Security

/// The XPC interface between cmds and its privileged wake helper (#498), compiled into both. The helper runs as root
/// (an `SMAppService` daemon the user approves once in System Settings › General › Login Items & Extensions) and does one
/// thing: keep the wake times cmds asks for (`IOPMSchedulePowerEvent`, type wake, tagged with its label), within
/// `WakePolicy`'s limits. It never runs commands, touches files or schedules anything but wakes.
@objc(CmdsWakeHelperProtocol)
protocol WakeHelperProtocol {
    /// Replaces every wake this helper holds with `seconds` (since 1970). Replies nil, or an English error.
    func replaceWakes(_ seconds: [NSNumber], reply: @escaping (String?) -> Void)
    /// The wakes this helper holds now (seconds since 1970).
    func scheduledWakes(reply: @escaping ([NSNumber]) -> Void)
}

enum WakeHelperNames {
    static let suffix = ".wakehelper"
    static let executable = "cmds-wake-helper"

    /// The daemon's launchd label, Mach service and power-event tag: tokyo.n-n.cmds.wakehelper (Debug: tokyo.n-n.cmds.dev.wakehelper).
    static func label(appID: String) -> String { appID + suffix }

    /// Contents/Library/LaunchDaemons/<label>.plist, written into the app by a build phase (project.yml).
    static func plistName(appID: String) -> String { label(appID: appID) + ".plist" }

    static func interface() -> NSXPCInterface {
        let interface = NSXPCInterface(with: WakeHelperProtocol.self)
        let classes = NSSet(array: [NSArray.self, NSNumber.self]) as! Set<AnyHashable>
        interface.setClasses(classes, for: #selector(WakeHelperProtocol.replaceWakes(_:reply:)), argumentIndex: 0, ofReply: false)
        interface.setClasses(classes, for: #selector(WakeHelperProtocol.scheduledWakes(reply:)), argumentIndex: 0, ofReply: true)
        return interface
    }
}

/// Who signed this process, and the code-signing requirement each side puts on the other: the same team, and the exact
/// identifier (cmds for the helper, the helper for cmds). Unsigned or ad-hoc builds get no team, so they connect to nothing.
enum WakeHelperSigning {
    static func ownTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String, isSafeTeam(team) else { return nil }
        return team
    }

    /// nil when either value could change the requirement's meaning (only letters, digits, dots and dashes pass).
    /// Release builds accept only a Developer ID signature (the Developer ID CA and leaf extensions), so an Apple
    /// Development build or a binary signed with the team's development key on this Mac cannot drive the release
    /// helper; Debug builds (their own `.dev` identifiers) accept any Apple-issued certificate of the team.
    static func requirement(identifier: String, team: String) -> String? {
        guard isSafeIdentifier(identifier), isSafeTeam(team) else { return nil }
        let base = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        #if DEBUG
        return base
        #else
        return base + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        #endif
    }

    static func isSafeIdentifier(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 200 && text.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "." || $0 == "-"
        }
    }

    static func isSafeTeam(_ text: String) -> Bool {
        text.count == 10 && text.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }
}
