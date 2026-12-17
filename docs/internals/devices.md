# Device simulators: design

Status: design (#861). Detailed design: [devices-detail.md](devices-detail.md).

cmds lets people and agents use the iOS Simulator and the Android Emulator from inside cmds, to check Flutter and
native apps while they are built:
- list devices, start and stop them;
- show a device's screen in a pane;
- install and start an app;
- open a URL;
- take screenshots and recordings;
- read logs.

Every action is a cmds command and an API method, so any agent can use it (Claude Code, Codex, agy, a script). Agents
with MCP also get MCP tools.

## Scope

- **Simulators and emulators only.** Physical phones are out of scope. A phone connected over USB (`adb`) holds
  personal data and accounts, so cmds never lists it, installs on it or reads its logs. A later release may add phones
  behind an explicit per-device opt-in.
- **iOS:** the Simulator, through `xcrun simctl`. No private frameworks.
- **Android:** the Emulator, through the Android SDK's `emulator`, `adb` and the emulator's local gRPC endpoint. AVDs
  are the person's own; cmds does not create or delete them.
- **Not a build system.** `flutter run`, `xcodebuild` and Gradle keep running in terminal panes, as today. cmds gives
  them a device, and an agent the commands to look at the result.

## What a person sees

- **Devices** in the sidebar's "+" menu and the command palette: a list of simulators and emulators with their state.
  Start, Stop and Show.
- **A device pane:** the device's screen, live, in a pane like a preview.
  - Android: the pane passes clicks, drags, typing and the hardware keys (home, back) to the emulator.
  - iOS: the pane shows the screen, but `simctl` has no supported way to send touches, so it has buttons for what it
    can do (home, open URL, screenshot) and "Open in Simulator" for touch (the person's action; cmds never opens the
    Simulator window by itself).
- **Starting is quiet.** cmds starts devices without their own windows (`simctl boot`, `emulator -no-window`), so
  nothing jumps in front of the person's work. The screen is in the pane.
- **Logs** open in a terminal pane (`cmds device logs`), filtered to the app when one is named.
- **Resources:** a device uses 2–4 GB of memory. cmds checks free memory before starting one. When memory is short, it
  says so and does not start it, unless the person insists. At most two devices that cmds started run at a time. Ones
  cmds started stop when cmds quits; ones the person started outside cmds are left alone.

## What an agent can do

The same set as CLI commands (`cmds device …`), API methods (`device.*`) and MCP tools (`device_*`):
- `list`, `boot`, `shutdown`;
- `install` (an `.app`, `.ipa` for the simulator, `.apk`), `launch`, `terminate`;
- `open-url`;
- `screenshot`, `record`;
- `logs` (a bounded snapshot, or a stream in a pane);
- on Android: `tap`, `swipe`, `type`, `key`, and `ui` (the screen's element tree, from `uiautomator`).

A screenshot is returned as a file path that the agent can open, and is also shown with `open_file`.

## Security

- **Only local virtual devices.** Physical devices are filtered out by their kind (simctl's device type; adb serials
  that are not `emulator-NNNN` with a matching cmds-known AVD).
- **The emulator's gRPC endpoint** is bound to 127.0.0.1 with the emulator's token, and the token stays in cmds.
  Agents go through cmds, never to the port.
- **Installs come from files.** cmds installs only from a file path the caller gives (`.app`, `.ipa`, `.apk`). It
  checks that the file exists and is a regular file or bundle, and installs nothing from a URL.
- **Screenshots, recordings and log snapshots** are written to the session's own folder in cmds' support directory
  (0700 folder, 0600 files) and are removed after 7 days. Logs can hold tokens, so a snapshot is not put in run
  records or the team board.
- **Input from agents** (`tap`, `type`) goes only to devices. It cannot reach the Mac's own windows.
- **No device is erased or reset by cmds.** `erase` and AVD wipes stay the person's commands.

## Agents other than Claude

Nothing depends on MCP. Codex, agy and scripts use `cmds device …` with the same output: plain text, and `--json`
where it is useful. The skill "device-check" (Settings › Skills) explains the loop to any agent:
1. build;
2. install;
3. launch;
4. screenshot and look;
5. read the logs.

## Releases

1. **First:**
   - list, boot, shutdown;
   - install, launch, terminate, open-url;
   - screenshot;
   - logs;
   - the device pane, view only;
   - CLI, API and MCP;
   - memory checks.
2. **Then:**
   - Android input from agents (`tap`, `swipe`, `type`, `key`), and taps and swipes from the pane (clicks and drags
     on the live view, `DevicePointer`; typing and keys from the pane not yet);
   - `ui`;
   - recording;
   - the device-check skill.
3. **Later:**
   - devices on the team board (which agent uses which device; done in 0.128.0);
   - Flutter hot reload from the pane (done: `FlutterRun` finds the pane's `flutter run` from the process's arguments
     when asked, and the command types `r` / `R` there);
   - iOS input, if Apple offers a supported way;
   - physical devices with an explicit opt-in.

## Order with the other work

#858's first release is nearly done and ships first. Device simulators' first release comes next: it is new, often
asked for, and independent. Then come #858's next releases, the remaining orchestration phases (#838) and ER diagrams
(#852), one release at a time.
