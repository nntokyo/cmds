# Simulators and emulators

cmds starts and uses the iOS Simulator and the Android Emulator, so you and your agents can check an app while it is
built (Flutter or native) without leaving cmds (#861).

- **Only simulators and emulators.** Phones connected over USB or Wi-Fi are never listed, installed on or read from.
- **No device windows.** cmds starts devices in the background; nothing jumps in front of your work.
- **Any agent.** Everything is a `cmds device` command, so Claude Code, Codex, agy and scripts can all use it. Agents
  with MCP also get the `device_*` tools.

## Commands

| Command | What it does |
|---|---|
| `cmds device list` | Simulators and emulators, with their state and ids |
| `cmds device boot <device> [--force]` | Start one (waits until it has started) |
| `cmds device shutdown <device>` | Stop one |
| `cmds device install <device> <app.app\|app.apk>` | Install an app from a file |
| `cmds device launch <device> <bundle-id\|package> [arguments…]` | Start an app (iOS restarts it if it runs) |
| `cmds device terminate <device> <bundle-id\|package>` | Stop an app |
| `cmds device open-url <device> <url>` | Open a web page or a deep link |
| `cmds device screenshot <device> [--out file.png] [--open]` | Save the screen as PNG; `--open` shows it beside you |
| `cmds device record <device> [--seconds N] [--out file] [--open]` | Record the screen for about N seconds (1 to 180, default 10; the iOS Simulator starts a moment late, so a little less): `.mov` from the iOS Simulator, `.mp4` from Android. It returns when the recording ends, so act on the device from another pane meanwhile. Kept 7 days like screenshots |
| `cmds device logs <device> [--app X] [--lines N]` | The recent log, at most 500 lines |

`<device>` is an id or a name from `cmds device list` (`"iPhone 16 Pro"`, `Pixel_9_Pro_XL_API_35`). A name that matches
several devices is refused with the list.

## A typical check (Flutter)

```sh
cmds device list
cmds device boot "iPhone 16 Pro"
flutter build ios --simulator --debug
cmds device install "iPhone 16 Pro" build/ios/iphonesimulator/Runner.app
cmds device launch "iPhone 16 Pro" com.example.app
cmds device screenshot "iPhone 16 Pro" --open
cmds device logs "iPhone 16 Pro" --app com.example.app
cmds device shutdown "iPhone 16 Pro"
```

On Android: `flutter build apk --debug`, then install `build/app/outputs/flutter-apk/app-debug.apk`. `flutter run -d
<id>` in a terminal pane works too: it sees the devices cmds started.

## Memory

A device takes about 3 GB (iOS) or 4 GB (Android). cmds checks free memory first and refuses when it is short. It also
refuses when two devices that cmds started are running. `--force` starts one anyway. When cmds quits, it stops the
devices it started; ones you started yourself are left running.

## Files

Screenshots go to the `devices` folder in cmds' support folder (only you can read it) and are removed after 7 days.
`--out` saves one where you choose.

## Requirements

- iOS: Xcode with an iOS simulator runtime (Xcode › Settings › Components).
- Android: the Android SDK with the emulator and at least one AVD (Android Studio › Device Manager). cmds looks in
  `ANDROID_HOME`, `ANDROID_SDK_ROOT`, then `~/Library/Android/sdk`.

Design: [internals/devices.md](../internals/devices.md).
