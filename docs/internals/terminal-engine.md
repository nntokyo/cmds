# cmds terminal engine (#1047)

Goal: a terminal engine of cmds' own, so cmds no longer depends on GhosttyKit (libghostty). The work is staged. Each
stage ships behind a setting and is compared with libghostty on the same input. Only when the new engine matches does
it become the default. GhosttyKit is removed last.

Status: stage 1 (this document and the inventory). Stage 2 lands as small stacked PRs, each behind tests, with
nothing in the app using it until stage 5.

## The boundary that already exists

The app shell uses the engine only through `App/Sources/Terminal/TerminalSurface.swift`:

- `TerminalEngine.makeSurface(config:)` makes a surface. `TerminalEngineProvider.shared` picks the engine (today
  always `GhosttyTerminalEngine`).
- `TerminalSurface` holds the view, input (`sendText`, `typeText`, `pasteText`, `focus`, `keyboardRedirect`) and
  screen reads: `visibleText`, `visibleStyledRows`, `cursorPosition`, `gridSize`, `scrollbackText`, `scrollbar`,
  `historyRows`, `historyStyledRows`, `screenRows`, `screenText(ansi:)`, `scroll(toRow:)` and `cellRect`. It also
  covers search (`search`, `navigateSearch`, `endSearch`), process facts (`foregroundProcessGroupID`,
  `shellPromptState`) and person-input facts (`lastKeyDownAt`, `lastKeyWasReturn`, `isComposing`, `noteHumanInput`).
- `TerminalSurfaceDelegate` reports title, working directory, bell, notifications (OSC 9/777), focus, close, child
  exit, link clicks, key input, search requests and results, command end (OSC 133;D), shell exit and progress
  (OSC 9;4).

Everything libghostty-specific lives in `App/Sources/Terminal/Ghostty/`: 6 files, about 2,500 lines, 59 distinct
`ghostty_*` calls. A new engine implements the same two protocols. Nothing outside `Terminal/` needs to change, apart
from where an outside file still reaches into Ghostty types; the inventory below lists those.

## Inventory (stage 1)

Outside `Terminal/Ghostty/`, only these reach libghostty, and each moves behind the engine:

| Where | What | Change |
| --- | --- | --- |
| `App/AppSettings.swift` (`ghosttyOverrides`, font family and size) | Settings written as Ghostty config lines over the user's config | An engine-neutral terminal settings struct; the Ghostty engine turns it into config lines |
| `App/SettingsWindowController.swift` | "Ghostty Default" font and the config's size (`GhosttyRuntime.shared.defaultFontSize`) | The engine reports its default font and size |
| `Panes/TerminalFind.swift` | Plain search runs in libghostty; case and regex searches read rows | Both go through `TerminalSurface`; the cmds engine searches its own screen model |
| `App/MenuBarReplyPanel+Input.swift` | Comment on `GhosttySendText` key bytes | None (comment only) |

The 59 `ghostty_*` calls, by `TerminalSurface` role:

| Role | Calls |
| --- | --- |
| App and config | `ghostty_init`, `ghostty_app_new`, `ghostty_app_tick`, `ghostty_app_update_config`, `ghostty_app_set_focus`, `ghostty_app_keyboard_changed`, `ghostty_config_*` (new, load default/recursive/file, finalize, get, diagnostics, free) |
| Surface life | `ghostty_surface_new`, `ghostty_surface_config_new`, `ghostty_surface_free`, `ghostty_surface_userdata`, `set_size`, `set_content_scale`, `set_display_id`, `set_occlusion`, `set_focus`, `set_color_scheme`, `size` |
| Input | `ghostty_surface_key`, `key_is_binding`, `key_translation_mods`, `text`, `preedit`, `ime_point`, `mouse_button`, `mouse_pos`, `mouse_scroll`, `mouse_pressure`, `binding_action` |
| Screen reads | `read_text`, `read_text_vt` (cmds patch), `read_selection`, `has_selection`, `free_text`, `scrollbar` (cmds patch), `prompt_state` (cmds patch), `foreground_pid` |
| Clipboard | `complete_clipboard_request`, `deny_clipboard_request` |
| Runtime callbacks | wakeup, action (title, pwd, bell, notification, progress, search, close, open URL, command finished, child exited), clipboard read/write/confirm |

