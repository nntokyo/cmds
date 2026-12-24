import CmdsCore
import DeclaredAgeRange
import Foundation
import PermissionKit
import UIKit

/// The system's declared age range and a parent's consent, asked for at launch where they are required (#1263,
/// docs/internals/age-signal.md). The rules are in CmdsCore's `AgeSignal`.
@MainActor
enum AgeSignals {
    /// What a parent would read about this version's significant change; nil: it has none. A version that sets it uses
    /// what changed only while `consent.allowsChange`.
    static let significantChange: String? = nil

    static let age = AgeSignalCheck(source: SystemAgeSignal(), load: { load("ageSignal") ?? AgeSignalRecord() },
                                    save: { save($0, "ageSignal") })
    static let consent = ParentalConsentCheck(change: significantChange, source: SystemParentalConsent(),
                                              load: { load("parentalConsent") }, save: { save($0, "parentalConsent") })

    /// Beside the launch: nothing waits for it.
    static func run() async {
        await age.run()
        await consent.run()
    }

    private static func load<Value: Decodable>(_ key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private static func save(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    struct Unavailable: Error {}

    /// What the system's sheets are shown over: the front view controller of the app's window.
    static func presenter() throws -> UIViewController {
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        guard var top = windows.first?.rootViewController else { throw Unavailable() }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

private struct SystemAgeSignal: AgeSignalSource {
    func need() async throws -> AgeSignalNeed {
        if #available(iOS 26.4, *) {
            return try await AgeRangeService.shared.requiredRegulatoryFeatures.contains(.declaredAgeRangeRequired) ? .required : .none
        }
        if #available(iOS 26.2, *) {
            return try await AgeRangeService.shared.isEligibleForAgeFeatures ? .applies : .none
        }
        return .none
    }

    func ask() async throws -> AgeSignalAnswer {
        guard #available(iOS 26.2, *) else { throw AgeSignals.Unavailable() }
        let gates = AgeGroup.gates
        switch try await AgeRangeService.shared.requestAgeRange(ageGates: gates.0, gates.1, gates.2, in: AgeSignals.presenter()) {
        case .declinedSharing: return .declined
        case .sharing(let range): return .shared(AgeGroup(lowerBound: range.lowerBound, upperBound: range.upperBound))
        @unknown default: throw AgeSignals.Unavailable()
        }
    }
}

private struct SystemParentalConsent: ParentalConsentSource {
    func isRequired() async throws -> Bool {
        guard #available(iOS 26.4, *) else { return false }
        return try await AgeRangeService.shared.requiredRegulatoryFeatures.contains(.significantAppChangeRequiresParentalConsent)
    }

    func ask(change: String) async throws {
        guard #available(iOS 26.2, *) else { throw AgeSignals.Unavailable() }
        let question = PermissionQuestion(significantAppUpdateTopic: SignificantAppUpdateTopic(description: change))
        try await AskCenter.shared.ask(question, in: AgeSignals.presenter())
    }

    func answers() -> AsyncStream<(approved: Bool, change: String)> {
        AsyncStream { stream in
            guard #available(iOS 26.2, *) else { return stream.finish() }
            let task = Task {
                for await response in AskCenter.shared.responses(for: SignificantAppUpdateTopic.self) {
                    stream.yield((response.choice.answer == .approval, response.question.topic.description))
                }
                stream.finish()
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }
}
