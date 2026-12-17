# Diagrams: roadmaps, mind maps and ER diagrams

cmds draws three kinds of Mermaid diagram in the Markdown preview (`cmds open FILE`, or the MCP tool `open_file`):
- **roadmaps**, written as `gantt` blocks;
- **mind maps**, written as `mindmap` blocks;
- **ER diagrams** (tables and how they relate), written as `erDiagram` blocks.

A diagram is plain text in a Markdown file, so any agent (Claude Code, Codex, Gemini CLI, Antigravity…), a script, or you in an editor can write it. GitHub draws the same file in issues, pull requests, wikis and Markdown files. The preview redraws whenever the file changes, so you can watch an agent keep a plan current.

Design: [internals/maps.md](../internals/maps.md).

## Mind map

````markdown
```mermaid
mindmap
  root((Release))
    Team board #839
      every agent kind
      terminals with --all
    Orders
      team send #846
    Docs https://example.com/plan
```
````

How it reads the block:
- Each line is a node, and indentation sets the parent. Use either spaces or tabs, not both.
- The shapes are `[square]`, `(rounded)`, `((circle))`, `)cloud(`, `))bang((`, `{{hexagon}}` and plain text.
- `#123` links the node to that issue of the file's GitHub repository. cmds reads the repository from `.git`; no `git` command runs and nothing is fetched.
- A `https://` address in a node links to it.

## Roadmap

````markdown
```mermaid
gantt
  title Orchestration
  dateFormat YYYY-MM-DD
  excludes weekends
  section Phase 1
    Team board #839   :done,   p1, 2026-12-15, 2026-12-16
  section Phase 2
    Team send #846    :active, p2, after p1, 3d
    Release           :milestone, after p2, 0d
```
````

cmds follows Mermaid's rules, so the chart matches GitHub's:
- **Task fields:** a task's fields are read by position:
  - 1 value: the end, starting where the previous task ended;
  - 2 values: start and end;
  - 3 values: id, start and end.
- **Tags:** `done`, `active`, `crit` and `milestone` may come first.
- **End dates** are exclusive, so `2026-12-15, 2026-12-16` is one day. Add `inclusiveEndDates` to count the end date's own day too.
- **Durations** are whole days or weeks (`3d`, `2w`). `excludes` (`weekends`, weekday names, dates), `includes` and `weekend friday` work as in Mermaid.
- **Today** is a red line. `todayMarker off` hides it.
- **Text after `;`, `#` or a `%`** in a task line is not part of the task, as in Mermaid. Write `:` in a label as `#58;`.
- **Issue links:** a `#123` written as such links to the issue. A `#` written as the code `#35;` is shown as `#` and links nowhere.

### Writing a roadmap from GitHub issues

`cmds roadmap --project 6` writes a roadmap of this folder's GitHub repository as a `mermaid` block (#852). The issues come from your own `gh` (GitHub CLI); cmds keeps no token.
- **Dates:** the start and target dates come from the date fields of GitHub Project 6, named Start date or Start and Target date or Target. Use `--start-field` and `--target-field` for other names, and `--owner` when the project belongs to another user or organization. An issue with one date gets a one-day bar. Issues without dates are listed in a comment at the end, not drawn.
- **Status:** closed issues are `done`, and an open issue whose start has passed is `active`.
- **Sections:** `--label bug,ui` makes one section per label, in that order. An issue goes under the first of them it has, and the rest go under Other. Without `--label`, there is one section per milestone when issues have milestones.
- **Which issues:** `--repo OWNER/NAME` for another repository; `--state open` (the default), `closed` or `all`; `--limit N` (200 by default, up to 1,000).
- **Writing the file:** `--out ROADMAP.md` writes it between `<!-- cmds:roadmap -->` markers, as `cmds er` does.

Issue titles are written as text: a title such as `Section 2: fix` or one holding `%%`, `#` or `:` cannot change the chart. Each bar links to its own issue.

### Writing a map of the team

`cmds team map` writes the team board (`cmds team`) as a mind map. Under the root are your sidebar groups. Under each group is one node per agent pane: its id, tag, workspace, kind, state and for how long. Under each pane are the instructions from `cmds team send` that are still waiting or have a check to come. `--all` adds the other terminal panes, and `--group G` keeps one group.
- **Nothing read from a pane** is written: no last lines and no error text.
- **Names:** workspace and group names are written only when Settings › Agents › Orchestration › "Show agents the panes' last lines" is on. Otherwise workspaces are shown by id and groups are numbered.
- **Where to keep it:** the map describes this Mac's panes. `--out FILE` (marker `team`) is best kept outside any repository you share.
- **Devices:** the simulators and emulators a pane uses are listed under it (their names only when names are shown).

### Keeping a generated map up to date

`--every SECONDS` (60 to 86,400, with `--out`) makes `cmds roadmap` or `cmds team map` write the file again at that interval until you stop it (Ctrl-C), for example in a terminal pane beside its preview: `cmds team map --out ~/team.md --every 120`. It runs in that terminal, not in the app: cmds itself never runs `gh` or reads the repository on its own. A run that fails after the first is reported and the next one still comes; a failure on the first run stops it.

