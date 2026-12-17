# Diagrams: roadmaps, mind maps and ER diagrams, detailed design (#852)

The design and its reasons are in [maps.md](maps.md). This page fixes the syntax subset, the types, the layout, the API and the tests, phase by phase. The Mermaid rules below follow Mermaid's own grammar, so a block draws the same in cmds and on GitHub, or is not drawn by cmds at all.

## 1. Where it plugs in (phase 1: #853, #854)

`MarkdownHTML` (CmdsCore, `Preview/MarkdownHTML.swift`) renders fenced blocks today as `<pre><code class="language-…">`. Phase 1 adds one branch there.

**Raw lines.** `MarkdownHTML.render` expands tabs before it parses blocks. A `mermaid` fence keeps its raw lines instead, so its indentation is counted as Mermaid counts it.

**Where.** Only fences at the top level of the document are drawn. A fence inside a list or a block quote stays code, since the block parser re-parses those without the file's line numbers. A note's line number is the fence's first line plus the line within it.

**Detection.** For a fence whose info word is `mermaid`, the block is first cleaned as Mermaid does:
- front matter (`---` … `---` at the top) is removed;
- `%%{…}%%` directives are removed;
- `%%` comment lines are removed.

The first remaining non-blank word then picks the diagram:
- `mindmap`, `gantt` or `erDiagram` goes to `MermaidMap.render(_:context:)`;
- any other word (`flowchart`, `sequenceDiagram`…) leaves the block as a code block, with no note, since it is simply not a cmds diagram.

**Result.**
- Success: `<figure class="cmds-map">` holding the SVG and a hidden text twin (section 5).
- Failure (`MermaidMap.Failure`): the code block as before, then `<p class="cmds-map-note">Not drawn: <reason> (line N of the file)</p>`. The reason is escaped, and the line is counted in the file, not the block.

**Context.** `MarkdownHTML.page(_:title:)` gains `context: MermaidMap.Context?` (nil: no issue links, today from the clock). `PreviewPane` builds it:
- `issueBase` (section 6): read off the main thread on each render (a few small files), so a pane reused for another file never keeps the old repository's;
- `today`: the local date as whole days.

**Budget.** The limits apply to the whole document, not per block:
- 2,000 items (nodes, tasks, entities, attributes and relationships) across all blocks;
- 4 MB of SVG.

A block past the budget stays code with the note "too large to draw".

**Off the main thread.** `MarkdownHTML` is a pure static `enum` with no shared state; the text-width cache (section 5) is per render. Rendering moves off the main thread:
- **macOS:** `PreviewPane` renders a file on a background task, with a generation counter so that only the newest result is loaded. A newer render cancels the older one, and a render checks for cancellation before each block (the rest stays code; the result is dropped anyway). The existing reload coalescing (0.15 s) stays.
- **iOS:** the preview (`iOS/Sources/Views/PreviewFileView.swift`) calls `MarkdownHTML.page` from its SwiftUI body today. It renders once per content instead, off the main thread, cached by the content's hash, with `context: nil` (no issue links).

Everything below is pure CmdsCore code with unit tests. The app only passes the context and shows the result.

## 2. Types

```swift
public enum MermaidMap {
    public struct Context: Equatable, Sendable { var issueBase: URL?; var today: DayNumber }
    public enum Failure: Error, Equatable {
        case tooLarge, unsupported(line: Int, String), noContent, badDate(line: Int, String), spanTooLong
    }
    public static let maxItemsPerDocument = 2_000
    public static let maxSVGBytes = 4 << 20
    public static let labelLimit = 120          // drawn; the text twin keeps the whole label
    public static func render(_ source: String, firstLine: Int, context: Context?, budget: inout Budget)
        -> Result<String, Failure>
}

/// Days since 1970-01-01 in the proleptic Gregorian calendar, UTC: no time zone, no daylight saving time, and no
/// `Calendar.current` (a Japanese-calendar Mac would read 2026 as a Reiwa year).
public struct DayNumber: Comparable, Hashable, Sendable { public var value: Int }

public struct MindMap: Equatable, Sendable {
    public struct Node: Equatable, Sendable {
        public enum Shape: Equatable, Sendable { case plain, rounded, square, circle, cloud, bang, hexagon }
        public var label: String; public var shape: Shape; public var issue: Int?; public var url: URL?
        public var children: [Node]
    }
    public var root: Node
    public static func parse(_ source: String, firstLine: Int) -> Result<MindMap, MermaidMap.Failure>
}

public struct Roadmap: Equatable, Sendable {
    public struct Task: Equatable, Sendable {
        public var id: String?; public var label: String; public var section: String?
        public var start: DayNumber; public var end: DayNumber   // end exclusive
        public var done: Bool; public var active: Bool; public var critical: Bool; public var milestone: Bool
        public var issue: Int?
    }
    public var title: String?; public var accTitle: String?; public var accDescr: String?
    public var showsToday: Bool; public var tasks: [Task]
    public static func parse(_ source: String, firstLine: Int) -> Result<Roadmap, MermaidMap.Failure>
}

public struct ERDiagram: Equatable, Sendable {
    public struct Attribute: Equatable, Sendable {
        public var type: String; public var name: String
        public var keys: Set<Key>; public var comment: String?
        public enum Key: String, Sendable { case pk = "PK", fk = "FK", uk = "UK" }
    }
    public struct Entity: Equatable, Sendable { public var name: String; public var alias: String?; public var attributes: [Attribute] }
    public struct Relationship: Equatable, Sendable {
        public enum End: Equatable, Sendable { case zeroOrOne, exactlyOne, zeroOrMore, oneOrMore }
        public var from: String; public var to: String
        public var fromEnd: End; public var toEnd: End
        public var identifying: Bool; public var label: String
    }
    public var entities: [Entity]   // in first-seen order
    public var relationships: [Relationship]
    public static func parse(_ source: String, firstLine: Int) -> Result<ERDiagram, MermaidMap.Failure>
}
```

## 3. Text rules shared by all three

**Line breaks.** Lines are split on `\n`, `\r\n` and a lone `\r`.

**Removed characters.** Labels lose:
- C0 and C1 control characters, and DEL;
- U+2028 and U+2029;
- the bidi overrides (U+202A–202E, U+2066–2069).

They are invalid in XML, and some could change how text is shown.

**Mermaid entity codes.** `#58;` and `#name;` (`#quot;`, `#amp;`, `#lt;`, `#gt;`, `#nbsp;`) are decoded first, as Mermaid does.

**Issue links.** An issue is `#123` as a whole word that is not followed by `;`.

**`<br>`.** `<br>` in a label is a line break, and no other HTML is kept. Text between `<` and `>` stays as text.

**Markdown strings.** Mermaid's markdown strings (`` "`text`" ``) lose their quotes and backticks. The `**` and `*` marks of bold and italic are removed and the text is drawn plain (styling within a label is later work); nothing else is changed. A markdown string that spans lines is `unsupported` with its line, since cmds reads one node per line.

