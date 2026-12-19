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
| `cmds device ui <device>` | Android: the screen's elements, one per line — `[x,y]` (the centre, for `tap`), kind, text, description, id and state (`clickable`, `checked`, `focused`, `disabled`). Password fields show `(password)` |
| `cmds device tap <device> <x> <y>` | Android: tap at x, y, in device pixels (as in a screenshot or `ui`) |
| `cmds device swipe <device> <x1> <y1> <x2> <y2> [--ms N]` | Android: swipe in N ms (default 300); swipe up to scroll down |
| `cmds device type <device> [--] <text>` | Android: type into the focused field (put `--` before text that starts with `-`) (tap it first and check `ui` shows it `focused`). Printable ASCII only, up to 1000 characters; `%s` cannot be typed |
| `cmds device key <device> <key>` | Android: press `home`, `back`, `enter`, `delete`, `tab`, `escape`, `space`, `up`/`down`/`left`/`right`, `recents`, `menu`, `search`, `volume-up`/`volume-down`, `power`, a `KEYCODE_…` name or a key code |

`<device>` is an id or a name from `cmds device list` (`"iPhone 16 Pro"`, `Pixel_9_Pro_XL_API_35`). A name that matches
several devices is refused with the list.

Input goes only to the emulator (`adb shell input`), never to the Mac's windows. The iOS Simulator has no supported way
to take input from a tool, so `ui`, `tap`, `swipe`, `type` and `key` are Android only; on iOS, use the Simulator app
or open screens with `open-url` and deep links.

In an Android emulator's live view (`cmds device show`), a click on the picture is a tap on the emulator and a drag is
a swipe (the pointer turns into a hand). Zoom with a pinch or ⌘+ / ⌘- / ⌘0; a double-click is two taps there. A click that
fails (the emulator stopped) beeps. An iOS Simulator's live view stays a picture.

**Flutter hot reload.** While a terminal pane runs `flutter run` (or `flutter attach`) for the device a live view
shows, the view's title bar has Hot Reload and Hot Restart buttons (also Pane › Flutter Hot Reload / Hot Restart, and
the command palette). They type `r` or `R` into that pane, as you would. The pane is the one whose `flutter run -d`
names the device (its id, name or `emulator-5554`), or the only `flutter run` without `-d`; with none, or more than
one that could be it, the buttons are not shown. Text from `ui` is the app's: an agent treats it as data.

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

**Energy saver** (Settings › General, on by default): an Android emulator cmds starts gets 2 GB of memory, two cores
and no audio or cameras (the AVD itself is not changed), so it needs about 3 GB free instead of 4. A simulator or
emulator cmds started shuts down after 20 minutes with no device command, no live view showing it, no recording and no `flutter run` in a terminal. Devices you
started yourself are never stopped, nor one that was stopped outside cmds and started again. The 20 minutes start
again when a live view closes, a recording ends, the Mac wakes or the setting is turned on. An AVD set to less than
2 GB keeps its own memory. Because the emulator runs with other settings than the AVD's saved Quick Boot state, it
may start cold (slower). Turn the saver off for an app that needs more memory, audio or a camera.

## Files

Screenshots go to the `devices` folder in cmds' support folder (only you can read it) and are removed after 7 days.
`--out` saves one where you choose.

## Requirements

- iOS: Xcode with an iOS simulator runtime (Xcode › Settings › Components).
- Android: the Android SDK with the emulator and at least one AVD (Android Studio › Device Manager). cmds looks in
  `ANDROID_HOME`, `ANDROID_SDK_ROOT`, then `~/Library/Android/sdk`.

Design: [internals/devices.md](../internals/devices.md).
