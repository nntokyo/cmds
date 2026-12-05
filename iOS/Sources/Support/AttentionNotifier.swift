import AVFoundation
import Foundation
import UserNotifications

/// Posts local notifications for `notification` messages and shows them while the app is in the foreground. With
/// Settings › Read alerts aloud (#243 P3c, off by default) an alert that comes while cmds is open is also read out.
final class AttentionNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AttentionNotifier()
    /// Settings › Read alerts aloud.
    static let speakKey = "speakAlertsWhileOpen"

    private var authorizationRequested = false
    private let synthesizer = AVSpeechSynthesizer()
    /// The assistant listens for a request or an answer: an alert read out now would be heard as one.
    @MainActor var assistantListening = false

    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorizationIfNeeded() {
        guard !authorizationRequested else { return }
        authorizationRequested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func post(title: String, body: String, macName: String, workspaceID: String, paneID: String?) {
        let content = UNMutableNotificationContent()
        content.title = title.isEmpty ? macName : title
        content.subtitle = title.isEmpty ? "" : macName
        content.body = body
        content.sound = .default
        content.threadIdentifier = workspaceID
        content.userInfo = ["workspaceID": workspaceID, "paneID": paneID ?? ""]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Reads an alert out (the app is open and Read alerts aloud is on), unless the assistant is listening. Alerts
    /// that come while one is read out are queued; the silent switch is respected (the ambient category).
    @MainActor func speak(title: String, body: String, macName: String) {
        guard UserDefaults.standard.bool(forKey: Self.speakKey), !assistantListening else { return }
        let heading = title.isEmpty ? macName : title
        let text = body.isEmpty ? heading : "\(heading). \(body)"
        try? AVAudioSession.sharedInstance().setCategory(.ambient, mode: .spokenAudio, options: [.duckOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        synthesizer.speak(AssistantSpeech.utterance(text))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}
