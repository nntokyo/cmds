# iPhone and iPad companion

> Pairing the iOS/iPadOS companion with the Mac, what it shows, the three ways it connects (local network, Bluetooth,
> SSH relay) and how to fix connection problems.

The companion mirrors the Mac's workspaces and terminal screens, lets you type into panes, and posts a notification
when a pane needs attention. Everything travels in a TLS 1.3 session pinned to your Mac's own certificate, whichever
path it takes ([internals/sync-protocol.md](../internals/sync-protocol.md)).

## Requirements

- iPhone or iPad with iOS/iPadOS 17 or later. The app is on the App Store (id6828885265); you can also build and
  install it from source (scheme `CmdsCompanion`, see the [README](../../README.md#build-from-source)).
- The Mac app with **cmds › Enable iOS Sync** on (the default). The Mac listens on port 47823 (or a free port if that
  one is taken) and advertises itself with Bonjour.
- For the first pairing, the phone and the Mac must reach each other directly: same network, or Bluetooth when you
  pair with the QR code (pairing without the camera needs the Mac's network address).

## Pairing

On the Mac choose **cmds › Pair iPhone/iPad…**. The window shows a QR code, a 6-digit code, the Mac's identity (a
short fingerprint like `A1B2-C3D4-E5F6`) and the paired devices. The code works only while this window is open; it
changes every 10 minutes, after each pairing and after 5 wrong tries.

### With the camera (recommended)

On the phone tap **Scan Pairing Code** and scan the QR code. The phone pins the Mac's full certificate fingerprint
from the code before it sends anything, connects and pairs. Close the pairing window afterwards.

### Without the camera

1. On the phone, pick the Mac under **On this network**, or enter its address under **Manual** (`host` or
   `host:port`).
2. Tap **Pair Without Camera**. The phone shows the identity the Mac presented; compare it with "Mac identity" in the
   pairing window and tap **It Matches** only if it is exactly the same.
3. Enter the 6-digit code.

The comparison checks 48 bits of the fingerprint, the QR code all 256; prefer the QR code on networks you do not
trust ([why](../internals/sync-protocol.md#not-protected)).

### Managing paired devices

- Mac, pairing window: **Revoke…** next to a device disconnects and unpairs that one (also `cmds sync revoke <id|name>`;
  `cmds sync devices` lists them); **Revoke All Devices…** disconnects and unpairs every phone; **Reset Sync Identity…** creates a
  new certificate (every phone must pair again); **New Code** rotates the code.
- Phone, ⋯ menu of a Mac: **Unpair This Mac**, **Switch Mac…**, **Remote Access via SSH…**.

If a phone is lost, revoke it on the Mac: a paired phone can type into every terminal.

## What the companion shows

- **Workspaces**: the same list as the Mac's sidebar with directory, branch, attention, CPU and memory, and the coding
  agent of each workspace, with the Claude account its pane runs under (`@work`) and, while that account is at a limit,
  when it resets (Mac 0.11.0 or later). The bottom bar shows the Mac's CPU, memory and memory pressure and each agent's account
  limits. Long-press a workspace for **Show on Mac**. After the branch the row shows what the Mac's sidebar does: changed
  files and commits ahead / behind (`±3 ↑1 ↓2`), the pull request and its checks
  (`#405 ✓` green, `✗` red, `●` running) and `⚠︎2` in red for files another worktree changed too. Notification text
  has the Mac's colour and symbol: `✓` success in green, `⚠︎` warning, `✗` error in red (with a cmds release
  after 0.32.0 on the Mac). The marks and colours of the Mac's states need the phone app's next version; until then changes,
  running checks and warnings are orange. The Mac's [workspace groups](workspaces-and-panes.md) show as sections (#529, with a cmds
  release after 0.50.0 on the Mac): a header with the group's name, how many workspaces it has and, in orange, how
  many need you; collapsed as on the Mac. Tap a header to open or close it on the phone (the Mac's sidebar stays as
  it is).
- **Chat** (#593, with a cmds release after 0.139.0 on the Mac): a pane running Claude Code, Codex
  (0.190.0 or later on the Mac) or Antigravity has
  **Terminal / Chat** at the top. Chat shows the conversation as the Mac's chat view does (View › Show as Chat): your
  messages, the agent's replies, its tool calls (tap one for its result) and its thinking, the latest 200 items first
  and **Show Earlier** for more. Write in the message box and tap the arrow: the Mac sends it as its own chat view
  does, only while the agent waits at its prompt. When the agent asks a numbered question its options are buttons.
  Where Claude Code also takes an answer in your own words, a field for it stands under them (with a cmds release after
  0.171.2 on the Mac; one question with one choice, one line of at most 500 characters);
  while it works, the red Stop button ends its turn. The note above the box says why it cannot send now (a question,
  text already in the agent's own input, not at its prompt); switch to Terminal for those. A link in a reply opens in
  Safari when you tap it. VoiceOver reads whether a tool runs, is done or failed, that long output is shortened, and when
  a message was written.
- **Panes**: each terminal's live screen, with pinch to zoom; it follows the cursor row. Colours and bold, italic,
  underlined or inverse text are shown as on the Mac (with a cmds release after 0.12.0 on the Mac; earlier ones send
  plain text), also in the earlier output above the screen. Swipe down for earlier output
  (up to 500 rows above the screen when you open the pane, 200 over Bluetooth; iOS 18 or later, and cmds 0.3.0 or later
  on the Mac): while you read it the screen stays put, and **Latest** (最新へ) or scrolling back down returns to the
  live screen. With cmds 0.4.0 or later on the Mac the earlier output keeps up, also while you read it: the rows that
  scroll off the screen are added below it and the text you read does not move (the phone keeps up to 2,000 rows,
  10,000 while you read). With 0.3.0 those rows appear only when you return to the live screen. The key bar
  has esc, tab, a ctrl latch, arrows, home/end, ^C, ^D, delete and return. Two input modes: *Direct* sends every
  keystroke at once; *Line* lets you compose a line and send it with return. Long-press Send for **Send without Enter**. Shortcut buttons above the key bar send a canned text and Return: by default 承認, 考慮, 別案, 再確認 (Approved, Consider, Suggest an alternative, Double-check it in English), `claude` and `codex`; long-press one to insert it without Return. In line mode, while you are typing a line, a shortcut is added to that line instead of being sent. Edit, reorder or remove them in ⋯ › **Settings…**. With a hardware keyboard (iPad), tap the screen and keys go
  straight to the pane. The toolbar has **Show Workspace on Mac** and **Focus Pane on Mac**.
- **Text size**: ⋯ › **Settings…** on the workspace list. **Fit to width** (default) sizes the font so the whole
  terminal width fits the screen; **Fixed size** uses a font size you pick (6–24 pt) and wide terminals scroll
  sideways. Pinch zooms from there, double-tap resets. **Remember pinch zoom per pane** keeps each pane's zoom
  (pane ids are reassigned when cmds restarts on the Mac). This only changes the phone's view, never the terminal
  size on the Mac.
- **Preview panes**: images (with zoom) and PDFs are fetched from the Mac (up to 10 MB); Markdown and diffs are
  rendered like on the Mac (links open in Safari), other text files are shown as text (the first 256 KB); other files
  show their name and **Open on Mac**.
- **Browser panes**: the pane's page in a web view, with Reload and **Open in Safari**. The phone loads the page
  itself (its own network, cookies and sign-ins, not the Mac's). A sign-in made on the phone stays while the app
  runs, also when you switch panes or workspaces, and ends when the app is closed; Reload reloads the page shown
  (not the Mac's address), and links that open a new window open in the same view. Pages the Mac serves itself (`localhost`, files)
  are shown as a picture the Mac takes instead (with a cmds release after 0.32.0 on the Mac; older ones say the page is
  the Mac's only): **As on Mac** (the pane as it is; a responsive pane's frames side by side), or **iPhone**, **iPad**
  and **Desktop**, for which the Mac loads the page again off screen at that size, so you can check a dev server's
  layouts from the phone. Pinch to zoom; the arrow takes a new picture. The Mac's pane does not change.
- **Files panes**: with a cmds release after 0.14.0 on the Mac, the folder's contents with icons, sizes and dates. Tap
  a folder to go into it (on the phone only; the Mac pane stays where it is), **Back** to return, pull to refresh, and
  tap an image, PDF or text file to open it. Read only; see [Files](files.md#iphone-and-ipad). Older Macs show
  the folder's path.
- **Schedules**: ⋯ › **Schedules** on the workspace list (with a cmds release after 0.13.0 on the Mac; the item is not
  there for older ones) lists the Mac's [schedules](schedules.md), read only: each one's trigger, what it does (no
  prompts, commands or folders are sent to the phone), its next run, the run in progress or the last result with its
  reason (succeeded, failed, skipped, missed), and below them the recent runs. Times are shown in the phone's time
  zone; a weekly schedule's times of day are the Mac's. With 0.45.0 or later on both, the switch beside each schedule
  turns it on or off, and swiping it left (or touching and holding it) offers **Run Now** (after a confirmation); the
  Mac does it and says why when it cannot. Schedules are made and changed on the Mac only.
- **Assistant**: with a cmds release after 0.48.0 on a Mac running macOS 26 or later, the waveform button on the
  workspace list asks the Mac's [assistant](assistant.md#from-iphone): type a request or tap the microphone and speak
  (speech is turned into text on the iPhone; only the text goes to the Mac), and the answer is shown and, when you
  spoke, read aloud on the phone. Something it would do (sending text to a pane, starting a session) comes back as a
  card with exactly what it would type and where: tap the button to confirm (also for what needs a click on the
  Mac, such as `rm` or `git push`; the card says why to check it) or **Cancel**; it can be answered on the Mac too.
  When you spoke the request, the card is read out and the phone listens a few seconds for "yes" / 「はい」 or "no" /
  「いいえ」 (with a release after 0.49.0 on both); a card that needs a click on the Mac is only confirmed by a tap
  ("no" still cancels it). The assistant must be on on the Mac; Settings › Assistant › **Allow requests from
  iPhone** turns this off.
- **Siri and Shortcuts** (#243, companion 0.52.0 or later): say "Ask cmds" / 「cmdsに頼む」 (Siri asks what to ask)
  or "cmds status" / 「cmdsの状況」, or use the **Ask the Mac's Assistant** and **Agent Status on the Mac** actions in
  Shortcuts. The companion opens and sends the request to the Mac's assistant as soon as it is connected, as if you
  had said it in the app: the answer is read out, and anything it would do still waits for you on its card, which a
  request from Siri or Shortcuts confirms only by a tap (the phone does not listen for "yes": an automation may run
  it with nobody there). The phone has no answer of its own, so the app has to open (after unlocking). A request
  the Mac does not get within 90 seconds, or whose assistant screen is closed first, is dropped, never sent later.
- **Sign-ins**: with a cmds release after 0.49.0 on the Mac, ⋯ › **Sign-ins** on the workspace list shows the
  passwords saved in the Mac's browser panes as sites and user names (search them; swipe one left to remove it from
  the Mac's Keychain, after a confirmation), the [login profiles](workspaces-and-panes.md#login-profiles) with the panes using them,
  and the profile each workspace's new browser panes open in, which you can change here; the person button makes a new
  profile. Passwords themselves never reach the phone: show, copy, add, edit, import and export them on the Mac in
  Settings › Browser › Saved Passwords…; rename or remove profiles and their website data in Login Profiles….
- **Notifications**: every pane notification on the Mac (agent waiting, finished, OSC 9/777, bell, `cmds notify`) is
  posted on the phone while the app is connected, except for the pane you have open on the phone. With ⋯ ›
  Settings › **Read alerts aloud** on, an alert that comes while cmds is open on the phone is also read out (not in
  the background; the silent switch mutes it).
- **Try with demo data** on the connect screen runs the app without a Mac.

## How it connects

The phone tries the paths below and keeps the first one whose TLS handshake matches the pinned identity. The status
badge shows which one is in use.

### Local network

Wi‑Fi or Ethernet: the phone finds the Mac by Bonjour (`_cmds._tcp`), or uses the address you entered. Both sides
allow Apple's peer-to-peer Wi‑Fi (AWDL), so a Mac and phone with Wi‑Fi on can also connect when they are not on the
same access point. iOS asks once for **Local Network** access.

### Bluetooth

When the Mac cannot be reached over IP (for example Wi‑Fi is off) the phone also tries Bluetooth LE: after 3 s
without a network connection, as soon as the network attempt fails, or at once when the phone has no Wi‑Fi.
On the Mac, **cmds › Allow Bluetooth Sync** must be on (the default) and cmds must be allowed to use Bluetooth; the
phone asks for Bluetooth access the first time. There is no Bluetooth pairing prompt: the same pinned TLS session runs
over the Bluetooth link. Screens update up to 4 times a second, and only while the app is in the foreground.

### Remote access via SSH (away from home)

Away from your network, the phone can reach the Mac through an SSH server you already use (the *relay host*). The
Mac keeps an `ssh -R` forward to the relay; the phone logs in to the relay with its own key and connects to that
forward. The relay only passes encrypted bytes. Pair on the local network first: pairing codes are refused over SSH.

1. **Mac**: **cmds › Remote Access via SSH…** → turn on **Allow remote access via SSH**, enter the relay host (a `Host`
   alias from `~/.ssh/config` or `user@host`) and a relay port (1024–65535, default 47824), **Apply**. The Mac's
   `ssh` uses your keys and `known_hosts` and never prompts, so connect to the relay once in a terminal first.
2. **Phone**: ⋯ › **Remote Access via SSH…** for that Mac → turn on **Use Remote Access**, enter the relay host, SSH
   port, user and the same relay port.
3. Copy the line shown under **This Device's Key** into `~/.ssh/authorized_keys` of that user on the relay (replace an
   older cmds line for this phone: one line lists the relay ports of all your Macs). It only allows forwarding to
   those ports (no shell); the private key never leaves the phone.
4. **Check Connection**, compare the relay's host key fingerprint with
   `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the relay, and tap **It Matches — Trust This Host**.

The phone then also tries SSH when the other paths have not connected after 6 s or have all failed (at once when it
has no Wi‑Fi). The relay needs
OpenSSH with TCP forwarding allowed: [relay host requirements](../internals/sync-protocol.md#remote-access-via-ssh).

## Troubleshooting

| Symptom | What to check |
|---|---|
| "Connecting…" forever, or "The Mac did not answer" | The Mac's firewall (System Settings › Network › Firewall) must allow incoming connections for cmds. macOS asks once per app signature: a rebuilt app signed differently (or moved) may be blocked again until you allow it. Also check that cmds runs and **Enable iOS Sync** is on. |
| The Mac does not appear under "On this network" | On the phone: Settings › Privacy & Security › Local Network › cmds. Bonjour does not cross routers or guest-network isolation; enter the address under **Manual** instead. |
| Works at home but not with a VPN on | A VPN that routes all traffic (on the phone or the Mac) can hide the local network. Allow local network access in the VPN app or turn it off for pairing; Bluetooth and remote access via SSH still work. |
| "This Mac's identity changed — re-pair" | The Mac's sync identity was reset (or something else answered at its address). The phone never connects to a different identity; scan the new QR code. |
| A paired Mac asks to pair again | Up to companion 0.15.0 the phone knew a Mac by its network name or address, so a Mac whose name changed (macOS adds " (2)" after a name conflict, e.g. around an update) or that was paired by address looked new, and pairing again lost its remote access settings. From 0.16.0 the phone recognises the Mac by its identity and keeps the pairing and remote access. If the Mac says the device was removed (**Revoke…**, **Reset Sync Identity…**), pairing again is needed. |
| Pairing code rejected | The pairing window must be open; the code changes every 10 minutes and after use. 5 wrong tries from one address within a minute lock it out for 5 minutes (20 failures in total within a minute pause
pairing for everyone for 1 minute). |
| No Bluetooth fallback | **Allow Bluetooth Sync** on the Mac; Bluetooth permission for cmds on both devices (Mac: System Settings › Privacy & Security › Bluetooth). `cmds sync` shows `authorization` and `advertising`. |
| Remote access fails | `cmds sync` (line `ssh relay`) and the status in **cmds › Remote Access via SSH…** show the Mac's side; **Check Connection** on the phone shows whether the relay login and the Mac's forward work. |

`cmds sync` prints the Mac's view: listener, Bonjour, Bluetooth, SSH relay and every connected phone with its path.
Deeper diagnostics: [internals/testing.md](../internals/testing.md#testing-sync-on-a-device).
