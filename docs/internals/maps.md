# Diagrams: roadmaps, mind maps and ER diagrams (#852)

Three pictures that a team of agents and people keep coming back to:
- A **roadmap** shows what happens when: the phases of a project, their dates, what is done, what runs now and what waits.
- A **mind map** shows how things hang together: a goal, its parts, the ideas and tasks under each.
- An **ER diagram** shows a database: its tables, their columns and keys, and how the tables relate.

They are designed together because they share almost everything:
- the file format (a Mermaid block in Markdown);
- the place they are drawn (the preview);
- the safety rules (static SVG, escaped text, a closed set of links);
- the second step, where cmds writes them from data it can read safely.
Only the parser and the layout differ per diagram.

Today these live as text that nobody can see at a glance:
- a Roadmap page in a wiki;
- an issue list with start and target dates on a project board;
- a manager agent's notes;
- a design document's outline;
- a schema spread over migrations, or an `erDiagram` block in a design document that cmds shows as code today.

cmds should draw them beside the terminals and keep them current, without tying them to one agent or one service.

Detailed design (syntax subset, types, layout, API, files, tests): [maps-detail.md](maps-detail.md).

## Principles

- **Text first.** A map is plain Markdown in a file, in a fenced `mermaid` block:
  - Any agent (Claude Code, Codex, Gemini CLI, Antigravity, aider…), a script or a person in a terminal can write and change it with the tools they already have.
  - No agent needs a cmds-specific tool to take part.
  - The file can live in the repository, go through review, and keep its history in git.
- **One syntax that GitHub also draws.** The blocks use Mermaid's `mindmap`, `gantt` and `erDiagram` diagrams. GitHub draws the same file in issues, pull requests, wikis and Markdown files.
  - cmds draws a documented subset itself. It does not bundle Mermaid.
  - The subset follows Mermaid's own rules (dates, task fields, indentation). A block that uses something outside it stays a code block with a note naming the line. It is never half drawn, and never drawn differently from GitHub.
  - Other Mermaid diagrams (`flowchart`…) stay code blocks, as today.
- **Static drawing.** The preview pane's page runs no JavaScript of its own (`allowsContentJavaScript` is off; the app only scrolls it). cmds turns a block into SVG in Swift, styled for Light and Dark mode.
  - Nothing in a map can run code.
  - Labels are escaped text.
  - A map's links are only `http(s)` links and issue numbers.
