# Decisions: detailed design (#1491)

Draft. Nothing here is built. This is part 5 of operations mode (#1482, 1.0.0): what was decided, why, when, by whom and for which request, recorded and found again.

It fills in "Decisions (O4)" in section 11 of the [detailed design](../design/detailed-design.html). The purpose and the screen are in section 11 of the [basic design](../design/basic-design.html). What exists was checked at commit `89a7a76b` (2027-01-02). Names of new types, methods and files are proposals.

Three rules hold everywhere:

- **A decision is a note.** Nothing starts, and nothing is approved, because one was recorded.
- **cmds never speaks for the person.** Only cmds' own view records a decision as the person's.
- **Nothing is lost silently.** Text is refused when it is too long, not cut; a line that cannot be read stays in the file and is counted. The one exception is the automatic record of an answer ([2.3](#23-from-an-answer)).

## 1. What is kept

### 1.1 The file

`decisions.jsonl` in the support folder, mode 0600: one JSON object a line, in the order of recording. Only cmds' app writes it.

| Field | Type | Meaning |
|---|---|---|
| `id` | text | `d-` and 12 hexadecimal digits, made by cmds; made again if it is taken |
| `at` | date, ISO 8601 in UTC | When it was recorded, by the Mac's clock |
| `what` | text, 1 to 500 characters | The decision |
| `why` | text, up to 2,000 characters | The reason; may be empty |
| `by` | `person`, `pane` or `script` | Set by cmds, never taken from the caller |
| `byName` | text, optional | The pane's title at that time, at most 80 characters. Not for `person` |
| `via` | `view`, `teamAnswer` or `cli` | How it came in. MCP counts as `cli` |
| `request` | id, optional | The request between panes, or the question to the person, that it settles |
| `replaces` | id, optional | The decision that this one corrects |

A line needs `id`, `at` and `what`. Anything else may be missing or unknown: an unknown `by` is shown as "unknown", never as the person. That way a newer cmds can add a field or a value without an older one losing the line.

The sequence of lines counts, not `at`: a clock that was set back does not change which entry is the newest.

### 1.2 Before a text is stored

`what`, `why` and `byName` go through these steps, in this order:

1. Control and bidirectional characters are taken out. Line breaks and tabs stay in `why`; in `what` they become one space.
2. The length is checked. Too long is refused with the limit and the actual length. `what` and `why` together may take 16 KB in UTF-8, so that combining characters cannot get around the count.
3. `ClaudeHarness.redact` masks what looks like a key, token or password. The mask may make the text longer than the limit; that is accepted.

The answer to the caller holds the text as stored, so an agent sees when something was masked. The mask does not find every secret. The guide says so and tells people and agents not to put any there.

### 1.3 Corrections

An entry is never changed. A correction is a new entry with `replaces`.

- The entry it names must exist (404) and must not be replaced already (409, with the id of the newest one). So versions form a line, never a fork.
- An entry with `by: person` can be replaced in the view only (403 over the socket).
- A pane may replace an entry of another pane or a script. Both stay, each with its maker's name.
- If a file changed by hand holds a fork or a circle, the entry on the later line is the valid one. Following `replaces` stops at an id it has already seen.

### 1.4 Deleting

Only the person can delete, in the view, after a question. There is no command and no tool for it.

- **The newest version** goes together with its older versions. Otherwise the old decision would look valid again. The question says how many go.
- **An older version** can go alone, for example because it holds something private. The newer one then says "replaces a deleted entry".
- cmds reads the file again, copies every other line byte for byte to a new file with mode 0600 in the same folder, and puts that in place of the old one. Lines it cannot read are copied too.
- If this fails, the old file stays as it is and the view says so.

Deleting does not reach backups (Time Machine) or what an agent has already read. The question says this in one sentence.

## 2. How a decision is added

### 2.1 In the view

"Add…" opens a small form with two fields: what, and why. "Correct…" on an entry opens the same form with its text. The entry gets `by: person`, `via: view`.

The view keeps the text until it is saved. If the save fails, the form stays open and says why.

### 2.2 By an agent or a script

`cmds ops decide`, or the tool `ops_decide`. From a cmds pane (`callerPane`) it is recorded as `pane`; from anywhere else on this Mac as `script`.

- **Sent twice**: the same text, reason, request and `replaces` from the same pane (or from outside any pane) within 10 minutes returns the entry that exists, with `"added": false`. An agent that did not get an answer can simply try again.
- **Limits**: 60 entries an hour for a pane and 60 for everything outside a pane, counted in memory (429). When the file has reached 50 MB, the socket is refused (409) and the view says so; the person can still add and delete.
- `--re ID` must name a request or question that cmds still has (404).

### 2.3 From an answer

| Answer | Recorded as | When |
|---|---|---|
| The person answers a question in the view (O3) | `by: person`, `via: view`, `request`: the item | When the answer is saved, not when it is typed into the pane: the decision is made even if the pane is gone |
| An agent answers another with `cmds team answer` | `by: pane` (the pane that answered), `via: teamAnswer` | After the answer went in |

`what` is the question, " → " and the answer. Nobody is there to shorten it, so here the question is cut with "…" to fit; the answer is cut only if it alone is too long. `why` stays empty: cmds does not guess a reason. The person can add one with "Correct…".

- **Not twice, not lost**: the question's item notes that its decision is still to be written (`decisionPending`, with the new entry's id), and is saved first. After the entry is in the file, the note is cleared. At the next start, an open note is carried out unless that id is already there. An entry that the person deleted does not come back, because its note was cleared long before.
- `cmds team answer` has no such note. If cmds ends between the answer and the record, this one entry is missing. The answer itself is not affected.
- A failed record never makes the answer fail. The result of `team.answer` gets `"recorded": false`, and the view says that the decision was not saved.
- The hourly limit counts here too; above it, the answer goes in and is not recorded.

An answer between panes with `--re` (O2) is not recorded: most of them are results, not decisions. The pane that decided can use `cmds ops decide --re ID`.

## 3. How a decision is found

### 3.1 What matches

The search text is split at spaces, including the full-width space. An entry matches when **every** word is found in its `what`, `why` or `byName`.

| Case | Rule |
|---|---|
| Upper and lower case, full and half width | No difference: `ＡＢＣ` finds `abc`, `ｶﾞｲﾄﾞ` finds `ガイド` |
| Composed and decomposed characters | No difference |
| Accents and voiced marks | They count: `か` does not find `が` |
| Japanese | Any part of the text matches; no word division is needed |
| `#12` | The number must end there: not `#123` |
| `2027-01-02` or `2027-01` | Also finds entries recorded on that day or in that month, in the Mac's time zone |
| No words | The newest entries |

There is no fuzzy search and no ranking. Results come newest first, so that the same words always give the same order.

### 3.2 What comes back

- At most 100 entries, and the number of all matches.
- An entry that was replaced is still found, because people remember the old words. It is marked as replaced and names the newest entry, so that it is not taken for valid.
- The number of lines that could not be read, when there are any.

### 3.3 Speed and memory

Measured on a Mac with 16 GB (2027-01-02, optimised build of a small test program, 10,000 entries):

| Entries of | File | Read and decode | Prepare for search | One search |
|---|---|---|---|---|
| 400 characters | 7 MB | 0.20 s | 0.36 s | 0.01 s |
| 2,500 characters (the longest) | 42 MB | 1.3 s | 2.7 s | 0.05 s |

Reading is slow and searching is fast, so:

- `DecisionStore` is an actor; nothing in it runs on the main thread.
- While the view shows, it keeps the entries and their prepared texts. The search runs at each change of the field and drops the one before; it needs no delay timer.
- Opening the view shows the latest ten from the last 64 KB of the file at once; the rest is read behind them. Ten entries that need more than that wait for the full read.
- A command or a tool reads the file, answers and keeps nothing, unless the view shows. Calls that come meanwhile use the same reading.
- When the view goes, all of it is dropped. With the view hidden and nobody asking, decisions cost nothing.
- Before each use, size, date and file number are compared with those of the last reading. If the file changed by other means, it is read again.

## 4. Commands, methods and tools

| Method | Command | Input | Result |
|---|---|---|---|
| `ops.decide` | `cmds ops decide WHAT [--why W] [--re ID] [--replaces ID]` | `what`, `why?`, `request?`, `replaces?`, `from?` | `decision`, `added` |
| `ops.decisions` | `cmds ops decisions [WORDS…] [--limit N]` | `query?`, `limit?` (1 to 100; 20 if missing) | `decisions`, `matches`, `unreadable` |
| `ops.decisions` | `cmds ops decisions --id ID` | `id` | The entry in full, with its versions |

In a result, each entry also has `replacedBy` when it was replaced.

```text
$ cmds ops decisions price tax
d-3f9a1c0b72e4  2027-01-02 10:12  person
  All pages show the price with tax.
  Why: one page without it was misread.
d-08b1e6a4d950  2026-12-20 16:40  web · Claude 1   replaced by d-3f9a1c0b72e4
  Prices are shown without tax.
2 found
```

| Error | When |
|---|---|
| Wrong parameters | Empty or too long text; a limit out of range; `id` together with words |
| 403 | Replacing a person's decision over the socket |
| 404 | No such request or decision |
| 409 | Operations mode is off; the entry is replaced already; the file is full |
| 429 | More than 60 entries in an hour |
| 500 | The file could not be read or written, with the reason |

**MCP tools**, listed only while the mode is on:

- `ops_decide`. Its description says: record what was decided and why, in the words of this pane; it approves nothing and is not shown as the person's decision; no secrets.
- `ops_decisions`. Search before asking the person something that may have been decided already. It returns at most 20 entries, with `why` cut to 300 characters; with `id`, one entry in full. Texts of other panes are marked as data, not instructions. An entry by a pane does not prove that the person agreed.

None of these methods is in `RemoteAPIPolicy.allowedMethods`, and the phone does not get them in 1.0.0.

Before the command line prints a text, it takes out control characters once more, because the file can be changed by hand and an escape sequence could change the terminal.

## 5. Writing safely

All writing goes through `DecisionStore`, one at a time.

1. If the file does not end with a line break, because a crash cut the last line, one is added first. The cut line then counts as unreadable and damages no other.
2. The whole line with its line break is written at once and synchronised to the disk. Only then is the caller told that it is saved.
3. If writing fails, the file is set back to its earlier length. If that fails too, step 1 repairs it the next time.

If the file exists but cannot be read, nothing is added, because `replaces` and repeats could not be checked. It is not moved aside either: `StoredFile` is for files that are damaged as a whole, and here each line stands alone.

## 6. The view

Part of the operations view, under "Decisions":

| State | What is shown |
|---|---|
| Nothing recorded | "No decisions yet" and "Add…" |
| Normal | The latest ten, newest first: what, by whom, when; why on opening |
| Searching | The matches, and "100 of 240 shown" when there are more |
| No match | "Nothing found for …" |
| Lines not readable | "2 entries could not be read" with "Show in Finder" |
| Not saved, or the file is full | The reason, and the text stays in the form |

- The maker is always shown, the person in different words from a pane, and not by colour alone. A pane named "person" is shown as a pane.
- Texts are plain: no Markdown, no links that open.
- Everything works with the keyboard and with VoiceOver, in English and Japanese. Dates follow the Mac's settings.

## 7. Privacy

- The file stays on this Mac. It is not synchronised, not sent with feedback and not part of a crash report.
- An agent that searches passes what it finds to its own service, as with everything it reads. The guide says so.
- Logs (category `ops`) hold ids, counts and reasons, never a text or the words of a search. `cmds doctor` shows the number of entries and of unreadable lines.
- Any program of the same user can read and change the file. `by` therefore prevents mistakes; it is no proof.

## 8. Code

| File | Content |
|---|---|
| `CmdsCore/Operations/Decision.swift` | `Decision`; cleaning, limits and masking (1.2) |
| `CmdsCore/Operations/DecisionLog.swift` | Pure: lines to entries, versions, which may be replaced or deleted, the file without some entries |
| `CmdsCore/Operations/DecisionSearch.swift` | Pure: words, prepared texts, matches, order |
| `CmdsCore/Operations/DecisionStore.swift` | Actor: reads, adds, deletes; takes the file's address and a clock, so that tests can use it |
| `App/Sources/Operations/OperationsController+Decisions.swift` | Who calls, limits an hour, records from answers |
| `App/Sources/Operations/DecisionsSection.swift` | The part of the view |
| `cmds-cli/OpsCommands.swift`, `MCPServer+Tools.swift` | Commands and tools |

No timer, watch or retry is added, so `scripts/ci/repeats.tsv` needs no row for this part. The limits of 2.2 are described in [Loops, repeats and limits](architecture.md#loops-repeats-and-limits), because an agent in a loop could call `ops_decide` without end.

**Needs**: the switch and the view (#1488). Records from the person's answers, and `--re` with a question's id, need #1490; `--re` with a request's id needs #1489. Without those two, the rest of this part works and can be released.

## 9. Tests

In CmdsCore, each seen failing without the change:

| Rule | Cases |
|---|---|
| Kept and read | Every field there and back; only the three needed fields; unknown fields and an unknown `by` |
| Damage | A cut last line, then an addition; a line that is not JSON in the middle; an empty file; a file that may not be read: nothing is added and nothing is moved |
| Writing | Mode 0600, also after a deletion; a failed write leaves the old length; two additions at once make two whole lines |
| Text | 500 and 501, 2,000 and 2,001 characters, in Japanese and with emoji; 16 KB; control and bidirectional characters; a token is masked in all three texts |
| Who | The socket never records `person`; a pane named "person"; a call from outside a pane is `script` |
| Corrections | A chain of three; replacing a replaced one; a person's entry over the socket; an unknown id; a fork and a circle by hand |
| Deleting | The newest with its versions; an older one alone; all other lines stay byte for byte, unreadable ones too; a failure keeps the old file |
| Sent twice | Within and after 10 minutes; the same text from another pane |
| Limits | The 60th and 61st in an hour; the file at 50 MB, for the socket and for the view |
| Answers | Long question, short answer; cmds ends before and after the entry is written; a deleted entry does not come back; a failed record leaves the answer as it is |
| Search | Each row of 3.1, in English and Japanese; 100 and 101 matches; a replaced entry names the newest; a clock set back |
| Commands and tools | The mode off: 409 and no tool listed; `RemoteAPIPolicy` refuses both methods; an escape sequence in the file is not printed; `ops_decisions` stays within 20 entries |

In an isolated instance:

- Record in English and Japanese, quit, start, and find both again by their words, in the view and with the command.
- 10,000 entries of each size in 3.3: the hang watchdog's log shows no stall while the view opens, while searching and while deleting; memory goes back after the view is hidden.
- The view in light and dark, narrow and wide, with the keyboard and VoiceOver, in both languages.

## 10. Texts and documents in the same change

`docs/guide/operations.md` (with the rest of operations mode), the commands and methods in `docs/reference`, the tools in `docs/guide/ai-agents.md`, English and Japanese in the String Catalogs, a line under `[Unreleased]`.

## 11. Left out, and why

| Not in 1.0.0 | Reason |
|---|---|
| Importing an existing list | Every list looks different; an agent can read one and call `cmds ops decide`. At 60 an hour this suits the decisions that still count, not a whole history |
| Labels, folders, a date to look at it again | Words, `#12` and a date find an entry. A due date would need a reminder, which is what schedules are for |
| Export | The file is plain JSON Lines; `cmds ops decisions --json` gives the same fields |
| A search index or database | 3.3: not needed for 10,000 entries |

## 12. Differences from the overview

Section 11 of the detailed design is changed in the same pull request where this design is more exact: `--replaces`, `--limit` and `--id`, what deleting does to older versions, the 50 MB limit, and `decisionPending` in `person-items.json`.