## What libghostty does for cmds today

| Area | libghostty provides | cmds' own engine needs |
| --- | --- | --- |
| Process | PTY, `login -flp` shell, environment, foreground process group, exit codes, wait-after-command | `forkpty`/`posix_spawn` with a controlling tty; `tcgetpgrp`; `SIGCHLD` handling |
| Parsing | VT/xterm sequences: CSI, OSC, DCS, ESC, UTF-8, grapheme clusters, wide characters | A state-machine parser (Paul Williams' DEC model) in CmdsCore, unit-tested on recorded streams |
| Screen | Primary and alternate screens, scroll regions, tabs, origin and wrap modes, reflow on resize, scrollback with a row limit | A screen model with styled cells, a ring-buffer scrollback and reflow, in CmdsCore |
| Text and styles | SGR (16, 256 and true colour; bold, italic, underline styles, inverse, strike), hyperlinks (OSC 8) | Cell attributes; `StyleRun` rows as today (`visibleStyledRows`) |
| Shell integration | Injected zsh/bash/fish integration, OSC 133 marks, OSC 7 cwd, prompt state (cmds patch 0003) | cmds' own integration scripts (zsh/bash/fish) and the mark parser |
| Input | Key encoding (legacy, xterm modifyOtherKeys, Kitty keyboard protocol), IME preedit, mouse reporting (X10/SGR), bracketed paste, focus events | An encoder over `NSEvent` and `NSTextInputClient` |
| Rendering | Metal renderer, font discovery and fallback, shaping and ligatures, cursor styles, selection, search highlights, scrollbar, padding, dark/light | A Core Text glyph atlas with a Metal (or Core Animation) renderer; selection and find over the screen model |
| Config | The user's Ghostty config: fonts, theme, key bindings, padding | cmds settings for fonts, theme and bindings, with import of an existing Ghostty config |
| Misc | Clipboard (OSC 52) with confirmation, bell, title stack, desktop notifications, progress (OSC 9;4), terminfo `xterm-ghostty` | The same reports through the delegate; a cmds terminfo entry or `xterm-256color` |

## Stages

1. **Design and inventory** (this document): every `ghostty_*` call mapped to the `TerminalSurface` API it serves.
   Every use of Ghostty types outside `Terminal/Ghostty/` is listed. A test corpus is recorded: byte streams from
   real sessions (zsh, Claude Code, Codex, agy, vim, htop, less, git log with colours) together with libghostty's
   screen for each. That gives the expected output.
2. **Core** (CmdsCore, no AppKit): parser, screen, scrollback, reflow, styles, OSC handling. Tests replay the corpus
   and compare with libghostty's screens cell by cell. vttest's screens are checked too. Target: every corpus case
   matches.
3. **Process and input**: PTY and shell start as libghostty does them (login shell, `TERM`, environment, `CMDS_*`),
   foreground process group, exit codes. Key, IME, mouse and paste encoding. Tests compare the encoded bytes with
   libghostty's for the same events.
4. **View**: renderer, cursor, selection and copy, search, link detection, scrollbar, focus, the dark and light
   themes, Retina and display changes. Measured against libghostty for CPU while idle and while streaming, memory per
   pane, and key-to-glyph latency.
5. **Switch-over**: Settings › Advanced › Terminal engine (libghostty | cmds, experimental), for new panes. Both
   engines run side by side in daily use. Once there is a week without a regression, the new engine becomes the
   default; one release after that, GhosttyKit and `vendor/ghostty` are removed.

Each stage is its own issue and PR series, with an adversarial review (agy). Every merge runs the corpus in CI.

## Risks

- Correctness across the long tail of programs: the corpus and side-by-side running are the guard. Nothing switches
  by default until it matches.
- Performance: libghostty's renderer is fast. The view stage has numeric targets before the switch.
- Input methods (Japanese IME): tested by hand on every view change. `isComposing` and preedit must behave as today.
- Scope: about 15–25 thousand lines all told. The core (stage 2) is the largest part and the easiest to test.
