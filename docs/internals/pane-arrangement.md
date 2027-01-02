# Arranging panes: kind by operation

Every kind of pane must keep what it shows and what runs in it, whatever way it is moved (#1480). This table is the
answer for each pair; `PaneArrangement` in CmdsCore holds the same answers, and `PaneArrangementTests` compares the two.
A new `PaneKind` does not build, and a new row or column does not pass, until each cell has an answer.

- **yes**: it works, and what is listed under [What must hold](#what-must-hold) stays.
- **no**: not offered; the reason is under the table.

| Operation | terminal | browser | preview | files | mail |
|---|---|---|---|---|---|
| Drop on an edge | yes | yes | yes | yes | yes |
| Swap two panes | yes | yes | yes | yes | yes |
| Make it a tab | yes | yes | yes | yes | yes |
| Reorder tabs | yes | yes | yes | yes | yes |
| Tab to a split | yes | yes | yes | yes | yes |
| Show another tab, and back | yes | yes | yes | yes | yes |
| Zoom | yes | yes | yes | yes | yes |
| Tiled view | yes | yes | yes | yes | yes |
| To another workspace | yes | yes | yes | yes | yes |
| To a new workspace | yes | yes | yes | yes | yes |
| Narrow and wide again | yes | yes | yes | yes | yes |
| Order after a restart | yes | yes | yes | yes | yes |
| Order on the phone | yes | yes | yes | yes | yes |
| Duplicate Tab | yes | yes | yes | yes | no |
| Export Workspaces | yes | yes | yes | yes | no |

- **Mail, Duplicate Tab**: a workspace opens one mail pane, because each has a connection of its own. The menu item is off.
- **Mail, Export Workspaces**: accounts belong to one Mac, so the file gets an empty browser pane in its place.

Views inside a kind follow that kind: an agent's command line, its chat view and an SSH shell are terminals; a device's
live view, the editor and a playing video are previews; remote folders are files panes.

## What must hold

| Kind | After every move |
|---|---|
| all | the pane's id, title, icon and attention mark; the keyboard is in the moved pane (except with `--no-focus`) |
| terminal | its programs run on, no line of its output is lost, unsent text stays; in the chat view the draft and the messages |
| browser | the page is not loaded again: its state, typed text, scrolling and sound stay |
| preview | the place in the text, unsaved edits, and a video plays on |
| files | the folder, the selection and the scrolling |
| mail | the message shown, the folder, and the unsent message with its text |

Three things are meant to be so:

- A rendered page (Markdown, a website) keeps its distance from the top, as in Safari. When the width changes, the
  words at that distance change too. Source text keeps its top line.
- A terminal narrower than its text wraps it, and unwraps it when it is wide again.
- A workspace's folder follows its terminals only. Moving another kind does not change it.

## How to check

A `debug.pane_drag` call (DEBUG builds) drops a pane as the mouse does; see [testing.md](testing.md). After each
operation compare what the table above lists, and look at `firstResponder` in its answer. Do it in an isolated instance.
