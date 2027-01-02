# Versioning, signing and release builds

> How versions are numbered, how the apps are signed (hardened runtime, entitlements), and how to cut a release:
> signed DMG with the notarized app, website, GitHub release; the companion's App Store builds.

## Versions

| What | Where | Current |
|---|---|---|
| App version (`CFBundleShortVersionString`) | `MARKETING_VERSION` in `project.yml`, shared by the Mac app and the companion | see `project.yml`; the companion in the App Store may be older |
| Build number (`CFBundleVersion`) | `CURRENT_PROJECT_VERSION` in `project.yml` | higher with every Mac release |
| Sync protocol | `SyncProtocol.version` (`CmdsCore/Sync/SyncProtocol.swift`); checked in `hello`, both sides must match ([sync-protocol.md](sync-protocol.md#versioning)) | 2 |
| `cmds-remote.sh` | `CMDS_REMOTE_VERSION` in `CmdsCore/RemoteHelperScript.swift` | 2 |
| Workspace export bundle | `WorkspaceBundle.currentVersion` (`CmdsCore/WorkspaceTransfer.swift`); newer bundles are refused | 1 |

`cmds identify` (`system.identify`) reports the running app's version and build. Changes are recorded in
[CHANGELOG.md](../../CHANGELOG.md) (Keep a Changelog). Mac releases are tagged `vX.Y.Z` (with a GitHub
release); an App Store build of the companion is tagged `ios-vX.Y.Z` on its version commit (no GitHub release).
Every issue gets a label: `enhancement`, `bug`, `documentation`, or `refactor` for the refactor issue that gates a
release.

Compatibility rules worth keeping:

- Sync: adding optional fields or message types is backward compatible (receivers ignore unknown keys/types and
  older phones get preview panes as browser panes); removing or changing fields requires a protocol version bump,
  which forces every phone to update.
- Socket API and CLI output are consumed by scripts and agents; keep methods and `--json` shapes stable, add instead
  of changing. A newer CLI talks to an older app where it can (`cmds export --legacy`).
- `session.json` must keep decoding sessions written by older builds (new fields are optional).

## Two lines until 1.0.0

0.192.0 is the last planned 0.x version for the Mac. Until 1.0.0 is published there are two lines:

| Branch | Takes | Published |
|---|---|---|
| `master` | Fixes for 0.x only, and what the website and the phone app need now | Yes, as 0.192.1 and so on, when a fix is urgent |
| `tenku` | Everything for 1.0.0: operations mode ([#1482](https://github.com/nntokyo/cmds/issues/1482)) and the new look ([#1494](https://github.com/nntokyo/cmds/issues/1494)) | No, not before 1.0.0 |

- Work for 1.0.0 starts on a branch from `tenku`, one issue each, and its pull request has `tenku` as its base. The checks and the
  review are the same as for `master`. `Closes #N` works only on the default branch: close the issue by hand after the merge.
- `tenku` is created from `master` right after the pull request that adds this section.
- A fix for 0.x goes to `master`. Then merge `master` into `tenku`, at the latest before the next pull request for 1.0.0. CI runs on
  every push to `tenku` too. Never merge
  `tenku` into `master` before 1.0.0, and do not copy single commits between them.
- Guide, reference, `[Unreleased]`, and the guide and privacy pages of the website for 1.0.0 change on `tenku`, so that the published documents describe the published version.
- For 1.0.0, `tenku` is merged into `master` with one pull request and then deleted. This section goes with it, and so do the links to it
  in `AGENTS.md` and the basic design, and `tenku` in `.github/workflows/ci.yml`, `ci.md` and `scripts/release/clean-up.py`.

Why not a hidden switch on `master`: the new look changes the whole window and cannot be hidden, and an urgent 0.x version would carry unfinished code.

## Signing

| Target | Debug | Release |
|---|---|---|
| `cmds` (Mac app) | Apple Development, team `LY354RVYHA` (N.N. LLC), hardened runtime off | Hardened runtime on, entitlements `App/cmds.entitlements`; Xcode signs with Apple Development, `scripts/release/build-dmg.sh` re-signs with Developer ID |
| `cmds-cli` | Ad-hoc (`-`), re-signed when embedded | Hardened runtime on; re-signed with Developer ID inside the app |
| `CmdsCompanion`, `CmdsDeviceDriver` (iOS) | Automatic signing, team `LY354RVYHA` | App Store distribution (automatic signing at export) |

A stable identity keeps the firewall allowance and notification permission across rebuilds. Debug builds of the
Mac app have their own bundle identifier, `tokyo.n-n.cmds.dev` (widget `tokyo.n-n.cmds.dev.widget`), name "cmds
Dev" and URL scheme `cmds-dev` (#236): macOS keys privacy grants (TCC), URL handlers, the default browser and
widgets by bundle identifier and keeps one code requirement per grant, so a development-signed build sharing
`tokyo.n-n.cmds` took the release's grants (Screen Recording …) away from it. Debug builds therefore get their own
privacy grants. They also keep their data in `~/Library/Application Support/cmds-dev` (#247): the build setting
`CMDS_SUPPORT_FOLDER` (`cmds` / `cmds-dev`) becomes the Info.plist key `CMDSSupportFolderName` of the app, the widget
and the bundled CLI, and the widget's read-only sandbox exception (`/Library/Application Support/$(CMDS_SUPPORT_FOLDER)/widget.json`,
expanded when signing). Debug builds and isolated instances also opt out of being reopened at login
(`disableRelaunchOnLogin`): after a restart macOS had reopened a Debug build without its `CMDS_SUPPORT_DIR`, and it
restored the release's workspaces and resumed its Claude sessions a second time. Release builds, and so every DMG,
keep `tokyo.n-n.cmds` / `tokyo.n-n.cmds.widget` (the App ID of the passkeys entitlement request, #162) and
`~/Library/Application Support/cmds`. To build with your own
Apple account, change `DEVELOPMENT_TEAM` for the three targets in `project.yml` (or pass `DEVELOPMENT_TEAM=<your
team>` to `xcodebuild`) and regenerate the project. The iOS bundle identifiers (`tokyo.n-n.cmds.companion`,
`tokyo.n-n.cmds.devicedriver`) belong to that team; with another team you may also need your own identifiers.

### Hardened runtime and entitlements

Notarization requires the hardened runtime. The Release configuration turns it on for the app and the CLI, and the
app carries `App/cmds.entitlements` in every configuration (without the hardened runtime, Debug builds ignore them).
cmds is not sandboxed. Tested with an isolated Release instance (hardened runtime, then re-signed by
`build-dmg.sh`): terminals render (libghostty/Metal, bundled terminfo), browser panes (WKWebView), Markdown/diff
previews, SSH panes, the CLI socket, agent hooks and the tiled view all work.

| Entitlement | Why |
|---|---|
| `com.apple.security.automation.apple-events` | `osascript` "with administrator privileges", started by cmds (Install Command Line Tool…, Keep Awake With Lid Closed), and `osascript` / Apple Events sent by programs in a terminal (macOS attributes them to cmds) |
| `com.apple.security.device.audio-input`, `…device.camera` | Programs in a terminal that record audio or use the camera; without them the hardened runtime refuses them before macOS can ask |
| `com.apple.security.personal-information.addressbook`, `…calendars`, `…location`, `…photos-library` | Same for terminal programs that read Contacts, Calendars, Location or Photos (each still asks the user) |

The set matches Ghostty.app's release entitlements; `project.yml` adds the matching usage strings
(`NSAppleEventsUsageDescription`, `NSMicrophoneUsageDescription`, … in `App/Resources/InfoPlist.xcstrings`).
Deliberately absent: `cs.allow-jit` / `cs.allow-unsigned-executable-memory` (libghostty has no JIT; WebKit's JIT runs
in its own WebContent process), `cs.disable-library-validation` (GhosttyKit is linked statically, no plug-ins),
`get-task-allow` (notarization rejects it; Xcode adds it to Apple Development builds, `build-dmg.sh` drops it), and
the sandbox keys for network and Bluetooth (not sandboxed: the `NSLocalNetworkUsageDescription`,
`NSBonjourServices` and `NSBluetoothAlwaysUsageDescription` strings are what macOS needs).

Not exercised under the hardened runtime yet: the administrator dialogs (Install Command Line Tool…, lid-closed
keep-awake), iOS sync over the network and Bluetooth (test instances run with sync disabled), and macOS
notifications. Check them on the signed build before publishing it.

## Releasing

### One-time setup (maintainer)

1. The **Developer ID Application: N.N. LLC. (LY354RVYHA)** certificate with its private key in the login keychain
   (`security find-identity -v -p codesigning`). If it is listed twice, pass the SHA-1 with `--identity`; codesign
   refuses an ambiguous name. The first `codesign` with this key may show a keychain prompt: choose **Always Allow**
   so later runs need no prompt.
2. A notarization profile in the keychain. Create an app-specific password at <https://account.apple.com> (Sign-In
   and Security › App-Specific Passwords), then run once, yourself:

   ```sh
   xcrun notarytool store-credentials cmds-notary --apple-id <Apple ID e-mail> --team-id LY354RVYHA
   ```

   `build-dmg.sh` only refers to the profile name; it never sees the password, and stops with this command when the
   profile is missing.
3. GhosttyKit built in the checkout with `scripts/build-ghostty.sh` (`vendor/GhosttyKit.xcframework` with cmds'
   libghostty patches, and `vendor/ghostty/zig-out/share`; README "Build from source"): without `zig-out/share` the
   app has no terminfo, shell integration or themes, as in 0.172.0 (#1315). Without them, a Release build, `build-dmg.sh`,
   `make-appcast.sh` and `deploy-site.sh` stop (`scripts/release/check-app-resources.sh`). In a new
   worktree, link both parts of the main checkout (`<main>`: its absolute path):
   `ln -sfn <main>/vendor/ghostty/macos/GhosttyKit.xcframework vendor/GhosttyKit.xcframework` and
   `mkdir -p vendor/ghostty/zig-out && ln -sfn <main>/vendor/ghostty/zig-out/share vendor/ghostty/zig-out/share`.

### Mac app

> Without a `cmds-notary` profile (0.1.0 and at least 0.171.2 to 0.176.0 were cut this way), notarize through the Xcode
> account instead:
> `xcodebuild archive -scheme CmdsApp -configuration Release -archivePath build/release/cmds.xcarchive`, then
> `xcodebuild -exportArchive` with ExportOptions `method=developer-id`, `destination=upload`, `teamID=LY354RVYHA`,
> then repeat `xcodebuild -exportNotarizedApp -archivePath … -exportPath build/release/notarized` until it succeeds
> (stapled app). Build the DMG from that app as `build-dmg.sh` does and sign it with the Developer ID SHA-1 that does
> not prompt for keychain access; the app inside is notarized and stapled, the DMG itself is signed only.
> Apple's own check agrees: `syspolicy_check distribution` passed the app of 0.176.0 and reported "Notary Ticket
> Missing" for the DMG of 0.175.0. `make-appcast.sh` refuses a DMG whose app is not notarized, but does not look at the
> DMG's own ticket; only `build-dmg.sh` does, when it notarizes the DMG with the profile.
> Notarizing only the app is on purpose (#1324). On 2026-12-28, the DMG of 0.176.0 was downloaded with a browser pane of
> cmds and marked `com.apple.quarantine`; macOS 27.4 opened it without a warning. `spctl` still rejects that DMG as
> "Unnotarized Developer ID". This was tried on one Mac, which already had cmds installed; a Mac without cmds, and starting
> the app from the DMG, are not tested. Look at it again when someone reports a warning or a DMG that does not open, or
> with a new major macOS. If macOS warns, notarize the DMG too: the Xcode account cannot (`xcodebuild`
> takes an archive only), and `notarytool` needs credentials of its own. Create the `cmds-notary` profile (above) once,
> then submit the signed DMG with `notarytool submit … --wait` and staple it, as `build-dmg.sh` does (not tried yet with
> a DMG made this way). `build-dmg.sh` itself staples only the DMG, not the app inside.
> Before removing the archive, keep its dSYMs: `scripts/release/keep-dsyms.sh X.Y.Z build/release/cmds.xcarchive`
> (`build/dsyms/X.Y.Z/`, never deleted, packed when two newer versions are out; hang reports of that release are symbolicated with them, #714).

0. Run the [upgrade rehearsal](testing.md#upgrade-rehearsal) with this `master`'s Debug build: the running cmds'
   workspaces, panes and login profiles must come back the same.
1. Start from a clean, up-to-date `master` with the submodule at the committed revision
   (`git submodule update --init`); rebuild GhosttyKit (`scripts/build-ghostty.sh`) if the submodule or
   `vendor/ghostty-patches` changed.
2. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in `project.yml`, move the `Unreleased` entries in
   `CHANGELOG.md` under `## [X.Y.Z] - YYYY-MM-DD` with a compare link, then `xcodegen generate`.
3. Run the unit tests ([testing.md](testing.md#unit-tests)).
   Then compare the version with the privacy page (`site/public/privacy`, `site/public/en/privacy`). Each new connection, each new thing
   that is sent or kept, and how it is deleted must be there in both languages and go live with the version. When the page changes, also
   update its "Updated" date, its list of changes and `lastmod` in `site/public/sitemap.xml`. Check the page on the branch you release
   from: text on the branch of a later version is not published (0.184.0 came out before the page described its mail pane).
4. Commit the version bump.
5. `scripts/release/build-dmg.sh` (`--dry-run` prints every step without running it). It
   - builds the Release configuration into `build/dd-release` and keeps its dSYMs in `build/dsyms/X.Y.Z/`
     (`keep-dsyms.sh`; keep them, #714),
   - copies the app to `build/release/stage`, re-signs `Contents/Resources/bin/cmds`, the wake helper
     `Contents/MacOS/cmds-wake-helper` (keeping its identifier, #498) and then the app with the
     Developer ID, `--options runtime`, `--timestamp` and `App/cmds.entitlements` (inside-out, no `--deep`),
   - verifies the signature, the runtime flag, the absence of `get-task-allow`, that every Mach-O is signed by the
     team, and that Ghostty's resources are in the bundle,
   - creates `build/release/cmds-X.Y.Z.dmg` (the app and an `Applications` link) and signs it,
   - submits it with `xcrun notarytool submit --keychain-profile cmds-notary --wait`, staples the ticket and checks
     it with `stapler validate` and `spctl`,
   - writes `site/public/download/SHA256SUMS` and `latest.json` (version, size, SHA-256, the GitHub download URL;
     its `notarized` is about the app, not the DMG).
   `--skip-notarize` stops after the signed DMG (for testing; not for publishing).
6. Smoke-test the DMG on a Mac: open it, drag cmds to Applications, start it. Gatekeeper must not warn.
   (A DMG built on this Mac is not quarantined, so this does not show what a browser download does; see the note above.)
   Check terminal, browser, preview, sync with a phone, notifications, Install Command Line Tool…, and that
   cmds › Check for Updates… is enabled.
7. `scripts/release/make-appcast.sh build/release/cmds-X.Y.Z.dmg [notes.html]` writes and signs
   `site/public/download/appcast.xml` ([Automatic updates](#automatic-updates)); commit it. The version then goes out in
   groups ([Phased rollout](#phased-rollout)), counted from this moment: **deploy within one hour**, or `deploy-site.sh`
   refuses the feed.
   The notes are shown in the update window: only what this version changes, in Japanese and English, with links to the GitHub releases and the
   wiki for earlier ones. Add the version to the wiki page Releases after publishing.
8. Tag the commit `vX.Y.Z` and push the tag; it stays for good. A build that is not published gets the tag
   `build/<version>-<build>` instead.
9. GitHub release for the tag with the CHANGELOG section and the DMG attached (`gh release create vX.Y.Z
   build/release/cmds-X.Y.Z.dmg --notes-file <section>`). It must exist before the appcast is deployed: the
   appcast downloads the DMG from it.
10. Website: `python3 -I scripts/release/update-site.py build/release/cmds-X.Y.Z.dmg` points the download button,
   version, size, SHA-256, date and GitHub links in `site/public/index.html`, `site/public/en/index.html` and the guide
   pages at the new release (from the DMG itself, after make-appcast.sh: it checks the DMG against the feed; the date
   is today in UTC, `--date` for another day, `--check` to only compare). It stops without writing when a page lacks
   one of those fields. When the version ends a [milestone](https://github.com/nntokyo/cmds/milestones), or the plan changed, also update the
   roadmap pages (`site/public/roadmap`, `site/public/en/roadmap`) and their `lastmod` in `site/public/sitemap.xml`: move what is out to
   “Available now”. Commit the pages with the appcast, then deploy (below). Installed copies (0.2.0 and later)
   get the update in groups, the last ones up to about 30 hours later ([Phased rollout](#phased-rollout)).
11. Once the new feed is live, delete the version's branches (`release/X.Y.Z`, `pub/X.Y.Z`, `site/X.Y.Z`). For each, first check that
   `git ls-remote origin refs/tags/vX.Y.Z` shows the same hash as `git rev-parse vX.Y.Z`, then, after `git fetch`, that
   `git merge-base --is-ancestor origin/<branch> vX.Y.Z` succeeds. If it fails, the branch has commits the tag lacks: tag its
   head `build/<version>-<build>` and push that tag first. A `pub/` or `site/` branch that `origin/master` holds needs no tag.
   The branch of an unpublished build is deleted the same way, against its `build/` tag.
12. Clear what the release left. In the main checkout, `python3 -I scripts/release/clean-up.py` lists it, and with `--apply` it removes
   the archives, apps and disk images of versions before the last two (a disk image only when GitHub has the same file, an archive only when its
   dSYMs are kept) and packs the older dSYMs in `build/dsyms` (needs `brew install zstd`). It lists merged worktrees without changes: `git worktree remove` each one that no one
   works in, never with `--force`.
   A release built in a worktree has its dSYMs and disk image there: move that worktree's `build/dsyms/*` and `build/release/*` to the main
   checkout first, with `mv -n` so that nothing there is replaced (add the lines of an `index.tsv` to the one there). Then remove `build/dd*`, `build/ci-*` and `Packages/*/.build` of the worktrees used for the release.

### Automatic updates

The Mac app updates itself with [Sparkle](https://sparkle-project.org) 2 (`App/Sources/App/Updater.swift`; the
Info.plist keys are in `project.yml`).

- **Feed**: `https://cmds.n-n.tokyo/download/appcast.xml`, committed as `site/public/download/appcast.xml` and cached
  for 5 minutes. One item, the latest release; its enclosure is the DMG of the GitHub release. Sparkle
  compares `CFBundleVersion`, so every Mac release needs a higher `CURRENT_PROJECT_VERSION`.
- **Keys**: EdDSA. The private key is in the login keychain (Sparkle's `generate_keys --account cmds`) and exported to
  `~/.keys/cmds-sparkle-ed25519` (mode 600). Keep a backup outside this Mac: without the key no update can reach the
  installed apps again. The public half is `SUPublicEDKey`.
- **Verification**: the DMG and the feed are both signed (`SURequireSignedFeed`), and updates are verified before they
  are extracted (`SUVerifyUpdateBeforeExtraction`); macOS also checks that the new app is signed by the same team.
  Never edit `appcast.xml` by hand: `make-appcast.sh` writes and signs it.
- **Behaviour**: a check once a day without asking first (`SUEnableAutomaticChecks`, `SUScheduledCheckInterval`),
  automatic download and install when cmds quits (`SUAutomaticallyUpdate`); cmds › Check for Updates… installs
  right away (cmds asks first if agents are running). Users change both in Settings › Updates. A daily check that
  fails because the network is down (a wake of a few seconds while the Mac sleeps) is tried again every 15 minutes,
  up to 8 times (`UpdateCheckRetry`): Sparkle counts a failed check as the day's check, so a Mac whose check time
  kept falling on such a moment stayed on its version (0.32.0 missed 0.33.0 to 0.35.0 this way).
- **Where it runs**: only in builds signed with the Developer ID (releases). Debug and local Release builds and
  isolated instances (`CMDS_SUPPORT_DIR`) never update themselves; `CMDS_UPDATE_FEED_URL` points an isolated instance
  at a test feed and makes it check at launch.
- **Who gets it when**: in groups over 6 hours, or everyone at once ([Phased rollout](#phased-rollout)).
- **Tools**: `generate_keys`, `sign_update`, `generate_appcast` are in
  `build/<derived data>/SourcePackages/artifacts/sparkle/Sparkle/bin/` after any build.
- **End-to-end test** (before a release that changes the updater): export the release candidate (Developer ID) and a
  copy built with a higher version and build number (`xcodebuild archive … MARKETING_VERSION=X CURRENT_PROJECT_VERSION=N`
  and `-exportArchive` with `destination=export`); zip the newer one (`ditto -c -k --keepParent`), write a test feed
  with `APPCAST_OUT` and `APPCAST_DOWNLOAD_URL` and serve both over HTTPS (a Firebase preview channel); copy the
  candidate to a temporary folder (the test feed is ignored for a copy in an Applications folder, and for anything but
  https) and start it isolated with `CMDS_SUPPORT_DIR`, `CMDS_SYNC_DISABLED=1` and `CMDS_UPDATE_FEED_URL`; after the
  download, quit it with its own CLI (`env -u CMDS_SOCKET_PATH -u CMDS_PANE_ID -u CMDS_WORKSPACE_ID CMDS_SUPPORT_DIR=…
  …/cmds.app/Contents/Resources/bin/cmds quit`; check with `identify` first that it is not the app in use) and check
  that the copy now has the newer version and a valid signature. Sparkle keeps its state in the `tokyo.n-n.cmds`
  defaults domain even for isolated instances: the test needs automatic download on there. All copies share its cache and
  installer too, so **run the whole test through** `python3 -I scripts/release/update-test.py -- <command>` (#1318): a second
  test does not start while one runs (exit 75), and afterwards every `SU*` key, the rollout group included, has the value from
  before, also when the test was stopped. When the wrapper itself was killed, run it
  at once with `-- true`: it puts them back (after 6 hours it only shows the file with the old values). The command must not end before every copy it opened
  has quit and its update is installed. A copy with a test feed that is left behind, for example because the test was stopped, is asked
  to quit, and the keys are put back again after it is gone: a copy writes them also when it quits. Exit 76: it did not quit; quit
  it, then run the wrapper with `-- true`. Exit 77: an update waits to be installed, such as that of the cmds in use until it quits. A
  copy would then download nothing, so the test does not start. One test may update several copies, one after the other.
  Sparkle finds a waiting installer by the bundle identifier: quit the copy soon after the download, and not around the time
  the cmds in use makes its daily check. A feed edited after signing must be refused (no download).
  Before every release, also update with a sign-in that has no expiry date in a browser pane: 5 times at a load below 40 and
  3 times above 80, none lost. The 3 may be left out only if all of this is true: the previous build passed them within 24
  hours; `git diff --name-only` shows no change to quitting, updating or sign-ins (name the files in the release's pull
  request); the 5 and the updates from the older versions passed.
  The release after one that left them out always makes the 3 runs, if need be with a load made for them.

### Phased rollout

From 0.172.1 on a new version goes out in steps, so that a serious bug reaches few people before it is noticed (#1302).
`make-appcast.sh` writes `sparkle:phasedRolloutInterval` 3600 (14400 up to 0.172.2): Sparkle puts every Mac into one of 7 groups at random, and
one more group gets the version every hour after `pubDate`. A shorter time than before, because a new version ends the rollout of
the one before it: with frequent releases a fix would otherwise never reach the last groups.

| Hours after `pubDate` | 0 | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|---|
| Groups that get it | 1 of 7 | 2 | 3 | 4 | 5 | 6 | all |

- A Mac looks once a day, so the last ones get it up to about 30 hours after the release. The next version does not wait for that.
- cmds › Check for Updates… gives the version at once to the person who chooses it, whatever the group.
- `make-appcast.sh --critical "REASON"` writes `sparkle:criticalUpdate` instead: everyone gets the version at the next check. It
  is only for the fix when a published version does not start, loses data or has a security hole. Its window has no Skip This
  Version and no Install on Quit, so a person cannot cancel a bad critical update. **Before you publish it**, test it from two copies, one of the last
  good version and one of the bad version: update each to the fix, start it, and check that the workspaces come back. The maintainer decides on every
  release.
- Without an interval, or without a date Sparkle can read, Sparkle gives the version to everyone at once and says nothing.
  `make-appcast.sh` therefore does not write such a feed, and `site_check.py` stops the deploy. Feeds up to build 202 have no
  interval and stay allowed, for the way back.
- `deploy-site.sh` refuses a new phased version whose `pubDate` is more than an hour old. The groups are counted from `pubDate`, so
  a late deploy shortens the time between them, and after an hour two groups get it at once. A critical update has no such limit.
  When it is refused, put the old feed back (`git checkout vX.Y.Z -- site/public/download/appcast.xml`, where `vX.Y.Z` is
  the version **before** the new one), run `make-appcast.sh` again and commit the new feed.

**What to look at 1, 4 and 24 hours after the release:**

1. A test copy of the version before (isolated, see the end-to-end test above, with `CMDS_UPDATE_FEED_URL` set to the live feed)
   finds the new version and installs it when it quits. Start it again: its workspaces must come back. First
   put the copy into the first group: `defaults write tokyo.n-n.cmds SUUpdateGroupIdentifier -int 0`. In any other group it
   finds nothing until its turn, and that is not a fault. Run it through `scripts/release/update-test.py`, which puts the
   defaults back. Exit 77: the cmds in use waits to install an update. Do not quit it for this: note the check as not done
   and go on with 2 and 3.
2. New GitHub issues, and comments on open ones, about starting, updating, lost data or freezing.
3. The download count of the DMG (`gh api repos/nntokyo/cmds/releases/tags/vX.Y.Z --jq '.assets[] | [.name, .download_count]'`).
   In the first hours few Macs are due. CI and your test copy add a few downloads themselves. If
   the count has not gone up beyond those after 8 hours, check the feed and the download link.

If one of them shows a serious bug, go to the next section at once.

To test the groups, use a test feed and `APPCAST_PUBDATE`. The group (`SUUpdateGroupIdentifier`, modulo 7), the last check and a
skipped version are in the `tokyo.n-n.cmds` defaults, which the cmds in use shares (Sparkle also draws a new group after each
phased download): note them first and put them back afterwards.

### Way back after a serious bug

For a bug that loses data, stops cmds from starting, or puts people at risk, in this order:

1. **Put the previous version back on the website at once.** In this step `vX.Y.Z` is the last good version, not the bad one.
   The feed is signed as a whole, so use its old file unchanged:
   `git show vX.Y.Z:site/public/download/appcast.xml > site/public/download/appcast.xml`. Put the pages back in the same commit
   (`scripts/release/update-site.py` with that version's DMG and `--date` with the day of its release), because
   `deploy-site.sh` deploys only a clean `master` whose pages match the feed. Get the commit onto `origin/master` (while GitHub is
   down, add `--offline`), then deploy with `scripts/ci/deploy-site.sh --way-back`.
   If that version lacks files that later ones have (fonts before 0.169.0), the script warns and goes on.
   Then check what `https://cmds.n-n.tokyo/download/appcast.xml` serves (it is cached for 5 minutes), and mark
   that version as the latest release on GitHub (`gh release edit vX.Y.Z --latest`).
2. **Prepare a fix with a build number higher than the bad version's.** Check the number yourself: after the way back,
   `make-appcast.sh` compares it only with the older feed. Write the feed with `make-appcast.sh --critical "REASON"`. Do not
   wait for reports as you would between normal releases. Sparkle never installs a lower build, so only a fix helps a Mac that already has the bad version.
3. **Publish the fix when the maintainer has decided to.** The checks before a release stay the same.

Once the previous version is back on the website, Macs that have not downloaded the bad version no longer get it. **A Mac that has already downloaded it still installs it when
cmds quits**, whatever the feed says by then: while a downloaded update waits, Sparkle 2.10.1 does not read the feed again.
**Nothing on our side can cancel it.** The person can: cmds › Check for Updates… shows the waiting version, and Skip This Version
drops it. The fix still reaches that Mac, because Sparkle leaves out only the skipped version and older ones. For a critical update the window has no
Skip This Version, and closing the window does not stop the installation when cmds quits (from Sparkle's source, not tried): a
bad critical update can only be replaced by the next fix.

After the bad version is installed, a Mac gets the fix when that version checks for updates itself, or when the person installs
it by hand from the website. If the bad version may not start, say so on the release page and the website, next to the download
of the previous version.

Tested on 2026-12-25 with a test feed (#1302), 0.171.2 installed and 0.172.0 as the new version, with 4 hours between the groups:

| Situation | Result |
|---|---|
| 1 hour after `pubDate` | group 0 gets it, groups 1 and 6 do not |
| 5 hours after | groups 0 and 1 get it, groups 2 and 6 do not |
| check by hand, last group, 1 hour after | gets it |
| critical update, last group | gets it |
| downloaded, then the feed goes back, then cmds quits | the new version is installed |
| not downloaded yet, the feed goes back | does not get it |
| downloaded, then skipped, then cmds quits | the old version stays |
| afterwards a fix with a higher build | is downloaded and installed |

The skip was the answer the button gives to Sparkle, sent by a test program; nobody clicked the button in the window.

### Website (cmds.n-n.tokyo)

Static files in `site/public` (no build step), Firebase Hosting in project `startup-project-4f8f8`, hosting target
`cmds` → site `cmds-n-n-tokyo` (`site/firebase.json`, `site/.firebaserc`), custom domain `cmds.n-n.tokyo`.

- Preview: `python3 -m http.server 8765 -d site/public` (or `firebase emulators:start --only hosting` in `site/`).
- Deploy: from master on a Mac with `scripts/ci/deploy-site.sh` ([ci.md](ci.md#website-deploy-from-a-mac): checks,
  writes `latest.json` / `SHA256SUMS`, deploys, checks the live site; `--offline` while GitHub is down). One-time,
  before the first deploy:
  `firebase hosting:sites:create cmds-n-n-tokyo --project startup-project-4f8f8`, then add the custom domain in the
  Firebase console and its DNS records.
- `firebase.json` sets the security headers (CSP allowing only `/assets/*.js` and the Google Analytics endpoints, HSTS, nosniff, Referrer-Policy,
  Permissions-Policy) and caching: HTML revalidates; `/assets/**` and `/img/**` are cached for a year as immutable,
  so **give a changed file a new name** (`site-2.css`, new image name) instead of overwriting it. DMGs are versioned
  and immutable; `latest.json` / `SHA256SUMS` are cached 5 minutes.
- The DMG, `SHA256SUMS` and `latest.json` in `site/public/download/` are not committed (`.gitignore`). Deploying from
  another checkout or worktree removes them from the site unless you copy them in first.
- Firebase Hosting on the Spark plan refuses executable files such as `.dmg` ("Executable files are forbidden"), so
  the DMG is served from the GitHub release (`https://github.com/nntokyo/cmds/releases/download/vX.Y.Z/cmds-X.Y.Z.dmg`)
  and the site links there; remove the DMG from `site/public/download/` before deploying.
- Screenshots come from an isolated demo instance (`CMDS_SUPPORT_DIR`, sync off, a fake home with demo repos,
  synthetic agent reports through `cmds hook claude-status` / `cmds hook claude`) and the companion with `-mock` in
  the simulator, converted to WebP (1600/800 px). Never use screenshots of a real working instance.
- Measurement (privacy policy section 6 discloses it):
  - Google Analytics 4: account N.N, property `cmds.n-n.tokyo` (561703084), stream measurement ID `G-6JN971XLBV`,
    loaded by `assets/analytics-N.js` (give it a new number on every change; assets are cached as immutable).
    Besides page views it sends `download_mac` (DMG link), `app_store_click` and `github_click`; see Reports ›
    Engagement › Events, or Realtime. It is not loaded on the privacy pages, which hold the visitor opt-out;
    cookies are host-only with the prefix `cmds` (sibling n-n.tokyo sites keep their own `_ga`); consent mode
    denies analytics cookies in the EEA, the UK and Switzerland; Google signals and ad features are off. Keep
    privacy policy section 6 in step with any change here.
  - Search Console: URL-prefix property `https://cmds.n-n.tokyo/`, verified by the `google-site-verification` meta
    tag in `index.html` (keep it), sitemap submitted.
  - Actual DMG downloads (including direct links from GitHub): `gh api repos/nntokyo/cmds/releases --jq
    '.[] | .tag_name as $t | .assets[] | "\($t) \(.download_count)"'`.
  - iOS installs and App Store page views: App Store Connect › Analytics.

### Discord announcement

After the release is live (site deployed, appcast updated), post it to the cmds Discord channel:

```sh
scripts/release/post-discord.sh build/release/discord-X.Y.Z.md   # --dry-run prints the payload only
```

- The post is short Japanese Markdown (at most 2000 characters): the main additions and fixes from the release notes
  and the download link `https://cmds.n-n.tokyo/`. It is not committed (`build/` is ignored).
- The channel's webhook URL is a secret and never goes into the repository: the script reads `CMDS_DISCORD_WEBHOOK`
  or `~/.config/cmds-release/discord-webhook` (mode 600, one line). Mentions are not pinged (`allowed_mentions`).

### iOS/iPadOS companion

On the App Store since 0.1.0 (2026-10-31, "cmds Companion", id6828885265); 0.42.0 since 2026-11-29. Store releases
need the App Store Connect app record for `tokyo.n-n.cmds.companion`, the app's privacy details (no data collected)
and review notes (pairing needs a Mac: the reviewer can use **Try with demo data**). Then:

1. Archive the `CmdsCompanion` scheme (Release, `-destination generic/platform=iOS -allowProvisioningUpdates`) and
   upload it with `xcodebuild -exportArchive -exportOptionsPlist build/release/ExportOptions-ios.plist` (method
   `app-store-connect`, destination `upload`, team `LY354RVYHA`; it signs in with the Xcode account). Tag the version
   commit `ios-vX.Y.Z`.
   `EXPORT SUCCEEDED` only means the upload went through: App Store processing can still refuse the build. Check
   TestFlight › Build Uploads, where a failed build's reason shows when you click Failed (0.52.0: ITMS-90626, an App
   Intent description may not contain "Mac").
2. The first version that asks for the age range (#1263) also needs the privacy page to say so: what is asked, that it is
   not kept or sent. Decide for every version whether it is a significant change, and what
   [age-signal.md](age-signal.md#before-a-version-declares-a-significant-change) asks for then.
3. In App Store Connect, add the version, fill in "What's New" in Japanese (primary) and English (U.S.), add the
   processed build, update the last paragraph of the review notes ("New in X.Y.Z") and submit for review. Release is
   automatic after approval.

Availability: every country and region except mainland China, removed on 2026-11-29 rather than file the security
assessment and AI-generated content declaration it now requires. The age rating is 4+ (no shared location, no
dating). For development, build it to a device with Xcode or `xcrun devicectl device install app`
([testing.md](testing.md#testing-sync-on-a-device)).

### Local builds for your own Macs

`xcodebuild -scheme CmdsApp -configuration Release -derivedDataPath build/dd-release build` gives a Release app
signed with Apple Development (hardened runtime on), without a keychain prompt. Copy it to the same place as before
(keeps the firewall allowance), quit the old instance and start the new one; export the workspaces first to keep
the agent sessions ([guide/ai-agents.md](../guide/ai-agents.md#moving-to-a-new-version)). Scripts can quit without
the "agents are running" confirmation with `cmds quit`.