### Small edits from the command line

Two commands let you or an agent change a map without rewriting the file. An open preview of the file redraws when it changes.

```
cmds map add plan.md --under "Ideas" "Live team map"
cmds map done plan.md a2
```

- **`cmds map add FILE --under LABEL TEXT`** adds TEXT to a `mindmap` as the last child of the node labelled exactly LABEL (as the preview shows it), after the `::icon(…)` and `:::class` lines that belong to the node before it, and indented as the node's other children (else one step deeper, in the map's own tabs or spaces). TEXT is written as text, never as Mermaid syntax, except that an issue number such as `#123` stays a link. A TEXT that starts with `-` goes after `--`.
- **`cmds map done FILE ID`** adds `done` to the `gantt` task whose id is ID, the value before its start date (`Login page :a1, 2026-12-01, 3d`). Tasks are named by id, never by label. A task already done is left as it is.
- **Nothing is guessed:** a label or id that matches no node or task, or several, writes nothing and names the lines. The edited map must read back the same way the preview reads it (for `done`: with the same dates), and the file is written in place only when it has not changed since it was read.

### Sending a map item to an agent

A mind map node or roadmap task whose label names a pane by its tag (`@t` and 8 hex digits, as `cmds tag` or
`cmds ls` show it) is a link in the preview:

```mermaid
mindmap
  root((Release 0.130))
    Write the release notes @t1a2b3c4d
```

Clicking it never types anything by itself. cmds asks first, in a sheet that shows the file and line the text comes from,
the pane the tag names now (its id, workspace and agent) and the text, which is the label without the tag. **Cancel**
is the default button. **Send** keeps the text for that pane like `cmds team send` (with no sender): it is typed only
into Claude Code or Codex, only when the agent is free, never over a question or text being typed, and it shows in
`cmds team orders` and `cmds queue list`. A pane running something else (a shell is not enough: the agent must be in
front), or a tag no open pane has, is refused in the sheet.

A label is a link only when the sheet can show everything that would be sent: one tag, at most 500 characters, no
invisible characters (zero-width or other format characters, Unicode tag characters, variation selectors outside an
emoji), and not starting with `!` or `/` (a shell or slash command in Claude Code). A label that does not qualify
stays plain text (or keeps its issue or web link); one that does links to the question instead of to its `#123` issue.

In a map written by `cmds team map`, each open order (`q1a2b3c4d · waiting`) is a link too. Clicking it shows that
order's record as it is now, like `cmds team orders`: the pane it went to, its state, when it was kept and typed, its
check and its first line. Nothing can be sent from that sheet.

## ER diagram

````markdown
```mermaid
erDiagram
  CUSTOMER ||--o{ ORDER : places
  ORDER ||--|{ LINE-ITEM : contains
  PRODUCT ||--o{ LINE-ITEM : "ordered in"
  CUSTOMER {
    string name PK "full name"
    string email UK
  }
  ORDER {
    int orderNumber PK
    string customer FK
  }
```
````

How it reads the block:
- **Entities:** `NAME`, `NAME { … }` with attribute lines `type name [PK, FK, UK] "comment"`, and an alias with `NAME["Shown name"]`. A second block for the same entity adds to it.
- **Relationships:** `A <end><line><end> B : label`. The ends are `||` (exactly one), `|o` (zero or one), `}|` (one or more) and `}o` (zero or more), from either side (`o{`, `|{` and `o|` too), or in words (`only one`, `zero or more`, `1+`…). `--` is a solid line (identifying), `..` a dashed one. A label is required; put one with spaces in double quotes.
- **Layout:** top to bottom, or left to right with `direction LR`. The side marked `||` or `|o` is the parent and is drawn first; entities with no relationship come last.

