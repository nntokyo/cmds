import AppIntents
import CmdsCore
import Foundation
import Observation

/// Siri and Shortcuts on the iPhone (#243 P3c part 2): a request for the Mac's assistant. The phone has no answer of
/// its own (the Mac is the brain), so the action opens the companion, which hands the request to the Mac as soon as
/// it is connected and reads the answer out, as for a spoken request. Anything the assistant would do still waits for
/// a confirmation on its card, never for Siri.
struct AskMacIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Ask the Mac's Assistant",
                                                                        comment: "Shortcuts action: a request for the Mac's assistant")
    // App Store processing refuses an intent description that names the Mac (ITMS-90626, 0.52.0).
    static let description = IntentDescription(LocalizedStringResource(
        "Opens cmds and asks the assistant of the paired computer, as if you said it in the app. The answer is read out; anything it would do waits for your confirmation on its card.",
        comment: "Shortcuts action description"))
    static let openAppWhenRun = true  // `supportedModes` needs iOS 26; the companion runs on 17
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: LocalizedStringResource("Request", comment: "Shortcuts action parameter: what to ask the Mac's assistant"),
               requestValueDialog: IntentDialog(LocalizedStringResource("What should I ask your Mac?", comment: "Siri asks for the request")))
    var request: String

    static var parameterSummary: some ParameterSummary {
        Summary("Ask the Mac's assistant \(\.$request)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AskMacIntentError.empty }
        guard text.count <= SyncAssistant.maxLength else { throw AskMacIntentError.tooLong }
        AssistantInbox.shared.pending = AssistantInbox.Request(text: text)
        return .result()
    }
}

/// What the status shortcut asks: the same as the app's own example.
struct MacStatusIntent: AppIntent {
    static let title: LocalizedStringResource = LocalizedStringResource("Agent Status on the Mac",
                                                                        comment: "Shortcuts action: the Mac's agents' status")
    // App Store processing refuses an intent description that names the Mac (ITMS-90626, 0.52.0).
    static let description = IntentDescription(LocalizedStringResource(
        "Opens cmds and asks the assistant of the paired computer which agents are working and which wait for you; the answer is read out.",
        comment: "Shortcuts action description"))
    static let openAppWhenRun = true  // `supportedModes` needs iOS 26; the companion runs on 17
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        AssistantInbox.shared.pending = AssistantInbox.Request(text: String(localized: "What's the status?",
                                                                             comment: "the request the status shortcut sends"))
        return .result()
    }
}

enum AskMacIntentError: Error, CustomLocalizedStringResourceConvertible {
    case empty, tooLong

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .empty: return LocalizedStringResource("Say what to ask your Mac.", comment: "Shortcuts error")
        case .tooLong: return LocalizedStringResource("That request is too long.", comment: "Shortcuts error")
        }
    }
}

/// The request a shortcut left for the assistant screen (`WorkspaceListView` opens it, `AssistantView` sends it once
/// the Mac is connected). Never stored: a request not sent before the app quits is dropped.
@MainActor @Observable
final class AssistantInbox {
    static let shared = AssistantInbox()

    struct Request: Equatable {
        let id = UUID()
        let text: String
        let createdAt = Date()
    }

    /// A request not sent within this many seconds (the Mac could not be reached, another screen was up) is dropped
    /// rather than sent later, maybe to another Mac.
    static let lifetime: TimeInterval = 90

    var pending: Request?

    /// The pending request, once; nil (and dropped) when it is older than `lifetime`.
    func take(now: Date = Date()) -> Request? {
        defer { pending = nil }
        guard let pending, now.timeIntervalSince(pending.createdAt) <= Self.lifetime else { return nil }
        return pending
    }
}

/// Siri phrases (en here, ja in AppShortcuts.xcstrings); each has to name the app.
struct CompanionShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskMacIntent(),
                    phrases: ["Ask \(.applicationName)", "Ask my Mac in \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Ask the Mac's Assistant", comment: "Shortcuts action: a request for the Mac's assistant"),
                    systemImageName: "waveform.circle")
        AppShortcut(intent: MacStatusIntent(),
                    phrases: ["\(.applicationName) status", "What are my agents doing in \(.applicationName)"],
                    shortTitle: LocalizedStringResource("Agent Status on the Mac", comment: "Shortcuts action: the Mac's agents' status"),
                    systemImageName: "list.bullet.circle")
    }
}
