import AppKit
import CmdsCore

/// Flutter hot reload from a device's live view (#861): Pane › Flutter Hot Reload (and Hot Restart) types `r` (`R`)
/// into the terminal pane whose `flutter run` drives the device shown. The pane is found from what runs in each local
/// terminal now (`FlutterRun`), never remembered, so a key goes only to a `flutter run` that is in front at that moment.
extension DeviceService {
    /// The terminal pane running `flutter run` / `flutter attach` for the device the live view in `paneID` shows: the
    /// only one aimed at it with `-d`, else the only one with no `-d`. nil when there is none, or more than one.
    func flutterPane(forLiveView paneID: String) -> Pane? {
        guard live[paneID] != nil, let device = liveDevices[paneID] else { return nil }
        var runs: [(String, FlutterRun)] = []
        for workspace in AppController.shared.workspaces {
            for pane in workspace.orderedPanes where pane.ssh == nil && !pane.isClosing {
                guard let group = pane.terminal?.foregroundProcessGroupID else { continue }
                // Late (#1291): it may be another run, so no pane is the only one.
                guard let arguments = PaneProcessProbe.argumentsInTime(group, max: 256) else { return nil }
                guard let run = FlutterRun.parse(arguments) else { continue }
                runs.append((pane.id, run))
            }
        }
        return FlutterRun.pick(for: device, among: runs).flatMap { AppController.shared.pane(id: $0) }
    }

    /// Whether the live view in `paneID` has a `flutter run` to reload, for showing the commands: looked up at most once
    /// a second (the title bar validates on every interface update; each look reads every terminal's process).
    /// The command itself looks again.
    func hasFlutterRun(forLiveView paneID: String) -> Bool {
        guard live[paneID] != nil else { return false }
        if let look = flutterLook, look.paneID == paneID, Date().timeIntervalSince(look.at) < 1 { return look.found }
        let found = flutterPane(forLiveView: paneID) != nil
        flutterLook = (paneID, Date(), found)
        return found
    }

    /// Types `r` (reload) or `R` (restart) into that pane; false when there is none.
    @discardableResult
    func flutterReload(fromLiveView paneID: String, restart: Bool) -> Bool {
        guard let pane = flutterPane(forLiveView: paneID), let terminal = pane.terminal else { return false }
        deviceLog.info("live view \(paneID, privacy: .public): flutter \(restart ? "restart" : "reload", privacy: .public) in \(pane.id, privacy: .public)")
        terminal.typeText(restart ? "R" : "r")
        return true
    }
}