**`accTitle` and `accDescr`.** `accTitle: …` and `accDescr: …` (also `accDescr { … }`) are read in all three diagrams and used for accessibility (section 5).

## 4. Syntax subsets

### 4.1 `mindmap`

**Tree.** Each non-blank line after `mindmap` is a node. Its parent is the nearest earlier node with less indentation. Indentation is the number of leading whitespace characters, as Mermaid counts it. A block that mixes tabs and spaces in indentation is `unsupported` ("mixed tabs and spaces"): Mermaid's tree for it would not be obvious.

**Root.** The first node is the root. Another node at the root's indentation or less is `unsupported`, as in Mermaid.

**Shapes,** by the brackets around the text (the id before them is dropped):

| Syntax | Shape |
|---|---|
| `id[text]` | square |
| `id(text)` | rounded |
| `id((text))` | circle |
| `id)text(` | cloud |
| `id))text((` | bang |
| `id{{text}}` | hexagon |
| bare text | plain |

**Skipped lines.** `::icon(…)` and `:::class` lines are skipped.

**Links.**
- `#123` links the node to the issue when there is an `issueBase`.
- A bare `https://` or `http://` URL in a label becomes the node's link:
  - it is shown as the URL itself, cut in the middle when long;
  - the full URL is in the node's `<title>`;
  - an IDN host is shown in punycode.
  Mermaid shows the same text, without the link.

### 4.2 `gantt`

**Keywords** after `gantt`, in any order:

| Keyword | Treatment |
|---|---|
| `title`, `accTitle`, `accDescr` | read |
| `dateFormat YYYY-MM-DD` | read; any other format is `unsupported` |
| `axisFormat`, `tickInterval`, `topAxis`, `displayMode` | ignored: they change only the look of the axis |
| `todayMarker off` | today's line is not drawn |
| `todayMarker <style>` | ignored |
| `inclusiveEndDates` | end dates include their own day |
| `excludes` | the days a duration skips, applied as in Mermaid: weekday names, `weekends`, and dates |
| `includes` | days that count although excluded |
| `weekend friday` or `weekend saturday` | which two days `weekends` means |
| `weekday`, `vert`, `until`, and any other keyword | `unsupported` with its line, never ignored, since they change dates or bars |
| `click`, `call` | skipped. GitHub runs neither; cmds draws no link from them |
| `section S` | read |

**Task lines.** A task line is `Label : data`:
- The label runs to the first `:`. A label that holds `:` must write it as `#58;`.
- In the data, `;` and anything after `#` end it, and a `%` after any character comments out the rest of the line, as in Mermaid. `%%` comment lines are removed beforehand, and `#58;`-style codes in the label are decoded.