- **Readable without seeing it.** Every diagram has a text twin (a list or a table holding every label in full). VoiceOver, copy, find-in-page and print use it.
- **The agent decides, cmds draws.** As with orchestration (#838), cmds does not plan the work. It draws what the file says, and in later phases generates maps from data it already has (issues, the team board, kept instructions).
- **Any pane.** The team map (phase 2) covers every member the board covers:
  - every agent kind, and terminals with `--all`;
  - the same states, and the same rule for pane text: never by default to agents.

## What exists

- The preview pane (`cmds open FILE`, MCP `open_file`) draws Markdown and reloads when the file changes. That makes it a live view of a map an agent is editing.
- The team board (`cmds team`), kept instructions with a record (`cmds team send`, `cmds team orders`) and the stall notice: the orchestration data a team map would show.
- Issue tracking (`track_issue`, a project with start and target dates): the data a roadmap is usually drawn from.

## Design

### Phase 1: draw diagrams in the preview (#853 mind map and roadmap, #854 ER)

The Markdown preview draws a fenced ```` ```mermaid ```` block when its first word is `mindmap`, `gantt` or `erDiagram`.

Mind map:

````markdown
```mermaid
mindmap
  root((cmds orchestration))
    Team board
      states for every agent kind
      terminals with --all
    Orders
      team send #846
      checks
    Recovery
```
````

- Drawn as a tree from the root to the right, one level per column.
- Mermaid's node shapes are drawn: square, rounded, circle, cloud, bang, hexagon and plain.
- `::icon()` lines and class lines are ignored.
- A node may carry `#123`: it links to that issue of the repository the file belongs to (from its git remote). With no GitHub remote it stays plain text.

Roadmap:

````markdown
```mermaid
gantt
  title Orchestration
  dateFormat YYYY-MM-DD
  section Phase 1
    Team board #839      :done,   p1, 2026-12-15, 2026-12-16
  section Phase 2
    Team send #846       :done,   p2, after p1, 1d
    Answer questions     :active, p3, 2026-12-17, 3d
  section Phase 3
    Recovery rules       :        p4, after p3, 5d
```
````

- Drawn as a timeline: sections as bands of rows, tasks as bars on a day scale, and today as a line.
- `done`, `active`, `crit` and `milestone` change the bar's look.
- Dates follow Mermaid's rules:
  - end dates are exclusive unless `inclusiveEndDates`;
  - `after id`, durations in days (`d`) and weeks (`w`), and `excludes` (weekends, weekdays, dates) are taken into account.
- A task's `#123` links like a mind map's.
- `dateFormat` must be `YYYY-MM-DD`. A block with another format, another unit, a keyword that would move dates (`weekday`, `until`), or a task that cannot be placed, stays a code block with a note that says which line.

ER diagram:

````markdown
```mermaid
erDiagram
  USER ||--o{ ORDER : places
  ORDER ||--|{ ORDER_ITEM : contains
  PRODUCT ||--o{ ORDER_ITEM : "is in"
  USER {
    int id PK
    string email UK "login name"
  }
  ORDER {
    int id PK
    int user_id FK
    date placed_at
  }
```
````

- Each entity is drawn as a box: its name in the header, and its attributes in rows (type, name, then the keys `PK`, `FK`, `UK` and a comment).
- Relationships are lines with crow's-foot ends for `|o`, `||`, `}o`, `}|` (and their mirrors), solid when identifying (`--`) and dashed when not (`..`), with the label at the middle.
- Entities are placed in layers along the relations, parents above children, as Mermaid draws them, or left to right with `direction LR`. Lines run between the boxes, never through one, and relations that form a cycle still draw.
- An entity alias (`USER["User account"]`) is shown by its alias.

Size limits apply to the whole document: at most 2,000 items and 4 MB of drawing. Drawn labels are cut at 120 characters, and the text twin keeps them whole. Rendering runs off the main thread on the Mac and on iPhone and iPad, and only the newest render is shown while a file changes, so a huge or hostile file cannot stall the pane.

### Phase 2: diagrams from data

- **`cmds roadmap [--repo R] [--label L] [--out FILE]`** writes a `gantt` block from GitHub issues: one section per milestone or label, and one task per issue.
  - Each task carries the issue's start and target dates (the project's fields, as `track_issue` sets them), and `done` when the issue is closed.
  - It reads with the user's own `gh` login, read-only.
  - The output is a file the user or an agent then keeps or edits. cmds never commits it.
- **`cmds team map [--all] [--out FILE]`** writes a `mindmap` of the team:
  - groups → panes, each with its kind, state and minutes;
  - its open orders (`cmds team orders`): id and outcome.
  - It holds no pane text, the same rule as the board's check notes.
  - Workspace and group names can be folder names a pane chose, so they appear only when the user lets agents see pane text (Settings › Agents › Orchestration). Otherwise ids are shown.
  - It describes this Mac's panes, so the guide suggests a file outside the repository.

