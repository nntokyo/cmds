import Foundation

/// What the app answers or reports for a program's requests to the host (#1047 stage 4 step 2), as libghostty's
/// `Surface.zig` does it, kept apart from AppKit so it can be tested.
public enum VTHostRequests {
    /// The clipboard an OSC 52 target names (`termio/stream_handler.zig` `clipboardContents`: its first character,
    /// `s` selection, `p` primary, anything else the standard clipboard).
    public enum Clipboard: Character, Sendable {
        case standard = "c", selection = "s", primary = "p"

        public init(target: String) {
            self = target.first.flatMap(Self.init(rawValue:)) ?? .standard
        }
    }

    /// The reply to an OSC 52 read a person allowed (`completeClipboardReadOSC52`): `ESC ] 52 ; kind ; base64 ESC \`.
    public static func clipboardReply(_ clipboard: Clipboard, text: String) -> [UInt8] {
        Array("\u{1B}]52;\(clipboard.rawValue);".utf8) + Array(Data(text.utf8).base64EncodedString().utf8)
            + [0x1B, 0x5C]
    }

    /// The command's run time from its shell integration's marks, as `Surface.zig` times it: OSC 133;C starts the
    /// timer, OSC 133;D stops it and reports the exit code — 0 when the shell gave none, 1 when it is not a byte
    /// (`stream_handler.zig` `semanticPrompt`). A D without a running timer reports nothing.
    public struct CommandTimer: Sendable {
        private var started: Date?

        public init() {}

        /// The command that finished with this mark, if any: its exit code and how long it ran.
        public mutating func mark(_ kind: Character, exitCode: Int?, at now: Date = Date())
            -> (exitCode: Int, duration: TimeInterval)? {
            switch kind {
            case "C":
                started = now
            case "D":
                guard let started else { return nil }
                self.started = nil
                let code = exitCode ?? 0
                return ((0...255).contains(code) ? code : 1, max(now.timeIntervalSince(started), 0))
            default:
                break
            }
            return nil
        }
    }
}
