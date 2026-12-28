import Foundation

/// Tests only (#1392): which steps the copy of undated cookies went through, and when, in a file of the test's own support
/// folder. A log line can get lost on a busy Mac. Only the names below are written: nothing of a cookie, a site or a key.
/// The cmds a person uses writes none of it: `init` gives nil without both variables of a test.
public final class SessionCookieSteps: @unchecked Sendable {
    public enum Step: String, CaseIterable, Sendable {
        // The launch.
        case launched, copyTaken, choiceRead, putBack, putBackTooLate, allPutBack, launchLimit
        // Why a quit carries nothing over.
        case notAvailable, notHolder, notReady, noChoice, never, noUpdate, noStores
        // The quit.
        case asked, wakesWithPage, wakesWithNewPage, wakesNothing, wakeFailed, storeRead, cookiesRead, keysCleared, sealed, keyWritten, fileWritten, told
        case nothingToKeep, keysNotCleared, tooLarge, keyRefused, fileFailed, limitInWebKit, limitInWriting
        // The end of cmds after it.
        case wakePageGone, terminates, devicesStop, devicesStopped, terminated
    }

    /// The variable that lets an isolated cmds carry sign-ins over.
    public static let testVariable = "CMDS_TEST_SESSION_COOKIES"
    public static let fileName = "session-cookie-steps.txt"
    private let descriptor: Int32

    /// Nil but in an isolated cmds that a test lets carry sign-ins over.
    public init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let directory = CmdsEnv.supportDirectoryOverride(environment: environment), environment[Self.testVariable].flatMap(SessionCookieVault.Choice.init) != nil else { return nil }
        descriptor = open((directory as NSString).appendingPathComponent(Self.fileName), O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return nil }
    }

    deinit { close(descriptor) }

    /// At once, so that the steps before a forced end are there too.
    public func mark(_ step: Step) {
        let line = String(format: "%.3f %@\n", ProcessInfo.processInfo.systemUptime, step.rawValue)
        _ = line.withCString { Darwin.write(descriptor, $0, strlen($0)) }
    }
}
