#!/usr/bin/env python3
"""Records the synthetic cases of the terminal corpus (#1047, docs/internals/terminal-engine.md "Corpus").

Each case's bytes are written through `script -q -r` (macOS), so the recording goes through a real pseudo-terminal
(LF becomes CR LF) and has the same format as the recordings of real programs. Run from the repository root:

    python3 -I scripts/vt/make-synthetic-corpus.py

It rewrites `output.rec` and `case.json` of the cases below in Packages/CmdsCore/Tests/CmdsCoreTests/VTCorpus/ and
leaves `libghostty.json` (libghostty's screen, read by the app's DEBUG API) alone.
"""
import json
import os
import subprocess
import sys
import tempfile

E = "\x1b"
CORPUS = os.path.join("Packages", "CmdsCore", "Tests", "CmdsCoreTests", "VTCorpus")

CASES = {
    # SGR in its forms, wrap at the edge, wide and combined graphemes, a hyperlink.
    "styles-wrap": {
        "columns": 20, "rows": 12,
        "text": (
            f"{E}[1mbold{E}[0m {E}[31mred{E}[0m {E}[38;5;208m208{E}[0m\n"
            f"{E}[38:2::10:20:30mrgb{E}[0m {E}[4:3mcurly{E}[0m {E}[7minv{E}[27m\n"
            f"{E}[44m blue background {E}[K{E}[0m\n"
            "日本語と絵文字 👍🏽 🇯🇵 e\u0301\n"
            "a long line that wraps over the right edge of a twenty column pane\n"
            f"{E}]8;;https://example.com{E}\\link{E}]8;;{E}\\ {E}[9mstrike{E}[0m"
        ),
    },
    # The alternate screen with a scroll region, then back to the primary screen.
    "alternate-screen": {
        "columns": 20, "rows": 6,
        "text": (
            "first line\n"
            f"{E}[?1049h{E}[2J{E}[H{E}[2;4r{E}[2;1Hscroll a{E}[3;1Hscroll b{E}[4;1Hscroll c\n"
            f"next{E}[r{E}[6;1H{E}[32mstatus{E}[0m{E}[?1049l"
            "after"
        ),
    },
    # Long lines and wide text, then a narrower pane (the resize offset is the byte count of the first part).
    "resize-reflow": {
        "columns": 30, "rows": 6,
        "text": (
            "row one is quite long and wraps once in thirty\n"
            "two\n"
            "三つ目の行は日本語で、幅の広い文字が折り返されます\n"
            "four"
        ),
        "after_resize": "\nfive after the resize",
        "resize": {"columns": 17, "rows": 8},
    },    # Grapheme edges where terminals and Unicode versions disagree (skin tones after VS16, ZWJ without VS16,
    # Hangul jamo, Indic conjuncts, prepend, format characters): each between bars, so the columns show the widths.
    "graphemes-edge": {
        "columns": 24, "rows": 29,
        "text": (
            "00|" + '\u261d\ufe0f\U0001f3fb' + "|\n"
            "01|" + '\u26f9\ufe0f\U0001f3fb\u200d\u2640\ufe0f' + "|\n"
            "02|" + 'a\U0001f3fb' + "|\n"
            "03|" + '\u2764\u200d\U0001f525' + "|\n"
            "04|" + '\u26a1\ufe0e\u200d\U0001f525' + "|\n"
            "05|" + '\u261d\U0001f3fb' + "|\n"
            "06|" + '\u1100\u1100' + "|\n"
            "07|" + '\u1100\uac00' + "|\n"
            "08|" + 'a\u1161' + "|\n"
            "09|" + '\u1100\u11a8' + "|\n"
            "10|" + '\uac01\u1161' + "|\n"
            "11|" + '\U0001f469\u200d\ufe0f\U0001f525' + "|\n"
            "12|" + '\U0001f469\u200d\u200d\U0001f525' + "|\n"
            "13|" + '\U0001f469\u0903\u200d\U0001f525' + "|\n"
            "14|" + '\u0e01\u0e33' + "|\n"
            "15|" + '\u1000\u102b' + "|\n"
            "16|" + '\u0915\u094d\u0937' + "|\n"
            "17|" + '\u06001' + "|\n"
            "18|" + 'a\u200b\u0301' + "|\n"
            "19|" + '\u1100\u1161' + "|\n"
            "20|" + '\u1100\u1161\u11a8' + "|\n"
            "21|" + '\uac00\u11a8' + "|\n"
            "22|" + 'a\u200e\u0301' + "|\n"
            "23|" + 'a\ufeff' + "|\n"
            "24|" + 'a\u200c\u0301' + "|\n"
            "25|" + 'a\u2060' + "|\n"
            "26|" + '\u0915\u094d\u200d' + "|\n"
            "27|" + '\U0001f1ef\U0001f1f5\U0001f1fa' + "|\n"
        ),
    },
}


def record(text: bytes, path: str) -> None:
    with tempfile.NamedTemporaryFile(delete=False) as payload:
        payload.write(text)
    try:
        # stdin stays open until the command is done: closing it earlier makes the pty echo "^D" into the output.
        process = subprocess.Popen(["script", "-q", "-r", path, "cat", payload.name], stdin=subprocess.PIPE,
                                   stdout=subprocess.DEVNULL)
        if process.wait() != 0:
            raise SystemExit(f"script failed for {path}")
        process.stdin.close()
    finally:
        os.unlink(payload.name)


def output_length(path: str) -> int:
    """Output bytes in a recording (records with direction 'o')."""
    data = open(path, "rb").read()
    i, total = 0, 0
    while i + 24 <= len(data):
        length = int.from_bytes(data[i:i + 8], "little")
        direction = int.from_bytes(data[i + 20:i + 24], "little")
        i += 24
        if direction == ord("o"):
            total += length
        i += length
    return total


def main() -> int:
    if not os.path.isdir(os.path.dirname(CORPUS)):
        print("run from the repository root", file=sys.stderr)
        return 1
    only = set(sys.argv[1:])
    for name, case in CASES.items():
        if only and name not in only:
            continue
        folder = os.path.join(CORPUS, name)
        os.makedirs(folder, exist_ok=True)
        meta = {"columns": case["columns"], "rows": case["rows"]}
        text = case["text"].encode()
        if "resize" in case:
            # The pty turns "\n" into "\r\n": measure the first part as recorded.
            record(text, os.path.join(folder, "output.rec"))
            offset = output_length(os.path.join(folder, "output.rec"))
            meta["resizes"] = [dict(offset=offset, **case["resize"])]
            text += case["after_resize"].encode()
        record(text, os.path.join(folder, "output.rec"))
        with open(os.path.join(folder, "case.json"), "w") as f:
            json.dump(meta, f, indent=2)
            f.write("\n")
        print(name, output_length(os.path.join(folder, "output.rec")), "bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