- **`cmds er SOURCE [--out FILE]`** (#855) writes an `erDiagram` from a schema it can read without a server or a password:
  - a SQLite database, opened read-only and immutable, so cmds never writes to it or locks it. It reads the schema with SQLite's defensive settings on, and never opens virtual tables or views from the file (a file from someone else is treated as untrusted);
  - SQL files with `CREATE TABLE` statements (a migrations folder is read in name order);
  - a Prisma schema;
  - a Rails `db/schema.rb`, read as text and never run.

  Columns, types, primary keys, unique keys and foreign keys become attributes. Foreign keys become relationships from the child table:
  - `}o--||` for a required key, `}o--o|` for a nullable one;
  - `|o--||` or `|o--o|` when the key is also unique;
  - an identifying (solid) line only when the key is part of the child's primary key.

  Tables and columns that cannot be read are listed in a comment line at the end, so nothing disappears silently. Names that Mermaid would not accept get a safe name with the real one as the alias.
- Servers (PostgreSQL, MySQL) are left to the user's own client, piped in: `pg_dump --schema-only | cmds er -`. cmds never stores or asks for a database password.

All three commands print to stdout by default, so any agent can pipe or save them.
- With `--out`, running them again replaces the block between marker comments, `<!-- cmds:roadmap -->`…`<!-- /cmds:roadmap -->`, and leaves the rest of the file as it is.
- These exact marker lines are hidden in cmds' preview, as on GitHub. Other HTML comments stay visible, so a file cannot hide text from the person reading it in cmds.
- A file that changed since it was read is not overwritten.
- Text from issues, folders and tables is written so that Mermaid reads it as text, never as syntax.

### Phase 3: a live map and small edits

- `cmds map open FILE` opens the preview of a map file and keeps it beside the terminals.
- `cmds roadmap --every 600 --out FILE` (and the other generators) keep regenerating from the CLI that runs them. The app itself never runs `gh` or touches a repository on a timer.
- `cmds map add FILE --under "Orders" "Answer questions"` adds a mind-map node, and `cmds map done FILE p2` marks a roadmap task done by its id, rewriting only that line. Agents without a file editor tool, or scripts, can keep a map current with these.
- No drag-and-drop editing: the text stays the one source.

### Phase 4: from a map to work

- In the preview, a task or node that names a pane tag (`@t` and 8 hex digits, as `cmds tag` shows) gets an action.
- Clicking it opens a confirmation sheet that shows:
  - the file the text comes from;
  - the target pane (id, workspace, kind);
  - the full instruction.
- Only the user's Send hands it to that pane, through `team.send` with all the queue's rules. Nothing is typed into a terminal, and nothing is sent by a click alone.
- Kinds the queue cannot type into yet (Gemini CLI, aider, terminals) are refused there until #838 phase 2 extends the queue.
- The team map links each order to its record.

## Security and privacy

- **No code.** The SVG is built from parsed values, never by passing the block through. Labels lose control and bidi-override characters and are escaped, and the page runs no JavaScript of its own.
- **Safe links.** A map draws a link only for `http`/`https` URLs (without any user or password in them) and for issue numbers turned into the repository's GitHub URL. Other schemes are text. The phase 4 action link holds only an index into the app's own parse, and Markdown links cannot use its scheme.
- **Bounded work.** There is a budget per document (items and drawing size), with checked date arithmetic, and a chart spans at most 20 years. Rendering runs off the main thread and is debounced, so a hostile or huge file cannot hang or crash the pane.
- **Untrusted repositories.** The repository's address for issue links comes from its `.git` config, which is read with care:
  - as text, up to 64 KB, regular files only (never a FIFO or device);
  - only `remote "origin"`, never `include` files;
  - any user and password in the URL are dropped.
- **Text from others is not an instruction.** Issue titles, map labels and folder names are text. In phase 4, they reach an agent only after the user sees them in the confirmation sheet and presses Send.
- **No pane text.** Phase 2 maps hold no pane text. The team map follows the board's rule (`teamBoardPaneTextForAgents`): states, kinds, ids and counts only.
- **Read-only GitHub.** `cmds roadmap` only reads, with the user's `gh`. Nothing is posted, and nothing is pushed.
- **Read-only schemas.** `cmds er` opens a SQLite file immutable and read-only, and parses schema files as text, never running them (a Ruby or SQL file is never executed). It reads no rows: names and types only. The diagram can still show table and column names a project wants to keep private, so it is written only where the user says (stdout or `--out`).

## Out of scope

- A graphical editor (drag nodes, draw arrows). The text is the source; agents edit text well.
- Running SQL against a database, reading rows, or connecting to a database server.
- Mermaid's other diagrams (flowchart, sequence, class, state…). GitHub draws them; cmds may take some later.
- Writing to GitHub Projects or milestones from a map.
- Sharing maps between Macs: a file in a repository or a synced folder does that already.

## First release

Phase 1 ships first: the mind map and roadmap drawing (#853), then the ER drawing (#854) in the release after, with the same renderer. It is self-contained and safe (static drawing of text the user already has), and it gives every agent a way to show a plan beside the terminals at once:
- the agent writes a file;
- `cmds open` shows it;
- GitHub draws the same file.

Phase 2's `cmds roadmap`, `cmds team map` and `cmds er` (#855) follow, each in its own release.