**Exploring and arranging** (#878):
- **Zoom and move around:** the buttons above the diagram zoom out, zoom in, fit the whole diagram, or show it at actual size. Drag the background to move around, or hold ⌘ and scroll to zoom where the pointer is.
- **See a table's relationships:** click a table (or press Tab to it, then Return). Its lines and the tables they lead to stay clear and the rest fades. A panel below lists its attributes in full and its relationships. Click it again, press Esc, or click the background to clear.
- **Move tables:** drag a table where you want it, or use ⌥ and the arrow keys (with ⇧ for bigger steps). Its lines follow.
  - cmds remembers where you put tables, per file and diagram, and the Markdown file is not changed.
  - **Reset Layout** puts every table back in its automatic place.
  - Tables you did not move stay where cmds lays them out.
- **Edit the diagram:** **Edit…** in a table's panel opens a sheet for its name, shown name, attributes (type, name, PK/FK/UK, comment) and relationships; **Add Table…** above the diagram adds one.
  - Saving rewrites only the lines that changed in that diagram's block. The rest of the file is kept byte for byte (line endings included), and a file reached through a link is edited in its real place.
  - If the diagram changed since it was drawn or since you opened the sheet, or the result is something cmds would not draw, cmds says why and nothing is written.
  - ⌘Z undoes the edit.

### Writing an ER diagram from a database schema

`cmds er app.db` prints an ER diagram of a SQLite database file as a `mermaid` block (#855). It also reads:
- **a SQL schema file**, such as the output of `pg_dump --schema-only`, `mysqldump --no-data` or `sqlite3 app.db .schema`: `cmds er schema.sql`;
- **a migrations folder**: its `.sql` files in name order (`2_…` before `10_…`), and Prisma's `*/migration.sql`. `*.down.sql` files are left out, and the diagram notes that a full dump is the exact source;
- **a Prisma schema**: `cmds er prisma/schema.prisma`, or a folder of `.prisma` files (`prisma/schema`). Tables and columns get their database names (`@@map`, `@map`). Implicit many-to-many relations get the join table Prisma makes (`_CategoryToPost`, with columns `A` and `B`);
- **a Rails `db/schema.rb`**, read as text and never run: `create_table` blocks with the `id` column Rails adds, unique indexes and `add_foreign_key`;
- **SQL on stdin**, for a database server: `pg_dump --schema-only mydb | cmds er -`. Your own client connects to the server; cmds never asks for or keeps a password.

SQL is read as text and never run. Tables, keys and unique indexes come from `CREATE TABLE`, `ALTER TABLE`, `CREATE UNIQUE INDEX` and `DROP` statements, applied in order. Other statements (functions, triggers, grants) are counted in the closing comment. `cmds er app.db --out SCHEMA.md` writes it into a Markdown file instead, between `<!-- cmds:er -->` and `<!-- /cmds:er -->`. Running it again replaces only that block, so the rest of the file stays yours.

- **What it shows:** each table with its columns, types and keys (PK, FK, UK). Each foreign key becomes a relationship from the table that holds it:
  - `}o--||` for a required key and `}o--o|` for one that can be empty;
  - `|o` instead of `}o` when the key is also unique;
  - a solid line only when the key is part of the table's primary key, and a dashed one otherwise.
- **Names:** a table name that is not a plain word (spaces, signs, a Mermaid keyword such as `class`) is written as `T1`, `T2`… with the real name shown. A column name or type with spaces or signs is written with `_`, and the real one goes into the attribute's comment.
- **What it leaves out:** views and virtual tables (full-text search, R-Tree) are listed by name in a comment at the end, never opened.
- **Smaller diagrams:** `--keys-only` keeps only the key columns, and `--tables users,orders` keeps the named tables and the keys between them. cmds warns when the diagram is larger than the preview draws.
- **Safety:** a SQLite database is opened read-only and as unchanging. cmds never writes to it, locks it or reads its rows, and the file's date stays the same. When a `-wal` file is next to it, recent changes may be missing and cmds says so.
- **Writing the file:** nothing is written when the block is already up to date, or when the file changed while cmds was writing (it says so). A file reached through a link is written in its real place.

A Rails foreign key without `column:` is matched to the column named after the parent table in the singular (`people` → `person_id`). The app's own inflections are not known, so when no such column exists, the key is drawn with the likeliest name and listed in the closing comment.

## When cmds does not draw a block

A block is left as a code block in three cases:
- **It uses something cmds does not draw exactly as Mermaid does:** another `dateFormat`, hours or months as durations, `weekday`, `until`, `vert`, a node shape cmds does not know, or in an ER diagram the `u` end, `direction TB`/`BT`/`RL`, styles and classes, a comma or `?` in a type, Mermaid settings (`config:` or `%%{init}%%`), or a label or alias that GitHub would read otherwise (spaces or signs outside quotes, or a keyword such as `one-to-many`). A note under the block gives the reason and the file's line.
- **It is another kind of Mermaid diagram** (`flowchart`, `sequenceDiagram`…). It stays code with no note.
- **The file is too large:** a file draws at most 2,000 nodes, tasks, entities, attributes and relationships in all, and a chart spans at most 20 years. Larger blocks stay code with a note.

Diagrams inside lists or quotes are not drawn. Put them at the top level of the file.

## Safety and access

- **Nothing in a diagram runs.** cmds builds the drawing from the parsed text, the page runs no scripts, and all text is escaped. The ER diagram controls are cmds' own script, kept apart from the page. It can only tell cmds that a table moved or which table to edit; cmds checks that, and edits happen in cmds' own sheet.
- **Links** go only to `https`/`http` addresses (with any user name or password removed), to the repository's issues, and, for labels that name a pane, to cmds' own question before anything is sent. Such a link carries only the item's number on the page and a random value drawn again for each render, so a link written in the file cannot open the question; link targets with control characters are dropped.
- **Each diagram has a text version** for VoiceOver, copying, find and printing: a list for a mind map, a table for a roadmap, and a table per entity plus a list of relationships for an ER diagram. Long labels are cut in the drawing but whole in the text version.
- **Comment markers:** the lines `<!-- cmds:NAME -->` and `<!-- /cmds:NAME -->` (used by `cmds er`, `cmds roadmap` and `cmds team map`) are hidden. Any other HTML comment is shown, so a file cannot hide text from you.
