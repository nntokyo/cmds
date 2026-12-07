import AppKit
import CmdsCore
import os

private let quietLog = Logger(subsystem: "tokyo.n-n.cmds", category: "assistant")

/// Quiet times (#243 P2): while a camera is on and during the quiet hours the assistant speaks nothing; answers and
/// reports show as text in the HUD. The rules are `AssistantQuiet`; Core Media IO says whether a camera runs, asked
/// every `cameraCheckInterval` on the assistant's clock.
@available(macOS 26.0, *)
extension AssistantController {
    static let cameraCheckInterval: TimeInterval = 2

    /// Why it is silent now (`tick`). Entering a quiet time stops what is being said.
    func updateQuiet(now: Date = Date()) {
        let rules = settings.assistantQuiet
        if let pretended = overrides.camera {
            cameraInUse = pretended
        } else if rules.whileCamera, isOn {
            if now >= nextCameraCheck {
                cameraInUse = AssistantCamera.inUse()
                nextCameraCheck = now.addingTimeInterval(Self.cameraCheckInterval)
            }
        } else {
            cameraInUse = false
        }
        let reason = isOn ? rules.reason(cameraInUse: cameraInUse, minute: overrides.minute ?? AssistantQuiet.minute(of: now)) : nil
        guard reason != quietReason else { return }
        quietLog.info("assistant quiet: \(reason?.rawValue ?? "no", privacy: .public)")
        quietReason = reason
        if reason != nil, machine.voiceActive { voice.stop() }
        refresh()
    }

    /// The menu bar's line while it is silent; nil when it may speak.
    var quietTitle: String? {
        switch quietReason {
        case .camera?:
            return String(localized: "Silent: a camera is on", comment: "menu bar item: assistant, disabled; it speaks nothing during a video call")
        case .hours?:
            let end = AssistantQuiet.clock(settings.assistantQuietEnd)
            return String(localized: "Silent until \(end)", comment: "menu bar item: assistant, disabled; quiet hours, the time they end")
        case nil:
            return nil
        }
    }
}
