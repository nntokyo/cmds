# Device simulators: detailed design

Status: design (#861). Overview: [devices.md](devices.md).

## 1. Model (CmdsCore)

```swift
public struct DeviceInfo: Codable, Equatable, Sendable {
    public enum Platform: String, Codable, Sendable { case ios, android }
    public enum State: String, Codable, Sendable { case shutdown, booting, booted, shuttingDown }
    public var id: String          // simctl UDID, or "avd:<name>"
    public var platform: Platform
    public var name: String        // "iPhone 16 Pro", AVD display name
    public var runtime: String?    // "iOS 18.6", "API 35"
    public var state: State
    public var serial: String?     // Android: "emulator-5554" once running
    public var startedByCmds: Bool
}
```

- `DeviceList.parseSimctl(json:)` parses `xcrun simctl list devices available --json`. Only `isAvailable` devices are
  kept. Device pairs (watches) are out of scope.
- `DeviceList.parseAVDs(_:)` parses `emulator -list-avds`. `DeviceList.parseADB(_:)` parses `adb devices -l`. A
  running AVD is matched to its serial with `adb -s <serial> emu avd name`.
- An AVD's API level is `target=android-NN` in its `<name>.ini` (`DeviceList.avdTarget(ini:)`), looked up in the
  emulator's order of AVD roots (`ANDROID_AVD_HOME`, `ANDROID_PREFS_ROOT`, `ANDROID_SDK_HOME`, `ANDROID_EMULATOR_HOME`,
  `ANDROID_USER_HOME`, `~/.android/avd`). Only plain names (no `/`, no leading dot) are looked up, and at most 64 KB
  of each file is read, off the main thread. Without one, `…_API_NN` in the name is used (#914).
- **Physical devices are dropped here, in one place, and tested.** On Android, only serials `emulator-NNNN` whose AVD
  name is in the AVD list are kept. A USB phone (`R58M…`, `adb-…._adb-tls-connect`) never appears, even with
  `--json`. simctl lists only simulators.
- The tools are found without the shell's PATH (cmds may be started from Finder):
  - `xcrun` at `/usr/bin/xcrun`;
  - Android: `ANDROID_HOME`, then `ANDROID_SDK_ROOT`, then `~/Library/Android/sdk`, each checked for
    `emulator/emulator` and `platform-tools/adb`.

  A missing tool gives a short "not installed" line with the platform's setup link, not an error dialog.

## 2. Process runner (App)

`DeviceService` (`@MainActor`, one per app):
- **Runs tools with `Process`.** Arguments go as an array (never through a shell). Each call has a timeout: list 10 s,
  boot 120 s, install 300 s, others 30 s. Output is capped at 2 MB.
- **iOS boot:** `simctl boot <udid>`, then `simctl bootstatus <udid> -b` as the wait. Simulator.app is not opened.
- **Android boot:** `emulator -avd <name> -no-window -no-boot-anim -no-snapshot-save -grpc-use-token -port <even port from 5554>` (the AVD's Quick Boot state is never written by cmds), run as
  a child process. It waits for `adb -s emulator-<port> wait-for-device shell getprop sys.boot_completed` to print
  `1`. The child's pid is kept in `devices-started.json` (support directory), the same way `sync-remote-ssh.pid` is kept
  for remote access, so a crash leaves nothing behind: the next launch ends only processes whose pid and start time
  match.
- **Stop:**
  - iOS: `simctl shutdown`;
  - Android: `adb -s <serial> emu kill`, then SIGTERM to the child after 10 s.

  At quit, cmds stops the devices it started, and only those.
- **Memory check:** `system_stats` gives free memory, and cmds needs 3 GB free for iOS and 4 GB for Android. If there
  is not enough, `boot` returns `memoryLow` with the numbers. `--force` (CLI) or "Start Anyway" (UI) starts the device
  anyway. Of the devices cmds started, at most 2 run at a time.

## 3. Screen in a pane

`DevicePane` is a new pane kind, `device`, saved with the device id. It shows the screen and a small toolbar.

> **As built (#861 first release, #919):** `device show` opens a preview pane of `live-<id>.png` in the screenshots
> folder, rewritten about once a second while the pane is on screen. When screenshots fail (at once when the device is
> no longer running; each live screenshot waits at most 10 s), a line under the pane's header says the view stopped and
> why, with a Resume button. A pane restored after cmds restarts resumes by itself when its device runs, else shows
> that line. DEBUG builds with `CMDS_DEBUG_LIVE_VISIBLE=1` treat the pane as on screen, so a test instance kept behind
> other windows still runs the loop.

- **iOS:** Apple gives no supported live stream. `simctl io <udid> screenshot --type=png -` (stdout) is polled while the
  pane is visible:
  - 4 frames a second when the frame changed in the last 2 s, otherwise 1 a second;
  - stopped when the pane is hidden or the window is minimised;
  - stopped while the Mac is short of memory (the `system_stats` advice).

  A frame that is the same as the last one (same SHA-256) is not drawn again. The toolbar has:
  - no Home button: simctl has no supported home key;
  - Open URL…;
  - Screenshot (saves the file);
  - Appearance (light or dark: `simctl ui <udid> appearance`);
  - "Open in Simulator", which opens Simulator.app showing this device (the person's click only).
- **Android:** the emulator's gRPC endpoint (`127.0.0.1:<8554+n>`, token from the emulator's discovery file in
  `~/Library/Caches/TemporaryItems/avd/running/pid_<pid>.ini`, read by cmds only):
  - `streamScreenshot` gives frames;
  - `sendTouch`, `sendKey` and `sendMouse` handle input from the pane;
  - the toolbar has Back, Home, Recents, Rotate and Screenshot.

  gRPC goes through a small client built on `Network.framework` HTTP/2 with the emulator's published proto subset. If
  it cannot connect, the pane falls back to `adb exec-out screencap -p` at 1 frame a second, view only.
- **Size:** the frame is scaled to the pane, keeping its aspect ratio. A click maps to device pixels the same way.
- **Light and Dark:** only the toolbar follows the Mac's appearance; the frame is the device's own picture.
- **Not on the phone (iOS Sync):** a device pane is shown on the phone as "Device: name (open on the Mac)". Frames are
  not sent over sync in the first release.

## 4. API, CLI, MCP

| API method | CLI | MCP tool | Notes |
|---|---|---|---|
| `device.list` | `cmds device list [--json]` | `device_list` | both platforms, physical devices dropped |
| `device.boot` | `cmds device boot <id\|name> [--force]` | `device_boot` | memory check; no window |
| `device.shutdown` | `cmds device shutdown <id>` | `device_shutdown` | only devices that are booted |
| `device.show` | `cmds device show <id> [--pane P]` | `device_show` | opens the device pane beside the caller |
| `device.install` | `cmds device install <id> <path>` | `device_install` | `.app` (iOS), `.apk` (Android); path checked |
| `device.launch` | `cmds device launch <id> <bundle-or-package> [-- args…]` | `device_launch` | |
| `device.terminate` | `cmds device terminate <id> <bundle-or-package>` | `device_terminate` | |
| `device.open_url` | `cmds device open-url <id> <url>` | `device_open_url` | http(s) and custom schemes; no `file:` |
| `device.screenshot` | `cmds device screenshot <id> [--out F]` | `device_screenshot` | returns the path; MCP also returns the image |
| `device.record` | `cmds device record <id> [--seconds N] [--out F]` | `device_record` | a fixed 1–180 s: iOS `simctl io recordVideo --codec=h264` stopped with SIGINT (simctl finishes the file on it); Android `screenrecord --time-limit N` to `/sdcard`, `adb pull`, then the device copy removed. Written in a private temporary folder and moved into place; one recording per device at a time; returns the path |
| `device.logs` | `cmds device logs <id> [--app X] [--lines N] [--follow]` | `device_logs` | snapshot ≤ 500 lines; `--follow` in a pane |
| `device.ui` | `cmds device ui <id>` | `device_ui` | Android: `uiautomator dump` to a file of cmds' own in `/data/local/tmp` (removed after; leftovers of a slow dump removed before), read with `exec-out cat`, ≤ 16 MB; `AndroidUITree` lists elements with text, a description, an id or a click/scroll action, ≤ 400 lines, the app's text, class names and ids flattened to one line and ≤ 120 characters, password text hidden; the raw dump is not returned (it holds password fields' text) |
| `device.tap` / `device.swipe` | `cmds device tap <id> <x> <y>`, `swipe … [--ms N]` | `device_tap`, `device_swipe` | Android: `input tap` / `input swipe`; coordinates 0–20000, duration 1–10000 ms (`AndroidInput`) |
| `device.type` | `cmds device type <id> <text>` | `device_type` | Android: `input text` as one single-quoted word for the device's shell; spaces sent as `%s`; printable ASCII only, ≤ 1000 characters, a literal `%s` refused |
| `device.key` | `cmds device key <id> <key>` | `device_key` | Android: `input keyevent`; names, `KEYCODE_[A-Z0-9_]+` or 0–400 |

Names resolve case-insensitively to one device, or the command fails and lists the candidates. Not in
`RemoteAPIPolicy.allowedMethods` (SSH-pane sockets get 403), like `pane.split`.

**Who uses which device (team board):** every `device.*` call may carry `from`, the caller's pane (the CLI and the MCP
server send `CMDS_PANE_ID`). It counts only when the connecting process runs in that local pane's terminal
(`PaneProcessProbe.runs`), so another pane or a process outside cmds cannot claim a device for a pane. A successful call
makes the device that pane's (`DeviceUsers`: one user per device, the last, credited by the device the call's query
resolved to); a shutdown frees it whoever asks. A listing frees a device it shows stopped only when that platform's
tools answered (simctl; adb listing and naming every serial, since a timeout or an offline serial lists a running
emulator as shut down) and the device was not used after the listing started. Reading the board lists again in the
background when a device is in use and the last listing is over 30 s old. The pane closing (or closing during the
call) and two hours without use free it too. Programs inside tmux, screen or zellij hold the multiplexer's pty, not the
pane's, so their calls are not credited. `team.status` members carry
`devices` (names), `cmds team` shows a `devices` column when a pane has one, and the team map lists them under the
pane (names only when the map may show workspace names).

**Logs:**
- iOS: `simctl spawn <udid> log show --last 2m --style compact`, with `--predicate 'process == "<exe>"'` when an app
  is named. `--follow` uses `log stream`.
- Android: `adb logcat -d -t <N>`, with `--pid=$(pidof <package>)` when an app is named.

**Screenshots** go to `<support>/devices/<pane-or-cli>/shot-<time>.png` (folder 0700, file 0600). A file older than 7
days is removed at launch.

## 5. Security checks (tested)

- **Physical devices are filtered out** in `DeviceList`. Tests feed `adb devices -l` output with USB and wireless
  phones; none of them may come through.
- **Install paths:** the path must resolve (with symlinks) to an existing regular file (`.apk`) or a directory
  (`.app`). Nothing is downloaded.
- **URLs for `open-url`:** must parse, and the scheme may not be `file` or `javascript`. They go to the device only.
- **The gRPC token** is never logged, never shown, and never put in API results.
- **Logs** are returned only to the caller, never written to run records, the team board or notifications.
- **No `erase`, `delete` or wipe** commands exist.

## 6. Agents other than Claude

- Every tool is also a CLI command with plain-text output, so Codex, agy and scripts need nothing else.
- The skill `device-check` is added to the SkillCatalog. It has these steps:
  1. `cmds device list`;
  2. boot one if none is booted (memory check);
  3. build in a pane (Flutter: `flutter run -d <id>`, or `flutter build` then `cmds device install`);
  4. launch;
  5. take a screenshot and look at it;
  6. read the logs;
  7. shut down what you booted.

## 7. Tests

- **CmdsCore:**
  - parsers for simctl JSON (iOS 15–18 shapes), AVD lists and `adb devices -l`, including physical devices (which
    must be dropped);
  - name resolution;
  - path and URL checks;
  - the memory rule;
  - the screenshot folder rules.
- **App, isolated instance:**
  - `cmds device list`;
  - boot the iPhone simulator, take a screenshot, open a URL, shut it down;
  - boot an AVD with `-no-window`, take a screenshot, shut it down;
  - the device pane shows frames (`debug.preview_snapshot`-style check), in Light and Dark.

  All of this runs with `open -g`, and no Simulator window opens.

## 8. First release, in order

1. `DeviceList` with the filters and tests.
2. `DeviceService`: list, boot, shutdown and the memory check, with `devices-started.json`.
3. install, launch, terminate, open-url, screenshot and logs.
4. API, CLI and MCP; [the guide](../guide/devices.md).
5. The view-only device pane (iOS by polling; Android by `screencap`, with gRPC in the second release).
6. Review, CHANGELOG, release.
