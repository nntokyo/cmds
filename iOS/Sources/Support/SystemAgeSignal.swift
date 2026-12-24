import CmdsCore
import DeclaredAgeRange
import Foundation
import Observation
import PermissionKit
import UIKit

/// The system's declared age range and a parent's consent, asked for at launch where the system wants it (#1263,
/// docs/internals/age-signal.md). The rules are in CmdsCore's `AgeSignal`.
@MainActor
@Observable
final class AgeSignals {
    static let shared = AgeSignals()

    /// What a parent would read about this version's significant change; nil: it has none. Read the design page before
    /// setting it.
    static let significantChange: String? = nil

    /// A question of the system is over the app's root: a sheet of the app's own waits until it is gone, as UIKit drops
    /// one that is presented meanwhile.
    private(set) var questionShown = false

    @ObservationIgnored private lazy var age = AgeSignalCheck(source: SystemAgeSignal(), store: AgeSignalStore(.standard))
    @ObservationIgnored private(set) lazy var consent = ParentalConsentCheck(
        change: Self.significantChange, source: SystemParentalConsent(), store: AgeSignalStore(.standard))

    /// Beside the launch: nothing waits for it.
    func start() { AgeSignalLaunch.start(age: age, consent: consent) }

    struct Unavailable: Error {}

    /// Shows a question of the system as soon as the app shows no sheet, for ten minutes; then the next launch asks.
    func present<Answer>(_ question: (UIViewController) async throws -> Answer) async throws -> Answer {
        for _ in 0..<600 {
            if let root = Self.root, Self.isFree(root) {
                questionShown = true
                Task { await releaseSheets(root) }
                return try await question(root)
            }
            try await Task.sleep(for: .seconds(1))
        }
        throw Unavailable()
    }

    /// By what is on screen, not by the question's return: it returns before its sheet is gone, and a question that
    /// never came up may not return at all. The first seconds are for the question to come up.
    private func releaseSheets(_ root: UIViewController) async {
        repeat { try? await Task.sleep(for: .seconds(2)) } while !Self.isFree(root)
        questionShown = false
    }

    private static func isFree(_ controller: UIViewController) -> Bool {
        controller.presentedViewController == nil && controller.transitionCoordinator == nil
    }

    private static var root: UIViewController? {
        UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow?.rootViewController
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
        do {
            let response = try await AgeSignals.shared.present {
                try await AgeRangeService.shared.requestAgeRange(ageGates: gates.0, gates.1, gates.2, in: $0)
            }
            switch response {
            case .declinedSharing: return .declined
            case .sharing(let range): return .shared(AgeGroup(lowerBound: range.lowerBound, upperBound: range.upperBound))
            @unknown default: throw AgeSignals.Unavailable()
            }
        } catch AgeRangeService.Error.notAvailable {
            // By Apple's documentation also what a person who decides not to share causes.
            return .declined
        }
    }
}

private struct SystemParentalConsent: ParentalConsentSource {
    func isRequired() async throws -> Bool {
        if #available(iOS 26.4, *) {
            return try await AgeRangeService.shared.requiredRegulatoryFeatures.contains(.significantAppChangeRequiresParentalConsent)
        }
        // Only whether age features apply is known there, not whether a parent has to agree.
        if #available(iOS 26.2, *), try await AgeRangeService.shared.isEligibleForAgeFeatures { throw AgeSignals.Unavailable() }
        return false
    }

    func ask(change: String) async throws -> ParentalConsentQuestion {
        guard #available(iOS 26.2, *) else { throw AgeSignals.Unavailable() }
        let question = PermissionQuestion(significantAppUpdateTopic: SignificantAppUpdateTopic(description: change))
        return try await AgeSignals.shared.present { controller in
            // The iOS 27 SDK's call (Xcode 27, Swift 6.4); GitHub's runners still build with Xcode 26.
            #if compiler(>=6.4)
            if #available(iOS 27.0, *) {
                switch try await AskCenter.shared.askSignificantChangePermission(for: question, permissionFlow: .askToApprove, in: controller) {
                case .askToApprove(let didSend): return didSend ? .sent : .notSent
                case .approveInPerson(let approved): return .answered(approved: approved)
                case .cancel: return .notSent
                @unknown default: return .notSent
                }
            }
            #endif
            // Does not say whether the question went out: taken as sent, and asked again after a while.
            try await AskCenter.shared.ask(question, in: controller)
            return .sent
        }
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
