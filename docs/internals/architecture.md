# Architecture

> How the code is organised: targets, packages, the main concepts and how the pieces fit together. For an overview start with
> the [basic design](../design/basic-design.html) and the [detailed design](../design/detailed-design.html); this page has the details.

cmds is a native macOS terminal workspace for coding agents. Swift + AppKit, terminal rendering via libghostty
(GhosttyKit.xcframework built from `vendor/ghostty`), an iOS/iPadOS companion in SwiftUI. GPL-3.0.

## Repository layout

| Path | Contents |
|---|---|
| `Packages/CmdsCore` | SwiftPM package shared by the macOS app, the CLI and iOS: RPC wire types, snapshot models, sync protocol, the split tree and its pane frames (`SplitTree`, `SplitLayout`), agent usage parsing, preview renderers, keep-awake logic, workspace export bundles. Also the `cmds` CLI executable (`Sources/cmds-cli`) and the unit tests (`CmdsCoreTests`, `CmdsCLITests`, `CmdsPasteboardTests`, `CmdsAppKitTests`). |
| `Packages/CmdsCore/Sources/CmdsPasteboard` | What a pasteboard offers, by its types only, for Paste in the menus. Apart from CmdsCore because it needs AppKit: only the Mac app links it, not the CLI. |
| `Packages/CmdsCore/Sources/CmdsAppKit` | Rules about views that a test can check in a window that is never shown: `EditedField`, the field that is typed in while the layout is built again. Apart from CmdsCore for the same reason. |
| `Packages/CmdsSSH` | SSH client for the companion's remote access (swift-nio-ssh); only the iOS app links it, so the Mac app and CLI do not pull in SwiftNIO. `Scripts/test-relay-sshd.sh` runs a throwaway sshd for its tests. |
| `App/Sources/App` | App delegate, main window, language menu (`AppLanguage`), keep-awake (`KeepAwake.swift`), settings (`AppSettings`: UserDefaults, own suite for isolated instances; `SettingsWindowController`; the terminal font is a Ghostty config override loaded from a temporary file and pushed with `ghostty_app_update_config`), localized texts for core errors. |
| `App/Sources/Terminal` | `TerminalSurface.swift` (contract) + `Ghostty/` (libghostty implementation, plus a standalone debug harness). |
| `App/Sources/Workspace` | Workspace/pane model (the split tree itself is `CmdsCore/SplitTree.swift`), `AppController` (single source of truth, main actor), session store, export/import, SSH sessions, metadata/CPU sampling, Codex session watcher. |
| `App/Sources/Sidebar` | Vertical tabs: title, git branch, cwd, listening ports, coding agent (model, context, cost, 5-hour limit), CPU/memory, latest notification text, attention dot. Footer: account limits per agent (Claude, Codex) and Mac-wide CPU and memory meters. Compact rail variant. |
| `App/Sources/Mail` | The mail pane (#1442): `MailPane`, its state in `MailModel`, the accounts in `MailAccountStore`. Protocols and mails are in `CmdsCore/Mail`, see [Mail](#mail). |
| `App/Sources/Panes` | Split container views, pane container with notification ring, SSH connect sheet and overlay, agent resume banner. |
| `App/Sources/Browser` | WKWebView browser pane. |
| `App/Sources/Preview` | File preview pane (`PreviewPane`: header, Quick Look / image view / rendered HTML, file watcher). Renderers in `CmdsCore/Preview` (`MarkdownHTML`, `DiffHTML`, `PreviewHTML`). |
| `App/Sources/Files` | Files pane (`FilesPane`: bar, list, footer; `+Table` cells, sorting, rename, drag and drop; `+Actions` commands, copy/move, conflicts; `+Remote` folders on SSH hosts; `+Tree` and `FolderTreePanel` the folder tree; `GitStatusReader`), `RemoteConnections` (one SFTP connection per host), `TransferCenter` (the transfer queue, `transfer.*`) and the Transfers window. Logic in `CmdsCore/Files` (`FileSorting`, `FolderTree`, `FileNames`, `FileSelection`, `ShellQuoting`, `GitStatus`, `FileOperation`, `CommandOutput` for running git; `FileLocation`, `SFTPPacket`/`SFTPClient`, `SSHFileConnection`, `FileTree`, `RemoteTrash`, `TransferJob`/`TransferQueue`; [files-sftp.md](files-sftp.md)). |
| `App/Sources/Schedule` | Schedules: `ScheduleRunner` (owned by `AppController`; files, timers, runs, the 1-minute notice), the Schedules window and editor sheet, `ScheduleAPI` (`schedule.*`), pane tags, the limit banner's Continue at, UI text. Rules in `CmdsCore` (`Schedule`, `ScheduleStore`, `ScheduleCalendar`, `ScheduleRunTiming`, `ScheduleTarget`). |
| `Widget/Sources` | The cmds widget (#96, WidgetKit extension `CmdsWidget`, embedded at `cmds.app/Contents/PlugIns/CmdsWidget.appex`). It reads `widget.json` (CmdsCore `WidgetSnapshot`), which `WidgetPublisher` in the app writes to the support folder; the extension is sandboxed with a read-only exception for that one file (`Widget/CmdsWidget.entitlements`, resolved from the real home, not the sandbox container). The menu bar item and the widget share `AgentOverview`. Clicks open `cmds://workspace/<id>`. |
| `App/Sources/Assistant` | The voice assistant (#243, macOS 26+): `AssistantController` (ties it together), `AssistantListener` (microphone → SpeechAnalyzer), `AssistantMicrophone` (its audio engine, on a queue of its own), `AssistantVoice` (AVSpeechSynthesizer), `AssistantBrain` (Foundation Models, `claude -p`; the process: `AssistantClaudeProcess`), `AssistantTuning` (timings and caps), `AssistantHUD` / `AssistantOrbView` (the panel), `AssistantIdleOrb` (the orb while waiting), `AssistantHotkeys` (Carbon hot keys), Settings › Assistant, `debug.assistant`. Rules in `CmdsCore/Assistant`. |
| `App/Sources/Shortcuts` | Main menu + key equivalents (`MainMenu`), menu actions (`CommandRouter`). |
| `App/Sources/API` | Unix-socket JSON-lines server dispatching to `AppController`; the bundled CLI and its installer. |
| `App/Sources/Sync` | Companion server (Bonjour `_cmds._tcp`, WebSocket over TLS, keychain sync identity, pairing window, Bluetooth L2CAP relay, remote access via SSH) for the iOS app. |
| `App/Sources/Dashboard` | The Dashboard window (agents, timeline, chat with a local model) and the Agent Turns window. |
| `App/Sources/Devices` | iOS Simulator and Android Emulator panes, API and energy saver ([devices.md](devices.md)). |
| `App/Sources/Team`, `App/Sources/Stall`, `App/Sources/Power` | Team orders, the notice about stalled agents, the notice to agents about the battery. |
| `App/Sources/Video` | The preview pane's video editor ([guide](../guide/video.md)). |
| `App/Resources`, `iOS/Resources` | Asset catalogs (app icons) and String Catalogs (`Localizable.xcstrings`, `InfoPlist.xcstrings`). |
| `Shared/Sources` | Localized UI text for CmdsCore values, compiled into both apps. |
| `iOS/Sources` | SwiftUI iOS/iPadOS companion (`Connection/` transports and client, `Views/`, `Support/`). |
| `iOS/UITests` | `CmdsDeviceDriver` UI test target: `DeviceDriverTests` (scripted driver) and `TerminalScreenTests`. |
| `integrations/claude` | Skill for Claude Code and Codex working inside cmds. |
| `design/icon` | App icon artwork and the scripts that generate every icon size ([README](../../design/icon/README.md)). |
| `scripts` | `build-ghostty.sh` (GhosttyKit with cmds' libghostty patches), `l10n-sync.sh` (String Catalog sync), `check-links.py` (Markdown link check). |
| `vendor/ghostty` | Ghostty source (submodule, pinned upstream revision). `vendor/GhosttyKit.xcframework` is a symlink/copy of `vendor/ghostty/macos/GhosttyKit.xcframework` (ignored); build steps in the [README](../../README.md#build-from-source). |
| `vendor/ghostty-patches` | cmds' patches on libghostty (exact screen points above the viewport, `ghostty_surface_scrollbar` with the rows pruned from the scrollback, `ghostty_surface_read_text_vt`, and
`ghostty_surface_prompt_state`: the shell integration's prompt state at the cursor for queued shell commands; the output above a prompt stays when the shell redraws it after a resize, #1480), applied for the build only by `scripts/build-ghostty.sh`. |

The Xcode project is generated from `project.yml` with `xcodegen generate` (do not commit `cmds.xcodeproj`).
Targets: `cmds` (Mac app; scheme `CmdsApp`), `cmds-cli` (the CLI, embedded at `cmds.app/Contents/Resources/bin/cmds`),
`CmdsWidget` (the widget extension, embedded in `cmds`), `CmdsCompanion` (iOS app; scheme `CmdsCompanion`),
`CmdsDeviceDriver` (iOS UI tests; scheme `CmdsDeviceDriver`).

## Key concepts

- **Workspace** = one vertical tab. Holds a split tree of panes. Each workspace has a primary working directory.
- **Pane** = terminal (`TerminalSurface`), browser (`WKWebView`), preview (a local file) or files (a local folder). IDs are short strings (e.g. `p1`, `w1`), stable while the app runs and reassigned on launch.
- **Preview pane** (`PaneKind.preview`, `PaneInfo.file` = absolute path): header (name, folder → Reveal in Finder,
  Open in Default App, Reload/⌘R). Images: `NSImageView`; Markdown (`.md`): `MarkdownHTML` (GitHub-flavoured subset,
  raw HTML escaped, only http(s)/mailto/file/relative links) and unified diffs (`.diff`/`.patch` or `format: diff`):
  `DiffHTML`, both in a WKWebView with JavaScript off, a CSP, light/dark CSS, and local images of the Markdown's folder
  served by a `cmds-preview:` scheme handler (images/media inside that folder only); text without a known type as
  `<pre>`; everything else `QLPreviewView`. Rendered text is capped at 8 MB. A vnode `DispatchSource` reloads on
  writes (coalesced, scroll position kept); on delete/rename (atomic save) it re-attaches to the new file, and while
  the file is missing the pane shows a placeholder and polls once a second. Opened by `pane.open_file`, File › Open in
  Preview… (⇧⌘O) and ⌘-click on a file path in a terminal: libghostty detects links (its default regex covers URLs and
  paths, resolving relative paths against the shell's OSC 7 directory when the file exists) and reports
  `GHOSTTY_ACTION_OPEN_URL` (handled after the call returns: libghostty holds the surface's lock while it reports
  the click, and a new split calls back into the surface); `TerminalSurfaceDelegate.terminalSurface(_:openLink:)` turns an existing local file
  (also `path:line[:col]`) into a preview (reusing the workspace's preview pane, keyboard stays in the terminal);
  URLs, folders and missing files keep the default (open with the default app). In SSH panes a path link only beeps
  (the file is on the server). Session restore keeps preview panes (path, forced format).
- **Browser DevTools** (`Browser/BrowserPane+DevTools.swift`; buffer, parsing and page scripts in
  `CmdsCore/BrowserDevTools.swift`; #167): two user scripts per pane at document start, main frame only. The console
  hook must run in the page world (only there are the page's `console` functions); it wraps `console.*`, listens for
  `error` and `unhandledrejection`, and hands each record over as a `CustomEvent` with a JSON string detail on
  `document`, named `cmds-console-<uuid>` per web view and dispatched with references taken before any page script
  runs. The listener in the `.defaultClient` world batches them (100 ms, at most 200 a second) to the `cmdsConsole`
  handler, which exists only in that world, into a `ConsoleBuffer` (1000 entries). Tree, click, fill and wait_for are
  `callAsyncJavaScript` bodies in `.defaultClient`; refs live in that world's `window.__cmdsRefs` (`WeakRef`s), so
  the page never sees them and the DOM is not changed. User scripts and `callAsyncJavaScript` are compiled by WebKit,
  so a page's CSP does not apply (as for `browser.eval`'s fallback, #88). The responsive view no longer removes all
  user scripts on close (that would drop the console capture); its scroll script stays and posts nothing without its
  handler. `isInspectable` follows Settings (`BrowserInspectable`).
- **Page script deadlines** (#338; `WKWebView.callScript` in `Browser/BrowserPane.swift`, timeout and English error
  text in `CmdsCore/BrowserEval.swift`): every page script the API runs has a deadline and uses the completion form
  of `callAsyncJavaScript`, so a page that never answers keeps neither the reply nor the web view. `browser.eval`
  (default 30 s) and tree / click / fill (30 s) then try a trivial script for 2 s; no answer means the page's main
  thread is stuck, so `replaceStuckWebView` gives the pane a new web view (same content controller, data store,
  emulation and responsive view) and loads the URL again. Freeing the old web view does not end its WebContent
  process (it never handles the close and spins until quit), so its pid from `_webProcessIdentifier` (WebKit SPI;
  skipped when missing) is killed after checking the process name. `wait_for` asks in 1 s rounds with their own
  deadline, so a round lost with its document (navigation) is replaced by one on the new page. Closed panes are
  freed: the owner's callbacks capture the view `unowned`, and `tearDown` drops the script message handlers.
- **Responsive view** (`Browser/ResponsiveView.swift`, `BrowserPane+Responsive.swift`; settings, requests and scroll
  math in `CmdsCore/BrowserResponsive.swift`; #170): still a `browser` pane (no new `PaneKind`, no sync protocol
  change: the iPhone shows the first frame's URL). The pane's own `WKWebView` becomes the first frame; the others are
  web views sharing its website data store, each its own WebContent process, removed in `close()` (view off, pane
  closed). All frames are laid out at their device size in one `ViewportHostView` scaled by a common factor (labels
  above, unscaled). Navigation: a frame's URL change (KVO, so link clicks, form posts, history and `pushState` alike)
  is loaded in the others unless that frame is still loading, or settling for a second after, a URL the view gave it
  (keeps per-UA redirects from bouncing). A page that redirects later than that would still send the frames back and
  forth: `FrameBounce` counts the turns between frames and ends them until a person acts in the pane or it opens a page.
  A frame whose web process ends is reloaded within the limits of `CrashReloads`, then its label says so (both:
  [Loops](#loops-repeats-and-limits)). Scrolling: `ResponsiveScroll.frameScript` in the `.defaultClient` world
  posts the scroll fraction of the scrollable height to the `cmdsResponsiveScroll` handler (a timer, not
  `requestAnimationFrame`, which WebKit pauses in covered windows); the others scroll to the same fraction via
  `__cmdsScrollTo`, whose own scroll event is ignored for 150 ms. A `FileWatcher` reloads every frame when a
  `file://` page changes. Saved as `browser.responsive` in session.json and `responsive` in bundles (optional keys).
- **Reload on file changes** (`Browser/BrowserPane+Watch.swift`; settings, ignore rules, local-page test, request and
  debounce in `CmdsCore/BrowserWatch.swift`; [guide](../guide/workspaces-and-panes.md#reload-on-file-changes), #252):
  a `DirectoryWatcher` is an FSEvents stream on the folder (file-level events, 0.1 s latency, main queue), not the
  vnode `FileWatcher` of preview panes (one file only). It runs only while the `BrowserPane` is in a window
  (`viewDidMoveToWindow`: a hidden workspace's panes have none) and its page passes `BrowserWatch.reloads` (re-checked
  on every URL change); when it stops because the pane left the window it keeps `FSEventsGetCurrentEventId()`, and the
  next stream starts `since` that id, so what changed meanwhile is replayed (one reload); stopping for a page that does
  not reload keeps nothing. `ReloadGuard` ends a reload that sets itself off
  (a server that writes a log or a database into the folder with each request), see
  [Loops](#loops-repeats-and-limits). While held, the toolbar button and `browser.watch` say so (`held`), and the page
  reloads once more when 10 s passed without a change, so the end of a long build is shown.
  Paths are filtered by `BrowserWatch.isIgnored` (the `file://` page's own folder
  is exempt from the folder rules) and a `WatchDebounce` (0.3 s trailing, 2 s ceiling) schedules `reload()` (all
  frames in the responsive view). Not saved in session.json or bundles; no sync protocol change.
- **Loads during an agent's sign-in** (`CmdsCore/SignInGuard.swift`): from the moment `agentSignIn` fills the form until it ends,
  `BrowserPageDelegate` asks the guard about every load of the pane, its frames and its popups. It ends soon after the page has moved on, else
  after about 3 to 10 s (`clearPassword`); 60 s is only the most it can ever last. The rules are pure and
  tested alone and in WebKit (`SignInGuardWebTests`: redirects, SAML, frames, popups). The guard's
  reasons are fixed texts: no address and no password in errors or logs. `BrowserPane.currentURL` and the console and request
  records leave out what the guard hides, and an address the page changed by itself is looked at once more before the guard goes.
- **Sign-ins kept over a restart** (#1314; `Browser/SessionCookies.swift`, rules and file format in
  `CmdsCore/SessionCookieCopy.swift`, file and key in `SessionCookieVault.swift`): WebKit forgets cookies without a date when the process ends. `applicationShouldTerminate`
  copies the undated ones of all stores (without `Secure` too, and a site's all or none: half a sign-in is worse than none, #1338), when Sparkle installs at this quit or the person chose every quit, into
  `session-cookies/copy` (AES-GCM; 0600 in a 0700 folder; no backup). Its key, made for each copy, is in the Keychain. At launch
  file and key are deleted **before** a cookie is put back, so a copy works once; age, build and choice are checked by the pure
  type. Until then no page loads: the browser's sources use `PaneWebView`, which holds its first load (`repeats_check.py`
  refuses a plain `WKWebView` there). Launch and a usual quit each wait 3 s at most, a quit that installs an update 20 s, 8 s at a logout or shutdown (#1392), where a second copy after the dialog adds as much again and 1 s, up to 30 s only while it is being written (#1463); every failure means "sign in again", never an old
  sign-in. The choice is in the Keychain, not in the settings file, so that no command, socket method or MCP tool sets it.
  Another program of the user can delete it or write over it; cmds cannot read it then, and with the marker `chosen` beside
  the copy a missing choice counts as none: nothing is kept until the person chooses again. An
  item another program made can be written but neither read nor deleted by cmds, so a new choice is read back before it counts. The file is deleted before the
  Keychain is asked anything. `lock` lets only one cmds use the folder. When the protection of one cookie (`HttpOnly`, `Secure`,
  SameSite, domain, partition) would not come back the same, its whole site is left out. A site is the registered name
  (`SessionCookieCopy.Site`); an ending the short list lacks makes the group larger, not smaller. All cookies are put back
  in one go, so the time limit cannot fall between them, also when the launch keeps the main thread longer than the limit. While cmds waits
  at a quit, a page with a script at work, one that is open or else an empty one, keeps WebKit's network process from the lowest priority, at which its answer
  took up to a minute on a busy Mac (#1392). The empty page's configuration comes from the first pane's page: a new one can hold the main thread for long, and no
  time limit ends that. A test's instance writes the steps with their times to `session-cookie-steps.txt` in its support folder (`SessionCookieSteps`). The log has only how many sites were put back or left out.
  AppKit waits for the answer to a quit in a run loop of its own. So nothing on that way uses the main queue or a main-actor
  task: `app.quit` asks from the run loop, the limit is a `Timer`, and the vault's end comes back through the run loop.
  The dialog that restores lid-close sleep waits for the person, so a quit shows it before the copy is made (#1463): pages go on meanwhile, and a cookie
  that a site renews then is copied too, also one that goes out as the dialog closes (1 s of pause, `SessionCookieCopy.pauseAfterDialog`). A
  second ⌘Q or `cmds quit` is ignored while the copy is made (`CmdsApplication.terminate`): AppKit would end cmds at once, without it. A quit by Apple event
  (the Dock, a logout) asks the delegate first and calls `terminate` only after the answer, so the flag is down again by then. Who forces cmds to quit at that dialog loses the copy and the record of the turns still open. Without a copy the dialog stays the
  last step. At a logout or shutdown it comes after the copy, when all else is saved, and the copy is made once more when it has closed (`copyAgainAfterDialog`, in
  `applicationWillTerminate`): if WebKit does not answer then, or cmds is forced to quit at the dialog, the first copy is still there. So it is
  when the second has no cookies or cannot be written: that one goes to `copy.new` with a key of its own, and is renamed over `copy` once it is complete. The run loop there runs in the mode of modal
  panels, in which no waiting question opens; a quit by Apple event is answered at once, and its `terminate` ignored. Each copy has a number (`SessionCookieRounds`): a limit or an answer of the first does nothing to the second.
  Isolated instances and Debug builds carry nothing over; `CMDS_TEST_SESSION_COOKIES=afterUpdates|always|never` turns it on in an
  isolated one, for its login profiles only, never for the shared data.
- **Signed out here, signed in there** (#1314; `Browser/BrowserPane+SharedSignIn.swift`): for the sites of `SharedSignIn.sites`
  the person's notice names the other profile; `warning` for agents never does, or a page's text could steer an agent into another
  account. Only stores already open are asked.
- **Temporary browser data** (#1331): a profile name `temporary:` and 8 hex digits stands for a non-persistent
  `WKWebsiteDataStore`. `BrowserProfiles` keeps only a weak reference; the web views own it, so it goes with the last one.
  It is never in the catalog, the session cookies kept over a restart or the "signed in elsewhere" notice. The name is
  saved with the session; an app older than this feature would restore it as an ordinary, listed profile.
- **Browser screenshots** (`Browser/BrowserPane+Snapshot.swift`, params and answer in `CmdsCore/BrowserSnapshot.swift`;
  #169): the visible page is `takeSnapshot`. `takeSnapshot` paints only what is on screen (a rect below the fold comes
  out blank), so a full page or an element is WebKit's PDF of the view (`pdf(configuration:)`; no rect = the whole
  document, a rect is in document coordinates whatever the scroll position) drawn into an sRGB bitmap on white. Page
  metrics (viewport, scroll, document height, the element's rect) are read in the `.defaultClient` world. Other
  sizes: a `CaptureWebView` (a `WKWebView` sharing the pane's configuration, so its website data, in a
  `RenderOnlyWindow` outside the screen) loads the pane's URL, waits for `didFinish` (30 s limit) and 600 ms, is
  captured the same way and closed; one at a time, at most 4. Unknown params are refused, and the answer's `images`
  tells clients the app knows the new params (an older app ignores them and returns only `png_base64`).
- **Claude harness** (`CmdsCore/ClaudeHarness.swift`, `cmds-cli/HarnessCommands.swift`; Window › Claude Harness runs
  the CLI in a split): scans `~/.claude/projects/*/*.jsonl` (first 20 MB of each) and `memory/`, builds digests of the
  user's prompts with `redact`, runs `claude -p` with `--tools ""` and the assistant's isolation arguments, writes to
  `<support>/Harness`, and replaces files only after a confirmation with `applyFile` (backup, atomic write).
- **Chrome bookmarks** (`Browser/ChromeBookmarksBar.swift`, parsing and profiles in `CmdsCore/ChromeBookmarks.swift`):
  `ChromeBookmarkStore` reads `<Chrome>/<profile>/AccountBookmarks` (account storage of signed-in profiles in newer
  Chrome) and `Bookmarks` off the main actor when cmds becomes active or settings change, only when a file or its date
  changed, merges them (account first) and posts `didChange`; each browser pane's `ChromeBookmarksBarView`
  rebuilds its buttons (at most 60; the rest in the » menu), deferred while the pane is off screen. macOS's
  protection of other apps' data makes the files look missing while listing Chrome's folder fails with EPERM: that
  is reported as `noAccess` (Settings offers Full Disk Access). `CMDS_CHROME_FOLDER` replaces Chrome's folder for
  tests.
- **Browser pop-ups, dialogs and downloads** (`Browser/BrowserPageDelegate.swift`, `BrowserPopupWindow.swift`,
  `BrowserDownloads.swift`; decisions, sizes and names in `CmdsCore/BrowserWindows.swift`;
  [guide](../guide/workspaces-and-panes.md#pop-ups-dialogs-and-downloads), #235): one `BrowserPageDelegate` per pane
  is the UI and navigation delegate of the pane's web view, the responsive view's other frames and the pane's
  pop-ups. `createWebViewWith` (`BrowserNewWindow.decide`): a link activation without window features to a web page
  opens a new tab of the pane, or with Settings › Browser › Open new pages in tabs off a browser split beside it
  (`AppController.openBrowser`, focused only when the pane is the focused one; `_blank` links have no opener in WebKit
  anyway), else the same pane; anything else (`window.open`, with or without
  features, forms) is a `BrowserPopupWindow` whose `WKWebView` is made from the configuration WebKit passes (so
  `window.opener` / `postMessage` work; it shares the pane's content controller, so the console hook runs there too),
  sized by `BrowserPopupSize`, centred over the opener's window, `.fullScreenAuxiliary`, ⌘W handled by the window
  (the menu's Close Pane has an explicit target). Pop-ups from a web view that is not in a visible window (hidden
  workspace, `RenderOnlyWindow` during a snapshot) are refused. Alert / confirm / prompt and the open panel are sheets
  on the asking web view's window, titled with the frame's origin (`BrowserDialogOrigin`); without a visible window, or
  for a responsive frame that is loading a URL another frame navigated to (`ResponsiveView.isFollowing`), they get the
  no-UI answers (OK, false, nil). Every pending completion handler is answered in `tearDown()` (WebKit raises for
  dropped ones) before the pop-ups close. Downloads: `shouldPerformDownload`, a response WebKit cannot show or a
  `Content-Disposition: attachment` become `WKDownload`s owned by `BrowserDownloads.shared` (they outlive the pane),
  saved to ~/Downloads under `BrowserDownloadName.unique` (`name 2.ext`); WebKit sets `com.apple.quarantine`. The
  notice is a `BrowserNoticeView` (also the passkey notice, #336) at the bottom of the pane (the container's top banner would cover the
  address bar). The snapshot `CaptureWebView` has no UI delegate: no windows, dialogs answered by WebKit, downloads
  fail the capture.
- **Browser pane device sizes** (`Browser/BrowserPane+Device.swift`, presets and settings in
  `CmdsCore/BrowserDevice.swift`; [guide](../guide/workspaces-and-panes.md#device-sizes-and-color-scheme), #168): the
  `WKWebView` sits in a `ViewportHostView` below the toolbar. Filling the pane, it takes the host's bounds and the page
  zoom. With a device size it gets exactly that size in points and page zoom 1, and the host's bounds are scaled
  (`setBoundsSize`) so it fits the pane: the page's CSS viewport is the device's and `devicePixelRatio` stays the
  Mac's. (Fitting with page zoom instead was tried: WebKit then rounds the layout width, 1918 for 1920, and scales
  `devicePixelRatio`.) `prefers-color-scheme` follows the web view's `appearance` (aqua / darkAqua; the system choice
  is `NSApp.effectiveAppearance`, as the main window has its own setting, `WindowAppearance`); the user agent is `customUserAgent`, and a
  change reloads the page. WKWebView has no public setting for reduced motion, the pixel ratio, touch or
  `<meta viewport>`. The breakpoint indicator runs `Breakpoints.pageScript` in the `.defaultClient` content world
  (the page cannot see it) after loads, resizes and changes, and `Breakpoints.thresholds` turns the media queries of
  readable style sheets into width thresholds. `DevicePreset` (ids, CSS sizes, user agents, `responsiveSet`) is meant
  for the screenshot (#169) and responsive-view (#170) work too. Settings are `BrowserEmulation`, saved in
  session.json (`browser.emulation`) and export bundles (`emulation`), both optional keys. The iPhone is not told
  (no sync protocol change): it keeps loading the pane's URL at its own size.
- **Find in Project** (#1368): `CmdsCore/Files/ProjectSearch.swift` reads the names of a repository's files once for each opening of the
  panel (`git ls-files`), keeps by bytes those that have the letters, and only the likeliest 1,000 go through `FuzzyMatch`; lines come from
  `git grep`, read up to 2 MB; a file whose long lines fill that is listed, and the search goes on without it. Settings in a folder's `.git`
  start no program (`core.fsmonitor`, a partial clone's fetch) and do not move the search to a folder without a repository (`core.worktree`).
  `Shortcuts/ProjectFinder.swift` runs both off the main thread; the next text stops git. The panel is `CommandPalette`'s: Return before the
  results of the text are there waits for them.
- **Run Check** (#1369): `CmdsCore/CheckRun.swift` has the rules and the states, `Workspace/AppController+Check.swift` the pane, the editor and the
  result. The command is typed by the pane queue (`PaneQueue`, source `check-command`, 20 s at most), so an agent, a half-typed line or a
  running program holds it. It is saved in session.json (`checkCommand`, `checkPaneTag`), is not in export bundles, and has no API method
  but the Debug build's `debug.check`: `CheckRunTests.testOnlyTheAppSetsTheCommand` fails when another file uses it.
- **Browser address input, load failures and find** (#338): `CmdsCore/BrowserAddress.swift` turns address-bar text
  into a URL (`BrowserAddress.url(fromUserInput:)`: file paths, kept schemes, http for local hosts, https for names
  with a plausible top-level domain, else a search; nil = an RPC error) and gives the English reasons of
  `browser.get_url`'s `error` (`BrowserLoadError`). `Browser/BrowserPane+LoadErrors.swift`: `BrowserPageDelegate`'s
  navigation-failure, crash (`webViewWebContentProcessDidTerminate`) and auth-challenge callbacks put a
  `BrowserLoadFailureView` over the viewport and keep `BrowserLoadFailure` (its URL is `currentURL` until another
  page starts loading). After a crash the page is loaded once more, not twice within 60 s nor more than 3 times in a row (`CrashReloads`, one record per
  web view: the pane's, the other frames of a responsive view, pop-ups); server-trust challenges get WebKit's default handling unless the host:port is in
  `BrowserPageDelegate.trustedHosts` (Continue Anyway, memory only); Basic / Digest challenges get a sign-in sheet
  (`URLCredential` `.forSession`). `Browser/PageFind.swift`: ⌘F reuses `TerminalFindBar` (no regex toggle)
  over the page and `WKWebView.find(_:configuration:)`, in preview panes too (#1367); `browser.find` is the same search without the bar.
- **Files pane** (`PaneKind.files`, `PaneInfo.workingDirectory` = the folder; [guide](../guide/files.md)): the
  folder is read on a background queue (`FileEntry` per item, sorted by `FileSorting`) and watched with the same
  vnode `FileWatcher` as preview panes (re-listed at most every 0.5 s). Git states come from
  `git --no-optional-locks status --porcelain=v1 -z -- .` (only below a `.git`, 4 s limit, parsed by `GitStatus`).
  Copies and moves are a `FileOperation` on its own thread: `copyfile(3)` recursive with a progress callback that
  also cancels (the partial item is removed), renames within a volume, copy + Trash across volumes; a taken name
  asks the main thread (semaphore) for skip / replace (Trash) / keep both (`FileNames.keepBoth`). Nothing is ever
  deleted for good. "The other pane" is the workspace's other files pane focused most recently (`Pane.focusedAt`).
  Opening one file (Return, double-click, the tree) shows it in the workspace's preview pane like Space
  (`openFileFromTerminal`); `FileOpening` keeps disk images, installers, archives, apps and links for their default app,
  as do several files and ⌥.
  Follow Terminal follows the workspace's local terminal pane focused most recently (`followedTerminal`), on its
  OSC 7 changes and when it takes focus. Session restore keeps the folder, hidden files and Follow Terminal.
  A files pane with a `host` lists a folder on an SSH host over SFTP through the user's `ssh`; copies and moves that
  touch a host go through the transfer queue ([files-sftp.md](files-sftp.md)). Restored remote panes wait for
  Connect; the workspace's location never follows a files pane.
  **Folder tree** (#484; `Files/FolderTreePanel.swift` the view, `Files/FilesPane+Tree.swift` the wiring, rules in
  `CmdsCore/Files/FolderTree.swift`): an `NSOutlineView` (source list) left of the list, with a draggable
  `FolderTreeDivider`; hidden, its width constraint is 0. One `Node` object per path, kept in a dictionary while the
  root stays, so rebuilt children reuse them and open folders stay open. A folder's children are read the first time
  the outline asks for them, off the main thread (`FilesPane.read`, or `readRemote` over the pane's SFTP connection;
  nothing while a restored remote pane waits for Connect); the shown folder's node takes the list's own listing
  (`applyRows` → `treeListingChanged`), so the folder watcher updates both. Other open folders are read again on
  ⌘R (`reloadAll`) and after a copy, move or transfer into or out of them (`treeFolderContentsChanged`). Every
  navigation calls `treeFolderChanged`: `FolderTree.root` keeps the root while the folder is inside it, else the
  folder becomes the root; `FolderTree.chain` lists the folders to open (each read first when needed) before the
  folder's row is selected. A row chosen in the tree navigates the list (a file: its folder with it selected, and
  the file stays selected in the tree); rows the tree selects itself do not report back. Drops onto a tree folder use
  the list's drop rules with that folder as the destination. Saved as `tree` (the root) in the session's `files`
  node, only while shown (older versions ignore it). `debug.files` drives it (`tree`, `treeClick`, `treeExpand`,
  `treeCollapse`, `treeDoubleClick`; `treeRows` in the answer).
- **SSH pane** ([ssh.md](ssh.md)): a terminal running the user's `ssh` with the pane's own restricted API socket
  forwarded to the server (`ssh -R`); `PaneInfo.remote` = `{host, connected, branch?}`, `WorkspaceInfo.remoteHost`
  while the focused pane is one (its cwd/branch are then remote). Survives `ssh` exiting (Reconnect overlay).
- **Scrollback export** (`AppController.exportScrollback`, `CommandRouter.exportScrollback`; chunking, path checks and
  the file in `CmdsCore/ScrollbackExport.swift`; [guide](../guide/workspaces-and-panes.md#exporting-the-scrollback),
  #253): `TerminalSurface.screenText(rows, ansi:)` reads screen rows as one non-rectangular selection
  (`ghostty_surface_read_text` / cmds' `ghostty_surface_read_text_vt`; exact screen points reach the whole history
  with the patch), which joins soft-wrapped rows. `ScrollbackExport.Job` reads 2000 rows per step, numbered absolutely
  (screen row + `TerminalScrollbar.pruned`), so rows pruned during the export are counted as `lost` instead of shifting
  the read; a step ends where a two-row probe shows a line ending on a non-blank row (no soft wrap, nothing trimmed at
  the edges), searching up to 200 rows past the chunk. The main actor yields between steps. `PrivateFileWriter` writes
  a temporary `.<name>.cmds-…` file beside the target (`O_EXCL | O_NOFOLLOW`, `fchmod 0600`) and renames it into place
  at the end (`renamex_np(RENAME_EXCL)` without force), so the target never sees a partial or world-readable file and
  a symlink there is replaced, not followed. Not in `RemoteAPIPolicy.allowedMethods`.
- **Tiled view** (`Workspace/AppController+Tiling.swift`, `Panes/TileViews.swift`, grid math in
  `CmdsCore/TileLayout.swift`): `tileMode` (off / all visible sidebar rows / a chosen set) decides which workspaces
  `WorkspaceContentViewController` shows as `WorkspaceTileView`s in a `TileGridView`; the selected workspace is the
  active tile. With "all", only the person's filter text moves the selection on, and the keyboard stays in the filter
  field meanwhile; a selected workspace that lost its row for another reason stays among the tiles
  (`CmdsCore/TileSource.swift`, #1385). Pane containers are re-parented, never recreated;
  `GhosttySurfaceView.viewDidMoveToWindow` re-reads size, scale, occlusion and whether it really is first responder. A
  surface still out of a window at the next
  main-thread turn, and a new one never put in a window, is reported occluded, so libghostty frees its swap chain; on
  becoming visible its `layout()` draws its last cells at once (unless the font, config, scale or appearance changed
  meanwhile; at most 4 surfaces or about 12 ms per turn; none at a load average of 25 or more per core, nor for 60 s after a
  draw of 0.1 s or more: those are empty until libghostty's own frame, `CmdsCore/SyncDrawBudget.swift`, #1155) (#1171). Terminal panes in no window are sized for where they
  will show (`sizeOffscreenPanes`, `CmdsCore/SplitLayout.swift`, #1175): a workspace without a tile gets its
  single-view layout, a tile's background tabs the size of their shown tab; tiled workspaces without a tile on screen
  (one tile zoomed, beyond the grid's limit) are left as they are. Every render asks for a pass; one that finds the same
  `OffscreenInputs` (sizes, trees, zoom, subagent strips, what is on screen) as the last ends there, before any layout
  (#1182). Divider ratios are kept per tiling set and grid
  shape; `session.json` stores `tiling` and `tileLayouts` (optional, by workspace index).
- **Moving panes** (`Workspace/AppController+PaneMove.swift`, tree operations and `pane.move` params in
  `CmdsCore/SplitTree.swift` / `PaneMove.swift`, the grip in `Panes/PaneDragHandle.swift`; #218): a move takes the leaf
  out of one tree (its sibling takes the parent's place) and splits the target leaf evenly on a side; a swap exchanges
  two leaves' ids. The `Pane` object moves between the workspaces' `panes` and its `workspaceID` changes; nothing is
  recreated, the containers are re-parented on the next render like tiles. An SSH pane's scoped socket is re-pinned to
  the new workspace. Processes keep their `CMDS_WORKSPACE_ID`: the metadata scan maps a process's pane to the pane's
  workspace now (`ProcessOrigins.Origin.following`), and the CLI / `cmds mcp` look up their pane's workspace. Drags
  carry the pane id (`.cmdsPane`): the content view hit-tests panes (`TileDropZone` → `PaneSide`, centre = swap),
  the sidebar takes drops on rows, and the grip moves the pane into a new workspace when the drag ends outside the
  window without Esc.
- **Tabs** (`CmdsCore/SplitTree.swift` `SplitNode.tabs`, `Workspace/AppController+Tabs.swift`,
  `Panes/TabGroupView.swift`; [guide](../guide/workspaces-and-panes.md#tabs)): a leaf holds one or more pane ids in
  tab order; `paneID` (the `.leaf` content) is the one shown. `paneIDs` lists every tab (API, sidebar, sessions, agent
  bookkeeping see all panes), `visiblePaneIDs` only the shown ones, and `layoutNode` (wire, iPhone) has the shown tab
  of each leaf; `PaneInfo.tabs` / `background` describe groups. `applyFocus` brings a pane's tab to the front, so the
  focused pane is always on screen; closing or moving a pane picks the next focus among the panes on screen
  (`nextFocus`), never a background tab. `structureKey` includes the tabs and the shown one, so switching tabs
  rebuilds the views like a split does: containers of background tabs leave the window (terminals keep running, as in
  a hidden workspace; their surfaces are reported occluded at the next main-thread turn and free their GPU frames,
  #1171), but they are still sized to their group's place (`SplitLayout.paneFrames`, #1175), so a program there has
  the right columns and rows and nothing resizes when the tab is shown. The tab bar selects on mouse up so a drag can
  start from any tab; drops on a bar or on the top strip of a pane are `PaneDrop.tab`. A swap exchanges tab slots (a
  pane taking a background slot stays in the background).
  Restored background browser tabs get `BrowserPane.deferLoad` (`pendingURL`, loaded in `viewDidMoveToWindow` or by
  `AppController.browser(paneID:)`); tab icons come from `Favicon` candidates through `FaviconCache` (in memory, by
  URL and host, also for the bookmarks bar). Agents' tabs: `reuseAgentTab` (same page, by `currentURL` or
  `requestedURL`) and `closeOldAgentTabs` (`maxAgentTabs`). `browser.open` (`openBrowser`) adds the page as a tab of
  the requesting browser or the workspace's browser (`browserTabGroup`) unless `AppSettings.browserOpensTabs` is off.
- **Attention / notification ring**: a pane lights up (colored ring border) when its program sends OSC 9/777,
  rings the bell, or `cmds notify` targets it — and the pane is not the focused pane of the key window.
  Focusing the pane clears it. An agent's question (`AttentionKind.question`, #1358) lights the focused pane too and stays until it
  is answered: by a key, by `personTyped` (the phone, the menu bar, a chat view), or when the agent goes on or ends. The workspace row in the sidebar shows a dot + the latest notification text.
- Every terminal gets env `CMDS_SOCKET_PATH`, `CMDS_WORKSPACE_ID`, `CMDS_PANE_ID` so the CLI targets its own pane by
  default ([reference/environment.md](../reference/environment.md)).
- **Session restore** (`Workspace/SessionStore.swift`): `session.json` in the support directory keeps the workspaces with their
  split layout, per-pane cwd / URL / preview file / SSH host and remote cwd, the focused pane and the remembered agent sessions;
  tab groups are saved as even columns in `layout` (so older versions read the panes side by side) plus `tabGroups` (pane indices
  and the shown one), which `SplitNode.stacking` turns back into groups; `agent-history.json` next to it the recent agent sessions
  of all panes (`CmdsCore/AgentSessionHistory.swift`, `AppController+AgentHistory.swift`). The main thread only takes a copy;
  `CmdsCore/SaveQueue` encodes and writes these two and the turn log, one at a time (#1362): only the newest content, a failed
  write again with the next save, and at quit cmds waits for it. Content that did not change is not written; `session.json` then
  only gets a new date, which says until when cmds ran. The turn log is written whole, so at most every five minutes
  (`AgentTurnLogSpacing`, #1279), when cmds quits and when the list is cleared. Pane and workspace ids are not persisted;
  they are reassigned on launch. Terminal contents and running processes are not restored. **Export/import** (`AppController+Transfer.swift`,
  `CmdsCore/WorkspaceTransfer.swift`) writes the same information as a portable bundle
  ([reference/cli.md](../reference/cli.md#moving-workspaces-to-another-cmds)).

### Resource usage

Code: `Workspace/MetadataMonitor.swift`, `ProcessScanner.swift`, `SystemSampler.swift`; branch and roots read in
`CmdsCore/GitInfo.swift`; math in `CmdsCore/ResourceSampling.swift`, `ProcessAttribution.swift`.

- Every 2 s one background scan finds each workspace's processes and reads their listening ports and
  `proc_pid_rusage`. The pace drops to every 6 s (`CmdsCore/IdleWork.swift` `ScanPace`, #1158) only while cmds is
  quiet and unseen: no cmds window on screen (`NSWindow.isSeen`: the main window, the Dashboard, the menu bar's reply
  panel), no phone connected, the menu bar menu closed (`AppDelegate.usageIsWatched`), no agent working, no Codex in a
  pane and no socket API request in the last 30 s (`AppController.needsTimelyScan`: the CLI, MCP
  tools and orchestrating agents polling `list_agents` / `list_ports`). A window showing, cmds becoming active, the menu
  bar menu opening or a phone signing in scan at once (`MetadataMonitor.noteWatched`); the Dashboard window is
  refreshed when that scan is applied. In practice the 6 s pace is rare: agents' hooks and status-line reports,
  CLI/MCP polling and an open Codex pane all keep the 2 s pace; it applies to a Mac where cmds sits unseen with idle
  agents. A pane running Codex keeps the 2 s pace, so a Codex hook waits for the scan that finds a new Codex no
  longer than before (see "Codex hooks" under Agent usage).
- While the main window is covered the sidebar rows and its footer skip the samples and catch up when it shows
  (`SidebarViewController.updateRowsIfStale`), except for the sidebar's narrowest width at a covered launch (#1181): the
  footer's "Awake" line follows at once, and the rest of the footer is filled once, with the first CPU and memory
  sample (figures that get wider after that wait; they matter only with a large sidebar text size). State changes reach the sidebar once per run-loop turn (#1170,
  `CmdsCore/SidebarRefresh.swift`): `noteChange` collects the workspaces that changed (`SidebarDirtyRows`; a change to
  the list, order or selection: every row) and `SidebarRefreshGate` applies them at the end of the turn while the window
  is seen, else when it is seen again (the occlusion change, becoming key or main, un-minimize, unhide, full screen, or
  the next usage sample); a change to which rows there are (add, close, move, group) reloads the table at the end of the
  turn, seen or not, and the selection follows while covered too. A row compares a model of what it shows
  (`WorkspaceCellView.Model`, with the sidebar settings read once per refresh) with the one it applied and sets only the
  labels, attributed strings and tooltips that differ; the usage and agent lines and the row heights are made again only
  for the rows whose workspace changed (the others follow the next usage sample). A row is filled in again in full when
  its appearance or its window changes, and every row when the system colours change.
  Colours (#1498): `CmdsCore/ColorRole.swift` holds the value of each role for Dark, Light and Increase Contrast, and
  `ChromeColors` makes an `NSColor` of it. The surfaces, frames and marks of the main window name a role, never a colour; body
  text and the grounds of content keep the system's label colours. `ColorRoleTests` measures the contrast. Buttons, switches and the selection of text stay with the system and the accent colour.
  The frame of a terminal pane, and the part of a tile's frame beside the terminal, takes the set that shows on the terminal's own background
  (`PaneContainerView.ringAppearance`), which need not match the window's: a dark terminal in a light window is usual.
  The agent lines' tooltip changes with every status report, so it is made only when it is about to show or VoiceOver
  asks for it (`ToolTipLabel`, #1185); the footer's account-limit tooltips are built again only when what they say
  changes (`Memo`; the limit lines' time-dependent parts from `AgentFormat.limitLinesClock`: whole minutes to the reset,
  seconds under a minute, the elapsed share), and `AgentFormat.resetTime` reuses its `DateFormatter`s
  (`DateFormatterCache`). The line with the next schedule, too, is made again only when its text
  changes (`NextRuns.Key`), and the width of a limit's label is measured
  once per text (#1155). Endless sidebar and ring animations run only while seen (`AnimationVisibility`).
- A process belongs to a workspace by (1) `CMDS_WORKSPACE_ID` in its environment with our `CMDS_SOCKET_PATH` — macOS
  hides the environment of Apple platform binaries (`/bin/zsh`, `make`, `git`), so this only covers third-party ones
  (node, python…); (2) its controlling tty, found from each pane's pty foreground process group
  (`TerminalSurface.foregroundProcessGroupID`); (3) its nearest attributed ancestor (detached children).
- Branch, project and worktree root per folder come from `GitInfoCache` (#1172): `GitInfo.resolve` walks up once,
  taking a `stat` signature of each `.git` entry it tries and of the `HEAD` it leads to before reading them; on the next
  scan a folder whose signatures are unchanged costs those `stat`s and nothing else. The scan's `listeningPorts` keeps
  one descriptor buffer from call to call.
- Workspace CPU = growth of own + reaped-children CPU time (catches processes that start and exit between scans) over
  wall time, Activity Monitor style (100 % = one core, capped at all cores); memory = sum of `ri_phys_footprint`.
- Mac-wide: `host_statistics` CPU ticks (0–100 % of all cores); memory used = app (internal − purgeable) + wired +
  compressed pages (Activity Monitor's "Memory Used"); pressure = `kern.memorystatus_vm_pressure_level` (1 normal,
  2 warning, 4 critical).
- Updates go through `AppController.usageChanges`, not `changes`: only the usage labels redraw (no reloads, session
  saves or socket events). Measured for #1179 (20 workspaces with working stand-in agents, PerfProbe `usage.*`):
  applying a sample costs about 0.01 ms, the consumers about 0.05 ms per sample while the sidebar is not seen (the
  phone, the Dashboard and the menu bar menu only act while connected or open). While the sidebar is seen its rows
  take about 3–4 ms per sample, almost all of it the agent tooltips (`WorkspaceCellView.updateAgent`), which change
  with every status report; left for a follow-up (built when shown instead of per sample).

### Agent usage

Code: `CmdsCore/AgentUsage.swift`, `AgentFormat.swift`, `ClaudeStatusLine.swift`, `CodexRollout.swift`; app:
`Workspace/CodexSessionWatcher.swift`, `AppController` "Agents". Per terminal pane an optional `AgentUsage`
(`PaneInfo.agent`) plus the latest account limits per agent kind (`AgentLimits`). Setup for users:
[guide/ai-agents.md](../guide/ai-agents.md#usage-and-limits).

- Claude Code: its status-line command runs `cmds hook claude-status`, which parses the status-line JSON and sends
  `agent.report` with the Claude process id (nearest ancestor recognised as Claude, else the nearest non-shell).
  The usage is dropped when that process exits (without a pid: after 30 min without updates). Whether a report comes
  from the pane's own agent (#865) is checked on every report by the controlling terminal of the socket peer or its
  parents, read with `proc_pidinfo` and, for a process it cannot read, `kinfo` (#1173); never cached.
- Codex: the metadata scan finds `codex` processes (exec path / argv; `app-server`/`exec-server`/`mcp-server` are
  services, `login`/`features`… are ignored) and places sessions in panes by `CMDS_PANE_ID` (else pane tty). A
  session process that holds its `rollout-*.jsonl` open owns it. Codex ≥ 0.16x TUIs run their sessions in the shared
  app-server daemon, which holds the files instead; such a file is matched by `session_meta.cwd` and time
  (`CodexSessionMatcher`: the most recently started Codex pane before the session was created, else before its last
  write, for resumed sessions). Files are read only when size/mtime change, only the appended bytes (≤ 256 KB tail);
  only lines mentioning `token_count`/`turn_context` are decoded, into types holding just the usage fields. Context
  % uses Codex's own formula (12k baseline). Usage is dropped when the pane has no Codex process left.
- Codex hooks (`cmds hook codex` → `agent.codex_hook`, `AppController.codexHook`, `CmdsCore/Client/CodexHook.swift`,
  `CodexHookParking.swift`, #1162). Only panes whose Codex started before the event arrived count (the scan carries
  each pane's Codex start time, `CodexWatchResult.started`), so an event never lands on a Codex started later in the
  folder or on a later `codex resume` of its session. A pane's session is its Codex usage's, unless no session
  file is matched to it and that usage is older than its Codex (`CodexHook.knownSession`: a restarted Codex). The event goes to (1) the pane whose session
  it names; (2) its `CMDS_PANE_ID` pane in its folder, unless a running Codex service (the app-server daemon) was
  started from that pane (`CodexWatchResult.servicePanes`): hooks of TUIs on the shared daemon carry the daemon's
  variable; a daemon started outside cmds carries none; and only when that pane has no known session or holds its own
  session files; (3) the only pane in its folder without a known session,
  unless a pane there that holds its own session files runs a known session (that one may have run `/new`; on the
  daemon a new session file goes to the newest pane anyway). Otherwise it is parked and retried after each scan with
  its own arrival time, then applied with that time (hook, working and notification dates). After 10 s it gets a
  last try with the rule from before (`CodexHook.lastTryPane`: among the panes in its folder without a known
  session that started before it, its `CMDS_PANE_ID` pane, else the only one) and is dropped only if that fails too. Of parked events only the state that still holds
  is applied: none older than a later event of the same session (parked, or applied at once) or on the same pane;
  superseded working events still count as work (`workingHookAt`); a parked `PermissionRequest` / `Stop` does not
  notify when the user typed into the pane more than a second after it arrived or the pane shows work more than
  3 s after it (`AgentSignals.notificationHolds`: Codex runs these hooks while its spinner still turns). Parking asks
  for no scan (the 2 s pace while a Codex pane exists, or a socket request in the last 30 s, bounds the wait); at
  most 32 events wait (first out: events for a folder with no Codex pane, then ones a later event of their session
  supersedes, then working events, then the oldest), with no ignore list. Events whose pane is
  known are applied at once, never parked; one for a pane closed since the scan is dropped.
- Codex account limits (#227): `token_count` events whose windows are null keep the known ones; a `task_complete`
  / `error` event with `codex_error_info: usage_limit_exceeded` (lines found by that marker) sets
  `Snapshot.limitReached` with the reset parsed from the message (`CodexRollout.limitReset`, local time) and is
  cleared by a later event with figures. `accountLimits` turns it into the matching window at 100 % (reset within
  15 min) or an extra `UsageLimit.usageLimit` at 100 % (no reset: dropped by `active(at:)` 24 h after `updatedAt`).
  Besides the panes' files the watcher follows, for limits only, the 4 newest rollout files of today's and
  yesterday's folders under `$CODEX_HOME/sessions` (else `~/.codex/sessions`) modified within 6 h (folders listed
  every 15 s, ≤ 64 KB tail). Antigravity's quota is kept the same way in `antigravity-limits.json` (#290; `agent.limits`, local socket only, takes it from `cmds hook agy-status` outside a pane). The newest limits are saved in `codex-limits.json` (`AgentLimitsStore`, support
  folder) when the figures change and restored at launch.
- Usage without updates for 3 min is marked `stale` (idle agent, dimmed). Limits whose `resetsAt` passed are left
  out. Report-driven updates go through `usageChanges` (coalesced to 4/s); only appearing/disappearing agents emit
  `pane` changes (row height).
- Session resume (`AppController+AgentSessions.swift`, `CmdsCore/AgentSession.swift`) remembers the session id per
  pane in `session.json`; behaviour: [guide/ai-agents.md](../guide/ai-agents.md#resuming-sessions).
- **Typing into panes by itself** (a resume command, an account switch's Ctrl-C, a schedule run): one readiness check.
  `Workspace/PaneInput.swift` looks at the pane (`PaneProcessProbe` for the foreground process of a local terminal,
  read 0.8 s after it starts; agent activity, subagents, the screen through `ScreenStability`) and builds a
  `PaneObservation`; the rules are `CmdsCore/PaneReadiness.swift` (unit-tested): shell input only at a settled empty
  prompt (0.4 s; SSH panes 1.5 s unless the remote shell reported its prompt), agent input only when it is idle
  (`ClaudeAccountSwitchTiming.isIdle`).

### Claude accounts

Code: `CmdsCore/ClaudeAccount.swift` (accounts, rules, `claude-accounts.json`), `ClaudeLimitDetector.swift`,
`ClaudeSessionSharing.swift`, `ClaudeAccountSwitchTiming.swift` (when a switch quits Claude Code); app:
`Workspace/AppController+Accounts.swift` (accounts, a pane's account, limits), `Workspace/AppController+AccountSwitch.swift`
(offer, switch, banner) with `Workspace/AccountSwitch.swift`, `App/ClaudeAccountsWindowController.swift`,
`Panes/AccountSwitchBannerView.swift`; CLI `cmds-cli/AccountCommands.swift`. Behaviour: [guide/ai-agents.md](../guide/ai-agents.md#several-claude-accounts).

- **Store**: `ClaudeAccountSettings` (accounts in order with their last limit, `autoSwitch`) in
  `<support dir>/claude-accounts.json`, so an isolated instance has its own. Names and paths only. Loaded through
  `StoredFile`: a damaged file is moved aside (`claude-accounts.json.corrupt-<time>`, kept) and reported; one that
  cannot be read stays in place and is not saved over.
- **Sign-in and setup** (read on demand for the list, a limit and a switch; nothing is stored): `ClaudeAccounts.signIn`
  reads the account id in `<config dir>/.claude.json` (the default directory also `~/.claude.json`) only to compare
  accounts: those with the same one share a limit (marked limited together, never a switch target for each other,
  `sameSignInAs`). `ClaudeAccountSetup` reads `<config dir>/settings.json` (and the status-line script it names) for
  cmds's status line and hooks (`needsSetup`) and, on Set Up for cmds / `account.setup`, adds what is missing after
  copying the file aside. Sign In / `account.login` opens a workspace under the account running `claude auth login`.
- **A pane's account** (`Pane.claudeAccount`, saved as `paneAccounts` per workspace in `session.json`): set when the
  pane is created with one (its environment gets `CLAUDE_CONFIG_DIR`), by a switch, or from the `configDir` that
  `cmds hook claude-status` sends with `agent.report` (the hook's own `CLAUDE_CONFIG_DIR`, inherited from Claude
  Code; dropped on SSH panes' sockets). A remembered Claude Code session carries `account` and `configDir`
  (`AgentSession`), so `AgentResume.command` resumes it with `env CLAUDE_CONFIG_DIR='<dir>' claude --resume <id>`
  (`env -u CLAUDE_CONFIG_DIR` for `~/.claude`, `ClaudeAccounts.isDefaultConfigDir`: a plain `claude`, whose sign-in is
  `~/.claude.json`, also what `signIn` reads first for it). A Claude Code that does not report (#360,
  AppController+SilentClaude): the metadata scan looks at local panes without Claude usage whose foreground process is
  Claude Code started over 45 s ago (`PaneProcessProbe.claudeProcess`: start time and `CLAUDE_CONFIG_DIR` from
  `KERN_PROCARGS2`), drops a remembered session older than the process, and offers Set Up once per folder;
  `switchProblem` returns `notReporting` for such a pane.
- **The account offered** (#1385): `ClaudeAccounts.toOffer` goes through the free accounts in order (`Fit`: works, unknown
  login, problem) and stops at the first that works; an unknown login counts only for the very next account. `skippedOthers`:
  one was passed over, so it is offered, never switched to automatically. `ClaudeSessionOwner.Reads` reads each directory
  listing, transcript and `.claude.json` once per offer or round (main thread). The notification carries the account it names
  (`AppController.accountKey`); `continueAccountSwitch(_:named:)` offers again when that is not the one offered now,
  or when its login changed since (`ClaudeSessionOwner.afterPress`).
- **Limits**: the metadata scan (2 s, 6 s while quiet and unseen) calls `scanClaudeLimits`: the visible text of local
  panes running Claude Code (read again only when it may have changed, `ScreenReadCache`, see
  [terminal-engine.md](terminal-engine.md#the-boundary-that-already-exists)) goes through `ClaudeLimitDetector.detect` (last 40 lines, a line must start with a limit message); `agent.report`
  checks the status-line windows (`hit(fromLimits:)`). Main-thread cost per scan (#1179): the screen is read in one
  libghostty call (`visibleTextInOneRead`) and used as is when its lines are the rows or it has no "limit" / "429"
  (then no row has, so nothing can be found); otherwise it is read again row by row (`screenToScan`). Each pane keeps
  the rows of its last screen cleaned and matched (`ClaudeLimitLineMemo`): a busy agent's screen changes every scan,
  but only its new rows are cleaned, and only rows with "limit" / "429" go through the patterns (all of them need one).
  Without a reset time a limit lasts 5 h (usage,
  `ClaudeLimitDetector.sessionWindow`) or 15 min (rate, `rateLimitWait`). A hit is handled once per pane, account and
  line until the limit it recorded ends, at least 5 h, and then only when one more such line appears while the agent works
  (`Pane.seenLimitLines`, #1216; in a session cmds resumed, before it works, only the line of the account's active limit; not while the view is scrolled up), merged into the account's limit
  (`ClaudeAccounts.merge`) and saved; offers in other panes to continue with that account are worked out again. After
  a switch the previous account's lines are carried (`Pane.carriedLimitLines`): the resumed session can show them
  again from its transcript (also older limits of the conversation), so until Claude Code works on a prompt under the
  new account every limit line on screen is carried too (#315, #329). Carried lines are ignored while they stay on
  screen. The same holds when a report shows another conversation, or a Claude Code started by hand
  (`ClaudeAccountLimit.screenIsOld`, #1434); under the same account only the lines on the screen are carried, not those handled before
  (`SeenLimitLines.carried`).
  `Context limit reached` and other limits of the conversation are not account limits. A zone cut by the wrap
  (`(America/Ne` / `w_York)`) is read with the next row joined without a space.
- **Switch** (`Pane.accountSwitch`, `AccountSwitch.Phase`): `offered(problem?)` → `waitingForIdle` → `quitting` →
  handed to the resume machinery (`resumeOffer` + `resumeRequestedAt`). A 0.3 s timer runs while a switch is in
  progress; the rules are `ClaudeAccountSwitchTiming` (unit-tested): idle (`PaneReadiness.isAgentIdle`) = Claude Code
  is the foreground process (`PaneProcessProbe`), activity not busy, no running subagent, screen unchanged for 2 s; then two Ctrl-Cs (`\u{3}\u{3}`)
  in one `sendText` (Claude Code quits only on a second Ctrl-C within about 0.7 s, too tight for the timer), again every 2.5 s up to three times, giving up 5 s after the last; once the shell is the foreground process with no agent on the tty, the pane's usage is dropped and the
  session is queued under the new account. The banner shares the pane's bar with the resume banner and wins.
- **Sharing**: `ClaudeSessionSharing.plan/apply` (unit-tested on temporary folders): the store is the first account
  whose folder exists, its `projects` with symlinks resolved (after reordering, the real folder a linked account points
  to; its owner counts as shared and is never moved aside); others get `projects` → store as a symlink, an own
  `projects` folder renamed `projects.before-cmds-<yyyyMMdd-HHmm>` first; a rename whose target exists fails, and a
  link that cannot be made after the rename moves the folder back. Then `copyMissing` copies what the store lacks
  from the renamed folder (recursing into folders both have, never overwriting). `transcriptReachable` checks
  `<dir>/projects/*/<id>.jsonl` by name before a switch.
- **MCP registration**: `AgentMCPRegistration` (CmdsCore, unit-tested) reads Claude Code's `.claude.json` (plain
  and per account), agy's `~/.gemini/config/mcp_config.json` (same shape) and Codex's `config.toml` and says
  registered / stale (cmds' own full path gone) / missing; `MCPAutoRegistration` (app) registers at launch, on
  `accountsDidChange` and on a pane's config-dir report (once a minute), through `claude mcp add --scope user` with
  `CLAUDE_CONFIG_DIR` or `agy mcp add`, or by appending a table to Codex's file (after a copy). Targets done are kept
  in `MCPRegisteredTargets` as `<file>@<config folder creation time>` (`doneKey`), so a removed registration is not
  added again but a folder made again is; a run asked for during another follows it; Settings › Agents
  (`RegisterMCPServer`).
- **Claude in Chrome**: `ClaudeChromeHost.check/repair` (unit-tested): each Chromium browser's
  `NativeMessagingHosts/com.anthropic.claude_code_browser_extension.json` names one account's
  `<configDir>/chrome/chrome-native-host`; a missing (or not executable) one is reported in `account.list`
  (`chromeHostMissing`) and offered once per run (`AppController+ChromeHost`: launch, accounts window, add, share, and
  a pane's status line report at most once a minute). Repair copies another config directory's wrapper, else writes
  `exec <claude> --chrome-native-host`; never overwrites, never edits the manifest.

### Schedules

Code: `CmdsCore/Schedule.swift` (model, file format), `ScheduleValidation.swift`, `ScheduleStore.swift` (`schedules.json` /
`schedule-runs.json`, history retention, API results), `ScheduleCalendar.swift` (next firing, `ScheduleCatchUp`),
`ScheduleRunTiming.swift` (when a run may type), `ScheduleTarget.swift` (`sendText` targets), `ScheduleNotice.swift`;
app: `Schedule/ScheduleRunner.swift` (+`Runs`, one file per action: +`ContinueSession`, +`SendText`; +`Notice`),
`PaneTags.swift`, `ScheduleAPI.swift`,
`SchedulesWindowController.swift`, `ScheduleEditorController.swift`, `ContinueAtReset.swift`, `ScheduleText.swift`;
CLI `cmds-cli/ScheduleCommands.swift`. Behaviour: [guide/schedules.md](../guide/schedules.md); design: issue #45.

- **Store**: `<support dir>/schedules.json` and `schedule-runs.json`, loaded through `StoredFile` (a damaged file is
  moved aside, never overwritten; a read error or a `version` above `ScheduleFile.currentVersion` makes the runner read
  only), written atomically with mode 600. Decoding is lenient: a schedule that fails to decode or validate is
  dropped, not the file; each dropped element is kept as it was, with why, in `schedules-deleted.json`
  (`ScheduleTrash`, ScheduleRunner+Trash.swift, #449), as is every removed schedule (with `removedBy`): 30 days, at
  most 100, newest first; `schedule.deleted` / `schedule.restore`. The version written is the lowest that runs every schedule (`Schedule.requiredVersion`):
  1 for phase-1 schedules, 2 once one uses `sendText`, Codex, `codexLimitReset` or `repeats`, 3 once one uses an
  `interval` trigger (#456), so an older cmds opens
  such a file read only instead of running a repeating trigger once or dropping what it cannot decode.
  `schedule-runs.json` stays at version 1 (unknown reason codes decode as `other`).
- **Pane tags**: a `sendText` target or a `continueSession` pane given as a pane id becomes that pane's
  `Pane.scheduleTag` (`t` + 8 hex; `ScheduleRunner.storingPaneTags`), saved per workspace as `paneTags` in
  `session.json` and restored (duplicates dropped, `ScheduleTarget.uniqueTags`); a run resolves the tag, or a workspace
  title, with `ScheduleTarget.resolve` and is skipped when no pane or several match. A `continueSession` tag only
  breaks a tie between panes holding the session (`ContinueSession.paneTag`); pane ids saved by cmds 0.6 are dropped
  when `schedules.json` is read.
- **Firing**: one `Timer` (`.common` mode, 1 s tolerance) for the earliest `nextFireAt`, re-armed on every change, on
  `NSWorkspace.didWakeNotification`, clock / zone / day changes and account or Codex limit changes (limit triggers
  follow `ScheduleCalendar.recomputed`: a one-shot moves with the limit, a repeating one fires for a reset after
  `lastDueAt`, unknown Codex limits keep the stored time), plus a 60 s safety check while anything is enabled. A second
  timer shows the "starts in 1 minute" notice (`ScheduleNotice`, once per firing time) whose Skip calls
  `ScheduleRunner.skip(id:dueAt:)`. `ScheduleCatchUp.decide` turns a due time into
  one on-time or catch-up run, or a missed entry; then `nextFireAt` moves on from now (one-shots are disabled).
  DEBUG builds move the runner's clock with `debug.schedule_clock`.
- **Runs** (`ActiveScheduleRun`): `waitingForAccount` → (`begin`: create the background workspace with
  `createWorkspace(select: false)`, find the pane holding the session id, or resolve a `sendText` target) →
  `waitingForPane` (shell stage: the
  command or `AgentResume.command`) → `waitingForAgent` → paste (`sendText`, bracketed) → `typing` → Return →
  `confirming` → ended. A 0.3 s tick builds a `ScheduleRunTiming.Observation` of the pane (the `PaneObservation` of
  "Typing into panes by itself" above, plus the agent kind of the foreground process, the reported session id,
  account switch, queued resume, a numbered choice or a working line on screen) and does what
  `ScheduleRunTiming.step` says; every 2 s while the agent works or something stays in the way (`PaneLooks`, #1264). Claude Code is idle by `PaneReadiness.isAgentIdle`; Codex, which has no hooks in
  cmds, only by the stricter `PaneReadiness.isCodexIdle` (its session file matched and quiet for 90 s, the screen
  unchanged for 5 s, no `esc to interrupt` in the bottom lines). Each typing step moves the
  run on, so nothing is typed twice. Ended runs go to the history (50 per schedule, 300 in all, 90 days;
  each schedule's newest run is kept before the rest, so frequent schedules do not push out a daily one's last run).
- **Events**: `ScheduleRunner.changes` (separate from `AppController.changes`) → socket events `schedule.changed`,
  `schedule.run`. `schedule.*` is not in `RemoteAPIPolicy.allowedMethods`.
- **Logging**: `Logger` category `schedule` with ids, states and reason codes only; prompts and commands never.

## Feedback

Help › Send Feedback… (`FeedbackWindowController`, `FeedbackModel`; rules in CmdsCore's `Feedback`, `FeedbackSender`, `FeedbackLog`, #1352).

- **What goes out** is made of the typed text and `Feedback.Facts`, a fixed list of short values. `Feedback.findings` marks what looks
  private; it runs off the main thread, and once more on the very text when Send is pressed.
- **No second issue**: an item is kept as `unsure` before `gh` starts. Until its end is known it cannot be edited, and the next Send first
  looks for its reference (`fb-…`) where it went. A list that does not go back to the first try (`sentAt`) is no answer.
- **`feedback.json`** in the support directory (mode 600) holds drafts, unsure ones and the last 200 sent. The text for `gh` is in a file
  `feedback-<UUID>.md` beside it while `gh` runs; one that a crash left goes when the window is first opened.
- No socket method, command or MCP tool opens, fills or sends it.

## Voice assistant

What the user sees: [guide/assistant.md](../guide/assistant.md). Code: `App/Sources/Assistant`; rules (unit-tested)
in `CmdsCore/Assistant` and `CmdsCore/PaidFeatures.swift`.

- **Availability**: `#available(macOS 26.0, *)` around everything (`AssistantController.start` in `AppDelegate`, the
  Settings tab, the menu bar items, `debug.assistant`); `Speech` and `FoundationModels` are weakly linked, so cmds
  still launches on macOS 14. `PaidFeatures.isUnlocked(.assistant)` gates it: unlocked while the feature is in
  `PaidFeatures.betaFree` (now), in Debug builds (`developmentBuild`, set under `#if DEBUG`) or by the licence
  provider (`NoLicenceProvider` until the subscription, #244). No environment variable or default unlocks anything.
- **Listening**: `AssistantMicrophone` taps `AVAudioEngine`'s input; `AssistantListener` converts to
  `SpeechAnalyzer.bestAvailableAudioFormat` on the audio thread (`AudioPump`, created outside the main actor) and
  feeds a `SpeechTranscriber` for the app's language (`AssistantLanguage`: ja_JP / en_US), downloading its asset once.
  Only final results leave it, as text. Nothing is written; partial results only drive the level. The end of an
  utterance (#248): `SpeechTranscriber` finalises Japanese only 7–10 s after the speech (English about 2 s), so
  `AssistantEndpoint` (CmdsCore) watches the level of every tap buffer (about 43 ms): at least 0.3 s of speech, then
  0.8 s quiet, and `SpeechAnalyzer.finalize(through: nil)` makes the final result come about 1 s after the speech.
  Speech is relative to the room (#270): the noise floor follows the level in decibels (down within 0.25 s, up within
  3 s), speech begins at 2× the floor (and at least `AssistantPresence.Hearing.onLevel`) for two buffers in a row (a
  clink or a knock is shorter) and goes on above 1.5×; when the noise is as loud as the voice, or is speech itself
  close by, the level never drops and the recogniser's own end counts, as before. A final of punctuation only
  (finalised noise) is dropped. Its `fastResults` option was tried and rejected: it gives early volatile results but a
  worse final transcript (「APIの」 → 「AP来の」), so partial transcripts are not used to route early. Speech beginning
  (`onSpeech`) warms the on-device model up (`AssistantBrain.prewarm`, at most every 30 s). Asking whether there is a model and making
  a session each took one to three seconds: never on the main thread (#1155).
- **Recognition only while someone speaks** (#243 P4, instead of a wake-word model): when listening all the time,
  `AudioPump` holds audio back from the recogniser between utterances, keeping the last 0.6 s
  (`AssistantSpeechGate.preRoll`); it opens when `AssistantEndpoint` hears speech begin and closes 1.6 s after the last
  moment the level was at least the endpoint's continue level (`AssistantSpeechGate.hangover`, longer than the 0.8 s
  that ends an utterance; soft speech after a final keeps it open), and on closing asks the recogniser to finalise
  what it holds (a short "yes" too brief for an early end is not joined to the next utterance). `AudioPump` decides
  keep or hand over and yields under one lock, so the pre-roll always goes out first. The name is still what
  addresses the assistant; the level only decides when recognition runs. In a quiet room the recogniser gets audio
  only while someone talks (a test file with 5.4 s of speech in 26.4 s: 9.2 s fed, the same transcripts, the first
  final 0.2 s later); a loud room keeps it open as before. `defaults write tokyo.n-n.cmds AssistantSpeechGate -bool
  false` turns it off (read when the microphone starts); `debug.assistant` `hear_audio` `gate: false` compares, and `heardAudio` reports `audioSeconds`
  and `analyzerSeconds`.
- **Loud places** (#270): `AssistantListening` (Settings › Assistant › Listening). `noiseReduction` and `pushToTalk`
  turn on `AVAudioInputNode.setVoiceProcessingEnabled` (noise suppression, echo cancellation, AGC) before the engine
  starts, with other apps' audio not ducked (`voiceProcessingOtherAudioDuckingConfiguration` `.min`); its input may
  have several channels, so `AudioPump`'s converter mixes them down. Push to talk: Carbon's hot key released event
  (`AssistantHotkeys.onRelease`); the engine runs but `AudioPump` holds audio back while the key is up (keeping the last
  0.3 s, `AssistantListening.preRoll`, for the first syllable), 0.2 s after the release it finalises (audio still going in
  until the result: cut at once, short requests in noise came back empty), and the
  finals since the press go out as one utterance with `AssistantHeard.pushed` (for the assistant without the name, also
  after the follow-up window, and replacing a card like a request by name). `AssistantHeard.noisy` (the endpoint's
  floor ≥ 0.08) makes `AssistantAddressing` drop a name the recogniser is unsure of (`transcriptionConfidence` of its
  characters < 0.5); follow-ups without the name are as in a quiet room (the hotkey's window must take a long command).
  Engine restarts are limited to 5 in 10 s. The microphone:
  `AssistantInputDevice.choose` (Settings › Assistant › Microphone: automatic = a Bluetooth or headset-named input when
  connected, else the system's; system default; a device UID, automatic while it is unplugged) over
  `AssistantAudioDevices.inputs()` (Core Audio, no permission), set on the input node's unit
  (`kAudioOutputUnitProperty_CurrentDevice`) before the engine starts. Device list and default input changes
  (`AudioObjectAddPropertyListenerBlock`) and `AVAudioEngineConfigurationChange` restart only the engine
  (`restartInput`): a new pump into the same analyzer, its fed seconds carried on. An engine is set up, started and
  stopped on the queue of `AssistantMicrophone` (voice processing took 2.9 s, #1155); the listener keeps the one it wants
  last, and a start that comes back to find another one, or none, gives up. After voice processing was stopped the input
  is not usable for a moment (no format, an exception from the tap, or an engine that runs and gives nothing), and an
  engine released while the system still tells it about its devices ends the app: so a start waits for the input's
  format, and a stopped engine is kept for 5 s.
- **Calls** (#278): on each tick (0.5 s) `AssistantAudioDevices.processes()` reads Core Audio's process objects
  (`kAudioHardwarePropertyProcessObjectList`: PID, bundle ID, `kAudioProcessPropertyIsRunningInput`; no permission, no
  audio), `AssistantMicrophoneShare.recorders` drops cmds itself and other cmds instances and the system's always-on
  listeners (CoreSpeech, assistantd, Sound Recognition), and `update` pauses (`stopListening`, silently; the
  menu bar names the app) or resumes after 2 s with nobody recording, only a pause of its own. The user's pause / resume
  (`pause()` / `resume()`) tell it: resumed during a call it stays on until that call ends. Announcements wait while
  paused for a call. Settings › Assistant › Pause while another app uses the microphone (on by default).
  Two instances (#295): `recorders` gets the app's own bundle ID; a Debug build (`tokyo.n-n.cmds.dev`) counts the
  released app (`tokyo.n-n.cmds`, which records only for its assistant) as a recorder, so only the released app
  answers and the Debug build's menu says "Paused while the assistant in cmds is listening"; the released app ignores
  Debug builds, and the own PID never counts. Apps the user chose with the menu bar's "Don't Pause for …"
  (`AssistantIgnoredRecorders`, a helper's app ID via `ignoreID(for:)`, matched as given and as the helper's app) never
  count; choosing it resumes at once (`recorderIgnored`). Settings lists them with Clear.
- **Rules**: `AssistantAddressing` (name prefix after an optional greeting, folded for width, case and kana; or the
  follow-up window), `AssistantMachine` (off → idle → listening / thinking / speaking / confirming, paused; follow-up
  8 s from the end of speech, confirmation timeout 60 s; only yes/no count without the name while a card waits),
  `AssistantIntent` (regular-expression grammar, Japanese and English; the rest is a question),
  `AssistantPlanner` with `AssistantWorld` (built by `AgentOverview.assistantWorld` from the menu bar's summary, each
  terminal pane's waiting flag and `AgentPromptOptions`): answers, summaries, questions back, or an `AssistantAction`
  to confirm. A pane is chosen only when unique (the one waiting, else the one agent, else the one terminal).
  `AssistantSafety` marks text (and an approved prompt's screen) that needs Return or a click.
- **Its own voice and barge-in**: the microphone stays open while the assistant speaks, so it can be interrupted.
  While it thinks or speaks (`voiceActive`, also a note spoken while a card waits) and `echoGuard` (1 s) after, only
  an utterance starting with its name counts. Any transcript that is mostly what it said (`AssistantEcho.isEcho`:
  `AssistantText.key` character pairs, ≥ 60 % found in the spoken text, utterances of 6+ characters so "はい" or a
  workspace name answering "Which one?" pass) is dropped while speaking and `echoMemory` (30 s) after: speech
  recognition can deliver a long answer's transcript seconds after it was said. The follow-up window opened by an
  answer takes only short utterances (`AssistantAddressing.isShortFollowUp`: ≤ 8 words, ≤ 20 Japanese characters);
  the hotkey's and the name alone's take any. Each new request (`.handle`, `.wake` while busy, the hotkey, a confirmed
  or cancelled card) increments `AssistantMachine.request`; `AssistantController.interrupt()` then stops the voice and
  cancels the `think` task, whose `claude -p` process `AssistantClaudeProcess.run` terminates in its cancellation
  handler, and `answer(_:request:)` refuses a late answer for an older request. "Asking Claude…" is tied to the
  request it was for. A yes / no while a card is being read out (or a note is said over it, or in the echo guard after)
  confirms or cancels it also without the name (`AssistantMachine.isCardAnswer`), unless the word is in what it is
  saying or just said (`AssistantEcho.isEchoedWord`: whole words in Latin script, a part of the text in Japanese; the
  card's last sentence names no yes word for that reason); anything else by name replaces the card.
- **Short answers**: every prompt (`AssistantClaude`: web, on-device instructions, summaries) asks for one short
  sentence (two at most), only what was asked; a session's summary is cut to its first sentence
  (`AssistantBrevity.first`), a detailed one to three; for a free answer still longer than `maxSpokenLength`
  (Japanese characters count double), only the first sentence is spoken (`AssistantBrevity.spoken`) and the HUD shows
  it all. `AssistantReport.status` is compact: counts and names (`waitingList` / `workingList`, joined by `AssistantStrings.list`: 「api、web」 in
  Japanese); an agent's question
  only for one workspace.
- **Several sessions and free commands**: `AssistantScope` (named / all / waiting / working) in the intents
  `checkAll`, `replyMany`, `approveMany` (rules for 「全部のセッションを確認して」, "approve all"…; "api と web に…" is split
  by the planner when the whole is no title and each part finds one). `checkAll` plans `.summarizeEach` (one item per
  agent pane, at most 8), summarised one after the other and listed on the HUD. `replyMany` / `approveMany` plan one
  `AssistantAction` carrying the rest in `also` (`AssistantAction.batch` / `all`): one card, one confirmation; its
  `confirmation` is the strictest of them (`allReasons`), so one dangerous text makes the whole card need Return or a
  click. Named targets that are not found or not clear ask back; with a filter they are left out and named. What the
  rules leave as a question and `AssistantInterpretation.mightBeCommand` thinks may be a command (it names a
  workspace or speaks of agents, sessions, all of them) goes to `AssistantBrain.interpret` (Settings › Assistant ›
  Use Claude to understand free commands, `AssistantInterpreter`, on unless false): `claude -p <prompt>
  --output-format text --model haiku --tools ""` plus the isolation flags (below), 30 s, with only the utterance and the
  workspaces' names, agents and states (`AssistantClaude.interpreterPrompt`). Its one JSON object
  (`kind` instruct / reply / approve / check / question, `targets`, `filter`, `text`, `detailed`) is parsed by
  `AssistantInterpretation.parse` and turned into an intent by `intent(in:)` (made-up names dropped, one line, at
  most 400 characters), which then goes through the planner and the card like any command; a question, no `claude` or
  a failure falls back to answering it as a question. On-device guided generation was tried and rejected: it named
  workspaces "agent", classed questions as instructions and tripped its guardrails on 「確認させて」. Which way a free
  question goes is `AssistantRoute.decide` (#248): no possible command (or the interpreter off) → the web for live
  information, else the on-device model, as before; a request (`isRequest`: 指示 / させて / もらって / 起動 / tell / have /
  start…) → the interpreter first; a live-information question that names no workspace ("Claude Codeの最新バージョンは？")
  → the web without the interpreter; anything else → the interpreter and the on-device model at once
  (`earlyModelAnswer`): the interpreter's verdict decides, the model's answer is used when it says "question" (never
  before: a command the model answered as text would be lost).
- **Vocabulary and misheard names**: `AssistantListener` sets `AnalysisContext.contextualStrings[.general]` (Speech,
  macOS 26 SDK) from `AssistantVocabulary.contextualStrings` (names, Claude Code, Codex, cmds, workspace titles and
  agents), refreshed on `StateChange.workspaces` / `.workspace`. `AssistantVocabulary.normalizingAgents` rewrites
  Claude Code as misheard (クロトコート, cloud code); `readings` / `soundDistance` compare names by how they sound
  (letter names, vowels as sounds, romaji in katakana; edit distance ≤ 1 from 3 characters, ≤ 2 from 6), used only as
  the last tier of `AssistantWorld.find` (`soundsLike`, closest ones; several → ask back) and in `mentioned(in:)` for
  `mightBeCommand`. The interpreter's prompt gets the likely misheard names as hints.
- **Several requests, starts and tasks**: `AssistantIntent.compound` splits at 、/,/then/after 「起動して」 (never quoted or
  dictated text) when every clause parses; a task clause after a start (`AssistantLaunch.request`: 「書かせて」 →
  「書いてください」, "have it fix…") becomes its `task`; a start without a place takes the place another clause names.
  `.sequence` plans the first (its card adds `AssistantPlanner.next`), the controller queues the rest and goes on
  (`AssistantMachine.proceed`) after the answer is spoken or the card's action ran; no to a card skips only that one
  (`AssistantMachine.cancelledAction`, `AssistantPlanner.skipped`: 「Claudeの起動は取り消しました。」, then the rest);
  expiry or a new request drops the queue. A start's new workspace whose folder name is already a workspace's title
  gets `AssistantWorld.uniqueTitle` (`api-2`) as its title, so the exact-title tier of `find` keeps "api" for the
  original. `.startAgent(kind, place?, task?)`: workspace folder, path, `AssistantPlaces.find` under the project
  folders (depth 3, repositories first), else `recentID` (5 min) / `focusedID`, else ask. The command is
  `AssistantLaunch.command` (single-quoted task, control characters and leading dashes removed, 400 characters);
  Debug builds take `CMDS_ASSISTANT_AGENT_EXECUTABLE` instead of `claude` / `codex` for tests. `.delegate` replies to
  the running agent of that kind, else starts one. The on-device model answers `AssistantModelReply.actionMarker` for
  actions; that or an apology (`isAction`) goes to the interpreter (kind `start` too), else `.cannotTell`.
- **Workspaces without an agent**: "what is X doing" and its summary (`AssistantWorld.Workspace.hasNoAgent`) answer at
  once from `AssistantReport.workspace`: no agent, and `AssistantWorld.Pane.shell` (the foreground process the typing
  rules read, `PaneProcessProbe`: idle at the shell, or the program's name, never its arguments); no screen goes to a
  model, which made up 「入力待ち」 for a shell. For an agent, a summary that is the prompt's example copied, or says
  it waits while the session does not (`AssistantModelReply.isSummary(_:waiting:)`), is replaced by the facts.
- **Follow-through**: `AssistantTaskWatch` follows panes started with a task or replied to (agent panes), fed from
  `AppController.changes` with `pane.agentActivity` and the workspace's notification text: needs input → one line,
  busy then idle → done (and forgotten), exit / 4 h / never started → forgotten. Spoken with `speakOnly` when the
  assistant is free (idle, listening, paused), else after; `assistantReportTasks` (default on).
- **Acting**: confirmed actions run in `AssistantController.run` through `AppController.sendText` + `typeText("\r")`
  after `ScheduleRunTiming.enterDelay` (as the reply panel), `typeText` of the digit, or `createWorkspace(cwd:command:
  select: false)`; the pane must still be in the same workspace.
- **Answers**: `AssistantReport` texts through `AssistantStrings.localized` (String Catalog); summaries and questions
  by `SystemLanguageModel.default` (never Private Cloud Compute, 20 s limit); a detailed summary by `claude -p
  --output-format text --model sonnet --tools ""` (no tools: the screen text is untrusted) in an empty temporary
  folder (always `$TMPDIR/cmds-assistant`), screen text on stdin, 90 s limit. The assistant runs Claude Code isolated
  from the user's settings: every call (`AssistantClaude`, argument lists unit-tested) adds `--setting-sources ""
  --no-session-persistence --strict-mcp-config`, so the user's CLAUDE.md, hooks (including `cmds hook claude`),
  output style and plugins are not loaded, no MCP server starts and no session transcript is saved (Claude Code still
  makes an empty project folder under `~/.claude/projects` for the working directory: one, as it never changes;
  `--bare` is not used: it ignores the OAuth sign-in); the process environment has no `CMDS_*` variables, so nothing can attribute it to a
  pane. Models are named constants: `interpreterModel` haiku, `answerModel` sonnet (not the user's default).
  Web questions (`AssistantWeb`, CmdsCore; Settings › Assistant › Use Claude for web questions, `AssistantWeb`
  defaults key, on unless false): `AssistantWeb.needsWeb` sends a question straight to `AssistantBrain.webAnswer`
  when it asks to search / ask Claude or is about something live (folded keyword lists for Japanese, regular
  expressions for English); otherwise the on-device instructions tell the model to answer `[[NEEDS_WEB]]` alone, and
  `answerNeedsWeb` (the marker, also broken or full width, or a "can't access the internet" sentence) falls back to
  Claude; `withoutMarker` keeps the marker from being spoken. `webAnswer` runs `claude -p <prompt> --output-format
  text --model sonnet --tools WebSearch,WebFetch --allowedTools WebSearch,WebFetch` plus the isolation flags (empty
  folder, 90 s, no permission-skipping flag); the prompt holds only the utterance, the date and time, the time zone
  and the locale, never screen text. `AssistantWeb.speakable` drops a "Sources:" list, links, URLs and Markdown. The
  HUD's `ClaudeMark` shows "Asking Claude…" while `claude -p` runs and "Claude" under its answer.
- **Latency** (#248): every `claude -p` runs with `--output-format stream-json --verbose --include-partial-messages`
  (`AssistantClaude.outputArguments`); `AssistantClaudeProcess` reads it line by line (`AssistantClaudeStream`) and
  returns the `result` line at once (Claude Code takes about a second more to exit, which is not waited for). A
  detailed summary is spoken sentence by sentence as it is written (`AssistantSpokenStream`: complete sentences of
  `AssistantWeb.speakable` text, the first at once with `say(open: true)`, the next with `AssistantVoice.append`, the
  end with `close`; `AssistantUtterances` counts the parts, so the follow-up window opens after the last one); calls with
  tools release nothing before the model's last turn ends and drop a turn that ends in a tool use, so a preamble ("I'll
  search…") is never spoken. A web answer or detailed summary not there after `AssistantAck.delay` (0.8 s) gets
  「調べます。」 / "Checking." (`acknowledge`: the voice only, no state or HUD change, once per request; the answer is
  queued after it, not cut into it). `AssistantWebCache` keeps web answers 10 minutes (key: the question folded by
  `AssistantText.key`, the language and the local day; at most 20). `AssistantClaude.webModel` stays sonnet: the
  web search takes most of the time (about 4–6 s a search) and haiku, in five questions, was not faster (median 10.7 s
  against 12.3 s, one 29.7 s), searched more often and gave up twice. A warm Claude Code process
  (`--input-format stream-json`) was measured and not used: a process keeps its conversation, so it could serve one
  request only and would have to be started before the request is known (no early partial transcript, see Listening),
  i.e. on any speech near the Mac, for about 230 MB and 0.7 s saved; reading the `result` line early saves about 1 s on
  every call for nothing. Stage times per request: `AssistantTimeline` (`+Timing`: `debug.assistant` `timing` /
  `timings`, and one log line `assistant timing r<request> <route>: <stage> <ms> …`, stage names and milliseconds only;
  the listener logs how long after the speech each final transcript came).
- **Voice**: `AssistantVoice` (`AVSpeechSynthesizer`, on the Mac only). Each utterance gets a number from
  `AssistantUtterances` (CmdsCore): stopping ends the current one at once, and the synthesizer's didCancel / didFinish
  (which for a stopped utterance arrive after the next one was queued) end an utterance only while it is the current
  one, so they cannot open the follow-up window or start the echo guard in the middle of the next answer. The list and the fallback are plain values in
  `AssistantVoices` (CmdsCore): `system` / `personal` voices for the app's language, `resolve` (the chosen voice if
  it still exists and speaks the language, else the system voice), `personalVoiceState` (Settings' note: not asked,
  denied, unsupported, none created, available, other languages only). Personal Voices (`voiceTraits` contains
  `.isPersonalVoice`) appear only after `AVSpeechSynthesizer.requestPersonalVoiceAuthorization`, which only
  Settings' "Use my Personal Voice…" button calls (the permission is per app: cmds Dev in Debug).
- **Keys and HUD**: the HUD is a `.nonactivatingPanel` that can never become key; Return / Enter / Esc are Carbon hot
  keys registered only while a card shows (ignored for 0.8 s after it appears), ⌥⌘J likewise; isolated instances
  register none.
- **Waiting orb**: `AssistantIdleOrb`, another never-key `.nonactivatingPanel` (all Spaces, `.stationary`), shows while
  the assistant is on and the HUD is not (`AssistantPresence.shown`, CmdsCore: off → nothing, HUD → none of it,
  paused → dim and hollow, `Hearing` (level ≥ 0.15 on, < 0.08 for 0.6 s off) → follows the level, a workspace needing
  the user → orange; Settings › Assistant › Show while waiting `AssistantShowWhileWaiting`, on unless false, and
  `AssistantOrbSize` small 56 pt / medium 72 pt). `AssistantController+Presence` updates it from `refresh()`, state
  changes (coalesced) and screen changes. It grows and fades as the HUD fades in, and comes back after the HUD fades
  out (0.22 s; none with Reduce Motion). Only the disc takes the mouse (`hitTest`): a click calls `showLast()` (the HUD
  with the last thing said for `hudLinger`), a drag past 4 pt moves it and stores its centre in `AssistantOrbCenter`
  (not observed, so no settings change), kept on the nearest screen within 160 pt (`AssistantPresence.center`), else
  bottom right above the Dock (20 pt margins of `visibleFrame`).
- **Muting in tests**: `debug.assistant` `on {mute}` sets `mutedOverride` (cleared by `turnOff`, gone after a
  relaunch), never `AssistantMuted`; the goodbye after "stop" keeps it (`speakOnly(_:muted:)`).

## Mail

The parts of the mail pane (#1442) that need no window are in `CmdsCore/Mail` (#1443), the pane is in `App/Sources/Mail` (#1444).

- **What leaves the pane:** nothing by itself. The pane's title names the folder alone; the notification says how many mails came. No
  method of the socket gives a mail, a sender or a subject, so an agent cannot read them by itself; a person can put one open mail into its input (#1446). Phones get the pane as an empty browser pane.
- **A mail's page** (`MailPage`, `MailWebView`): a content policy without scripts and network, and in the web view once more: JavaScript
  off, nothing kept, a rule that blocks each request, no navigation. "Load Pictures" lets pictures through for that mail. A link opens in
  a browser pane, after a question that shows its real address.
- **Attachments** (`MailAttachments`): Quick Look for pictures, PDF, text, sound and films; the rest is only saved, office files too: they can
  name pictures on a server. Each file gets the quarantine mark.
- **The pane reads.** A mail that is opened is marked as read by itself, everything else by a person (see the tables of moves below). That mark, a search and an opened mail say which folder and which numbering
  (`MailBox.Place`) they mean: the same number is another mail in another folder. When the server numbers a folder anew, a box throws away
  what it holds itself; the list on the disk says nothing about that, another pane may have written it already.
- **Writing** (#1445): `MailDraft` makes answers and says what is wrong or doubtful before a mail goes; `MailDrafts` keeps drafts and copies
  of their files in `mail-drafts` of the support folder. `MailComposer` saves a second after a change and sends 6 seconds after a press.
  A mail is in one of these hands, and none ends without the disk or the person knowing:

  | What happens | While it is written or waits | While it is being sent |
  |---|---|---|
  | The arrow | `close`: saved, then it leaves the screen; not saved, it stays and says so | not possible |
  | The pane goes, shows another account or another mail | `leave`: saved, not sent, also an answer sent as it stood (`goesWithItsEditor`); not saved, it stays in `MailComposer.open` and under **Not sent** | goes on; failed or perhaps sent, it is under **Not sent** of every pane, with the reason |
  | cmds quits | `saveAll`: not sent, saved | `perhapsSent` when it is read again |
  | The account is removed | deleted, `forget` | the end of the sending finds no draft and stops |
- **Only a person sends.** `MailSender.send` has one caller, `MailComposer`, which only the buttons of its view reach.
  `MailSendTests.testNothingElseReachesTheSender` lists every file that can; a new one needs a review.
- **Never twice by itself.** Before the server hears of a mail, the draft on the disk says `sending`; found so at a start, or after a
  connection that ended without an answer, it is `perhapsSent`. That one is locked: looked for in the Sent folder, sent once more by a person
  with the same `Message-ID`, or deleted. After the mail was taken, only the copy in the Sent folder can still fail.
- **A draft goes to the server** only when the person presses **Move to Drafts at the Server** (`MailSender.moveToServer`, #1445). Nothing is kept in
  step, and nothing is deleted there. The rows are tested in `MailSendTests`, the closed pane and the late
  words in the app; quitting has no test.

  | What happens | The draft |
  |---|---|
  | The server took it | it goes from this Mac. Those under Bcc are named in it, which a mail that is sent never does |
  | The server says no, or has no Drafts folder (then it is not offered either) | stays |
  | The connection ends before the mail is handed over | stays |
  | It ends after that | looked for once by its `Message-ID`, over a new connection: found, it goes; else it stays and "perhaps moved" is said |
  | An address cmds cannot read, or a file that is not attached | stays: both would be lost without a word |
  | It is being sent, or was perhaps sent | not possible |
  | The pane goes meanwhile | goes on; what fails is under **Not sent** |
  | cmds quits meanwhile | stays. It may be at the server too, and nothing says so |
  | It did not go, and the pane is closed without a word typed (an answer, a mail link) | stays: the press makes it the person's own |
  | The end of a word arrives after the press (Japanese input) | stays, and says that the last words are only here |
- **An open mail goes to an agent** only from the sheet of **Ask an Agent About This Mail** (`MailHandover`, `MailHandoverView`, #1446). Agents have no tool for it.

  | What happens | The mail |
  |---|---|
  | The sheet is shown | it names the agent and its service, and shows all that would go. Nothing is handed over yet |
  | Cancel | nothing is handed over |
  | **Put into the Input** | one paste into the agent's empty input, without Return. Sender, subject, date and text stand in a frame with a mark that is new each time |
  | The input is not empty, a question or a dialog is there, or somebody types there | nothing is handed over, and the sheet says so |
  | Another program or another agent is in that terminal since the sheet came up | the same: its service was not named |
  | The program does not take a paste as one piece | the same where the engine tells (cmds' own, in debug builds). libghostty does not: there the agent in front with its empty box, which takes pastes, is what counts |
  | A shell in front, an agent on a server or a local model, or one whose service cmds cannot name | not offered |
  | Characters nobody sees (the end of a paste, tags, zero width) | taken out |
  | `@` or `$` before a word | a space after it: an agent's input would take it for a file or a skill |
  | The account is removed while the sheet is up | the sheet goes |
- **What a person sees and does** has one rule each, with a test of its own. Who adds an action or a line adds a row.

  | Action | What it is given | When the pane shows another place by then |
  |---|---|---|
  | Open: the list, the mails of a conversation | the `MailConversation` it was drawn from, which carries its `Place` | refused with a line (`isIn`) |
  | Load Pictures | the conversation of the opened mail | the same |
  | Reply, Reply to All, Forward | the opened mail the button stood at | nothing |
  | A row | its identity is place and number (`MailConversation.ID`) | it is another row |
  | Mark as Read or Unread, Flag, Remove Flag (`MailModel.mark`) | the conversation of that row, as it was drawn; beside an open mail a conversation of that mail alone | refused with a line |
  | Archive, Move to Trash, Move to, the Delete key (`MailModel.move`) | the same, and the folder | the same |
  | Another folder | a folder of the account shown | nothing |

  | What is seen | Rule |
  |---|---|
  | Who sent it | the address has a line of its own, cut in the middle; a name with an at sign is not shown, a long or blank one is shortened (`MailAddress.shownName`) |
  | The text | only `multipart/alternative` chooses; all other texts stand on the page in their order (`MailPart.content`) |
  | What is missing | a line above the mail (`isIncomplete`) |
  | Who else got it | To and Cc, 20 of each; the rest is counted |
  | The answer of a search | the newest 200; a line says so when there are more |
  | A link | its real address, in the question before it opens |

- **Moving mails** (#1472, `MailMoves`): Undo never undoes anything at the server, because a move waits 6 seconds on the Mac before the server hears of
  it. No path deletes a mail for good: without `MOVE`, `IMAPClient.move` copies, then expunges only what it copied. A test per row, in
  `MailMovesTests` and `MailBoxTests`.

  | In the 6 seconds | The move |
  |---|---|
  | Undo | dropped; the button names the move it stands beside, so that it never stops a later one |
  | Another move | the first goes at once, the second waits |
  | Another folder or account is chosen | goes at once; the folder is left when the server answered, after 5 s at most (`finishMoves`) |
  | The pane is closed, its account is removed, cmds quits | dropped: the mails stay where they are |
  | The connection is lost | refused when its time comes, if it is not back. Without numbers for good, refused also when it is: there a `Place` ends with its connection, also for a mail that was open before |

  | What comes back | What is shown |
  |---|---|
  | Moved | gone from the list, also from one that was read before |
  | The server refuses | in the list again, with the server's words |
  | No clear answer: the connection ended, or one part of a long conversation moved and the next did not (`perhapsMoved`) | not tried again; the folder is read again and shows what is true |
  | Copied, but not taken out (`inBothFolders`) | the mail is in both folders, and a line says so. The mark `\Deleted` is taken off the one here, so that no other program deletes it later |
  | The server has neither `MOVE` nor `UIDPLUS`, or the folder is read-only (`canMove`) | moving is not offered |
  | Marks in the answer of a search | follow the list and what was opened there |
- **An open mail without its text** (`MailOpening`): the pane asks again by itself when the folder becomes ready again (`Snapshot.round`), three
  times more at most; Try Again starts the count anew. Each row has a test. Where a server's numbers are not for good, the open mail closes
  when the folder becomes ready again: its number may be another mail's by then.

  | The open mail | Connecting | Offline | Ready again |
  |---|---|---|---|
  | On its way | spinner | spinner, until the request fails | spinner |
  | Lost, timed out, or the server hung up; also chosen before the connection stood | spinner; after three times why, Try Again | why, Try Again | asked for; after three times only with Try Again |
  | Refused, or not understood | why, Try Again | why, Try Again | why, Try Again |
  | Gone at the server | why | why | why |

- **Opened mails that the server does not know as read** (`MailMarks`), opened from what is kept without a connection: marked when their folder is
  ready again, also when another mail is open by then, three times more at most. Forgotten where the folder is read-only, and when the pane
  closes. Where the server gives no `UIDVALIDITY`, neither a mail nor a mark is asked for again by itself, and a mail opened before the
  folder is ready is not marked: the same number may be another mail on the next connection. Whether a folder is read-only counts only while the state is `.ready`; before, it is what the last folder was.
- **The session file** holds a mail pane as a browser pane without a page, and its account's id and folder in `paneMails`: an older cmds
  can read the session.

- **What comes is a stranger's.** `MailPart`, `MailHeaders`, `MailText` and `IMAPValue` never fail and never trap: what cannot be
  read stays as bytes or replacement characters. Depth (20 parts, 50 lists), number (1,000 parts), header size (512 KB), line (8 MB)
  and answer (60 MB) have limits, and no input may need time that grows with the square of its length; the tests time that and
  feed random bytes. Names of senders and files lose control characters and marks that turn the text's direction.
- **What goes out cannot carry more than was meant.** `MailMessage` refuses line breaks in header values and addresses with other
  than plain characters; `IMAPClient.string` sends texts quoted or as counted bytes; `SMTPClient.stuffed` ends every line with
  CR LF, so that no text can end the mail (SMTP smuggling). Bcc is only in the envelope.
- **`MailConnection` is encrypted before anyone gets it.** For STARTTLS a framer under TLS (`SMTPStart`) has the short talk before
  it, and an answer that brings more than its line ends the connection. The Mac checks the certificate; there is no way around it.
  Network.framework, because a `URLSessionStreamTask` whose certificate is refused after STARTTLS never comes back.
- **`IMAPClient`** has one command at a time (`MailGate`), names messages by UID, and is of no more use after a lost connection, a
  time-out or an answer that breaks the protocol. One command may bring 100 MB and take 30 minutes at most. Work on messages names the
  `Folder` that `open` gave; when another one is open meanwhile, nothing is sent. The server tells of a change once, in the middle of
  whatever it is asked, so it is kept until `waitForChange` tells it; a wait ends at once when someone else wants the connection.
  A task cancelled before its turn leaves the connection as it is; one cancelled in the middle of a command ends it.
  Without `MOVE` it copies and then deletes only the same UIDs (`UIDPLUS`); without both it refuses, because a plain `EXPUNGE`
  deletes what other programs marked.
- **`SMTPClient`** sends to all recipients or to none. The end mark goes out by itself: a connection lost before it is `lost`, one
  lost after it `perhapsSent`, which is never sent again unasked.
- **Accounts** are in `mail-accounts.json` of the support folder, their passwords in the login Keychain (`MailAccountStore`), apart for
  each support folder. A password is kept with the servers and the name it was given for (`MailSecret`): another program that changes the
  file cannot send it elsewhere. `MailAccountCheck` says which step failed, with one try for each password.

## Keeping the Mac awake

What the user sees: [guide/workspaces-and-panes.md](../guide/workspaces-and-panes.md#keeping-the-mac-awake).

`App/Sources/App/KeepAwake.swift` (`KeepAwakeManager`); command strings, `pmset -g` parsing and the lid state machine
in `CmdsCore/KeepAwake.swift` (`SleepDisabledCommand`, `LidSleepController`, unit-tested with a fake `pmset`).

- **Idle sleep (automatic, no admin)**: while cmds runs it holds an IOKit `PreventUserIdleSystemSleep` assertion named
  "cmds: keeping AI agent sessions running" (cmds › Prevent Idle Sleep, default on; `UserDefaults`
  `KeepAwakePreventIdleSleep`). cmds › Keep Display Awake (default off, `KeepAwakeKeepDisplayOn`) adds
  `PreventUserIdleDisplaySleep`. Assertions belong to the process, so they end when cmds quits, crashes or is killed.
  Check with `pmset -g assertions`. **They do not prevent sleep when the lid is closed.**
- **Scheduled runs (#498, no admin)**: with Prevent Idle Sleep off, `ScheduleRunner+KeepAwake.swift` asks
  `KeepAwakeManager.holdForSchedules` for one more `PreventUserIdleSystemSleep` assertion, named
  `cmds: scheduled run "NAME" at HH:MM` (or `… in progress`), from `ScheduleKeepAwake.lead` (10 minutes) before an
  enabled schedule's firing until it is handled and while runs are in progress (`ScheduleKeepAwake.decide`, unit-tested;
  a timer re-decides at the next firing minus the lead). Settings › Agents › Keep the Mac awake for scheduled runs
  (`ScheduleKeepAwake`, default on). `cmds stats` says "idle sleep blocked for a scheduled run".
- **Waking a sleeping Mac (opt-in, #498)**: `IOPMSchedulePowerEvent` needs root, so it is done by a privileged helper,
  `cmds.app/Contents/MacOS/cmds-wake-helper` (target `cmds-wake-helper`, `App/WakeHelper/main.swift`), registered as
  an `SMAppService` daemon (`Contents/Library/LaunchDaemons/<app id>.wakehelper.plist`, written by a build phase) only
  when the user turns on Settings › Agents › Wake the Mac for scheduled runs (`WakeHelper`); macOS then needs the
  user's approval in System Settings › Login Items & Extensions. launchd starts it on demand; it exits a minute after
  the last connection. Its whole interface (`WakeHelperProtocol`, `App/WakeHelperShared`) is `replaceWakes(seconds)`
  and `scheduledWakes`: it keeps only `kIOPMAutoWake` events tagged with its label and the caller's uid
  (`<label>.uid<N>`: the daemon is shared by every account, one user's cmds cannot touch another's wakes), cancels
  only its own, schedules nothing after a failed cancel, and refuses more than 20 times, times less than a minute
  ahead, less than 15 minutes apart or beyond 8 days (`WakePolicy.validate`, the same file compiled into the helper;
  unit-tested), with at most 60 wakes for all users and 8 connections. Both sides check the other's code signature
  over XPC (`setConnectionCodeSigningRequirement` / `setCodeSigningRequirement`, also per connection): anchor apple
  generic, the same team as their own signature, the exact identifier (`<app id>` ⇄ `<app id>.wakehelper`) and, in
  Release builds, a Developer ID certificate, so the bundled CLI, other processes, Apple Development builds and the
  Debug build (`tokyo.n-n.cmds.dev`) cannot use the release helper. Turning the setting off clears the wakes first and
  stays on if the helper does not confirm (nothing could clear them once it is removed). `ScheduleRunner.updateKeepAwake` sends `WakePolicy.wakeTimes` (each enabled
  schedule's next firing minus 2 minutes, at most 20) when they change; `applicationWillTerminate` clears them; an
  isolated instance never registers or connects.
- **Lid closed (opt-in, needs an administrator)**: macOS has no unprivileged API against clamshell sleep. cmds › Keep
  Awake With Lid Closed… shows a warning, then runs `/usr/bin/pmset -a disablesleep 1` through
  `do shell script … with administrator privileges` in `/usr/bin/osascript` (`CmdsCore/AdministratorScript.swift`, #1360): macOS
  shows its own password dialog, cmds never sees the password, only ever runs these two fixed commands (turning it on first checks with `kill -0` that the cmds that asked still runs, as the dialog outlives a crash), and goes on while the
  dialog is open. One change at a time. cmds quit while the dialog that turns it on is open closes the dialog and leaves the marker
  below, as the command may have started just before; while the dialog that restores is open, it waits for its end. Unchecking it (or clicking the footer indicator)
  runs `/usr/bin/pmset -a disablesleep 0`; so does quitting cmds (one more dialog: before the sign-ins are copied, in `applicationShouldTerminate`, else last, in `applicationWillTerminate`). The
  setting is system-wide (`pmset -g` shows `SleepDisabled 1`) and is not tied to the cmds process.
  - cmds only turns `SleepDisabled` off again if it turned it on itself: it writes `lid-sleep-disabled.json` in the
    support directory *before* the dialog and removes it only after sleep is restored. If `SleepDisabled` was already
    on (another tool, or the user), the menu item shows a mixed state and cmds leaves it alone.
  - Next launch with the marker still there (crash, force quit, cancelled dialog at quit): if `SleepDisabled` is still
    1, an alert offers "Restore Sleep" (one dialog); if it is already 0, the marker is just removed.
  - Switching to battery while cmds keeps a closed Mac awake: a notification and an alert offer to turn it off.
    cmds cannot turn it off without the password, and nothing reacts to a low battery with the lid closed (no root
    helper; a closed Mac shows no dialogs) — macOS still sleeps/shuts down at its critical battery level.
  - **Caveat**: if cmds crashes or is killed, the lid keeps not sleeping the Mac until cmds starts again (and the
    user restores) or the user runs `sudo pmset -a disablesleep 0`. A closed laptop that never sleeps keeps running in
    a bag: it can overheat and drain the battery.
  - Status: the sidebar footer shows "Awake (lid closed OK)" (yellow, a moon icon in the compact rail) whenever
    `SleepDisabled` is 1; `cmds stats` has an `awake` line, `system.stats` a `keepAwake` object. `pmset -g` is re-read
    every 60 s (unprivileged).
  - Isolated instances (`CMDS_SUPPORT_DIR`) hold the idle assertion (settings in memory only) but never prompt or run
    `pmset` with privileges; the lid menu item is disabled.

## Loops, repeats and limits

Everything in cmds that acts on its own (reloads, types into a pane, retries) can set itself off again: the reload makes
the server write a file, the file reloads the page (#1209). So the design of each such thing answers four questions,
and a change that adds one adds it to the table:

1. **Trigger**: what starts it, and can its own effect be that trigger?
2. **Stop**: what ends it with nobody at the Mac? "It calms down when the cause is gone" is not a stop.
3. **Re-entrancy**: what happens when the trigger comes again while it runs: one pending run, never a second one.
4. **Limit**: how many times in a row at most, whatever the cause. A rate ("once in 2 hours", "3 an hour") is not a
   limit: it only makes an endless loop slow. The count goes back to zero only on proof that the cause is gone or that
   a person acted, not because time passed or the action ran.

At the limit the thing stops and says so where a person looks (the toolbar, the frame's label, the team board), and
goes on by itself when question 4's proof comes. The rule is a pure type in CmdsCore with a test that plays the endless
case (a log written by every reload, a context that never falls) and fails when the count has no bound.

| What repeats | Trigger | Stop and limit | Again after |
|---|---|---|---|
| Reload on file changes (`ReloadGuard`) | a counted change in the watched folder; one reload pending (`WatchDebounce`) | 5 reloads in a row, each less than 2 s after the last; 30 in 10 minutes; 100 with nobody at the Mac and no agent using the pane. A reload 10 s after the last change, twice at most | a change more than 2 s after the last reload; room in the 10 minutes; keyboard, pointer or (by an agent) the pane used; or the watch set again |
| Responsive view: a frame's URL loaded in the others (`FrameBounce`) | a URL change in a frame that is not loading or settling | 3 changes that come from another frame than the one before, or 100 in all | the first change after a click, scroll or key in the pane, or a page opened by the pane |
| Reload after a web process ended (`CrashReloads`) | the crash callback, for each web view on its own | once in 60 s, 3 in a row, then a notice (a responsive frame: its label; a pop-up stays blank) | Reload on the notice, an address opened, or an hour since the last reload |
| Looking for the form an agent wants to sign in with (`BrowserPane.signInButton`, #1348) | an agent's `browser_sign_in`, before the person is asked; it only reads the page | a look every 0.3 s until the form and its button are there, 1.5 s for a form without a button, 5 s in all; then the agent is told why not | the agent's next call |
| Waiting for the load a sent form asks for (`BrowserPane.agentSignIn`) | a sign-in a person allowed, once its form was sent | once, 0.05 s | as below: one sign-in per pane |
| cmds' own page that answers "Confirm your password" (`StandingSignInPage`, #1342) | an agent's or a script's request that an entry of `StandingSignIns` covers, or the person's Confirm Password Without Asking… (which only looks) | a look every 0.2 s: 12 s for the form, 45 s with what follows the sending (the allowed address is opened anew, 3 times at most, to see that it stopped asking); one per account, a second request is refused | noted as tried before the password is filled in. One try that does not get through, or three in a row of which it is not known, stops the entry until a person resumes it; at most one in 10 minutes per account, in an hour when it is not known whether the last one got through (`StandingSignIn.entry`), and a page that was only looked at is not opened again for 15 s |
| Looking whether a password an agent's sign-in filled in is gone (`BrowserPasswords.clearPassword`, #1343) | a sign-in a person allowed; one per pane, a second is refused | the page moved on, or the field was gone for 3 s; after 10 s the field is emptied. The script's own watch for a form drawn again ends after 60 s, 20 times, the person's next key or with the page | the next sign-in a person allows |
| Windows, panes and tabs a page opens, and links it follows to other apps (`PageWindowGuard`) | the page asks for one; the one opened may ask again when it loads | 10 in a row, counted for a page and everything opened from it, then a notice and a console line | a click or key in one of these pages, an address typed, or an agent's `browser.click`, `browser.upload` or `browser.navigate` |
| Assistant's microphone (`AssistantListening.Restarts`) | the audio engine stopped as its device changed or gave nothing for 4 s, or another microphone chosen; the start may change it again | 5 in 10 s, 10 in a row less than a minute apart; the assistant then pauses, Settings › Assistant says why | a new start (Resume), or a minute without a stop |
| Waiting for the microphone's input (`AssistantMicrophone.prepare`) | a start of the assistant's microphone, on its own queue | a look every 0.1 s for 2 s (three at least), or until it is stopped; then the start fails and the assistant pauses | the next start |
| Pages of an S3 listing (`S3Pages`) | the server says there is more | the same continuation token twice, or 1000 empty pages in a row, is an error | the next listing |
| Automatic compaction (`ContextWatch`) | the context figure at the threshold, agent idle 5 minutes | 3 tries, 30 minutes apart, 2 hours after one that ran | the pane's own agent reports a figure more than 10 points below the threshold |
| Carry on after API and network errors (`Recovery`) | the error on screen for 3 minutes | 3 lines an hour, 6 in a row | 30 minutes idle with the input box on screen and no error, or a person typing in the pane |
| Operations view (`OperationsPart`, #1488) | the view is shown and its window seen | a look every 3 s, and one 0.3 s after the workspaces changed (one pending); none while hidden or covered | the view shown again, or its window seen again |
| Chat table drawn for its width (`ChatTableWidth`) | the text's width, which its own height changes through a scroll bar that takes room | no limit needed: it is drawn again for a wider place only from 24 points on, more than a scroll bar takes | — |
| Queued lines (`PaneQueue`) | the agent free | typed once; `enteredAt` is saved before Return, so a line is never typed after a restart too; confirmation gives up after 20 s. The screen is read every 0.3 s, every 2 s while something stays in the way (`PaneLooks`, #1264). While macOS is late to tell what runs there: every 2 s, between paste and Return for up to 60 s (`lateWait`, #1311) | — |
| Told to go on after a restart (`RestartNotes`) | cmds starts and the agent or its jobs were cut off | 3 restarts in a row (saved with the session), then a notification | the agent worked and is idle, an hour or more after it was told |
| Account switch (`ClaudeAccountSwitchTiming`) | the limit, or a person | 3 double Ctrl-Cs; 10 minutes with another program in front; while macOS is late to tell whether Claude Code quit, a look every 2 s and up to 60 s more (`lateWait`, #1312) | a new switch |
| Shell started again under a cut-off agent (`ShellRestart`, `ShellRestartCount`) | the shell ended while its agent ran | once in 60 s (sooner: the pane closes); the agent is resumed by itself 3 times in a row, then only offered, with a notification | an hour without a restart, or a person resumes it |
| Limit message on screen (`SeenLimitLines`) | the scan of the screen: records the limit, offers or makes the account switch | once for each line: it is new again only when its limit is over and one more of it appears while the agent works; in a resumed session that has not worked, only the line of the limit the account still has; not looked at while the view is scrolled up | the next limit |
| Automatic account switch | a limit just hit | no count: a limited account is left out until its reset, so at most one switch for each other account until then; with none left, an offer | a limit's reset |
| Command of `cmds run` (`ChildRun`) | a person or an agent runs it | the command's own end; `--timeout`, then 5 s to clean up; more than 1 GB of output. Its size is looked at every 0.25 s until then | started anew only by whoever runs it |
| Schedule at a limit's reset (`ScheduleCalendar`) | the reset of a recorded limit | one run for each reset (a repeating one: the resets after the last one handled); its own work may use the limit up again, as with any schedule that repeats: it ends with the schedule's end date or by turning it off | the next reset |
| Bar and notification for text that waits for an input box (`InputBoxWait`) | each look of the queue and of a run that waits | one notification for each wait; coming and going of the box or of the text is no new wait | text typed into the pane, or 12 hours without such a wait |
| Stall notice (`StallNotice`) | a pane found stalled, once a minute | no count: one waiting line for each stall and 10 in all, told again after an hour at the earliest (a full context only once; an idle agent too, unless asked for) | the stall is over |
| Deleted file in a preview (`FileWatcher`) | the file is gone | no count: a look at the path, one pending, until it can be opened or the pane closes; loaded again at the deletion, when it can be opened, and once when it is there but cannot be read | — |
| `git` and `gh` in the sidebar | the metadata scan, for folders on show | no count: `git` every 15 s for a folder, 5 minutes after one that did not answer; `gh` every 2 minutes for a branch, 10 after a failure, 2 at a time; both only read, and give up after 2 and 15 s | — |
| Schedules | the schedule's time (see [Schedules](#schedules)) | one run; typed once, Return once; while macOS is late to tell what runs in the pane, a look every 2 s for up to 60 s (`lateWait`, #1311) | the next time |
| GPU frame of the own terminal engine (`VTScreenRenderer`) | a frame that could not be drawn | 5 more tries, 100 ms apart | the next change to draw |
| Lock at a password prompt, own terminal engine (`VTScreenRenderer.watchPrompt`) | an image shown while the program hides what is typed | no count: a look every 200 ms, one pending at a time; ends when the program shows its keys again, the images are released or the pane is gone. It only reads the terminal's mode, and draws once at the end | the next such image |
| Animation of an image, own terminal engine (`VTScreenRenderer.play`) | an image shown with an animation in the viewport that has a next frame | no count: as long as the program said (for ever, if it said so), 120 frames a second at most, one pending at a time; ends when the animation is over, stopped, deleted or scrolled away, with the images (a pane nobody sees) or the pane | the next image that shows it |
| End of a program, own terminal engine (`VTSession.exitTold`) | macOS told the end before the program can be reaped | no count: asked again after 5 ms, the wait doubling to 0.5 s, one pending at a time; ends when it is reaped (an ending program normally waits only for its output to be read; output held with Ctrl-S holds it too), when something else reaped it, or with the session | — |
| Requested resume of an agent (`PaneReadiness.resumeLookInterval`) | a resume asked for (by a person, the API, Resume Always or an account switch) in a pane that is not at a prompt yet | no count: a look every 0.4 s, every 2 s after the first minute, one pending; it only reads, and the command is typed once. Ends at the prompt, when an agent runs, or when a person dismisses it or closes the pane. At launch two agents start at a time (`ResumeTurns`, #1357): a pane that waits for its turn is not looked at; a place comes back at the agent's first report or after 20 s | — |
| Resume that was typed (`ResumeWatch`, #1345) | the resumed Claude Code has not reported yet: it may ask whether to trust the folder, or have ended | a look every second, every 5 s after the first minute, one pending; for an hour at most. It only reads the screen and what runs in front; the person is told once, and the session is offered again, never typed again by itself | the next resume |
| SSH host that does not answer (`SSHAnswerWatch`) | Return in a connected SSH pane | no count: a look every second; it only reads. Ends when the screen changes or `ssh` ends | the next Return |
| Energy saver shutting down an idle device (`FailedShutdowns`) | 20 minutes without use | 3 shutdowns that failed in a row, 20 minutes apart; the device then stays on, as the device list shows (each failure is in the log) | a device command that uses it |
| Device live view | a capture that failed | 5 in a row, or the device stopped | Resume, or the file opened again |
| Update check (`Updater`) | a background check that failed without a network | 8, 15 minutes apart | the next daily check |
| Phone chat waiting for the Mac's answer (`ChatStore.action`) | a message, a pick, an own answer or Stop sent; one wait for each | gives up once after 30 s; later only while pieces of a file come from the Mac (30 s after the last one), or 5 s after the app was suspended. It sends nothing again; ends with the answer, a new connection or the giving up | the person sends again |
| Relay, Bluetooth, phone connection | the connection lost, or advertising failed | no count: the wait grows to 5 minutes, 30 minutes, 30 s | connected (relay, phone: for 60 s) |
| Mail pane: connecting again, and asking a server that does not tell by itself (`MailBox`) | the connection lost; no IDLE at the server | no count: the wait grows from 5 s to 15 minutes; asked every 5 minutes. Opening a mail, a search or a mark ends the pause only when it loses the connection under way; Refresh, Try Again, another folder and older mails always end it. A refused sign-in, an invalid certificate and a Keychain that does not answer end it, and so does the pane's end | the wait is at 5 s again after a connection that held for a minute; after an end, Refresh in the pane |
| Mail pane: asking again for the open mail, or for its mark as read (`MailOpening`, `MailMarks`) | the connection ended while it was asked for, or, for a mark, another folder was opened before it arrived | three times after the first, one for each time the folder is ready again | Try Again, or opening the mail anew |
| Mail pane: the answer to a move before the folder is left (`MailModel.finishMoves`) | another folder or account chosen while a move is on its way | a look every 50 ms, for 5 s at most; then the folder is left without the answer | the next choice |
| Mail pane: ending a wait for changes that is in the way (`IMAPClient.makeRoom`) | a mail, a mark or a search wants the connection while it waits | one shot: a wait that has not ended 60 s after the server was told ends with the connection | the wait came to its end |
| Phone asking for earlier output (`CompanionClient.historyWaits`) | a request without an answer | no count: the wait grows from 3 s (Bluetooth: 10 s) to 60 s | an answer, a new connection, or the pane shown again |
| Claude Code brought back after Ctrl-Z in a pane of **Carry On Anew…** (`SessionCarryOn.command`, in the pane's shell) | Claude Code stopped itself | no count: one `fg` for each stop; ends when nothing is stopped, or when `fg` cannot | the next Ctrl-Z |
| Quit: the waits for the second copy of sign-ins (`SessionCookies.copyAgainAfterDialog`, #1463) | a logout or shutdown at which the administrator dialog was due | two run loops, 3 s for a first copy still being written and 30 s for the second; in between 1 s of pause | never: cmds ends |

Where a count alone does not end it, on purpose: with somebody at the Mac, reloads go on at 3 a minute at most (cmds
cannot tell the server's writes from an editor's), a page that crashes less than once an hour is loaded again each time, a
microphone that stops less than once a minute is started again, so is an agent told whose jobs restart cmds more than an hour later, and one resumed whose shell is cut off less than once an hour. The last two rows have a growing wait instead of a limit, as trying again costs nothing and is what the user wants while
the other side is away. The counts live in memory, except those of the queue and the restarts.

`scripts/ci/repeats_check.py` compares `scripts/ci/repeats.tsv`, not this table, with the code on every pull request ([ci.md](ci.md#loops)).

#### What the official documentation says

Read on 2026-12-23 for #1209. "Not stated" means not found on the pages named.

| Subject | Stated | Not stated, so cmds' own rule |
|---|---|---|
| [`webViewWebContentProcessDidTerminate`](https://developer.apple.com/documentation/webkit/wknavigationdelegate/webviewwebcontentprocessdidterminate(_:)) | WebKit calls it when the process ends "for any reason" | whether to reload, or how often |
| [`kFSEventStreamCreateFlagIgnoreSelf`](https://developer.apple.com/documentation/coreservices/1455376-fseventstreamcreateflags/kfseventstreamcreateflagignoreself) and `MarkSelf` (`FSEvents.h`) | leave out, or mark, the events of the *current process* | how to tell another process's writes: the server's are not covered, so the flags cannot end this loop |
| [`NSView.layout()`](https://developer.apple.com/documentation/appkit/nsview/layout()) | a view may not invalidate the layout of its superview or of views outside its hierarchy during layout | a change made after the pass, as the chat table's, is allowed, and nothing ends it when it changes its own cause |
| [`autohidesScrollers`](https://developer.apple.com/documentation/appkit/nsscrollview/autohidesscrollers) | a scroller not needed is removed "to leave more room for the content"; overlay scrollers ignore it | content whose height depends on that room |
| [Claude Code: compaction](https://code.claude.com/docs/en/model-config#set-the-auto-compact-window), [idle compaction](https://code.claude.com/docs/en/settings-reference#idlecompaction), [thrashing](https://code.claude.com/docs/en/troubleshooting#auto-compaction-stops-with-a-thrashing-error) | it compacts itself (current 1M models near 400K tokens; idle for about an hour from 200K on, with the one-hour cache) and stops with an error when the context refills several times in a row | another program typing `/compact`; its count is cmds' |
| [Codex: configuration](https://developers.openai.com/codex/config-reference) | `model_auto_compact_token_limit` compacts by itself ("unset uses model defaults"); after a turn only with `model_post_turn_compact_threshold_percent` set | as above; the defaults themselves |
| [Claude Code: retries](https://code.claude.com/docs/en/errors#automatic-retries) | transient failures: up to 10 tries with a growing wait before the error is shown (some, such as certificate errors, are not retried); `CLAUDE_CODE_RETRY_WATCHDOG` keeps retrying 429 and 529 in unattended sessions; the `StopFailure` hook says that a turn ended by an API error | going on after that error: `Recovery` starts only once Claude Code has given up |
| [Claude Code: Stop hooks](https://code.claude.com/docs/en/hooks#stop) | a hook may keep a turn going at most 8 times in a row (`CLAUDE_CODE_STOP_HOOK_BLOCK_CAP`, 0: no cap); the count starts again when Claude calls a tool, so it is no limit for a whole session | — (cmds' hooks do not block a stop) |

A loop spread over many turns of the main run loop does not trip the hang watchdog ([Hangs](#hangs)). To look for one:
count what repeats (`debug.perf` in DEBUG builds, the server's log for page loads) in an instance where nothing should
happen.

## Socket API and CLI

`App/Sources/API/APIServer.swift` maps JSON-lines requests on `cmds.sock` onto `AppController`; the `cmds` CLI
(`Packages/CmdsCore/Sources/cmds-cli`) is a thin client. Methods, events and types:
[reference/api.md](../reference/api.md); commands: [reference/cli.md](../reference/cli.md). SSH panes get a
restricted per-pane socket ([ssh.md](ssh.md)).

### Hangs

Everything the user and the API do waits on the main thread, and a hang leaves no crash report. `HangWatchdog`
(`App/Sources/App/HangWatchdog.swift`, rules in CmdsCore `HangWatchdogPolicy`) posts a beat to the main queue every
second from a background queue:

- After 5 s without the beat, `system.ping` is answered from the socket's thread as busy (`cmds ping` says "running
  but not responding"), so scripts and agents can tell a hung cmds from one that is not running.
- After 5 s, `/usr/bin/sample` records every thread for 3 s into `<support dir>/hangs/stall-YYYYMMDD-HHMMSS.txt` (0600; once per
  hang, at most every 10 minutes). When the hang lasts 30 s, that file becomes `hang-….txt`; a hang without one is sampled then.
  The newest 5 of each kind are kept, so short stalls never push out a hang, and `cmds doctor` tells only of hangs.
- Observers of the main run loop time each of its passes, in release builds too (`MainThreadStalls`, #1353). One of 0.5 s or
  more gets a line in `hangs/hangs.log` when it is over: when it started, its length, the named work that took at least half of
  it (`PerfProbe.measure`, `HangWatchdog.work`; else `-`), whether cmds was in front, the number of panes with an agent and the
  load of the Mac. Each hour with cmds in front gets one line with the number of stalls, those of 2 s or more and the longest,
  to compare versions. The names are `StaticString`s: a title, path, command or text of a pane cannot get in. Over 1 MB the
  oldest lines go.
- A wait that runs the run loop itself (a dialog, `Process.waitUntilExit` on the main thread) is not noted.
- Not while the administrator password dialog that puts sleep back at quit waits for an answer (`KeepAwakeManager.stop`; every
  other administrator dialog leaves the main thread free):
  `whileWaitingForPerson`. `system.ping` still answers busy then, with `waitingForPerson: true`. (A hang of 0.69.0 at
  quit was this dialog left unanswered.)

Look at the main thread (`com.apple.main-thread`) in the sample to see what it waited on. Release builds are
stripped: cmds' own frames read `???  (in cmds)` unless the build's dSYM is around. Every release keeps its dSYMs in
`build/dsyms/<version>/` (`scripts/release/keep-dsyms.sh`, #714); `sample` finds them through Spotlight (not the packed ones of older versions, `build/dsyms/<version>.tar.zst`), and
`python3 scripts/symbolicate-hang.py <report>` names the frames left over. Builds released before 0.76.0 have no kept
dSYM. To try it,
`debug.block_main {seconds}` holds the main thread of a DEBUG build.

On a Mac under heavy load macOS once took 45 seconds to answer a `sysctl` about another program (#1291), most likely the one
for its process record. Every such question `PaneProcessProbe` asks on the main thread now has a limit of half a second
(`BoundedRead`; until the answer is there, the same question is late at once and others get 50 ms):

| Question | Asked for | Read by |
|---|---|---|
| Arguments and environment (`KERN_PROCARGS2`), from the program's memory, which may be swapped out | Which agent a program is, its account, its background commands | `startData` |
| Process record (`KERN_PROC_PID`), also of another user's program | `login`, which starts a terminal's shell and runs as root | `ProcessRecords.program` (CmdsCore, #1301) |
| The records of one terminal (`KERN_PROC_TTY`), one question instead of one for each program on the Mac | An agent behind a shell | `ProcessRecords.onTerminal` |

Arguments that came within 5 ms in the last 2 seconds are asked for on the main thread itself, without that limit (handing
every such question to another thread cost CPU); only that they were prompt is remembered, never the answer. Records always
have the limit. `proc_pidinfo`,
`proc_pidpath` and `proc_listchildpids` have no limit: they are system calls of their own, not `sysctl`, copy what the
kernel holds about the program without reading its memory, and were never seen late; they are asked on every report of an agent.

Late is not "no agent": the foreground is `.unknown`, cmds types nothing by itself, closing the pane asks first when the
arguments are late (a pane started with a command asks only for an agent that reports), and an account switch waits; a pane whose agent last reported as Claude Code still moves to the other account with the rest. A report whose
sender cannot be placed in time counts as not the pane's own; text sent into a pane that shows a question is refused then
(`late`), since it may come from an agent. A schedule run, and a queued line between its paste and Return, look again for up
to a minute (`ScheduleRunTiming.lateWait`, timed by `LateSpell` from the first late look, #1311); after that the usual
rules decide, and nothing is typed on a late look. A queued line that is not pasted yet stays in its queue. An
account switch that is quitting Claude Code neither presses Ctrl-C nor gives up during such a minute, and `cmds team answer`
waits out three late looks in all, 2 s each (#1312). What cmds does for a new agent process is read on another
queue, and so are the options for resuming a session (`readLaunchFlags`); there an answer takes as long as macOS does.
In a DEBUG build `CMDS_DEBUG_SLOW_ARGUMENTS=bash:20` makes macOS seem to take 20 s for the arguments of every `bash`, and
`CMDS_DEBUG_SLOW_RECORDS=FILE` as many seconds as the file says for every process record, while the file is there.

## iOS companion sync

The Mac runs a WebSocket server over TLS 1.3 (Network.framework) advertised as `_cmds._tcp`, presenting its own
self-signed certificate (ECDSA P-256 key in the login keychain). Pairing: "Pair iPhone/iPad…" shows a QR code with the
certificate fingerprint and a 6-digit code; the phone pins the fingerprint (from the QR code, or after the user compared
a short fingerprint) before it sends the code, and afterwards accepts only that certificate. Messages are JSON
(`CmdsCore/Sync`). The Mac pushes workspace snapshots and per-pane screen text (only changed panes, ~10 Hz); the phone
sends `input` (text/keys) and `select`/`focus` commands. The same TLS session can also run over Bluetooth LE or
through an SSH relay host. Protocol, pairing and threat model: [sync-protocol.md](sync-protocol.md).
Where the system wants it, the app asks for the person's age range at launch: [age-signal.md](age-signal.md).

**Browser panes on the phone** (`iOS/Sources/Views/BrowserPaneView.swift`, `WebPageView.swift`; URL check in
`CmdsCore` `BrowserPaneURL`; #154, #480): the phone loads the Mac pane's URL in its own `WKWebView`; it never gets the
Mac's cookies, and the Mac pane does not follow what the phone does. Pages only the Mac can reach (`localhost`,
files) are pictures the Mac takes (`PageSnapshotView`). The rules:

- **One data store for the app's run.** Every browser pane's web view uses `WebPageView.dataStore`, a single
  `WKWebsiteDataStore.nonPersistent()`: a sign-in made on the phone stays while the user switches panes or
  workspaces (SwiftUI rebuilds the view each time, and a store per view lost it, so the pane opened on the
  sign-in page again), and nothing a page leaves outlives the app. Rendered previews (`.html`) keep a store of
  their own and never see those sign-ins.
- **The Mac's URL is loaded when it changes; Reload reloads the page shown.** `updateUIView` loads the content
  again only when the Mac pane's URL (or the HTML) changes; the Reload button calls `reload()` on the page the
  view shows, so a page reached after signing in is not replaced by the Mac's address (often the sign-in page).
- **New windows open in the same view.** The coordinator is the `WKUIDelegate`: `createWebViewWith` for a
  top-level request (`target=_blank`, `window.open`) loads it in this view and returns nil (the phone has no
  second window); without a UI delegate WebKit dropped those links.

## See also

- [ssh.md](ssh.md): SSH panes, the forwarded socket and its allowlist.
- [localization.md](localization.md): String Catalogs, language selection, what stays English.
- [testing.md](testing.md): unit tests, isolated instances, device tests.
- [release.md](release.md): versioning, signing, building a release.
