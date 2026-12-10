# Video editing

> Cut, join, add text and subtitles, change size, shape and format, adjust sound, remove silences and add music —
> in a preview pane yourself, or by an agent through `cmds mcp`, the CLI or the socket API (#562). cmds renders with
> macOS's own video frameworks (AVFoundation): nothing to install, nothing uploaded.

## In a preview pane

Open a video in a preview pane (`cmds open clip.mov`, `open_file`, or click it in a files pane): it plays in the
player. The scissors in the pane's header show the editing bar under the player:

| Row | What it does |
|---|---|
| Range | **Trim…** uses the player's own trimming handles on the clip the player shows; its range shows next to it |
| Clips | The clip menu picks which clip the player shows (each trimmed one with its range); **Add Clip…** joins more videos after the others, in order, and shows the first new one; ⊖ removes the clip shown (not the pane's own video) |
| Text | A line drawn over the video, at the top, centre or bottom (bottom: on a dark band) |
| Subtitles | An `.srt` (SubRip) or `.vtt` (WebVTT) file, burned into the picture |
| Frame | The shape: original, 16:9, 9:16 (vertical, for short videos), 1:1, 4:5; with a new shape, add bars or crop to fill |
| Sound | Volume (0–200 %) and **Remove silences** (cuts quiet parts: talking heads, screen recordings) |
| Music | A sound file mixed under the video at its own volume, repeated to the end and faded out |
| Export | MP4 (H.264, plays everywhere), MP4 (HEVC, about half the size), MOV or GIF (up to 60 s, 640 px wide, 10 fps) |

Hiding the bar (the scissors) shows the pane's own video again; the clips and their ranges stay until the pane
shows another file. **Export…** asks where to save (next to the source, `name-edit.mp4`); replacing a file is only possible after the
save panel asks you. The bar shows the progress and **Show** opens the result in the pane. The source files are never
changed.

## For agents (MCP)

Turn on **Settings › Skills › Edit videos** so agents follow the [video-edit skill](ai-agents.md#skill-catalog);
the tools are there either way:

| Tool | What it does |
|---|---|
| `video_info` | Length, size as shown, frame rate, codecs, sound, file size |
| `video_frames` | A contact sheet: frames taken evenly through a video (`count`, default 9, at most 24) in one picture with each frame's time, or at given `times` (seconds, e.g. a subtitle cue's start and end), returned to the agent so it can see text, subtitles, crop and cuts; `show: true` also shows it in a preview pane |
| `video_edit` | Render an edit (below), wait for it (up to `wait` seconds, default 120) and show the result in a preview pane |
| `video_status` | A render's progress (waiting up to `wait`), every render of the last hour, or `cancel: true` |

## The edit

One JSON object, the same for the CLI, the API and MCP. Paths are absolute (the CLI and MCP also take paths relative
to their working folder); times are seconds.

```json
{
  "clips": [{"source": "/Movies/talk.mov", "start": 12, "end": 95}, {"source": "/Movies/outro.mp4"}],
  "texts": [{"text": "Release 0.59", "start": 0, "end": 3, "position": "top", "background": true}],
  "subtitles": "/Movies/talk.srt",
  "music": {"path": "/Music/bed.m4a", "volume": 0.25, "fadeOut": 2},
  "removeSilence": {"threshold": -40, "minDuration": 0.8, "padding": 0.15},
  "volume": 1,
  "output": {"path": "/Movies/talk-short.mp4", "aspect": "9:16", "fit": "fill", "codec": "h264"}
}
```

- **clips** play one after another; `start`/`end` within each file (default: all of it), `volume` per clip.
- **texts**: `position` top / center / bottom, `size` (share of the height, default 0.06), `color` `#RRGGBB`,
  `background`. Times are on the output's timeline (after cuts).
- **subtitles**: SubRip or WebVTT (header, NOTE/STYLE blocks and cue settings are skipped); formatting tags are dropped and `&amp;`-style references decoded. Times on the output's timeline.
- **removeSilence**: sound below `threshold` dBFS for at least `minDuration` seconds is cut, keeping `padding` on
  each side.
- **output**: `.mp4`, `.mov` or `.gif`. Without a size, the first clip's size (with `aspect`: the largest frame of
  that shape inside it); `width` or `height` with `aspect`, or both without it. `fit`: `fit` (bars) or `fill` (crop).
  `codec` for mp4/mov, `fps` for GIFs. `overwrite: true` to replace an existing file.

## CLI

```sh
cmds video info talk.mov
cmds video frames talk-edit.mp4 --count 12 --open   # contact sheet JPEG (path printed), shown in a preview pane
cmds video frames talk-edit.mp4 --at 0:01.5,4.2     # frames at those times
cmds video render edit.json --open          # waits, showing the progress; --no-wait prints the id
cmds video status [id] [--wait 60]
cmds video cancel <id>
```

## Limits and safety

- Local files only: URLs are refused. Sources, subtitles and music are only read; the output may not be one of them,
  and an existing file is replaced only with `overwrite` (the preview pane: only after the save panel asked you).
- The output is written to a hidden temporary file in the same folder and moved into place when complete: a failed or
  cancelled render leaves nothing behind.
- One render at a time, at most 8 waiting; refused while the Mac's memory pressure is critical. Renders are kept for
  an hour for `video status`.
- At most 200 clips and 200 texts (500 characters each); sizes up to 7680 px; subtitles up to 2 MB and 5,000 cues;
  music at least 1 s. GIFs keep every frame in memory until written: up to 60 s, sides up to 1280 px and 1 billion
  pixels in all frames (640×360 at 10 fps for 60 s is about 140 million).
- Sources, subtitles and music must be regular files (also behind a symbolic link): devices and pipes are refused.
- Texts and subtitle cues that start after the output's end are left out, and the finished render says so
  (`Note: 2 of 14 subtitle cues start after the end (12.4 s) and are not shown`; `notes` in `video status --json`).
- An output file that appears while rendering is kept: the render fails unless `overwrite` was set.
- HDR sources (iPhone videos): HEVC without text keeps the HDR picture; H.264, GIF and any edit with text or subtitles
  come out in SDR (Rec. 709). With text, an HDR edit is rendered twice (the picture first, then the text), so it takes
  about twice as long.
- Quitting cmds while renders are unfinished asks first; quitting stops them and deletes their temporary files.
- `video.*` are refused on SSH panes' forwarded sockets: the files are on this Mac.
- `video info` and `video frames` read GIFs too (macOS's image tools: length from the frame delays, as browsers play
  them). Contact sheets take GIFs up to 4096 px a side and 16 million pixels (macOS decodes a GIF frame at full size).
- GIFs can be clips (crop, add text, shrink, join with videos): the part of each GIF the edit uses becomes a temporary
  video first (transparent parts black), removed after the render. Up to 4096 px a side and 4096×2160 pixels (what
  H.264 takes), and 6,000 frames for all GIF clips of an edit (fewer for big GIFs): trim long ones with start and end.
  Converting counts as the first 40% of the progress.
- Contact sheets are JPEGs in a private temporary folder (only your account can read it); sheets older than a day are
  removed when the next one is made. They read the video only, at most 24 frames.
- cmds' preview shows the result; a text layer's look (font, outline) is the system font, semibold, white with a
  shadow unless you give a colour or a band.
