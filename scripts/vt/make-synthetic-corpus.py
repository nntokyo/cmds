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


# Every output capability of the xterm-ghostty terminfo entry the panes announce (infocmp -1 -x xterm-ghostty),
# with parameters filled in: the own engine must act on each as libghostty does before it may announce the same TERM.
# Cursor movement, editing, margins and scrolling over a filled screen, each followed by a marker character.
CASES["terminfo-edit"] = {
    "columns": 20, "rows": 10,
    "text": (
        f"{E}]{E}\\{E}c"                                                        # rs1
        + "".join(chr(ord("a") + row) * 20 + "\n" for row in range(9)) + "j" * 20
        + f"{E}[3;4H1{E}[A2\n3\b4{E}[C5{E}[H6{E}[11G7{E}[6d8"               # cup cuu1 cud1 cub1 cuf1 home hpa vpa
        + f"{E}[2A9{E}[1B!{E}[3D#{E}[4C$"                                       # cuu cud cub cuf
        + f"{E}7{E}[8;1H%{E}8^\r&\t*{E}[Z("                                     # sc rc cr ht cbt
        + f"{E}[3g{E}[1;5H{E}H{E}[1;1H\t)"                                      # tbc hts
        + f"{E}[2;15H{E}[2X{E}[3;15H{E}[P{E}[2P{E}[4;15H{E}[@{E}[2@+"           # ech dch1 dch ich1 ich
        + f"{E}[6;3H{E}[4hins{E}[4l"                                            # smir rmir
        + f"{E}[7;10H{E}[K{E}[8;10H{E}[1K"                                      # el el1
        + f"{E}[5;1H{E}[L={E}[2L{E}[9;1H{E}[M{E}[2M"                            # il1 il dl1 dl
        + f"{E}[3;6r{E}[6;1H\nscr{E}[3;1H{E}Mrev{E}[2S{E}[1T{E}[r"              # csr ind ri indn rin
        + f"{E}[?7l{E}[1;15Hnowrap-nowrap{E}[?7h"                               # rmam smam
        + f"{E}[?69h{E}[5;10s{E}[4;5Hinside the margins{E}[?69l"                # Enmg Cmg Dsmg
        + f"{E}[10;1Hx{E}[3b{E}[10;12H{E}[J{E}[3J"                              # rep ed E3
        + f"{E}[s{E}[1;1H<{E}[u>"                                               # Clmg (SCOSC without margins)
    ),
}
# Attributes, colors, the line-drawing set, modes and requests that leave the screen alone.
CASES["terminfo-attrs"] = {
    "columns": 24, "rows": 12,
    "text": (
        f"{E}[1mbo{E}(B{E}[m {E}[2mdi{E}(B{E}[m {E}[5mbl{E}(B{E}[m {E}[7mrv{E}[27m "   # bold dim blink rev rmso
        f"{E}[3mit{E}[23m {E}[4mul{E}[24m {E}[8miv{E}(B{E}[m\n"                        # sitm ritm smul rmul invis
        f"{E}[9mst{E}[29m {E}[53mov{E}[55m {E}[4:3mcu{E}[4:0m "                         # smxx rmxx Smol Rmol Smulx
        f"{E}[4m{E}[58:2::1:2:3mlc{E}(B{E}[m\n"                                         # Setulc
        + "".join(f"{E}[{30 + c}m{c}" for c in range(8))
        + "".join(f"{E}[{90 + c - 8}m{c % 10}" for c in range(8, 16))
        + f"{E}[38;5;200mX{E}[39;49m\n"                                                  # setaf op
        + "".join(f"{E}[{40 + c}m{c}" for c in range(8))
        + "".join(f"{E}[{100 + c - 8}m{c % 10}" for c in range(8, 16))
        + f"{E}[48;5;22mY{E}[39;49m\n"                                                   # setab
        f"{E}[38:2:10:20:30mrgbf{E}[48:2:200:100:0mrgbb{E}(B{E}[m\n"                    # setrgbf setrgbb
        f"{E}(0{E}[0;1;4;7mlqk{E}(B{E}[0m {E}(0lqqkxxmqqj`afgjklmnopqrstuvwxyz{{|}}~{E}(B\n"  # sgr smacs acsc rmacs
        f"{E}]4;1;rgb:FF/00/00{E}\\{E}[31mpal{E}]104\a{E}(B{E}[m "                     # initc oc
        f"{E}[?25l{E}[?12l{E}[?25h{E}[?12;25h{E}[5 q{E}[0 q"                            # civis cnorm cvvis Ss Se
        f"{E}[?1h{E}={E}[?1l{E}>{E}[?2004h{E}[?2004l{E}[?1004h{E}[?1004l"              # smkx rmkx BE BD fe fd
        f"{E}[?1006;1000h{E}[?1006;1000l{E}[?2026hsync{E}[?2026l"                       # XM Sync
        f"{E}]2;title\a{E}]2;\a\a{E}[?5h{E}[?5l"                                        # tsl fsl dsl bel flash
        f"{E}[6n{E}[c{E}[>c{E}[>0q{E}]52;c;aGk=\a ok\n"                                # u7 u9 RV XR Ms
        f"{E}[?1049halternate{E}[?1049l{E}[201~{E}[200~ back"                            # smcup rmcup PE PS
    ),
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
