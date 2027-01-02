# cmds: for coding agents

cmds is a native macOS terminal workspace for people who run AI coding agents (Swift, AppKit, libghostty), with a command
line tool, a website and an iPhone/iPad companion app (SwiftUI). GPL-3.0. This repository is public.

## Read first

| For | Read |
|---|---|
| What cmds is, its parts and data | [docs/design/basic-design.html](docs/design/basic-design.html) |
| How a request, the phone and typing into panes work | [docs/design/detailed-design.html](docs/design/detailed-design.html) |
| The part you change | its section in [docs/internals/architecture.md](docs/internals/architecture.md) |
| Everything else | [docs/README.md](docs/README.md), the index |

The two design pages are the source of truth for the overview. Details stay in `docs/internals` and `docs/reference`.

## Map

| Path | What |
|---|---|
| `App/Sources` | The Mac app. `Workspace/AppController.swift` owns the state, on the main actor |
| `Packages/CmdsCore` | Rules and data types shared by the Mac app, the CLI, the widget and the phone; the CLI is in `Sources/cmds-cli` |
| `Packages/CmdsSSH` | SSH client, linked by the phone app only |
| `iOS/Sources`, `Widget/Sources`, `Shared` | The phone app, the Mac widget, texts shared by the Mac app and the phone app |
| `site` | Website and update feed (`site/public` is published) |
| `scripts/ci`, `scripts/release` | Checks and release steps |
| `vendor/ghostty`, `vendor/ghostty-patches` | The terminal engine (submodule) and cmds' patches |

`cmds.xcodeproj` is generated from `project.yml` with `xcodegen generate` and is not committed.

## Commands

```sh
git submodule update --init && scripts/build-ghostty.sh   # once: GhosttyKit (Zig, minutes)
xcodegen generate
xcodebuild -scheme CmdsApp -derivedDataPath build/dd DEVELOPMENT_TEAM=<your team id> build   # the Mac app
swift test --package-path Packages/CmdsCore --filter <Test>   # rules, CLI, protocol
scripts/ci/run-local.sh site links repeats design strings secrets    # the light checks
scripts/ci/run-local.sh                                       # every job of CI, and the secrets scan
```

The scheme of the Mac app is `CmdsApp`, not `cmds`. The phone app is `CmdsCompanion`.
Builds and full test runs are heavy. Prefer one at a time; the limits are in [Machine load](docs/internals/testing.md#machine-load).

## Try a change

Start an isolated instance; never test in the cmds you or someone else works in:

```sh
env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
open -g -n --env CMDS_SUPPORT_DIR=/tmp/cmds-test --env CMDS_SYNC_DISABLED=1 --env CMDS_AGENT_RESUME=never \
  build/dd/Build/Products/Debug/cmds.app
cmds --socket /tmp/cmds-test/cmds.sock ls
```

- Keep the `env -i …`: `open` hands your terminal's variables on, and they can hide what the app itself lacks (#1315).
- Do not run `cmds.app/Contents/MacOS/cmds` directly: without the variables, a Release build opens the real workspaces and may
  resume their agents. A Debug build opens the workspaces in its own support folder, `cmds-dev`.
- Inside a cmds terminal, unset `CMDS_SOCKET_PATH`, `CMDS_CLI_PATH`, `CMDS_PANE_ID` and `CMDS_WORKSPACE_ID` before you use the
  test instance's CLI.
- Stop only what you started, by its process id. Close only panes your test made.
- Check what people see: light and dark, a narrow and a wide window, English and Japanese.

## Rules

1. **Logic goes into CmdsCore with a test.** The app targets have no unit tests. Make sure that a new test fails without your change.
2. **Nothing slow on the main thread.** Windows, the socket and the state share it. Files, processes and network calls run
   elsewhere or have a time limit.
3. **Everything that repeats must have an end.** For a new timer, retry, watch or reload, answer the four questions of
   [Loops, repeats and limits](docs/internals/architecture.md#loops-repeats-and-limits), and add a row there and in
   `scripts/ci/repeats.tsv`. `scripts/ci/repeats_check.py` compares that file with the code, but does not read the
   table: keep the table right yourself.
4. **Text that cmds types by itself goes through `PaneReadiness`.** Type only at an empty prompt or into an idle agent. Never
   make cmds answer an agent's permission question.
5. **The app and its clients may differ in version.** New fields of a file or message are optional; new functions of the
   phone's protocol are agreed through `features`.
6. **An SSH server may call only what `RemoteAPIPolicy` allows**, for its own pane. A new method is refused there unless it is
   added on purpose.
7. **Whether a program is cmds' own agent is never cached** under a key a caller can choose.
8. **Texts are in English and Japanese** (String Catalogs, [localization.md](docs/internals/localization.md)). Code, comments,
   commits, pull requests and docs are in English; Japanese only in files that are already Japanese.
9. **Update the docs in the same change as the code**: `docs/guide`, `docs/reference` for commands, methods and variables, and
   a line under `[Unreleased]` in `CHANGELOG.md`.

## Do not touch

- `site/public/download/appcast.xml` by hand: `scripts/release/make-appcast.sh` writes and signs it.
- `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`, outside a release.
- `vendor/ghostty` itself: changes go into `vendor/ghostty-patches`.
- `Packages/CmdsSSH/Package.resolved` when only a build changed it: `git checkout -- Packages/CmdsSSH/Package.resolved`.
- `build/dsyms` and the `v*`, `ios-v*` and `build/*` tags: keep them; reports of old versions are read with the dSYMs of a build and the
  code at its tag. A `release/*` branch goes once its version is published or given up, and only when a tag on GitHub holds all its
  commits ([release.md](docs/internals/release.md#releasing), step 11).
- Secrets: none belong in the repository, in issues or in logs.

## How it is published

Until 1.0.0, `master` takes only fixes for 0.x and what the website and the phone app need now; work for 1.0.0 is branched from `tenku` and merged into it
([Two lines](docs/internals/release.md#two-lines-until-100)).

Merging publishes nothing. The Mac app is released from a maintainer's Mac: build, notarize, GitHub release, then the signed
feed on the website ([release.md](docs/internals/release.md)). The phone app goes through App Store review. The website is
deployed by hand ([ci.md](docs/internals/ci.md#website-deploy-from-a-mac)). An installed cmds checks once a day and installs an
update when it quits. For a serious bug after a release, follow
[Way back](docs/internals/release.md#way-back-after-a-serious-bug).

## Common mistakes

| What happens | What to do |
|---|---|
| The build is green, but the app did not change | The scheme was `cmds`; use `CmdsApp` |
| The app does not build in a new worktree | `vendor/GhosttyKit.xcframework` is missing. Link both parts of the main checkout (`<main>`: its absolute path): `ln -sfn <main>/vendor/ghostty/macos/GhosttyKit.xcframework vendor/GhosttyKit.xcframework` and `mkdir -p vendor/ghostty/zig-out && ln -sfn <main>/vendor/ghostty/zig-out/share vendor/ghostty/zig-out/share`. With only the first, the app has no shell integration, terminfo or themes (#1315). To build them instead (heavy): `GHOSTTY_DIR=<main>/vendor/ghostty scripts/build-ghostty.sh` |
| The CLI answers from the wrong cmds | The `CMDS_…` variables of the terminal you are in; see above |
| CI fails in `repeats` | A timer, delay or watch was added or removed; see rule 3 |
| A changelog line ends up under a published version after a merge | Move it to `[Unreleased]` |
| An edited style sheet or picture of the website is not seen | `/assets` and `/img` are cached for a year: give the file a new name |
