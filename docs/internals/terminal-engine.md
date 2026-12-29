# cmds terminal engine (#1047)

Goal: a terminal engine of cmds' own, so cmds no longer depends on GhosttyKit (libghostty). The work is staged. Each
stage stays behind a switch and is compared with libghostty on the same input. Only when the new engine matches does
it become the default. GhosttyKit is removed last.

Status: **paused on 2026-12-29** at stage 4, step 8. The own engine runs only in DEBUG builds with a switch for tests;
every released cmds uses libghostty, and there is no setting. Why, and what would start it again: the last measurement
of [stage 4, step 8](#stage-4-plan-pull-requests).

## The boundary that already exists

The app shell uses the engine only through `App/Sources/Terminal/TerminalSurface.swift`:

- `TerminalEngine.makeSurface(config:)` makes a surface. `TerminalEngineProvider.shared` picks the engine
  (`GhosttyTerminalEngine`, or the own one in a DEBUG build started with `CMDS_TERMINAL_ENGINE=cmds`).
- `TerminalSurface` holds the view, input (`sendText`, `typeText`, `pasteText`, `focus`, `keyboardRedirect`) and
  screen reads: `visibleText`, `visibleTextInOneRead` (#1179), `visibleStyledRows`, `cursorPosition`, `gridSize`, `scrollbackText`, `scrollbar`,
  `historyRows`, `historyStyledRows`, `screenRows`, `screenText(ansi:)`, `scroll(toRow:)` and `cellRect`. It also
  covers search (`search`, `navigateSearch`, `endSearch`), process facts (`foregroundProcessGroupID`,
  `shellPromptState`) and person-input facts (`lastKeyDownAt`, `lastKeyWasReturn`, `isComposing`, `noteHumanInput`).
- `outputStamp` (#1158) changes whenever the program wrote to its terminal: on libghostty the pty's mtime (`stat` of
  the tty `ghostty_surface_tty_name` names, looked up again after the child exits), on the cmds engine the time output
  last came. Periodic checks read through `ScreenReadCache` (the chat view's once-a-second tick, the
  usage-limit scan): a read is reused while the stamp, grid and cursor stay the same, after two identical reads taken at
  least 0.5 s after the last write and for at most 2 s (`CmdsCore/IdleWork.swift` `ScreenReuse`); an agent hook clears
  it. A screen change without a write to the pty (the terminal's own clear, a reflow) is missed for up to those 2 s.
- `visibleText` reads libghostty row by row (one `ghostty_surface_read_text` per row: rows stay rows, soft wraps are
  not joined). `visibleTextInOneRead` (#1179) reads the viewport with one rectangle selection, about ten times
  cheaper, but libghostty's text reader joins soft-wrapped rows and leaves out blank rows at the end; it returns the
  row count so a caller can tell (`ClaudeLimitDetector.screenToScan`). Engines that read the screen at once anyway
  return `visibleText()`. After an update of `vendor/ghostty`, check that its text reader (`src/terminal/formatter.zig`)
  still writes at most one line break per row and none for blank rows at the end: `screenToScan` relies on it, and a
  change would make the usage-limit scan miss messages without an error.
- `TerminalSurfaceDelegate` reports title, working directory, bell, notifications (OSC 9/777), focus, close, child
  exit, link clicks, key input, search requests and results, command end (OSC 133;D), shell exit and progress
  (OSC 9;4). These arrive asynchronously on the main queue, except `tookSpinnerFrame` (#1173): asked synchronously
  during libghostty's tick for a title where only an agent's spinner glyph moved, it returns true when the delegate
  took the frame in place (no `didChangeTitle` follows) and must not call into the engine.

Everything libghostty-specific lives in `App/Sources/Terminal/Ghostty/`: 6 files, about 2,700 lines, 50 distinct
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

The 50 `ghostty_*` calls, by `TerminalSurface` role:

| Role | Calls |
| --- | --- |
| App and config | `ghostty_init`, `ghostty_app_new`, `ghostty_app_tick`, `ghostty_app_update_config`, `ghostty_app_set_focus`, `ghostty_app_keyboard_changed`, `ghostty_config_*` (new, load default/recursive/file, finalize, get, diagnostics, free) |
| Surface life | `ghostty_surface_new`, `ghostty_surface_config_new`, `ghostty_surface_free`, `ghostty_surface_userdata`, `set_size`, `set_content_scale`, `set_display_id`, `set_occlusion`, `set_focus`, `set_color_scheme`, `size`, `draw` (a synchronous frame when a surface becomes visible, #1171) |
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
   - **Keys** (`VTKeyEncoder`): a port of libghostty's `input/key_encode.zig` and `function_keys.zig` (legacy keys,
     modifyOtherKeys state 2, fixterms CSI u, the kitty keyboard protocol, macOS Option-as-Alt). Every call in
     libghostty's own encoder tests is turned into `VTFixtures/key-encode.json` by
     `scripts/vt/convert-key-encode-tests.py` and must give the same bytes. The terminal keeps the modes the
     encoder reads (1, 66, 67, 1035 and 1036 on at start as in libghostty, XTMODKEYS 4;2, kitty flags).
   - **Mouse, paste, focus** (`VTMouseEncoder`, `VTPaste`, `VTTerminal.focusReport`): ports of
     `input/mouse_encode.zig` (X10, UTF-8, SGR, urxvt and SGR-pixel reports; moves sent once per cell; drags outside
     the view only with a button held) and `input/paste.zig` (xterm's unsafe bytes as spaces, the 2004 frame,
     newlines as CR without it, the safety checks). Their tests' cases are ported one for one.
   - **Process** (`VTPTY`, `VTShellCommand`): a pty set up as libghostty sets it up (IUTF8 on, the master
     close-on-exec, a new session whose controlling terminal is the tty, the usual signals back to their defaults),
     started with `posix_spawn` (`POSIX_SPAWN_SETSID` and opening the tty by name make it the controlling terminal,
     so no Swift code runs after a fork). The shell runs as libghostty runs it on macOS:
     `/usr/bin/login [-q] -flp USER /bin/bash --noprofile --norc -c "exec -l SHELL"`.
   - **What a pane's shell gets today** (`scripts/vt/read-libghostty-shell-env.py`, a pane of an isolated DEBUG
     instance; values with the app path, home and user replaced): the chain is the app, then
     `login -flp USER /bin/bash --noprofile --norc -c exec -l /bin/zsh`, then `-zsh`. libghostty adds `TERM=xterm-ghostty`
     with `TERMINFO=<app>/Contents/Resources/terminfo`, `COLORTERM=truecolor`, `TERM_PROGRAM=ghostty` and its
     version, `GHOSTTY_RESOURCES_DIR`, `GHOSTTY_BIN_DIR` (also appended to `PATH`), `GHOSTTY_SHELL_FEATURES`
     (`cursor:blink,path,title`), `GHOSTTY_SURFACE_ID`, and appends its folders to `XDG_DATA_DIRS` and `MANPATH`;
     cmds adds `CMDS_PANE_ID`, `CMDS_WORKSPACE_ID`, `CMDS_SOCKET_PATH`, `CMDS_CLI_PATH` and its `bin` to `PATH`.
   - **Environment** (`VTShellEnvironment`): ports `termio/Exec.zig`'s environment and
     `termio/shell_integration.zig`'s feature list and its setup for zsh (ZDOTDIR), fish and elvish (XDG_DATA_DIRS),
     bash (POSIX mode reading `ENV`, `GHOSTTY_BASH_INJECT`/`RCFILE`, HISTFILE) and nushell
     (`--execute 'use ghostty *'`), command lines split as libghostty splits them; held to their tests and to the
     values read from a pane. `term` and `termProgram` are options: that the own engine announces Ghostty too is
     looked at once more at switch-over (stage 5), when it is known which `xterm-ghostty` capabilities it covers.
   - **Session** (`VTSession`): a pty read on one queue and parsed into a `VTTerminal` on another (up to 256 KB
     wait between them, so a program that writes a lot goes on meanwhile), replies written back, and
     keys, mouse, paste, focus and raw bytes (an agent's typing, an input method's committed text) encoded for the
     program; tested end to end with `/bin/sh` (typing through the key encoder, a DSR reply read by the program,
     SIGHUP on close). Input-method preedit stays in the view: only committed text reaches the session. Replies
     and input go to a write queue of their own in the order they were made, so a program that does not read its
     input never stalls the reading (as libghostty's separate writer); the end of the program comes from a process
     source, also while a background job keeps the tty open.
   - **Reading** (`VTSession+Reading`): what the app reads from a pane besides drawing it, in the forms
     `GhosttySurface` gives today: viewport text and styled rows, history rows, screen rows counted from the oldest
     history row, screen text and scrollback text with soft wraps joined, and the scrollbar (rows pruned past the
     scrollback limit counted as libghostty's `pruned_rows`). The alternate screen has no history.
   - **Terminfo**: the corpus cases `terminfo-edit` and `terminfo-attrs` run every output capability of
     `xterm-ghostty` (`infocmp -1 -x`) with parameters filled in. Left and right margins (DECLRMM, mode 69, and
     DECSLRM, `CSI l;r s`; terminfo `Enmg`/`Cmg`/`Clmg`) were missing and are ported from `Terminal.zig`: printing
     and wrapping at the right margin, CR, cursor moves, tabs, IND/RI, SU/SD, IL/DL and ICH/DCH between the
     margins, CUP/HPA/VPA and CPR relative to the left margin in origin mode, and resets on mode 69 off, DECSTR and
     resize; tested with Terminal.zig's margin tests. Character sets were missing too (terminfo `smacs`/`acsc`, the
     line drawing of ncurses and tmux borders): G0–G3 designated with `ESC ( ) * +` and `B`/`A`/`0`, SI/SO,
     LS2/LS3 and SS2/SS3, saved with the cursor and kept across the screens, as `charsets.zig`. Both cases match
     libghostty's screens. Reverse wrap (modes 45 and 1045) is ported from `Terminal.cursorLeft`, for BS and CUB.
     Modes are saved and restored (XTSAVE, XTRESTORE). The size is told when asked (`CSI 14/16/18/19 t`) and with mode
     2048 when it changes, the focus also when mode 1004 is switched on. DECRQSS and XTGETTCAP are answered
     (`VTTerminal+DCS`).
     Columns are inserted, deleted and scrolled (DECIC, DECDC, DECBI, DECFI); SL and SR are not in
     libghostty either.
     DECSED and DECSEL leave protected characters (DECSCA, SPA); after SPA so do ED, EL and ECH.
     The pointer has the shape OSC 22 names. Visibility is reported (mode 2033), and text for a status line (DECSASD) is
     not shown. The columns are the view's: modes 3 and 40 (DECCOLM) are not known.
     Programs are told they run in Ghostty 1.4.1 (`VTTerminal.announced`), in the environment and by XTVERSION, as with
     the default engine but for its build's suffix (`-main+…`).
     **Kitty graphics** (`APC G`, `VTGraphicsCommand`): the commands (up to 65 MiB each) are read and the answers written
     as in `graphics_command.zig`, but that the keys after an unknown long one still count. **Images** (`VTImageLoader`, after `graphics_image.zig`): from the
     command, several of them, a file, a temporary file (removed, if it is in a place for those and named as the protocol
     says) or shared memory (removed); RGB, RGBA and PNG, deflated or not; up to 10,000 pixels a side and 400 MiB, sent
     and decoded. Kept as RGBA with the alpha multiplied in, as the renderer draws them. PNG is read with ImageIO, which
     follows a file's colour profile (libghostty takes its colours as sRGB), after a check that all its rows are there and
     undamaged, for ImageIO shows a part as well.
     **Placements** (`VTImageStore`, `VTScreen+Images`, after `graphics_storage.zig` and `graphics_exec.zig`): each screen keeps
     320 MB of images; when full, those that show nowhere go first, then those that show, in each group the transient before the
     others and then the oldest. It keeps 16,384 placements; for more, the highest rows' go. A placement is at an
     absolute row (as the selection), virtual, or relative to another, with which it goes. It scrolls with the text into the
     history; with a scroll region only when it is wholly in it, and then loses what gets past the edge. ED 2 and 22 remove the
     images on the screen and free all that then show nowhere, ED 3 those that begin in the history, a resize takes them along with the text. Unlike there, one
     whose first row has left the history (or the alternate screen) shows until its last has, and a transfer that failed ends
     with its last part.
     **Drawing** (`VTScreen+ImageDrawing`, `VTImagePlaceholder`, `VTImageTextures`, after `graphics_unicode.zig`,
     `terminal/render.zig` and `renderer/image.zig`): each frame takes the placements in the viewport, sorted by z and id: below
     the cells' backgrounds (z under -2^30), below the text (z under 0) or over it. Placeholders (U+10EEEE with marks) show their
     part of a virtual placement, always below the text. A terminal keeps the textures of its last frame, and 64 MB of others it still
     has the images of. Images paint a frame 64 times over at most; those below are left out. Unlike there, an image's colours are
     taken as sRGB, as all others are, and parts are not rounded to whole pixels, so they meet without a seam.
     **Animations** (`VTImageAnimation`, after `graphics_animation.zig`): each frame is kept whole and counts for the 320 MB. The
     renderer lets those in the viewport go on before each image and asks for the next one when a frame is due; unlike there, an
     animation nobody sees waits (there a placement anywhere is enough), and after the frame that shows is deleted, the one that
     takes its place shows.
   - **Kitty's clipboard protocol** (`VTClipboardProtocol`, OSC 5522, after `kitty/clipboard*.zig`): programs read and write the
     clipboard by MIME type, in parts (64 MB a write, 64 types and 64 other names, four types a read). A read is asked for as with OSC 52, except which
     types there are; a refusal is told too (EPERM). With mode 5522 a paste is told to the program with a password that lets it read
     once without a question, as long as the clipboard and the foreground program stay the same (there it holds for good). The app maps the types (`TerminalPasteboard`, for both engines). Unlike there, a packet over 1 MB, of
     which the parser keeps only the beginning, ends the write (EFBIG), and passwords are only those of pastes, as cmds never offers
     to remember an answer.
4. **View**: renderer, cursor, selection and copy, search, link detection, scrollbar, focus, the dark and light
   themes, Retina and display changes. Measured against libghostty for CPU while idle and while streaming, memory per
   pane, and key-to-glyph latency.
   - **Sprites** (`VTSprite`): the characters libghostty draws itself so lines join across cells whatever the
     font, into an 8-bit cell bitmap with a quarter-cell padding (`font/sprite/canvas.zig`). So far box drawing
     (U+2500–257F), block elements (U+2580–259F), the corner triangles of the geometric shapes and braille
     (U+2800–28FF), from `draw/box.zig`, `draw/block.zig`, `draw/geometric_shapes.zig` and `draw/braille.zig`.
     Checked against libghostty's reference images (`VTFixtures/sprites`, from `font/sprite/testdata`) at its four
     sizes, every cell of U+2500–25FF and U+2800–28FF (those the font draws must be empty): the rectangle glyphs
     match pixel for pixel; the arcs, diagonals and triangles, antialiased by Core Graphics instead of z2d, within
     19/255 per pixel and 7% of their ink. Strokes are filled outlines (`CGPath.copy(strokingWithWidth:)`): Core
     Graphics' own stroking drops the tip of a sharp mitred corner that z2d draws. The powerline symbols
     (U+E0B0–E0BF, U+E0D2, U+E0D4, `draw/powerline.zig`) too, with z2d's path offset for the half circle's inner
     outline (curves flattened within its 0.1 px tolerance); their long shallow edges differ most between the two
     rasterisers, within 38/255 per pixel and 8.2% of their ink. Branch drawing (U+F5D0–F60D, the git graph
     symbols, `draw/branch.zig`): lines and fading lines match exactly, the arcs as box drawing's, the nodes'
     circles within 30/255 and 8.4%. The decorations and cursors (`VTSpecialSprite`, `draw/special.zig`):
     underline in five styles, strikethrough, overline, and the block, hollow, bar and underline cursors, the block
     ones `cursorHeight` tall; libghostty has no reference images for them, so the tests check the rows and columns
     computed from `Metrics.calc` by hand. The symbols for legacy computing, U+1FB00–1FBEF (`VTSpriteLegacy`,
     `draw/symbols_for_legacy_computing.zig`): sextants, eighth blocks, shaded and checkerboard fills match exactly,
     the smooth mosaics, triangles and diagonal fills within 24/255 and 8% (measured 17 and 5.2%), the corner and
     cell diagonals and circles within 36/255 and 12% (measured 33 and 11.0%). Their supplement, U+1CC00–1CEAF
     (`VTSpriteLegacySupplement`, `draw/symbols_for_legacy_computing_supplement.zig`): the box drawing pieces
     (U+1CC1B–1CC1E, U+1CE16–1CE19), separated quadrants and sextants, octants (U+1CD00–1CDE5) and sixteenth
     blocks match exactly; the twelfth and quarter circle pieces (U+1CC30–1CC3F), the white circle halves
     (U+1CE00, U+1CE01) and ellipse halves (U+1CE0B, U+1CE0C) within 36/255 and 10% (measured 35 and 8.6%). The
     rest of the supplement (U+1CC00–1CC1A, U+1CC1F, U+1CC20, U+1CC40–1CCFF, U+1CE02–1CE0A, U+1CE0D–1CE15,
     U+1CE1A–1CE50) comes from the font, as in libghostty.
   - **Font metrics** (`VTFontMetrics`): the face read as `font/face/coretext.zig` reads it (`hhea`, `OS/2` with
     its typo metrics when the font asks, `post`; the widest printable ASCII advance; "水" for the ideograph width)
     and the cell computed as `font/Metrics.zig` does (rounded width and height, the line gap split, the baseline
     centred, decoration lines from the top, the same estimates and minimums). The cell size matches the one
     libghostty reports for Menlo, Monaco, Courier New and Andale Mono at 11–16 pt on Retina
     (`VTFixtures/cell-sizes.json`, read by `scripts/vt/read-libghostty-cell-sizes.py` from a DEBUG build).
   - **Font fallback** (`VTFontResolver`): which font draws a character, as `font/CodepointResolver.zig` and
     `font/discovery.zig` choose for the regular style: the faces already loaded in order (the primary font has a
     character in any presentation, a fallback only in its own), then for the CJK unified ideographs Core Text's own
     pick (`CTFontCreateForString`, which follows the system's languages), for anything else every installed font
     with the character ranked by libghostty's `Score` (has it, monospace, style, glyph count) and Core Text's pick
     only when none has it, never LastResort; then any presentation. Emoji presentation comes from Unicode unless
     VS15/VS16 asks; colour glyphs are an `sbix` table or the glyphs in `SVG `. A fallback face is sized so its
     ideograph width (else x height, cap height, line height) matches the primary font's in ems; Apple Color Emoji
     is there from the start at the primary's size, before any other emoji font. Different from libghostty: an
     explicit presentation is checked on the glyph also in a face not used yet, not on the font's colour trait.
     `font-codepoint-map` comes first, before the characters cmds draws itself too; the family it names serves other
     characters afterwards, before a fallback is looked for, as in libghostty.
     Bold, italic and bold italic cells (`VTFontStyle`) use the family's own face of that style, the best of those
     Core Text lists for it by the same `Score`, looked for when first needed. A family without one gets it made as
     `Collection.completeStyles` makes it: italic slanted by about 15°, bold by stroking the outlines (points / 14
     pixels, at least 1), bold italic from the real bold face or else from the italic one. A character the style's
     face does not have is drawn in the regular style. libghostty's built-in fonts are tried after the family (step 4
     below). With `font-synthetic-style` off the regular face is used. `font-style*` names the face or turns a
     style off, and `font-variation*` sets the axes of a variable font (`VTFontChoice`). Different from
     libghostty: an axis set to `nan` or `inf` is left out; a made bold space is empty rather than
     a blank bitmap; an emoji family without letters is used as it is for bold and italic. As in libghostty, sharp
     corners of a made bold can be cut by a fraction of a pixel at the bitmap's edge from about 15 pt up.
5. **Switch-over**: Settings › Advanced › Terminal engine (libghostty | cmds, experimental), for new panes. Both
   engines run side by side in daily use. Once there is a week without a regression, the new engine becomes the
   default; one release after that, GhosttyKit and `vendor/ghostty` are removed.

Each stage is its own issue and PR series, with an adversarial review (agy). Every merge runs the corpus in CI.

## Stage 2 plan (pull requests)

Each PR adds code to CmdsCore only (`Sources/CmdsCore/VT/`). Nothing in the app calls it yet. Every PR has unit tests and a
random-input test that checks the grid keeps its size and nothing traps.

1. **Parser** (`VTParser`): DEC state machine, UTF-8 with maximal-subpart replacement, CSI with `:` sub-parameters, OSC,
   DCS, SOS/PM/APC. Bounds: a CSI with more than 24 values is no command, as in libghostty, 4 intermediates, 1 MiB strings. DEL ignored in
   escape and DCS states; C0 other than BEL, CAN, SUB and ESC ignored inside OSC.
2. **Screen basics** (`VTScreen`): cells with styles, print with pending wrap (used as the autowrap mode says when
   the next character comes; ended by what moves the cursor, kept by tabs and scrolling), cursor moves with one-sided margins, erase/insert/delete that never
   leave half a wide character, scroll regions (a region at the top scrolls into the history, as in libghostty), tab stops, an explicit `0`
   as libghostty reads it (`1` for the cursor's movement, ECH, ICH and REP, nothing for tabs, IL, DL, DCH, SU and SD).
3. **Graphemes and widths** (`VTWidth`, `VTGraphemeBreak`): libghostty's own table of widths and grapheme classes
   (`generate-width-tables.py`) and its rules. A character joins the one in the cell before the cursor when they belong
   together, whatever came between; at most 65 scalars a cell.
4. **Screens and modes**: 47, 1047 and 1049 kept apart; per-screen saved cursor and keyboard flags, margins and
   origin mode shared as in libghostty; mouse modes switched off only by their own number; multi-parameter SM/RM; RIS resets everything but the colours of OSC 10 to 12; DA, DSR
   (origin-relative) and DECXCPR replies.
5. **SGR and OSC** (`VTTerminal`): SGR colours with missing arguments ignored without running them as other codes;
   OSC 0/2/4/7 (local host only)/8/9/9;4/10–12/21/52 (target kept; reads asked, never answered silently)/133/777 with field-exact
   parsing and length caps; the link table reference-counted and capped.
6. **Scrollback and resize**: the rows packed (`VTPackedRow`), the oldest dropped at the limit; same-size resize does nothing; resizes
   are a port of libghostty's (`VTScreen+Resize.swift`): the screen is always the last rows, so a lower one pushes rows
   into the history after blank ones at the end are dropped, and a higher one takes rows back when the cursor is on the
   last row; wrapped lines are wrapped again, wide characters kept whole, both cursors, the selection and the viewport
   moved with their text; the alternate screen, and with autowrap off the primary one, is cut or padded; a prompt the
   shell draws anew (OSC 133;A `redraw=`, on unless it says otherwise) is blanked.
7. **Corpus check**: recorded byte streams from real sessions replayed through the engine and compared cell by cell
   with libghostty's screens (read through `TerminalSurface.visibleStyledRows` in a DEBUG API). Differences are listed
   per case; stage 3 starts when the agreed cases match.

## Corpus (stage 2, PR 7)

libghostty owns the pseudo-terminal, and it has no hook that hands out the bytes it reads. The corpus is therefore
recorded outside cmds and replayed into both engines, so the app does not change for it.

- **Recording**: a program runs under `script -q -r FILE -F` (macOS `script(1)`: output with timestamps, flushed per
  write) in a pane of a fixed size. The size is written next to the file (`cols x rows`). Cases: shell prompt and
  `ls --color`, `vim` and `less` (alternate screen, scroll regions), `htop` or `top` (full redraws), `git log` with a
  pager, Claude Code, Codex and agy sessions (synchronized output, OSC 8/9/133), Japanese and emoji text, a resize in
  the middle, and `tput`-driven edge cases. Nothing private: cases are made in a scratch folder, and the files are read
  before they are kept.
- **Replay into libghostty**: a test build of cmds (isolated support folder) opens a pane of the recorded size and
  writes the recorded output to it with a small replay tool (raw bytes, no timing), then reads the screen through a
  DEBUG API built on `TerminalSurface.visibleStyledRows` and `historyRows`.
- **Replay into the own engine**: the same bytes go through `VTTerminal` in a unit test, chunked at random points
  (grapheme and escape sequences split across reads).
- **Compare**: per cell, text first, then width, then style (colours resolved to the same palette). The report lists the
  first difference per row and a count per case. Known differences that are libghostty's choices, not VT behaviour
  (for example its own default colours), are listed once and ignored by name.
- **Bounds**: a case is at most 4 MiB of output. The replay tool and the comparison run only in test builds.
- **Files**: a case is a folder in `Packages/CmdsCore/Tests/CmdsCoreTests/VTCorpus/` with `output.rec`, `case.json`
  (size, and resizes as byte offsets of the output) and, once read from libghostty, `libghostty.json` (rows and
  history as `StyledRow`s, the cursor). `VTScreen.styledRows()` reads the own engine in the same form. Synthetic cases
  (styles, the alternate screen, a resize) are recorded with `scripts/vt/make-synthetic-corpus.py`; real programs
  (`ls` with colours, `git log --graph`, `less`, `vim`, a `tput` script, `seq` into the scrollback, an
  interactive shell with an OSC 133 prompt, synchronized output, emoji and other graphemes terminals disagree on) with `scripts/vt/record-program-cases.py`,
  in an 80 × 24 pty, in a scratch folder with a made-up repository, without user configuration, keys typed with
  pauses. Every case is
  also replayed in random chunks and one byte at a time: the screen must not change.
  libghostty's rows are text without cell widths, so they are laid out with `VTWidth`; the own engine's rows keep
  their real widths. A width disagreement therefore shows as text in another column. What libghostty's text cannot
  show (two cells whose characters Swift joins into one grapheme) is out of reach of this comparison.
- **Random output against libghostty-vt** (#1193, #1205): `scripts/vt/compare-printing.py` feeds random output to both
  and compares every cell's scalars, width, style and link, the rows' wrap and prompt marks, the history and the cursor:
  characters that join, are wide or have no width, SGR, cursor movement, margins, wrap, insert and origin modes, editing,
  REP, character sets, tab stops, DECALN, DECSTR, prompt marks, both screens (47, 1047, 1048, 1049), parameters left out,
  0 or too many. 14 of 60,000 inputs differ: the colour of the empty cell a wide character left at the edge, once that
  character is gone, and a wide character past the right margin of a two-column region. 400 inputs with libghostty's
  answers are unit tests (`VTPrintingTests`). With `--resizes`, up to four
  a run, 66 of 5,000 differ, and 400 that do not are unit tests as well. Most of the 66 are two differences made on
  purpose. libghostty keeps the rows ED 22 erases on the alternate screen in a history nobody sees and shows them again
  when the screen gets higher. And when a line is as wide as the screen and the cursor is after it, libghostty joins the
  next line to it at the next resize, though a line feed came between (`$ make` at a width of 6, a line feed, wider
  again); here the line feed ends it. The others are an emptied edge cell whose row is in the history already, the
  cell a wide character left at a right margin, and its colour.
  As there, everything from the prompt on is blanked when the shell draws it anew, so output of a shell that sends
  OSC 133;A and B but never C goes too.
- **Reading libghostty**: `scripts/vt/read-libghostty-screens.py APP` starts a DEBUG build as an isolated instance and
  calls `debug.vt_replay` per case: an off-screen surface runs `/bin/sh` with the pty in raw mode and writes the parts
  with `cat`, the app sizing the surface before each part (the login banner is cleared first). The screen is read once it stays
  the same.

## Stage 4 plan (pull requests)

Stage 3 left a `VTSession` that runs a program and answers everything a surface is asked for as text (plain and
styled rows, history, screen text, scrollbar). Stage 4 draws it and takes input from a view, in the app, behind a
DEBUG-only switch until stage 5. Each PR has unit tests where the logic allows (CmdsCore) and a check against
libghostty in an isolated DEBUG instance where it does not (the view).

1. **Font and cell metrics** (CmdsCore, Core Text): the cell size from the font as `font/Metrics.zig` computes it
   (advance of the widest ASCII, ascent/descent/line gap rounded the same way, underline and strikethrough
   positions and thicknesses), fallback with `CTFontCreateForString` (`font/CodepointResolver.zig`), emoji in
   colour, wide glyphs fitted to two cells. The cell size is checked against the one libghostty reports for the same
   font and size; the other metrics by step 4's image comparison. Done in two PRs: the metrics first, then fallback,
   emoji and wide glyphs with the glyph cache.
2. **Surface adapter** (`VTTerminalSurface`, app): `TerminalSurface` over `VTSession` with a simple Core Text view so
   the app's paths (agents, schedules, the phone's sync, export, `screenRows` search) run on the own engine early.
   The grid size comes from the view's bounds, padding and step 1's cell size, on every layout and font-size change,
   and goes to the session and the pty (SIGWINCH). `cellRect(viewportRow:column:width:)` maps cells to view
   coordinates. Adds what the read side lacks: `shellPromptState` from OSC 133 marks kept per cell and row as
   libghostty keeps them (`semantic_content`, `semantic_prompt`, cmds' patch 0003's count), the command's exit code
   and duration from OSC 133;C to D (`commandFinishedWithExitCode`), and `screenText(ansi:)` as
   `ghostty_surface_read_text_vt` writes it (the own engine writes it now: `VTSession.screenText(_:ansi:)` ports
   `formatter.zig`'s VT output byte for byte, SGR, CUF, ECH, OSC 8 and the kept blank rows at the end; the one
   difference is that Ghostty closes and reopens the style and link at each of its memory pages, which the own engine
   does not have). The program's requests to the host go through the same paths as today:
   an OSC 52 clipboard read is by default (`clipboard-read`) answered only after a person allows it in the confirmation
   `GhosttyRuntime.confirmReadClipboard` shows (denied without one, never answered silently); OSC 52 writes, OSC
   9/777 notifications, OSC 9;4 progress, titles and the working directory through the surface delegate.
   First PR: `VTTerminalSurface` and `VTTerminalView` (app, `Terminal/VT/`), used by DEBUG builds started with
   `CMDS_TERMINAL_ENGINE=cmds`. The shell starts as libghostty starts it (login(1), `VTShellEnvironment`); the grid
   follows the view's size; text cmds sends is split as `GhosttySendText` splits it (`VTTextInput`: printable runs,
   Return, Tab, Backspace, Escape and Ctrl+letters as keys, other escape sequences as they are); keys go through
   `VTKeyEncoder` with the Mac key codes of libghostty's `keycodes.zig` (`VTKey(macKeyCode:)`). OSC 52 reads are
   by default answered only after the sheet's Allow (`VTHostRequests.clipboardReply`); writes go to the standard clipboard as
   libghostty's `clipboard-write = allow` does; OSC 133 C to D reports the command's exit code and run time as
   `Surface.zig` does (`VTHostRequests.CommandTimer`); `screenText(ansi: true)` is the VT form above. Not yet: search, scrolling back
   (steps 6–7), and link opening, which step 7 adds with the scheme allowlist.
3. **Box drawing and block elements** (CmdsCore): drawn as shapes, not taken from the font, as `font/sprite` does,
   so the line drawing of #1074 (DEC Special Graphics, U+2500–U+259F, powerline separators) joins without gaps.
   Unit tests rasterize every glyph at cell sizes from 5×10 to 40×80 at 1× and 2× and check that the strokes that
   should meet the cell's edges do; step 4's image comparison covers the look against libghostty.
4. **Renderer** (app, Metal): a glyph atlas (`font/Atlas.zig`), one pass for backgrounds and one for glyphs,
   underline styles, strikethrough, overline, the cursor styles (block, bar, underline; hollow while the view is not
   focused, from the window's key state), padding, the themes and the 256-colour palette, live dark/light changes,
   Retina and display changes. The viewport can show history (an offset kept while output arrives when scrolled up,
   back at the bottom on a key press, as libghostty does). Overlays are drawn from ranges the later steps give it:
   selection, search hits and the selected hit, the hovered link's underline and the input method's preedit at the
   cursor. Frames are drawn only after output or a change; the only timer is the blink of a focused blinking cursor
   (as libghostty's); synchronized output (mode 2026) holds frames. Checked by rendering the same corpus screens in
   both engines off-screen in an isolated DEBUG instance and comparing the images per cell.
   The glyph side (CmdsCore): `VTGlyphAtlas` packs glyphs into a square texture
   as `font/Atlas.zig` does (skyline, a border of one pixel, doubled when full, the regions written listed for
   the texture upload), `VTGlyphConstraint` is `font/Glyph.zig`'s sizing (symbols scaled down to their cells, emoji
   covering two; tested with its numbers), and `VTGlyphCache` rasterizes each glyph once, as `face/coretext.zig` does,
   into a grayscale or a Display P3 colour atlas, the box drawing and other sprites from `VTSprite`. Differences: an
   atlas stops at 8192 pixels a side (a glyph that finds no room then stays missing, where libghostty tries again) and
   grows as often as one glyph needs, not once; a glyph over 4096 pixels a side is not drawn; two characters that share
   a glyph but not a constraint are drawn separately (libghostty's key leaves the constraint out); the counters start
   at 0 and a glyph's place in a grown atlas can differ, which no pixel shows.
   `VTSymbols` has libghostty's sizes for the icons of Nerd Fonts (`VTNerdFontTable`, generated from its table by
   `scripts/vt/generate-nerd-font-table.py`; run it again after a libghostty update) and which cells a symbol may use
   (`constraintWidth`). The icons themselves come from the built-in symbols font.
   The underlines, strikethrough, overline and cursors (`VTSpecialSprite`) are kept in the grayscale atlas too.
   Shaping is in as well: `VTShaper` splits a row into runs as `font/shaper/run.zig` does (by face and by style
   but the background, at the selection's edges, around the cursor by default, inside "fl", "fi" and "st") and shapes them with
   Core Text as `font/shaper/coretext.zig` does, `liga` on by default and left to right; tested with its cases. Differences: a
   joiner the run's face lacks is left out (Core Text would change the font, and libghostty draws the other font's
   glyph numbers with its face); a sprite with a joiner or a presentation selector stays the sprite; a selection of
   the first column alone also ends a run; a run is looked up by its text, not by a hash alone, and the cache is
   limited by characters too. The first use of a character no font here has yet can take many milliseconds (font
   discovery), which the renderer has to keep off its frames.
   The passes: `VTRowBuilder` turns a row of cells, its selection,
   search hits and hovered link into a background a cell and the glyphs over them (`VTRowDrawing`, `rebuildRow` of
   `renderer/generic.zig`: the order of lines and text, inverse, faint, invisible, `bold-color`, the selection and
   search colours of `VTColorScheme`), and places the cursor; `VTMetalRenderer` draws them, one triangle for the
   backgrounds and one rectangle a glyph, with libghostty's shaders for its macOS defaults (`alpha-blending = native`,
   sRGB colours shown as Display P3) and `minimum-contrast`. Tests draw into a texture and check the pixels against
   the atlas and Core Graphics' colour conversion. One builder draws equal rows with equal colours alike, so a row's
   drawing can be kept until it changes. Differences:
   - The input method's text is put into the row's cells (`Row.compose`), so it is shaped like text there, moves left
     at the edge and shows its end when wider than the row.
   - The edges of emoji are as Core Graphics blended them; the libghostty in use here converts them once too often,
     which darkens them.
   - The shaders are compiled when the first renderer is made (half a second the first time on a Mac, so not on the
     main thread).

   The view uses them (`VTTerminalView`, DEBUG builds with `CMDS_TERMINAL_ENGINE=cmds`). `VTScreenRenderer` makes the
   images on one queue for all terminals: it reads the screen under the session's lock (nothing while mode 2026 holds it, a
   second at most), finds fonts, shapes, and draws into an `IOSurface`; the main thread only sets it as a layer's
   contents. One frame is made at a time and what comes meanwhile becomes one more, `updateLayer` asks at most once a
   display frame and not for a window nobody sees, and a row is drawn again only when it changed, also after it scrolled.
   The session's lock lets whoever waits go before the parser of the output (`VTSessionLock`), or a flood would hold up
   the renderer and the main thread. Terminals with the same font share its glyphs. The cursor blinks (0.6 s a half, as
   there) only in the focused view of the key window, and stays on while output comes; while nothing else changes, it
   goes from one to the other of two images made once (`VTSession.drawingState` tells). A terminal nobody sees frees its
   images; shown again, it draws one before it appears.

   `scripts/vt/compare-engine-images.py` shows the same output in both engines in isolated background instances and
   compares the images (what the layer is given, not its place on the screen). In Menlo, 9 of the 15 corpus cases are the same to the pixel; the others differ in the edges of
   emoji (above), by up to 28 of 255 at the edges of curly lines and slanted separators.

   A program that sets mode 2026 again right after unsetting it, without a pause, shows few of its frames, as there: a
   frame is only made while the mode is off.

   The default font is libghostty's (`VTBuiltInFonts`, files in `App/Resources/Fonts` from the archives its build uses):
   JetBrains Mono when no family is set or the one set is not installed, and in any other family for the characters it
   lacks, then the icons of Nerd Fonts, both before Apple Color Emoji as in `SharedGridSet.collection`. The page of styles
   in that font differs in 0.04 % of its pixels, in the same places.

   Colours a program sets (OSC 4, 10 to 12 and kitty's 21, their resets, `VTTerminal+Colors`) take the place of the
   user's in the image and in the answers to its questions, as in `stream_handler.zig`; `VTColorSpec` reads every form of
   `RGB.parse`, X11's names included. RIS and DECSTR reset only the palette. One sequence gets at most 512 answers;
   libghostty sends none when they outgrow its buffer (about 25). It also drops an OSC 4, 10 to 12 or 21 longer than 2048
   bytes, which is applied here.

   The config is read by cmds itself: `VTConfigFile` reads the files libghostty reads, those they include and the theme
   under them (one, or one for each appearance), `VTUserConfig` the keys as `Config.zig` parses them: the font's size
   and its families, several and for each style (`VTFontFamilies`; one that is not installed is passed over, and the first
   regular one makes the cells), colours with `palette-generate`, the cursor with `cursor-opacity`, the selection, the
   search, `minimum-contrast`, `window-padding-x`, `-y` and `-balance` (`VTGridLayout`), `window-padding-color`, `osc-color-report-format`. It is read again when the terminal font or
   size in cmds' Settings changes, not when a file does. A program that asks (CSI ? 996 n) or wants to be told (mode 2031) learns the appearance; from libghostty it
   learns the dark one only when the theme is a pair. With three configs, the
   images of both engines are the same to the pixel (`CONFIG=` of the comparison script).

   At a password prompt (the program reads lines and does not show them) the cursor is a lock. That is asked for with
   each image, and five times a second only while the lock shows: with a cursor that does not blink, it comes with the
   next output. There it is asked for all the time, but not while the terminal has no focus.

   The user's `font-feature`, `font-synthetic-style`, `font-thicken`, `font-thicken-strength`, `font-shaping-break` and
   `adjust-` keys are in `VTFontLook`, a part of the font families as the chosen styles, axes and replaced characters
   are, so terminals share glyphs only when all of these agree.

   Not yet in the renderer: background images and opacity, `window-colorspace`, linear blending and custom shaders.
5. **Input view** (app): the keys of `GhosttySurfaceView` through `VTKeyEncoder` (key codes to `VTKeyEvent` as
   `GhosttyInput` maps them); `lastKeyDownAt`, `lastKeyWasReturn` (Return alone, not an input method's commit),
   `noteHumanInput`, `terminalSurfaceDidReceiveKeyInput` and `didBecomeFocused` kept as today;
   `NSTextInputClient` with preedit and `isComposing`, `firstRect(forCharacterRange:)` from `cellRect` so the
   candidate window sits at the cursor; the menu's Copy, Paste (bracketed when asked, the unsafe-paste confirmation
   as today), Paste as Plain Text and Select All; the key bindings cmds uses from the user's terminal config
   (`start_search`, `search_selection`, font size); `scroll(toRow:)`, wheel scrolling and the alternate scroll mode
   (1007); drag and drop of files as quoted paths; focus reports. Mouse events go to the program while it reports
   the mouse, and to selection and links while it does not or with Shift held, as in libghostty. The Japanese input
   method is tested by hand on every change of this PR.

   The keys are in (`VTTerminalView.keyDown`): every key without a binding goes through the input method first.
   What ends a composition is sent as text, everything else as the key with its text. Option is Alt when `macos-option-as-alt` says so or, without it, on the US
   layouts (`OptionAsAlt.standard`). Releases and the modifiers themselves go to a program that asks for them (Kitty's
   keyboard protocol), without those of keys that did something here, and with those of the last key and the held
   modifiers when the view loses the keyboard (`VTHeldKeys`). ⌘ and ⌃ keys go to the main menu first; ⌘ keys nobody claims go to the program.
   Dropped files (quoted paths) and text are pasted, and Bigger, Smaller and Actual Size change one pane.
   `outputStamp` is the time output last came.

   Scrolling back is in (`VTScreen+Viewport`, `VTScrollWheel`): the viewport follows the output or is pinned to a
   row kept in absolute rows like the selection, so output keeps the same rows shown and rows pruned away leave it at
   the top; scrolling to or past the grid's top row, a resize that brings the pinned row into the grid, an erased
   history (ED 3) and a full reset follow the output again, as `PageList` does; each screen keeps its own viewport
   and the alternate screen always follows. `scrollViewport` takes `PageList.Scroll`'s active, top, row, delta_row
   and delta_prompt; the reads (`visibleText`, `visibleStyledRows`, `historyRows`, `scrollbar` with the real offset,
   `screenContents`, the cursor's viewport cell) and the mouse's cells follow it. The wheel goes as
   `Surface.scrollCallback` sends it: cursor keys on the alternate screen with mode 1007 (on by default) and no mouse
   reporting, wheel buttons 4–7 to a program that reports the mouse, else the viewport, with
   `mouse-scroll-multiplier`'s defaults (precise ×1, discrete ×3, macOS ticks at least one). A key that sends
   something, typed or sent text and a paste go back to the output (`scroll-to-bottom = keystroke`; output does
   not). `scroll(toRow:)` moves the viewport, and the engine's search scrolls the selected hit to the top when none
   of its rows is shown (`TerminalSearch.select` with `if_needed`).

   The keys are libghostty's macOS defaults that do something in cmds (`VTKeybinds.standard`, written as
   `keybind` lines; ⇧⌘V, `write_screen_file` and others are left out and go to the program) and the user's own
   `keybind` lines, read as `Binding.zig` reads them: places and characters of keys, `unconsumed:`,
   `performable:`, sequences (`ctrl+a>n`), `chain=`, `unbind` and `clear`. Not read are key tables, and
   `global:` and `all:` work only in the pane the key is pressed in. The main menu gets its keys first.
   `VTKeyBinding` has the actions a pane of cmds knows: scrolling, prompts, `text`, `csi` and `esc`, the
   selection (⇧ with an arrow, Page Up, Page Down, Home or End moves its end and keeps it in sight), copy,
   paste, the text size, searching, `reset` and `clear_screen`; the others (tabs, windows, splits,
   `write_screen_file`, `end_search`) do nothing, and the key of a user's line with one is not sent, unless it
   is `unconsumed:` or `performable:`. A "performable" binding with nothing to do lets its key go to the
   program. ⌘K clears the screen and the history (`VTScreen.clearAll`): at a prompt all of it, and the shell
   draws its prompt again on a form feed; in a running program what is above the cursor; on the alternate screen
   nothing. libghostty clears the history first, so the screen of a prompt stays in it; here it goes too. None
   of these work while the input method composes.

   A selection drag at or past the top or bottom edge (within a pixel, `autoscroll_buffer`) scrolls a row every
   15 ms (`selection_scroll_ms`) and drags the selection to the pointer's cell again
   (`SelectionGesture.autoscrollTick`) until the pointer moves back in, the button goes up or the press's screen
   is gone.
6. **Selection and copy** (CmdsCore model, app gestures): character, word (`selection_codepoints.zig` word
   boundaries) and line selection, rectangular with Option, selection kept while output scrolls it, scrolling while
   a drag passes the edge, copy with soft wraps joined as `screenText` joins them.
   The CmdsCore model is in (`VTSelection`, `VTScreen+Selection`, `VTSession+Selection`): `Selection.zig`'s order,
   corners, `contains`, `containedRow` and `adjust`, and `Screen.zig`'s `selectWord`, `selectWordBetween`,
   `selectLine` (whitespace and semantic prompt boundaries), `selectAll` and `selectionString` (the plain formatter
   with soft wraps unwrapped and trailing spaces trimmed), with their tests. The selection is kept in absolute rows
   (screen row plus `removedRows`, the rows gone from the top), so it stays on its text as rows scroll into the
   history; points on evicted rows read as the top left cell (libghostty moves pruned pins there, per page rather
   than per row), a resize maps them through the reflow, and switching screens clears it, as in libghostty.
   The app's gestures are wired (`VTSelectionGesture`, `SelectionGesture.zig` with its tests, in `VTTerminalView`):
   single, double and triple clicks (cell, word, line) and their drags with the 60% cell threshold, Option for a
   rectangle, Shift-click extending after the double-click interval, the selection drawn under the text, cleared
   (by default) by a key or input method composition that sends something; a right click selects the word for the menu; ⌘C
   copies `selectionText`, Select All selects history and screen. While the program reports the mouse, presses,
   releases and moves go to it (`VTSession.mouse`) and Shift selects instead, unless the program gets it too. Not yet: Force Touch word
   selection. A click in the shell's command line that selects nothing moves the cursor there (`VTPromptClick`,
   `Surface.maybePromptClick`), when the shell's integration takes that (OSC 133;A;click_events or cl): fish
   gets the click, zsh and bash get left and right keys, one for each character typed in between; a wide
   character is one step, where libghostty sends two. `VTBehaviour` has the keys of the user's config about the
   mouse, the selection and the clipboard: `cursor-click-to-move`, `mouse-reporting`, `mouse-shift-capture`
   (with XTSHIFTESCAPE), `mouse-scroll-multiplier`, `mouse-hide-while-typing`, `middle-click-action`,
   `right-click-action`, `click-repeat-interval`, `selection-clear-on-typing`, `selection-clear-on-copy`,
   `copy-on-select`, `selection-word-chars`, `scroll-to-bottom` (`keystroke` only, not `output`),
   `clipboard-read`, `clipboard-write`, `clipboard-trim-trailing-spaces`, `clipboard-paste-protection`,
   `clipboard-paste-bracketed-safe`, `link-osc8` and `link-url`.
7. **Search and links** (CmdsCore model; app highlights, hover and clicks): the find bar's search over history and
   screen off the main thread (plain text, ASCII case-insensitive, hits counted and selected from the bottom and
   updated as output arrives, as libghostty reports them through `searchDidUpdate`), OSC 8 links and detected URLs
   and paths (`renderer/link.zig`'s patterns), ⌘-click and the hover underline. A path is resolved against the
   shell's directory and kept only when the file exists, then given to the delegate's `openLink`; when it declines,
   the link opens with the default app. Only links with an allowed scheme open: the schemes of libghostty's URL
   pattern (`config/url.zig`: http, https, file, mailto, ftp, ssh, git, tel, magnet, ipfs, ipns, gemini, gopher,
   news) and plain file paths. The same list applies to OSC 8 links, which libghostty opens with any scheme: a
   program cannot make a click run a custom URL handler.
   Detection is ported: `VTLinkDetector` is url.zig's pattern in ICU (passing url.zig's whole test table) and finds
   the link under a cell on its logical line, as `linkAtPin` does (soft wraps joined, cut at a semantic-content
   change). The ICU pattern escapes `[:`, `$` and `&` in classes and writes the unbounded `(?<!\$\d*)` as the
   equivalent `(?<!\$)`; a link ending in a wide character also covers its tail column.
   Clicks are wired (`VTLinkHit`, `VTTerminal.link(at:)`, as `Surface.linkAtPos`): the cell's OSC 8 URI first (the
   hit covers the run of cells with that link; libghostty's is the one cell), else the detected link on its logical line (history included, at most 64 rows each way).
   ⌘-click opens it on the release of a single click that did not drag; the modifiers must be exactly ⌘, Shift left out
   while the program reports the mouse (`mouseModsWithCapture`), so ⇧⌘-click opens links in such programs, whose
   presses otherwise go to them (libghostty also checks links on a reported release; here every reported press
   keeps its release). The pane opens it first (a path in a preview pane, a server's localhost through its forward,
   as with the default engine), else `VTLinkPolicy` with the default app, or Finder for a file that would run.
   ⌘-right-click selects the link instead of the word (`right-click-action = context-menu`). With the link
   modifiers held the link under the pointer is underlined and the pointer is a hand (`mouseRefreshLinks`: looked up
   when the cell or the modifiers change, also on ⌘ pressed or let go without a move, not during a drag, and not
   while the program reports the mouse unless Shift is held); the underline is looked up again on each draw, so it
   follows the output. An OSC 8 link's underline is its run of cells (libghostty underlines every cell on screen
   with the same link). The pointer is otherwise the program's (OSC 22; the text one at first), and a held
   Shift or Option shows that a drag selects text or a rectangle (`VTPointerShape`).
   `debug.terminal_mouse` drives these through the view's own handlers (right click: its selection only).
   The search model is ported too (`VTSearch`, from `terminal/search`): the plain text with soft wraps joined as
   `PageFormatter` writes it, UTF-8 compared byte for byte with ASCII case ignored, overlapping hits, newest first,
   nothing selected until next (older, from the newest) or previous (newer, from the oldest), both wrapping. Hits
   keep absolute rows (`scrollback.pruned` plus the screen row; `VTScrollback.generation` tells when those stop
   meaning the same rows), so an update searches only the screen and what scrolled into the history since, and drops
   hits that fell off. `VTSession.search`/`navigateSearch`/`endSearch` copy the screen under the lock (constant time)
   and search on a queue of their own, one queued update per burst of output instead of libghostty's 24 ms poll,
   reporting `onSearchUpdate(total, selected)`; a full search of 10,000 rows takes 0.4 s in a debug build. Different
   from libghostty: no page boundaries (libghostty's per-page text can differ in how many line breaks separate blank
   rows, which only a needle with line breaks sees); a selected hit that scrolled into the history stays selected
   (libghostty can move it to the newest when the page leaves its active area); a resize, a cleared scrollback, a
   reset or a screen switch search again with nothing selected (libghostty keeps a per-screen search across a
   switch); a hit ending on a wide character also covers its tail column. Selecting a hit scrolls the viewport to it
   when none of its rows is shown, as libghostty does. The find bar drives it through `TerminalSurface.search`/`navigateSearch`/`endSearch`; the view
   draws the hits in libghostty's default `search-background` (#FFE082) and `search-selected-background` (#F2A57E)
   with black text, reading rows, selection and hits under one hold of the lock (`VTSession.screenContents`); every
   select is reported again, as libghostty's search thread does.
8. **Measurements** before stage 5, each engine in its own isolated instance: CPU-seconds and wall time for fixed
   workloads (`seq 1 2000000`, 5.5 MB of coloured `git log`, 5.5 MB of Japanese text), idle CPU with focus and cursor blink matched (a steady
   and a blinking cursor by turns), memory per pane as the growth over N panes with an empty and with a full scrollback,
   and key-to-glyph latency across the same outside boundary for both (a synthesized key event to the changed pixels
   in a capture of the window). The numbers go into this document; stage 5 starts when the own engine is not worse
   on any of them.

   `scripts/vt/measure-engines.py` takes them, with an optimised DEBUG build. Latency ends at the image on the view's
   layer, not at the screen, so no window has to come to the front. Apple M1, load 4 to 6, three runs an engine, the
   engines alternated, median and range (the idle rows: two runs, on a busier Mac):

   | | libghostty | own engine |
   |---|---|---|
   | `seq 1 2000000`, wall s | 2.80 (2.78–2.83) | 2.31 (2.31–2.32) |
   | the same, CPU s | 6.55 (6.50–6.57) | 3.40 (3.38–3.48) |
   | coloured `git log -p`, 5.5 MB, wall s ¹ | 0.09 (0.09–0.10) | **0.11** (0.10–0.13) |
   | the same, CPU s ¹ | 0.24 (0.22–0.28) | 0.22 (0.17–0.27) |
   | lines of Japanese text, 5.5 MB, wall s ¹ | 0.09 (0.08–0.10) | **0.11** (0.10–0.12) |
   | the same, CPU s ¹ | 0.22 (0.22–0.23) | 0.20 (0.14–0.23) |
   | idle, focused, steady cursor, CPU ms a second | 6.32 (6.27–6.37) | 2.09 (2.04–2.14) |
   | idle, focused, blinking cursor, CPU ms a second | 6.31 (6.20–6.41) | 4.14 (4.09–4.19) |
   | key to image, median ms | 23.1 (22.8–23.3) | 2.7 (2.7–3.1) |
   | a pane's memory, empty, MB ² | 4.8 (4.6–4.9) | under 1 |
   | the same after 20,000 lines of 100 characters, MB ² | 5.8 (5.7–5.9) | 4.8 (3.4–4.8) |

   libghostty makes a frame every 0.6 s also while a focused cursor is steady. The own engine is behind in the numbers in
   bold: some 0.02 s for 5.5 MB of coloured or Japanese text.

   ¹ Measured again, five runs, at a load of 24 to 36, after what follows; times of a tenth of a second depend on the load
   more than the others, so only the two engines of one run compare. Reading was split from parsing (`VTSession`: macOS
   hands a pty's output out 1 KB at a time, and the program waited while each piece was parsed). In a run at a load of 36
   to 46 after that the other rows were as far ahead as above: `seq` 2.48 s and 3.98 s of CPU against 3.52 and 7.91, key
   to image 2.8 ms against 24.0. A piece under 1 KB is parsed on the thread that read it: handed over like the others,
   `seq` took 5.71 s of CPU. Then rows were packed and moved faster, and ideographs and kana printed in runs
   (`VTScreen.printWide`): parsing alone 57 → 45 ms for the coloured file and 215 → 49 ms for the Japanese one, which took
   0.28 s in the app before. Last, the reader goes on while more output is waiting instead of returning after each piece.
   Five runs with that, at a load of 53 to 101 (so not in the table): coloured 0.12 s (0.11–0.13) against 0.11
   (0.10–0.13), Japanese 0.11 (0.09–0.13) against 0.10 (0.09–0.11), with 0.19 and 0.17 s of CPU against 0.29 and 0.23.

   ² Measured again, at a load of 14 to 20, after these changes. A history row (`VTPackedRow`) keeps no attributes when it
   has none and is an object of its own instead of an array: 62 bytes less for a row of plain text. And the script lets
   the shown pane draw before its first figure: the images of the one pane that is shown (some 26 MB in the own engine)
   were counted only at the end, and so as if they belonged to the 8 panes. Before all of it: 4.7 MB (4.6–5.3) against 6.1
   (5.8–6.1). The own engine drops the images of a hidden pane, so its empty panes come out below 0.

   **Five pairs under a load limit (2026-12-24): the condition for stage 5 is not met.** This table replaced the first
   one for that decision, and the one of 2026-12-29 below replaces this one; both stay as the record of the earlier
   states. Same Apple M1 and script, the order alternated. Whether a pair counted depended only on the load, never on
   its result: under 20 for a minute before it and, read every 5 seconds, never above 30 during it (it was 8 to 15 at
   the start with peaks of 15 to 20, more than for the first table; one pair reached 36 and was measured again). The own
   engine counts as not worse where the ranges overlap; the rows marked unresolved overlap too, but the notes say why
   that proves little. Median and range:

   | | libghostty | own engine | |
   |---|---|---|---|
   | `seq 1 2000000`, wall s | 2.50 (2.48–5.67) | 2.40 (2.39–2.46) | ahead, by 0.02 s between the ranges |
   | the same, CPU s ³ | 3.23 (2.99–4.72) | 4.49 (4.33–4.68) | unresolved |
   | coloured `git log -p`, 5.5 MB, wall s | 0.042 (0.035–0.045) | **0.058** (0.050–0.073) | behind |
   | the same, CPU s ⁵ | 0.17 (0.15–0.24) | 0.11 (0.09–0.26) | overlap |
   | lines of Japanese text, 5.5 MB, wall s | 0.063 (0.061–0.075) | **0.096** (0.082–0.104) | behind |
   | the same, CPU s | 0.16 (0.14–0.19) | 0.18 (0.13–0.25) | overlap |
   | idle, steady cursor, CPU ms a second ⁴ | 3.0 (2.2–6.1) | 2.5 (2.4–3.5) | unresolved |
   | idle, blinking cursor, CPU ms a second ⁴ | 6.6 (one reading) | 4.9 (4.8–5.4) | unresolved |
   | key to image, median ms | 22.4 (20.3–22.9) | 3.1 (3.0–3.2) | ahead |
   | a pane's memory, empty, MB | 4.7 (3.9–10.6) | under 1 | ahead |
   | the same after 20,000 lines of 100 characters, MB | 5.7 (5.0–11.7) | 4.6 (4.3–4.6) | ahead |

   Behind in two rows and in all five pairs, by about 0.02 s (coloured) and 0.03 s (Japanese) for 5.5 MB. The script looks
   for the end every 10 ms, so the size of these two is rough.

   ³ The ranges meet through one run of libghostty; the own engine used more CPU in four of the five pairs. The first table
   has it the other way round (6.55 against 3.40). For the own engine, reading apart from parsing (¹) is a likely part of
   the rise; for libghostty the focus (⁴) may play a part: its one run with focus in the idle part has its highest figure.
   Neither was tested on its own.

   ⁴ In four of the five runs of libghostty its terminal made no images while idle, with either cursor, so it had no focus
   and did less than a focused one; the own engine blinked in all five. The blinking row has only the run with focus, the
   steady row all five (with focus 6.1, and 2.6 for the own engine in that pair), so neither settles the idle condition.

   ⁵ Taken right after the run in which the images are counted, without a pause: work left over from that may be in it.

   **Five pairs again (2026-12-29): work on this engine is paused.** Measured after rows of one style go to the history
   without comparing their cells. Same Apple M1, script and load limit; one pair met a load above 30 and was measured
   again. Median and range, and in how many of the five pairs the own engine had the higher figure:

   | | libghostty | own engine | own higher in |
   |---|---|---|---|
   | `seq 1 2000000`, wall s | 2.53 (2.51–2.54) | 2.48 (2.43–2.59) | 1 |
   | the same, CPU s | 4.35 (3.36–4.99) | 4.73 (4.20–4.84) | 4 |
   | coloured `git log -p`, 5.5 MB, wall s | 0.044 (0.031–0.054) | 0.056 (0.044–0.064) | **5** |
   | the same, CPU s | 0.20 (0.13–0.23) | 0.13 (0.09–0.16) | 0 |
   | lines of Japanese text, 5.5 MB, wall s | 0.084 (0.059–0.086) | 0.104 (0.077–0.107) | 4 |
   | the same, CPU s | 0.19 (0.16–0.20) | 0.18 (0.12–0.23) | 2 |
   | idle, steady cursor, CPU ms a second | 3.3 (3.2–3.5) | 3.1 (2.7–3.2) | 0 |
   | idle, blinking cursor, CPU ms a second | none (no focus) | 5.1 (4.8–5.4) | – |
   | key to image, median ms | 20.2 (17.8–22.4) | 2.9 (2.8–3.1) | 0 |
   | a pane's memory, empty, MB | 4.7 (4.5–5.7) | under 1 | 0 |
   | the same after 20,000 lines of 100 characters, MB | 5.7 (5.3–6.6) | 4.6 (4.4–4.8) | 0 |

   The ranges of the coloured and the Japanese output now overlap, so by the rule above the own engine is not worse
   there. That is not a gain of the own engine: its medians are about those of 2026-12-24 (0.058 and 0.096), while
   libghostty's Japanese one rose from 0.063. The coloured text is the start of this repository's log at the time, so it
   was not the same in both rounds. Nor does the overlap settle it: the own engine was slower in all five pairs with
   colours and in four with Japanese, and in both the ranges meet through a single run: one of libghostty (0.054) for the
   coloured output, one of the own engine (0.077) for the Japanese one. The medians differ by 0.01 s (coloured) and
   0.02 s (Japanese) for 5.5 MB; in single pairs the own engine was up to 0.03 s and 0.05 s slower.

   The CPU time of `seq` stays unresolved too: the ranges overlap, but the own engine used more in four of the five
   pairs. The idle condition is open as before: libghostty's terminal had no focus and did not blink. So the condition
   for stage 5, not worse on every row, is still not shown to be met, and work stops here.

   Work starts again when someone needs what only the own engine gives, such as the shorter time from a key to its image,
   or when libghostty stops being usable for cmds. The first step is then to measure again: idle CPU with focus on both
   sides, and the end of the output looked for more often than every 10 ms.

   The history has libghostty's limits (`scrollback-limit-bytes`, `-lines`, `VTScrollbackLimits`): 50 MB of its pages are
   some 72,000 rows of 80 columns or 29,000 of 200. Differences: a small number of lines is kept as it is (there it is
   raised to a page of some hundred), and rows where every cell has another style than the one before take more room
   here, so fewer are kept. A resize wraps only the lines that need it: some 2 ms with 29,000 short lines, 25 ms when
   half of them wrap, 0.08 s with one line of 73,000 rows.

   Before the first table the own engine took 26 s for its first row and 73 MB for its last. What changed: a cell is plain bytes
   (`VTCellText` names its character, or a cluster in a table all terminals share; each may add 65,536 new ones, so that
   no program can use up the others' room), a history row is packed
   (`VTPackedRow`), ASCII, ideographs and kana go to the screen in runs, and widths below U+20000 come from
   a table.

## Risks

- Correctness across the long tail of programs: the corpus and side-by-side running are the guard. Nothing switches
  by default until it matches.
- Performance: libghostty's renderer is fast. The view stage has numeric targets before the switch.
- Input methods (Japanese IME): tested by hand on every view change. `isComposing` and preedit must behave as today.
- Scope: about 15–25 thousand lines all told. The core (stage 2) is the largest part and the easiest to test.