**Data, by position** (Mermaid's rule):
1. Leading tags are taken while they are one of `done`, `active`, `crit`, `milestone`, written in lower case as Mermaid matches them (`Done` is an id).
2. The remaining values are read by how many there are:

   | Values | Meaning |
   |---|---|
   | 1 | the end; the start is the previous task's end |
   | 2 | start, end |
   | 3 | id, start, end |

   No other count is accepted.
3. Each value is checked:
   - **Start:** a `YYYY-MM-DD` date, or `after id1 id2 …` (the latest end of those).
   - **End:**
     - a date: exclusive, unless `inclusiveEndDates`;
     - a duration `N` + `d` or `w`, with N a whole number from 0 to 3,650 days (`0d` for milestones); whole weeks without a dated exception are counted at once, so long durations cost little;
     - `h`, `m`, `s`, `ms`, `M`, `y`, decimals and anything else are `unsupported`.
   - With 2 values, a first value that is neither a date nor `after …` is `unsupported` ("not a start date"). Mermaid would fail there, so cmds does not guess an id.
4. Errors with their line:
   - an `after` naming an id not defined earlier;
   - a task that would end before it starts;
   - the first task given only an end.

**Durations and `excludes`.** A duration counts only days that are not excluded, so the task ends later when it crosses excluded days, as in Mermaid. Explicit end dates are kept as written.

**Range.** The whole chart spans at most 20 years. A wider chart is `spanTooLong` and stays code.

**Arithmetic.** All of it is `DayNumber` integer arithmetic with overflow checks. A date before 1900 or after 2200 is `badDate`.

**Milestones.** A milestone is drawn as a diamond at start plus half its duration, which is where Mermaid places it.

**Links.** `#123` in a label links to the issue. A gantt label cannot hold a URL: Mermaid would read its `:` as the end of the label.

### 4.3 `erDiagram`

The rules follow Mermaid 11's `erDiagram` grammar. Keywords are matched case-insensitively, as there.

**Relationship lines:** `A <end><line><end> B : label`.
- Either side may use any of the 8 end markers:
  - `|o`, `o|`: zero or one;
  - `||`: exactly one;
  - `}o`, `o{`: zero or more;
  - `}|`, `|{`: one or more.

  Mermaid reads each pair as the same token, so `o{--||` is valid.
- Word forms, on either side:
  - zero or one: `one or zero`, `zero or one`;
  - exactly one: `one`, `only one`, `1`;
  - zero or more: `zero or more`, `zero or many`, `0+`, `many(0)`, `many`;
  - one or more: `one or more`, `one or many`, `1+`, `many(1)`.

  `exactly one` is not a Mermaid form and is `unsupported`.
- Lines:
  - identifying (solid): `--`, `to`;
  - non-identifying (dashed): `..`, `.-`, `-.`, `optionally to`.
- A label is required, as in Mermaid: a double-quoted string (without a `"` inside), or one unquoted word of letters, digits, `_`, `-`, `*` and non-ASCII characters that does not start with a keyword or an end word (`one-to-many`, `many`, `1+` are read as tokens by GitHub's lexer). Anything else is `unsupported`.
- A line holding `direction` followed by `LR`, `TB`, `BT` or `RL` anywhere (even inside a label) is `unsupported`: GitHub's lexer reads the whole line as a direction.
- An entity named only in a relationship is created with no attributes.

**Entities:**
- `NAME`, `NAME {` … `}`, `NAME {}`, with an alias `NAME["alias"]` or `NAME[alias]` (one word, not a keyword), with or without a block. An alias with spaces outside quotes, or an empty one, is `unsupported`.
- A quoted name may not hold `` ` ``, `*`, `%` or `\` (Mermaid's quoted-name rule leaves out the last two).
- A second block for the same entity appends its attributes, as in Mermaid.
- Entity names that start with a grammar keyword (`one`, `many`, `to`, `u`, `class`, `style`, `classDef`, `direction`, `erDiagram`) followed by the end or a character that is not an ASCII letter, digit or `_` (`TO-DO`, `u注文`) are `unsupported`, since GitHub's lexer reads them as the keyword (JavaScript's `\b` is ASCII-only).

**Attribute lines:** `type name [keys] ["comment"]`.
- `type` and `name` follow Mermaid's attribute-word rule: a letter, `_`, `*` or a non-ASCII letter first, then letters, digits, `-`, `_`, `[`, `]`, `(`, `)`, `*` and non-ASCII letters. Generic types use `~` (`List~T~`).
- A comma or a space inside a type (`decimal(10,2)`) is `unsupported`: GitHub rejects it.
- Keys are `PK`, `FK` and `UK`, comma-separated, in any case. A type or name that is `PK`, `FK` or `UK` is `unsupported` (the lexer reads it as a key).
- A `~` anywhere but in pairs inside the type (in the name, the comment, or an odd count) is `unsupported`: Mermaid's generic-type rule runs from the first `~` to the last on the line.
- `#…;` codes are not decoded in attribute words. Mermaid does not decode them there.

**Front matter.** A `title:` in front matter is the diagram's title (`<title>`). Front matter with `config:`, or a `%%{init: …}%%` directive, is `unsupported` for ER diagrams, since Mermaid 11 settings (layout, direction, themes) can change the drawing.

**Accessibility.** `accTitle` and `accDescr` as in the other diagrams; an `accDescr {` without its `}` is `unsupported`, as there.

**`direction`.**
- `direction LR` is accepted: it is cmds' own layout.
- `TB`, `BT` and `RL` are `unsupported` until cmds draws them. Mermaid's default without a `direction` line is top to bottom, so cmds draws a block without one top to bottom too (section 5).

**Anything else** is `unsupported`, with its line:
- the `u` end;
- `style`, `classDef`, `class` and the `:::` shorthand;
- `subgraph`;
- `?` in types;
- markdown in names;
- attributes outside a block;
- a block left open.

## 5. Layout, SVG and accessibility

**SVG elements.** Plain SVG (`<g>`, `<rect>`, `<path>`, `<text>`, `<a href>`), styled with CSS custom properties from `PreviewHTML`'s stylesheet, so Light and Dark follow the page. No element gets an `id`, so map elements never collide with the heading anchors the pane scrolls to.

**Text width.** Text is measured with CoreText (`CTLineGetTypographicBounds`) in the font the page uses. Results are cached per render, not globally, so concurrent renders share no state. CoreText is available on both of CmdsCore's platforms (macOS 14 and iOS 17). Measuring in the renderer, rather than estimating, keeps labels inside their boxes for any script and for emoji.

**Size and printing.** The SVG's `viewBox` is sized to the content, at `max-width: 100%`, with horizontal scrolling on screen. A print rule scales the figure to the page width.

**Accessibility and copying.**
- Each SVG has `role="img"`, with a `<title>`: `accTitle`, else the gantt `title`, else the kind of diagram. `accDescr` goes in `<desc>`.
- Each figure is followed by a visually hidden text twin holding every label in full:
  - mind map: a nested `<ul>`;
  - roadmap: a `<table>` of task, section, start, end and status;
  - ER diagram: a `<table>` per entity and a list of relationships.
- The twin is what VoiceOver reads and what find-in-page and copy reach.
- A label cut with `…` carries its full text in a `<title>`.

**Mind map:**
- Columns are levels. A node's y is the middle of its children's span, and leaves are 28 px apart.
- Labels wrap at 220 px, as Mermaid's do, up to 4 lines, then are cut with `…`. Column width is the widest wrapped label of that level plus 48 px.
- Edges are cubic curves from the parent's right edge to the child's left edge.
- Level colours cycle through six hues, checked for contrast in both modes.

**Roadmap:**
- **Scale:** from the earliest start minus 1 day to the latest end plus 1 day, 20 years at most (section 4.2). The density depends on the span:

  | Span | Pixels per day | Ticks |
  |---|---|---|
  | up to 60 days | 24 | Mondays |
  | up to a year | 6 | month starts |
  | beyond | 1.5 | quarter starts |

  Ticks are at most 120.
- **Rows:** one 26 px row per task, grouped under section headers.
- **Bars** carry their status in shape and text, not only colour:

  | Status | Bar |
  |---|---|
  | `done` | filled, muted, with a ✓ |
  | `active` | filled, accent |
  | planned | outlined |
  | `crit` | red outline, plus a thick left edge |

  Milestones are diamonds.
- **Today:** a line, when it falls inside the scale and `todayMarker` is not off.
- **Labels:** left of the chart in a column sized to the widest label, at most 320 px, cut with `…`.

**ER diagram:**
- **Orientation:** top to bottom by default, as in Mermaid, and left to right with `direction LR`. Below, "layers" are rows or columns accordingly.
- **Box size:** the width is the widest of the name and the attribute rows (columns: type, name, keys, comment), with the comment cut at 40 characters. The height is a 28 px header plus 22 px per attribute.
- **Layers:** the longest-path layering of the relationship graph, from parent to child.
  - The parent is the side marked `||` or `|o`. When both or neither are, the first entity on the line is the parent.
  - Cycles are broken by reversing the edge that closes them (a back edge of a depth-first walk in entity order), for layout only; it is still drawn, with its ends where the text puts them.
  - Entities with no relationships go in a last layer.
- **Long edges:** an edge that spans several layers gets a dummy point in each layer between, so it runs in the gaps and never through a box.
- **Order within a layer:** barycentre passes by parents, by children, then by parents again, so a long line stays on its parent's side. Layers are at least 80 px apart, more when a gap holds many lines (each line gets its own 20 px track).
- **Lines:** orthogonal, routed in the gaps between layers. Where several lines meet one side of a box, their ends are spread along that side, and the box is made long enough for 20 px between them, so each crow's foot stays readable. The label is in a small box with the page's background, centred on the line's longest piece in a gap, where no box is; with `direction LR` (labels across vertical tracks) the gaps keep half the widest label clear on either side.
- **Self relations:** a loop on the box's right side (the bottom with `direction LR`), several loops on one box side by side 36 px apart (the box grows to fit them), each label beside its loop (in its own row below with `direction LR`), with room kept for them before the next box.
- **Cost:** O(n log n) per pass, for n entities plus relationships plus dummy points.

## 5.1 Working with an ER diagram (#878)

A drawn ER diagram can be explored and arranged; the Mermaid text stays the source.

**Where the code runs.**
- Pages still run no script (`allowsContentJavaScript` off).
- The app adds its own script, `ERInteraction.source`, as a `WKUserScript` in the content world `cmds-preview`, main frame only, with a script message handler `cmdsER` in that world only. A page cannot call the handler or the script's `window.cmdsER`.
- The script reads only the data attributes `ERDrawing` writes:
  - `data-er` (the block's ordinal among the file's ER diagrams) and `data-arranged` on the figure;
  - `data-e` and `data-name` (the entity's id, escaped) on each entity;
  - `data-r`, `data-a` and `data-b` (relationship, from and to) on lines, end marks, labels and the text twin's items.
- It builds its controls with DOM calls and `textContent`, never HTML strings. Its labels are localized by the app and put in as JSON.

**What it does** (for a diagram at the top level of a file; a page reached another way gets no controls).
- **Controls above the figure:** − / + (zoom by 1.25, 10–400 %), the percentage, Fit (the whole diagram in the pane width and 75 % of its height), Actual Size, and Reset Layout (only when boxes were moved).
- **The view** is a box with scrollbars (at most 75 % of the window's height). Dragging the background pans it, and ⌘ or Ctrl with the scroll wheel zooms around the pointer. Pinching still magnifies the whole page.
- **A click on a table** (or Return/Space on it; tables are in the tab order) shows its relationships. Its lines, end marks and labels and the tables at their other ends stay; the rest is dimmed. A panel under the view shows the table's text twin (every attribute in full) and its relationships. A second click, Esc, the panel's ×, or a click on the background clears it.
- **Dragging a table** (or ⌥ arrow keys: 10 px, ⇧ 50 px) moves it. While dragging, its lines are faint. On release, the script sends `{op: "move", er, name, x, y}` (clamped to 0–20,000).
- **State across reloads** is kept by diagram ordinal and table id: zoom, scroll, the table shown and the table with keyboard focus (so ⌥ arrows go on moving it). A table no longer there is not shown.

**What the app keeps.**
- `ERArrangementStore` keeps the moved box by file (resolved path), ordinal and entity id, in `er-arrangements.json` in the support folder. The Markdown file is never written.
- It checks every message:
  - the ordinal is 0–9,999;
  - the name is not empty and at most 500 characters;
  - the point is finite and in 0–20,000;
  - at most 2,000 entities per diagram and 200 files (the least recently arranged go first).
- Then it renders the page again. The script's state is read before the reload and put back after it: zoom, scroll and the table shown. A reload because the file changed keeps it too.
- `{op: "reset", er}` drops the diagram's moved boxes.

**Drawing with moved boxes (`ERLayout.arrange`).**
- The automatic layout comes first; moved boxes are then put at their points (at least the margin from the top and left). Entities not moved keep their automatic place.
- Then every line between two boxes is drawn again:
  - out of the facing sides, vertically when the boxes are further apart vertically than across;
  - with one bend halfway, and its label on the middle piece;
  - with the ends on one side spread along it, ordered by where the other box is.
- A self relation's loop and label move with their box. The drawing grows to hold everything.
- Moved boxes can overlap other boxes, or a line can cross one: the person arranged them.
- An id no longer in the diagram moves nothing. An entity renamed in the text goes back to its automatic place; one renamed in the sheet keeps its place.

**Not covered:** diagrams inside lists or quotes are not drawn at all; mind maps and roadmaps get no controls yet.

**Editing from the diagram** changes the text.
- **Where it starts:** **Edit…** in a table's panel, or **Add Table…** above the figure. The script sends `{op: "edit", er, first, count, hash, name}`: the block's content lines (1-based, from `data-first` and `data-count`), its fingerprint when drawn (`data-hash`, FNV-1a over the trimmed lines), and the entity id, empty for a new table.
- **Which file:** the pane takes the script's messages only while the page on screen is its file (`shownPath`, set when a load finishes): a click on the old page while another file loads does nothing.
- **The sheet:** the app's own sheet (`ERTableEditor`) edits:
  - the name and shown name (alias);
  - attributes: type, name, PK/FK/UK, comment;
  - relationships: this table's end, solid or dashed, the other end, the other table and the label.
- **Writing it** (`ERTextEdit.apply`):
  - Only changed lines are rewritten, keeping their indentation.
  - A removed attribute or relationship loses its line. New attributes go before the table's last `}`, or in a new block. New tables and relationships go after the block's last line.
  - A rename rewrites the table's declaration lines and every relationship line naming it. Its moved box keeps its place.
  - Names, aliases and labels are quoted when Mermaid would read them otherwise; `"` and line breaks are refused.
- **The file** (`ERFileText`): read as bytes (at most 8 MB, UTF-8), split into lines that keep their own endings and the byte-order mark. Only the block's lines are replaced; new lines take the ending of the block's first line. It is written over the same file (the path's symlinks resolved), so links, extended attributes, hard links and permissions stay.
- **What it refuses:**
  - a file that is not UTF-8, is over 8 MB, or has a lone carriage return (the renderer counts it as a line break);
  - the line before `first` not opening a fence whose language is exactly `mermaid`, or the line after the block not closing it (a fence the file ends in is fine);
  - a block whose fingerprint differs from the drawn one (the diagram changed and the preview has not redrawn yet);
  - the block's lines differing at Save from those the sheet opened on (text changed elsewhere in the file is kept);
  - a name already taken;
  - a result `ERDiagram.parse` refuses, or one that does not read back with the table as edited.
  - The reason shows in the sheet, which stays open.
- **Undo:** ⌘Z (the web view's undo manager) writes the file back as it was, only while it is still as the edit left it (else an alert says so); redo puts the edit back under the same rule.
- **Other rules:**
  - Rows the person did not change are not rewritten. A rename keeps each relationship's label as written (`<br>`, `#quot;`).
  - The alias goes on the table's first declaration, and later declarations lose theirs (the last one would win).
  - New lines are indented like the diagram's first line that is not a `%%` comment.
  - The refusal texts from `ERTextEdit` and the parser are English, as the parser's notes under refused blocks are.
- **Known limits:**
  - The write is in place, not atomic; a crash during the write could leave the file cut.
  - Moved boxes are kept by diagram ordinal, so an ER diagram added above another moves its boxes to the new one when names match.

## 6. Links and the repository's address

**Escaping.** Every label goes through `PreviewHTML.escape` after the characters in section 3 are removed.

**Links.** An `<a href>` is written only for:
- `issueBase` plus a decimal issue number;
- a URL from a mind map label whose scheme is `http` or `https`, with any user and password removed.

The existing navigation delegate opens these outside the pane. No new scheme is added in phase 1, and `PreviewHTML.safeURL` is unchanged.

**`issueBase`** comes from `GitRemote.issueBase(forFileAt:)`.

Finding the config:
- Walk up from the file's folder to the first `.git`. It is either a directory, or a regular file `gitdir: PATH`.
- For a worktree, its `commondir` file gives the shared repository.
- The config file is `<repository>/config`.

Every file read here (`.git` as a file, `commondir`, `config`):
- must be a regular file, checked with `lstat` (not a FIFO, device or symlink to one);
- is opened with `O_NONBLOCK` and read up to 64 KB;
- is skipped otherwise.

A `gitdir:` path is followed only to a folder that holds a `HEAD` file.

Reading the config:
- Only `[remote "origin"]` `url =` is read.
- `include.path` and `includeIf` are never followed.
- The URL forms taken are:
  - `git@github.com:OWNER/REPO(.git)`;
  - `ssh://git@github.com/OWNER/REPO(.git)`;
  - `https://[user[:password]@]github.com/OWNER/REPO(.git)`. The user and password are dropped, never shown or linked.
- OWNER and REPO must match `[A-Za-z0-9._-]+`. Any other host or form gives no `issueBase`.

It is read again on each render, off the main thread; the reads are a few small files.

## 7. Files (phase 1)

- `Packages/CmdsCore/Sources/CmdsCore/Preview/MermaidMap.swift`: detection, the budget, the text rules, and the SVG and text twin.
- `Packages/CmdsCore/Sources/CmdsCore/Preview/MindMap.swift`, `Roadmap.swift`, `ERDiagram.swift`: parsers and layouts.
- ER diagrams: `ERDiagram.swift` (parser), `ERLayout.swift` (layout and `arrange` for boxes moved by hand), `ERDrawing.swift` (SVG and text twin), `ERInteraction.swift` (the preview's own script) and `ERTextEdit.swift` (edits from the diagram, `ERFileText`) (#854, #878).
- `Packages/CmdsCore/Sources/CmdsCore/Preview/GitRemote.swift`.
- `Packages/CmdsCore/Sources/CmdsCore/Preview/MarkdownHTML.swift`:
  - the fence branch, raw fence lines, and `context`;
  - the exact marker lines `<!-- cmds:NAME -->` and `<!-- /cmds:NAME -->` outside fences are no longer shown. Every other HTML comment is still shown escaped as today, so a file cannot hide text from the person reviewing it in the pane.
- `iOS/Sources/Views/PreviewFileView.swift`: render once per content, off the main thread.
- `Packages/CmdsCore/Sources/CmdsCore/Skills/SkillCatalog+Skills.swift`: the design skill no longer says cmds' preview shows Mermaid blocks as code.
- `Packages/CmdsCore/Sources/CmdsCore/Preview/PreviewHTML.swift`: `.cmds-map` styles, the print rule, and the hidden-twin class.
- `App/Sources/Preview/PreviewPane.swift`: the context, rendering in the background, the debounce.
- A user guide page under `docs/guide/`, with the subset and its limits.

## 8. Tests (phase 1)

**Golden cases.** Sample blocks with the dates and tree that Mermaid computes for them, written down by hand from Mermaid's documented rules:
- exclusive and inclusive ends;
- `after` chains;
- `excludes weekends` with a duration that crosses a weekend;
- 1-, 2- and 3-value tasks;
- a milestone's position.

**Mind map parse:**
- indentation by character count, and mixed tabs refused;
- every shape;
- skipped lines, `%%` comments, a directive and front matter before `mindmap`;
- a second root refused;
- `#123` linked and `#58;` decoded;
- a URL with a user and password;
- a multi-line markdown string refused;
- `<br>`.

**Gantt parse:**
- each unsupported keyword and unit, with its file line;
- `x, 5d` refused;
- `%` comments, `;` and `#`;
- `click` skipped;
- `todayMarker off`;
- a 20-year span and an overflowing duration, refused without a crash;
- the result the same on a Mac set to the Japanese calendar.

**ER parse:**
- all 8 markers on both sides (`o{--||` accepted), every word form, all four non-identifying lines, mixed case;
- `exactly one`, `decimal(10,2)`, the `u` end and `direction TB` refused, each with its line;
- an entity from a relationship only, quoted and unquoted aliases, an empty block, two blocks for one entity, keys in lower case with a comment, `*name`, `List~T~`;
- keyword-like names (`class`, `TO-DO`) refused;
- a self relation and a cycle;
- a front-matter title.

**Tab handling:** a fence with tabs keeps them, while text outside fences is expanded as before.

**ER layout:**
- a parent is above its children (left with `direction LR`);
- no line passes through a box;
- no two boxes overlap, checked on random graphs of up to 60 entities;
- the same input gives the same output.

**SVG:**
- well-formed XML (`XMLParser`), also with labels full of control characters, bidi marks and injection attempts (`"><script>`, `javascript:` URLs);
- no `<script>`, no `on…=` attributes, no `id=`;
- links only for `http(s)` and issues;
- the text twin holds every full label.

**Budget:**
- a document of 100 blocks stops drawing at the budget, and the rest stay code;
- rendering a 4 MB file takes under a second in a release build.

**Git remote:**
- the URL forms above;
- a non-GitHub remote;
- a worktree with `commondir`;
- a `.git` FIFO and a `gitdir:` pointing to `/dev/zero`, both skipped without blocking;
- an `include.path` not followed;
- no repository.

**App:** a preview snapshot (`debug.preview_snapshot`) of a sample file in Light and Dark mode, and a VoiceOver label check of the figure.

## 9. Later phases (sketch, types kept stable)

### Phase 2: generated diagrams

**Writing Mermaid text.** All generators write through `MermaidText`, which writes labels safely:
- `:` becomes `#58;`, `;` becomes `#59;`, `#` becomes `#35;` and `%` becomes `#37;`;
- line breaks become spaces;
- control characters are removed.

Issue titles from strangers, folder names and table names are text, never syntax.

**`RoadmapSource`** turns `[IssueRecord]` (number, title, state, milestone, labels, start, target) into gantt text.
- **Grouping:** one section per milestone. Without milestones, one section per first matching `--label` (an issue with several labels goes under the first given), then "Other".
- **Status:** closed issues are `done`, and an open issue whose start has passed is `active`.
- **No dates:** issues without dates are listed in the text twin only, not as bars, so the file does not change every day.
- **Fetching:** the CLI runs `gh` from the user's shell environment (the CLI's own `PATH`, not the app's). It reads `gh issue list --json` and, with `--project N`, that project's `Start` and `Target` date fields by name (`--start-field`, `--target-field` to rename).

**`TeamMapSource`** turns a `TeamBoardInfo` and `[TeamOrder]` into mindmap text.
- **Built from:**
  - the board's `withoutPaneText` members, so there is never a `last`, error line or title;
  - pane ids, tags, kinds, states and minutes.
- **Workspace and group names** are used only when the user has turned on Settings › Agents › Orchestration › "Show agents the panes' last lines" (`teamBoardPaneTextForAgents`). Otherwise workspaces are their ids: their names can be folder names a pane chose.
- **Shape:**
  - the root is "team";
  - then one branch per group;
  - then one node per pane: `p12 · claude · working 5m`;
  - its open orders under it: `q1a2b3c4 · waiting`.
- **Default output:** `--out` defaults to stdout. The guide recommends a file outside the repository (it holds this Mac's panes), for example in the support folder.

**`SchemaSource`** (#855) turns a parsed schema into an `ERDiagram`, then into `erDiagram` text through its own writer, `ERText`.

**Relationships from foreign keys.** The child is the table holding the key. The label is the key's column name, quoted.

| Foreign key | Relationship |
|---|---|
| required (`NOT NULL`) | `CHILD }o--\|\| PARENT` |
| nullable | `CHILD }o--o\| PARENT` |
| also unique, required | `CHILD \|o--\|\| PARENT` |
| also unique, nullable | `CHILD \|o--o\| PARENT` |

- The line is `--` (identifying) only when every key column is part of the child's primary key, and `..` otherwise.
- A foreign key never makes a parent need a child, so `}|` and `|{` are never written.

**`ERText`** writes names and words that GitHub accepts:
- Table names:
  - a name that is not a plain word, or that clashes with a keyword (section 4.3), becomes `T1` with the real name as its alias: `T1["order items"]`;
  - `"` in an alias, label or comment becomes `#quot;`;
  - the default schema prefix (`public.`, `main.`) is dropped.
- Types and column names follow the attribute-word rule:
  - spaces and commas become `_` (`character_varying`, `numeric(10_2)`);
  - a name that starts with a digit gets a leading `_`.

  When the text changed, the original goes into the attribute's comment.
- The closing line lists, in a `%%` comment, the tables and columns that could not be read. It goes through the same writer, so no name can become a directive.

**Choosing a reader.** `SOURCE` is read by:
- `SQLite format 3\0` in its first 16 bytes: SQLite;
- the extension `.prisma`: Prisma;
- the extension `.rb`: Rails;
- a folder: Rails when it holds `schema.rb` (`db/`); else Prisma when a `.prisma` file is at its top (then its subfolders are read too, not `migrations` or `node_modules`; a `.prisma` file deeper down, such as vendored code, does not count); else a migrations folder;
- anything else: SQL.

`-` reads stdin and stops at 20 MB plus 1 byte.

**`SQLiteSchema`** opens a file it does not trust.
- **Opening:**
  - the path is made absolute and percent-encoded into `file:///…?mode=ro&immutable=1`;
  - it is opened with `sqlite3_open_v2(…, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)`;
  - regular files only.
- **Hardening before any read:**
  - `SQLITE_DBCONFIG_DEFENSIVE` on and `SQLITE_DBCONFIG_TRUSTED_SCHEMA` off;
  - `PRAGMA query_only = 1`, `PRAGMA mmap_size = 0` and `PRAGMA cell_size_check = ON`;
  - `sqlite3_limit` on length, SQL length, columns and expression depth;
  - extension loading stays off, as it is by default.
- **Reading:**
  - Tables are the `sqlite_schema` rows with `type = 'table'`, a name not starting with `sqlite_`, and `sql` not starting with `CREATE VIRTUAL TABLE`.
  - Virtual tables and views are listed by name only, because reading their columns would run a module (FTS, R-Tree) or compile the view over data from the file.
  - Columns come from `pragma_table_xinfo(?)` (generated columns included), unique keys from `pragma_index_list(?)` with origin `u` or `pk` and `pragma_index_info(?)`, and foreign keys from `pragma_foreign_key_list(?)`.
  - The table name is always bound as a parameter, never written into the SQL.
  - A foreign key whose `to` is NULL means the parent's primary key.
- **`immutable=1`** means SQLite takes no lock and ignores a `-wal` file and any hot journal. When a `-wal` file sits next to the database, the output warns that recent changes may be missing.
- **Limits:** 1,000 tables and 64 MB of schema text, whatever the file's size.

**`SQLDDL`** reads dumps and migrations.
- **Tokenizer:**
  - `'…'` with doubled quotes, `E'…'`, `"…"`, and `` `…` ``;
  - `$$` and `$tag$` bodies;
  - `--` comments, MySQL `#` comments, and nested `/* */`;
  - MySQL `DELIMITER`;
  - parenthesis depth counted iteratively and capped at 256.
- **Statements:**
  - `CREATE TABLE` (column definitions, `PRIMARY KEY`, `UNIQUE`, `REFERENCES`, table-level `FOREIGN KEY … REFERENCES`);
  - `ALTER TABLE [ONLY] [IF EXISTS] … ADD [CONSTRAINT …] PRIMARY KEY | UNIQUE | FOREIGN KEY`, which is how `pg_dump --schema-only` writes keys;
  - `CREATE UNIQUE INDEX`;
  - `ALTER TABLE … ADD COLUMN`, `DROP COLUMN`, `RENAME [COLUMN] … TO`, and `DROP TABLE`, applied in order.
  - Other statements are skipped and counted in the closing comment.
- **Migrations folder:**
  - files are read in natural order (`2_` before `10_`), and Prisma's `*/migration.sql` too;
  - `*.down.sql` files are skipped;
  - the output says it is built from migrations: a full dump is the exact source.

**`PrismaSchema`:**
- `model` blocks;
- scalar fields as columns (relation fields such as `User` or `Post[]` are not columns);
- `@id`, `@unique`, `@@id` and `@@unique`;
- `@relation(fields:, references:)`;
- `@map` and `@@map` for the real names.

**`RailsSchema`** is read as text by a line parser. Ruby is never run.
- `create_table` blocks:
  - `id: false`, `primary_key:` and `id: :uuid`;
  - `t.type "name"` with `null: false`.
- `add_foreign_key`:
  - without `column:`, the column is the parent table's singular form plus `_id`, found among the child's columns;
  - a table whose singular form cannot be matched (irregular plurals) goes in the unread list.

**Preview budget.** When the output has more items than the preview draws (section 1), `cmds er` warns. `--keys-only` (keys and foreign-key columns only) or `--tables A,B` makes it smaller.

**Tests:**
- fixtures for each reader, including a real `pg_dump --schema-only` output;
- every row of the foreign-key table above;
- keyword table names;
- `"` in names and types with spaces or commas;
- a SQLite file with a virtual table, a view and a `-wal` file next to it;
- after reading, the SQLite file's modified date and bytes are unchanged, and no `-journal`, `-wal` or `-shm` file was created;
- a `$$` body holding `;` and `'`;
- natural migration order.

**Markers.** `MapFile.replaceBlock(in:marker:with:)` replaces the lines between `<!-- cmds:NAME -->` and `<!-- /cmds:NAME -->`, or appends the block. Writing:
- happens only when the content changed;
- checks first that the file's modification date and size are what was read, and refuses with "the file changed meanwhile" otherwise;
- writes through the file (not a rename), so symlinks and hard links stay.

Tested with CRLF files, missing end markers, two blocks and a symlinked file.

**As built, generators (#852):** `MermaidText`, `RoadmapSource` and `TeamMapSource` in `CmdsCore/Maps`; the commands are in `cmds-cli/MapCommands.swift`. Beyond the plan:
- `MermaidText.label` codes more than the four characters above: also quotes, backticks, brackets of every kind, `<`, `>`, `&`, `|`, `\`, `*`, `~` and `=`, each as `#N;`. A label whose first word is a gantt keyword (`section`, `title`, `excludes`, `click`…) gets its first letter coded, because Mermaid's lexer reads those words before task text. Labels are cut to 100 characters.
- Roadmap bars are written as `Title #N :tags, start, end`, with the end exclusive (target + 1). The issue number goes last, because Mermaid's gantt lexer reads a line starting with `#` as a comment. One date gives a one-day bar, and a target before the start is read as the start's day. With `--label`, the sections follow the labels' order; with milestones, they follow each one's first bar, with Other last. Undated issues are named in a closing `%% no dates:` comment (50 at most, then a count).
- Project dates come from `gh project item-list N --format json`. gh names each field's value by the field's name in lower case (`"start date"`), so the defaults try `start date` then `start`, and `target date` then `target`. Items of other repositories and pull requests are skipped.
- The preview takes an issue link from the label as written, before codes are decoded. So a title's `#12`, written `#35;12`, does not take the link from the bar's own `#N`.
- `cmds team map` asks `team.status` as an agent does (`forAgent: true`), so the answer's `paneText` is the user's setting, and names follow it. Members are taken `withoutPaneText` in any case. Groups are numbered in the board's order, and members without a group come last under "no group". Open orders are those still waiting or with a check to come.
- Each generator reads its output back with the preview's own reader, as `ERText` does, and fails rather than write a chart that reads differently.

**As built, stage 2b (#855):** `PrismaSchema` and `RailsSchema` in `CmdsCore/Maps`. Each reads its own literal forms from tokens; neither runs anything. Beyond the plan:
- Prisma: implicit many-to-many relations (two list fields with no `fields:`) get Prisma's join table, `_<relation name>` or `_<A>To<B>` with models in order. Its columns are `A` and `B`, keyed to each model's id, with a unique key on both. Enum fields are columns typed by the enum, scalar lists are typed `String[]`, and `Unsupported("…")` is kept as the type. Attribute arguments may run over several lines, and `@map`/`@@map` take the name with or without `name:`. A folder of `.prisma` files, subfolders included, is read as one schema. A file reached twice through a link is read once, and anything but a regular file is skipped. Views are listed by name. Column names are looked up by dictionary, so 5,000 models or a 5,000-field `@@unique` read in well under a second.
- Rails: `id: :uuid` (and other types, also `id: { type: :string, … }`), `id: false`, `primary_key: "code"` and composite `primary_key: [...]`; `t.timestamps`, `t.references`/`t.belongs_to` (`polymorphic:`, `foreign_key: true`) and `t.column`; `array: true`; `t.unique_constraint`; `t.virtual` with its `type:`; composite `add_foreign_key … column: [...], primary_key: [...]` (Rails 7.1), and `to_table:`. Hash-rocket options (`:null => false`) and `:"quoted"` symbols are read. Lists are read one level deep (names are never nested), so deep brackets cost neither time nor stack. Tables, columns and unique keys are found by dictionary. A key named by both `t.references …, foreign_key:` and `add_foreign_key` is drawn once. Unique indexes on expressions (a string that is not a column) and partial ones (`where:`) are not keys. Heredocs (`create_view … <<-SQL`) are skipped, with CRLF lines too, and the view is listed. Singular forms try irregular words first, then `ies`→`y`, `es`, `s`; the column that exists wins.

**As built, stage 2a (#855):** `SQLTokens` and `SQLDDL` in `CmdsCore/Maps`; `cmds er` chooses the reader as planned (Prisma and Rails came in stage 2b). Beyond the plan:
- psql meta-command lines (`\restrict …`, which `pg_dump` 16.10 and later writes, `\connect`) are skipped at the start of a statement.
- Also read: MySQL `ALTER TABLE … CHANGE`/`MODIFY`, `DROP FOREIGN KEY`/`DROP INDEX`/`DROP PRIMARY KEY`, `RENAME TABLE a TO b`, PostgreSQL `ALTER COLUMN … SET/DROP NOT NULL` and `TYPE`, `DROP INDEX name`. Keys dropped by name are tracked by their constraint or index names.
- MySQL's `KEY name (columns)` lines are told apart from a column named `key` by what the parentheses hold.
- A primary key's columns are `NOT NULL`, as in SQL.
- **Dialect:** told by signs counted outside strings, comments and bodies. For MySQL these are backtick names, `ENGINE =`, `AUTO_INCREMENT`, `UNSIGNED`, a column's `COMMENT '…'`, `/*!`, and a string that ends in a backslash with a word right after it (`'it\'s'` read without escapes). For other dialects they are `$$` bodies, `::` casts, `E'…'`, `COPY … FROM stdin`, psql lines and `search_path`. MySQL wins only with more signs than the others. A migrations folder is told once, from all its files, as one small migration rarely shows its dialect. MySQL text is read with backslash escapes in strings, `#` comments and comments that do not nest. Elsewhere `#` is an operator (PostgreSQL's `#>>`) and comments nest. In every dialect, a `#` at the start of a line is a comment unless PostgreSQL's `#>`, `#-` or `##` follows it (a line starting with the `# ` XOR operator is read as a comment; pg_dump never writes one). Not told apart: SQLite text with backtick names and a string ending in a backslash, which is read as MySQL. A leading byte-order mark is skipped, and `COPY … FROM stdin` data is skipped up to `\.`. A word stops where a custom delimiter starting with a symbol starts (`END$$`); delimiters are at most 16 characters long.
- **Tables made again:** `CREATE TABLE IF NOT EXISTS` of an existing table changes nothing, and a plain `CREATE TABLE` of one replaces it in place. A dropped table's keys stay with the tables that hold them: when a table of that name exists again (SQLite's and Prisma's rebuild: new table, `DROP`, `RENAME`), they point at it; after `DROP … CASCADE` they go, even if a table of that name comes back. A key to a table made later points at it once it is made, and follows it through renames.
- **Names of keys:** unnamed keys get PostgreSQL's names (`users_pkey`, `users_email_key`, `posts_user_id_fkey`), and foreign keys also MySQL's (`posts_ibfk_1`), so `DROP CONSTRAINT`, `DROP FOREIGN KEY` and `DROP INDEX` find them. MySQL's name for an unnamed unique key (its first column) counts only where one table is meant (`ALTER TABLE t DROP INDEX`, `DROP INDEX … ON t`), so a PostgreSQL `DROP INDEX email` never removes other tables' keys. As in MySQL, that name stays when the column is renamed, and `t_ibfk_N` names follow `RENAME TABLE`. `ALTER INDEX … RENAME TO` and `RENAME CONSTRAINT` are followed. MySQL's `DROP INDEX name ON t` stays in `t`, and `DROP INDEX` never removes a foreign key.
- **Columns** are matched without regard to ASCII case, like tables. `period`, `fulltext`, `spatial` and `key` are column names unless a constraint follows (`PERIOD FOR`, an index's column list), and a following type name (`spatial geometry(Point)`, `key varchar(10)`) keeps them columns. In MySQL text, where the four words are reserved, they always start an index line. In `CREATE TABLE`, `"Email"` and `email` are two columns; `ALTER TABLE` finds columns without regard to ASCII case. A string is taken as a name, as SQLite does (`CREATE TABLE 'docs_data'`).
- **SQLite text:** `sqlite_*` tables and the storage tables of a `CREATE VIRTUAL TABLE` are left out, as in `SQLiteSchema`.
- **Migrations:** Flyway undo files (`U1__…`) are left out, and dbmate and goose files are read up to `-- migrate:down` / `-- +goose Down`. Only regular files are read, with symbolic links followed: a pipe or a device is refused, as is a file with NUL bytes. Sizes count what a link points at, are checked before reading and again while reading.
- **Limits and speed:** tables, columns, unique keys and key names are found through dictionaries kept up to date on drops and renames. Dropped tables and columns are marked rather than removed, so positions stay right. A statement longer than 200,000 tokens or nested deeper than 256 keeps no tokens and is listed as not read. Dollar tags and delimiters longer than 64 characters are not taken as such. 4,096 columns are read per table. A 7 MB dump of 60,000 tables reads in about 4 s (Debug build). Crafted files stay under 2 s each: 4,000 renames or 8,000 add-and-drop pairs on a table of 4,000 unique columns, 40,000 added columns, 10,000 unique indexes on one table, 20,000 create-and-drop or rename pairs, and 10,000 `DROP INDEX` over 10,000 tables. 10 MB of parentheses or 12 MB of words take 5–10 s, linear and under 120 MB.
- **Not read:** SQL Server `[bracketed]` names, inherited (`INHERITS`) and `LIKE` columns (listed as not read).
- The test fixture is a real `pg_dump --schema-only` of PostgreSQL 16 (identity columns, arrays, a schema-qualified table, an expression index, a partial index, a function with a `$$` body, a trigger and a view).

**As built, stage 1 (#855):** `DatabaseSchema`, `ERText`, `SQLiteSchema` and `MapFile` in `CmdsCore/Maps`, and `cmds er` in the CLI (no app needed). It reads SQLite files only; SQL, Prisma, Rails and migrations folders are stage 2. Where it differs from the plan above:
- **`SQLITE_DBCONFIG_DEFENSIVE`** is not set: `sqlite3_db_config` is a C variadic function, which Swift cannot call. What it blocks are writes, which a read-only, immutable, `query_only` connection cannot make. `PRAGMA trusted_schema = OFF` is set, and attached databases are limited to 0.
- **Unique keys** also come from `CREATE UNIQUE INDEX` (origin `c`), but not from partial or expression indexes.
- **Virtual tables' storage tables** are counted with their virtual table in the closing comment, not drawn: only the exact names SQLite's own modules make (FTS5 `_data _idx _content _docsize _config`, FTS3/4 `_content _segments _segdir _docsize _stat`, R-Tree and Geopoly `_node _rowid _parent`), so `search_history` beside `search` is an ordinary table. Tables are told apart by their `CREATE` text after leading comments, never with `pragma_table_list`, which compiles views and connects virtual tables to count their columns.
- **Limits:** 4,000 objects (tables, views, virtual tables) are listed and 1,000 tables read; the rest are counted in the closing comment, which names at most 50 items. A diagram over Mermaid's default 50,000 characters is warned about. The 64 MB check runs after SQLite has parsed the schema (it does that on the first statement), so it bounds what cmds goes through; each stored statement is bounded by `SQLITE_LIMIT_SQL_LENGTH`.
- **Names are matched as SQLite matches them**: exactly, else without regard to ASCII case (SQLite folds only A–Z, so `Ä` and `ä` stay two tables). A key's `REFERENCES Users` points at `users`, and `--tables` takes any case.
- **Table names that open another kind of line** (`subgraph`, `accTitle`, `accDescr`, `end`) get a `T` name too, an empty name is shown as "(unnamed)", and "direction LR" (TB, BT, RL) inside any text is written with `#32;` for the space, since GitHub reads a line holding it as a direction.
- **Markers and fences** follow CommonMark: markers count only outside code fences and indented by at most 3 spaces; a line starting with inline code (```` ```js``` ````) is not a fence; a file ending inside an open fence is refused rather than appended to. Before writing in place, cmds checks the volume has room for the new text.
- **Attribute words** keep ASCII letters, digits, `_`, `-`, `()` and `[]`; any other run becomes one `_` (so non-ASCII column names become `column3`, with the real name in the comment). Mermaid shows a comment holding `#quot;` as empty, so a `"` there is written as `'`.
- **Generated table names** skip any `T1`, `T2`… already used. A parent that a key names but the schema lacks is drawn as a bare table.
- **The closing comment** has no entry for a `-wal` file: that warning goes to stderr, with the preview-budget warning.
- **Output** is a fenced `mermaid` block, on stdout or between the markers. It is read back with `ERDiagram.parse` before it is printed or written, and was checked with Mermaid 11 in a browser (tricky names, keywords, aliases).

### Phase 3: small edits and a live map

**`cmds map add FILE --under LABEL TEXT`** (mind map) inserts a node under the node whose label is exactly LABEL, at that node's indentation plus 2.

**`cmds map done FILE ID`** (gantt) adds `done` to the task with that id. Tasks are named by id, not by label.

For both:
- an ambiguous or missing match is an error that lists the line numbers;
- the file is written as phase 2 writes.

**`--every N`** regenerates a phase 2 map. It runs in the CLI the user or agent started (`cmds roadmap --every 600 --out F`), not as an app timer. The app does not run `gh` or touch the repository by itself.

### Phase 4: from a map to work

**Status:** labels naming a pane are links with the confirmation sheet and Send (`MapAction`, `PreviewPane.onMapAction`, `AppController+MapActions.swift`), and team map order nodes link to their record (`MapAction.orderID`, `PreviewPane.onMapOrder`, `AppController.showMapOrder`). As built, after review:
- The link is `cmds-map-action:NONCE-N`: NONCE is random per render and kept with that render's list, which applies only once that page's own navigation finishes (`PreviewPane.pendingMaps`). A file cannot write a working link, and a click never resolves against another render's list.
- `PreviewHTML.safeURL` drops targets with control characters (the browser would remove them and could turn a "relative" link into any scheme).
- A label is an action only if the sheet can show all that is sent: exactly one tag, at most 500 characters, no format characters, tag characters, variation selectors or joiners outside emoji, private-use or unassigned code points, and not starting with `!` or `/`.
- The sheet shows the text without the tag (what is sent), not the whole label. The agent must be in front now (a stale report does not count). One sheet at a time; Send says where the instruction waits.

**Tags.** A node or task label can name a pane by tag: `@t` followed by 8 lowercase hex digits, checked with `ScheduleIDs.isValid`.

**Links.** Only for such labels, the preview draws an action link `cmds-map-action:N`:
- N is an index into the app's own parse of the file the pane shows. The link carries nothing else.
- `PreviewHTML.safeURL` never lets this scheme through, so a Markdown link with it elsewhere in the file is plain text.

**Clicking it** opens a native confirmation sheet. Nothing is typed into any terminal. The sheet shows:
- the file it came from, and that the text is from that file;
- the target pane's id, workspace and kind, resolved from the tag at that moment;
- the full label, as the instruction.

**Send** calls `team.send` directly, with `from` set to no pane. So every queue rule applies:
- it is typed only into Claude Code or Codex when free;
- it is never typed over a prompt or over typed text.

Other kinds (Gemini CLI, aider, terminals) are refused in the sheet until phase 2 of #838 extends the queue to them.

The text is the label without the tag, after the control characters of section 3 are removed.

**Team map.** Each order node links to its record in `cmds team orders`:
- a node whose label starts with a queue id (`q` and 8 hex digits) and ` · ` is drawn as `cmds-map-action:NONCE-oN`, an index into the same render's list of order ids (`MermaidMap.Budget.orderLinks`, rolled back with the actions when a map is too large). A label naming a pane by tag is an action first;
- the click shows a read-only sheet with the record as it is now (read from the team board when clicked): target pane, tag and workspace, state, when it was kept and typed, the check, and the summary. Control and format characters in names and summary are dropped or turned into spaces. Nothing can be sent or changed there;
- an order no longer kept (the board keeps the newest 200) says so.
