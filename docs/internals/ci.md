# CI and website deploys

> What GitHub Actions checks on every pull request, how to run the same checks on a Mac when Actions is unavailable,
> and how the website is deployed from a Mac (also while GitHub is down).

## Checks (`.github/workflows/ci.yml`)

Run on every pull request, on pushes to `master` and `tenku` ([two lines](release.md#two-lines-until-100)) and by hand (Actions › CI › Run workflow).

| Job | Runner | What it checks |
|---|---|---|
| Website and update feed | ubuntu-latest | `scripts/ci/site_check.py --release --dmg-cache build/ci-dmg`: every page in `site/public` is well-formed HTML; `appcast.xml` has a valid feed signature for `SUPublicEDKey` (so a hand-edited feed fails), one item, an enclosure on the GitHub release `vX.Y.Z`, and a rollout (groups or a critical update, with a date; [release.md](release.md#phased-rollout)); every download and release link and the byte count on the pages name the appcast's version; the release DMG has the enclosure's length and Sparkle signature, and its SHA-256 is the one on the pages. The DMG is kept in the Actions cache (key: the appcast) and downloaded again only when its SHA-256 is no longer the release asset's digest, so CI adds one or two downloads to a release's count instead of one per run (until 0.34.0, about 500 of 687 counted downloads were CI). On the Mac, `run-local.sh --release` and `deploy-site.sh` pass `--built-dmg-dir build/release` as well: the DMG built there is used without a download when its SHA-256 is the release asset's digest (the same bytes), so the local runs add nothing to the count. Then `scripts/check-links.py` (Markdown links, `docs/…` mentions) and `scripts/ci/repeats_check.py` ([below](#loops)), and `scripts/ci/design_contrast_check.py` (contrast of every colour pair in [visual-design.html](../design/visual-design.html)) |
| Swift packages and String Catalogs | macos-latest | every `.xcstrings` compiles (`xcstringstool`); `Packages/CmdsCore`: `swift test` (the library, the CLI and their tests); `Packages/CmdsSSH`: `swift test` (its end-to-end part needs a throwaway sshd and is skipped) |
| iOS companion builds | macos-latest | `xcodegen generate`, then `CmdsCompanion` built for the iOS Simulator without signing (`scripts/ci/run-local.sh ios`), so a CmdsCore change cannot break the iPhone app unnoticed (#373) |

Not covered by Actions: the Mac app (it needs GhosttyKit built with Zig,
[release.md](release.md#one-time-setup-maintainer)), signing, notarization, UI tests and running the iOS companion
(it is only built: it does not use GhosttyKit). Build them locally
([testing.md](testing.md)) when a change touches the apps.

The Ed25519 check is plain Python (`scripts/ci/ed25519.py`), so neither the runner nor a Mac needs Sparkle's tools
or extra packages. It only verifies; the private key never leaves the maintainer's Mac.

Merge a pull request when its checks pass. When they cannot run, run them locally (below) and put the summary on
the pull request.

A macOS job that shows **cancelled** after about 15 minutes, with no runner and no steps, never started: GitHub had
no macOS runner free (the run's annotations then mention longer queue times for macOS arm64 runners). It says nothing
about the change. Check with
`gh api repos/nntokyo/cmds/actions/runs/<run>/attempts/<n>/jobs --jq '.jobs[] | {name, conclusion, runner_name, steps: (.steps | length)}'`
(`runner_name` empty, `steps` 0) and run only that job again with `gh run rerun <run> --failed`; merge once it
passes. A job cancelled after its steps started is a real cancellation (a newer push to the same branch: the
workflow's `concurrency` stops older runs).

### Loops

`scripts/ci/repeats_check.py` (local job `repeats`) keeps loops without an end out (#1209). It fails when a file has more or
fewer timers, delays, watches or reloads than `scripts/ci/repeats.tsv` lists, and when the app no longer calls a loop
guard or a guard's test is gone; the tests themselves (`LoopGuardTests`) run with CmdsCore. When it fails for new code:
answer the four questions of [Loops, repeats and limits](architecture.md#loops-repeats-and-limits), add a row to the
table there when the code can repeat, a guard with a test and its line in `GUARDS`, then run it with `--update` and
write the file's note. It matches text. It does not see a layout that changes its own size, a call that comes back through an
event, a loop written as `while`, one kind swapped for another in the same file, or a guard whose answer is ignored: the
pull request template asks for those, and one review of every pull request answers the same four questions.

The same script refuses an AppleScript that runs inside cmds (`NSAppleScript`, OSAKit): it holds the main thread, and with it every
pane, until its dialog is answered (#1360). `AdministratorScript` in CmdsCore runs one in a process of its own.

## Website deploy (from a Mac)

The website is deployed from the maintainer's Mac, never from GitHub Actions, so a deploy does not depend on GitHub
(the CI job above only checks the site). After merging:

```sh
git switch master && git pull --ff-only && scripts/ci/deploy-site.sh
```

`scripts/ci/deploy-site.sh`:

1. refuses anything but a clean checkout of `origin/master`;
2. runs `site_check.py --release --dmg-cache build/ci-dmg --built-dmg-dir build/release --write-download-files
   site/public/download` (no download when `build/release` has the release's DMG), which also writes `latest.json` and
   `SHA256SUMS` for the appcast's release: they are not committed, and a deploy without them would remove them from
   the site;
3. reads the feed on the website and refuses a new phased version whose `pubDate` is more than an hour old
   ([release.md](release.md#phased-rollout)); `--dry-run` and `--offline` need the website for this too, `--way-back` does not;
4. looks into the DMG the pages name for the files the terminal needs (`scripts/release/check-app-resources.sh`, #1315);
   with `--way-back` it only warns about missing ones;
5. deploys hosting target `cmds` of project `startup-project-4f8f8` with your `firebase login`;
6. checks the live site with `scripts/ci/check-live.sh`: the appcast and the six main pages are byte for byte the
   checkout's, and `latest.json` / `SHA256SUMS` name the same release.

`--dry-run` stops before deploying. `scripts/ci/check-live.sh` on its own compares the live site with the checkout
(`CMDS_SITE_URL` for another host, e.g. a preview channel).

### When GitHub is unavailable

`scripts/ci/deploy-site.sh --offline` needs no GitHub: it does not fetch, deploys a clean `master` that contains the
last known `origin/master` (local commits on top are allowed), and checks the release DMG from
`build/release/cmds-X.Y.Z.dmg` (or `--dmg FILE`) instead of downloading it: its length, Sparkle signature and SHA-256
must match the appcast and the pages, so a wrong file is refused. `latest.json` keeps the date of the existing one
for the same version (else today). Push the local commits once GitHub is back.

The DMG itself is downloaded from the GitHub release (Firebase Hosting refuses DMGs,
[release.md](release.md#website-cmdsn-ntokyo)): while GitHub is down, new installs and Sparkle updates wait for it.

## Checks when GitHub Actions is unavailable

When Actions is out of minutes, disabled or down, or a run hangs in the queue:

- **Checks**: `scripts/ci/run-local.sh` runs the same jobs on this Mac (`site`, `links`, `strings`, `core`, `ssh`, `ios`;
  name some to run only those, `--release` adds the release DMG check), and `secrets`, which only runs here: gitleaks
  over every commit for keys and tokens committed by mistake (the repository is public). Made-up secrets of the
  redaction tests are left out in `.gitleaks.toml`; a checked false positive goes into `.gitleaksignore` (its
  fingerprint from `gitleaks git --report-path …`), never a real secret: rotate that and rewrite nothing in a hurry. The Swift jobs run one after another, only
  while memory pressure is normal (or at "warn" with at least 40% of memory free: macOS can stay at warn for hours
  after memory was freed) and fewer than two other Swift/Xcode builds run; they wait up to 10 minutes
  otherwise ([testing.md](testing.md#machine-load)). Logs and `summary.md` go to `build/ci/`. `--post N` puts the
  summary on pull request N, which then stands in for the Actions result:

  ```sh
  git switch <branch> && scripts/ci/run-local.sh --release --post 69
  ```

- **Merge** when the local run passes (or, with GitHub down, wait: nothing can be merged).

Public repositories get standard GitHub-hosted runners without a minutes quota, but jobs can still queue, hit
concurrency limits or fail when Actions is degraded; check <https://www.githubstatus.com>.
