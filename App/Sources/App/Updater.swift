import AppKit
import CmdsCore
import Security
import Sparkle

/// Automatic updates (Sparkle; docs/internals/release.md#automatic-updates): a daily background check of the
/// EdDSA-signed appcast on cmds.n-n.tokyo; an update (the DMG of the GitHub release with the notarized app, EdDSA-signed too) is
/// downloaded in the background and installed when cmds quits, or right away from cmds › Check for Updates….
/// The two switches live in cmds › Settings… › Updates.
///
/// Only a release signed with our Developer ID updates itself. Debug and local Release builds (signed for
/// development) never do: they would be replaced by the published release. Neither does an isolated instance
/// (`CMDS_SUPPORT_DIR`), unless `CMDS_UPDATE_FEED_URL` points a copy outside the Applications folders at an https test
/// feed — then it also checks at launch.
@MainActor
final class Updater: NSObject {
    static let shared = Updater()

    /// Test feed for an isolated instance; ignored by the app in use.
    static let testFeedEnvironmentKey = "CMDS_UPDATE_FEED_URL"

    enum Status: Equatable {
        case starting
        case running
        /// Debug or local build, or an isolated instance without a test feed.
        case notThisBuild
        case failed(String)
    }

    private(set) var status = Status.starting
    /// The version Sparkle downloaded and installs when cmds quits (`cmds doctor`).
    private(set) var readyOnQuit: String?
    /// Sparkle is about to replace cmds now (Install and Relaunch).
    private var isInstalling = false
    /// Whether another version of cmds takes this one's place when it quits now (`SessionCookies`).
    var installsAtQuit: Bool { readyOnQuit != nil || isInstalling }
    private nonisolated let testFeedURL: String?
    private var controller: SPUStandardUpdaterController?
    /// Tries made since a daily check failed without a network (`UpdateCheckRetry`).
    private var retryAttempts = 0
    private var retryTimer: Timer?

    override init() {
        testFeedURL = Self.testFeed()
        super.init()
    }

    /// The running updater; nil when this build or instance does not update itself.
    var updater: SPUUpdater? { controller?.updater }

    func start() {
        guard CmdsEnv.supportDirectoryOverride() == nil || testFeedURL != nil else {
            status = .notThisBuild
            return
        }
        // The signature check reads the code directory: off the main thread, so launch does not wait for it.
        Task.detached(priority: .utility) {
            let release = Self.isDeveloperIDRelease
            await MainActor.run { self.startUpdater(release: release) }
        }
    }

    private func startUpdater(release: Bool) {
        guard release else {
            status = .notThisBuild
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        do {
            try controller.updater.start()
        } catch {
            status = .failed(error.localizedDescription)
            NSLog("cmds: updater not started: \(error.localizedDescription)")
            return
        }
        self.controller = controller
        status = .running
        if testFeedURL != nil { controller.updater.checkForUpdatesInBackground() }
    }

    /// What Sparkle notes about its checks in the defaults of the bundle identifier, which a test copy shares with the
    /// cmds in use (#1298): the values from before the test.
    private static let checkKeys = ["SULastCheckTime", "SUInitialFailedFeedSigningValidationDate"]
    private var checksOfTheAppInUse = Updater.checkKeys.map { UserDefaults.standard.object(forKey: $0) }

    /// Puts them back in a test copy; Sparkle itself goes on with the time it remembers. A check the cmds in use makes
    /// during the test is not kept: that app remembers its time too, and checks earlier at most after its next start.
    private nonisolated func keepChecksOfTheAppInUse() {
        guard testFeedURL != nil else { return }
        // Sparkle calls its delegate on the main thread.
        MainActor.assumeIsolated { putBackChecksOfTheAppInUse() }
    }

    private func putBackChecksOfTheAppInUse() {
        for (key, value) in zip(Self.checkKeys, checksOfTheAppInUse) { UserDefaults.standard.set(value, forKey: key) }
    }

    var checksAutomatically: Bool {
        get { updater?.automaticallyChecksForUpdates ?? false }
        set { if testFeedURL == nil { updater?.automaticallyChecksForUpdates = newValue } }
    }

    var installsAutomatically: Bool {
        get { updater?.automaticallyDownloadsUpdates ?? false }
        set { if testFeedURL == nil { updater?.automaticallyDownloadsUpdates = newValue } }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        controller?.checkForUpdates(sender)
    }

    /// `CMDS_UPDATE_FEED_URL` of an isolated instance, if it is https and this copy is not the installed app (an
    /// update replaces the bundle it runs from, which may be the app in use).
    private static func testFeed() -> String? {
        guard CmdsEnv.supportDirectoryOverride() != nil,
              let feed = ProcessInfo.processInfo.environment[testFeedEnvironmentKey], feed.hasPrefix("https://")
        else { return nil }
        let path = Bundle.main.bundlePath
        let installed = ["/Applications/", NSHomeDirectory() + "/Applications/"]
        return installed.contains(where: path.hasPrefix) ? nil : feed
    }

    /// This app (bundle identifier) signed with our team's Developer ID certificate, as releases are; development
    /// signing is not.
    private nonisolated static var isDeveloperIDRelease: Bool {
        let developerID = "identifier \"tokyo.n-n.cmds\" and anchor apple generic"
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"LY354RVYHA\""
        var code: SecCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(developerID as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

extension Updater: SPUUpdaterDelegate {
    /// nil keeps `SUFeedURL` from Info.plist.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        testFeedURL
    }

    /// Asked right after Sparkle noted the time of a check, and before it installs: a test copy puts that back at once.
    nonisolated func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        keepChecksOfTheAppInUse()
    }

    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        keepChecksOfTheAppInUse()
        MainActor.assumeIsolated { isInstalling = true }
    }

    /// A background check that failed without a network is tried again (`UpdateCheckRetry`): Sparkle would wait a day.
    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        let background = updateCheck == .updatesInBackground
        let failure = error.map { $0 as NSError }
        keepChecksOfTheAppInUse()
        Task { @MainActor in self.checkFinished(background: background, error: failure) }
    }

    private func checkFinished(background: Bool, error: NSError?) {
        // An installation that was given up: the next quit is a usual one again.
        if error != nil { isInstalling = false }
        retryTimer?.invalidate()
        retryTimer = nil
        guard background, let error, let delay = UpdateCheckRetry.retryDelay(after: error, attempt: retryAttempts) else {
            retryAttempts = 0
            return
        }
        retryAttempts += 1
        NSLog("cmds: update check failed without a network, try \(retryAttempts) in \(Int(delay)) s")
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let updater = self.updater, updater.automaticallyChecksForUpdates,
                      !updater.sessionInProgress else { return }
                updater.checkForUpdatesInBackground()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    /// Only noted: Sparkle installs it when cmds quits, as before.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let version = item.displayVersionString
        Task { @MainActor in self.readyOnQuit = version }
        return false
    }
}

extension Updater: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard menuItem.action == #selector(checkForUpdates(_:)) else { return true }
        return updater?.canCheckForUpdates ?? false
    }
}
