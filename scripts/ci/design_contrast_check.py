#!/usr/bin/env python3
"""Contrast of the design tokens in docs/design/visual-design.html (#1494).

The page holds the tokens as JSON and a table with the lowest ratio of each. This measures every pair again with the
WCAG 2.2 formula, and fails when a pair is below its minimum or the table says something else.
--write puts the table in the page again after a token changed.
"""
import json
import re
import sys
from pathlib import Path

PAGE = Path(__file__).resolve().parents[2] / "docs/design/visual-design.html"
GROUNDS = ["sky-top", "sky-low", "window", "bar", "header", "raised", "float"]
TEXTS = ["text", "text-2", "text-3", "horizon", "needs-you", "failed", "done", "notice", "caution"]
# Foreground, its grounds, its minimum: 4.5 for text, 3 for the edge of a control (WCAG 2.2, 1.4.3 and 1.4.11).
RULES = [(name, GROUNDS, 4.5) for name in TEXTS]
RULES += [("edge", GROUNDS, 3.0), ("on-horizon", ["horizon", "text-3"], 4.5), ("on-needs-you", ["needs-you"], 4.5)]


def luminance(colour: str) -> float:
    parts = [int(colour[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    r, g, b = (p / 12.92 if p <= 0.04045 else ((p + 0.055) / 1.055) ** 2.4 for p in parts)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def ratio(a: str, b: str) -> float:
    low, high = sorted((luminance(a), luminance(b)))
    return (high + 0.05) / (low + 0.05)


def mixed(top: str, under: str, share: float) -> str:
    """`top` at `share` opacity over `under`."""
    return "#" + "".join(f"{round(int(top[i:i + 2], 16) * share + int(under[i:i + 2], 16) * (1 - share)):02X}" for i in (1, 3, 5))


def measure(tokens: dict) -> tuple[list[str], str, int]:
    """Problems, the rows of the table, and how many pairs were measured."""
    problems, rows, count = [], [], 0
    used = tokens["use"]
    for mode in ("dark", "light"):
        if set(tokens[mode]) != set(used):
            problems.append(f"{mode}: not the same names as in “use”: {sorted(set(tokens[mode]) ^ set(used))}")
        problems += [f"{mode}: {n} is {v!r}, not #RRGGBB" for n, v in tokens[mode].items() if not re.fullmatch("#[0-9A-Fa-f]{6}", v)]
        if not 0 < tokens["tab-light"][mode] < 1:
            problems.append(f"{mode}: tab-light is not between 0 and 1")
    unmeasured = set(used) - {name for name, _, _ in RULES} - set(GROUNDS) - {"line"}
    if unmeasured:
        problems.append(f"no rule measures {sorted(unmeasured)}")
    if problems:
        return problems, "", 0
    lowest = {}
    for name, grounds, minimum in RULES:
        for mode in ("dark", "light"):
            colours = tokens[mode]
            found = [(ratio(colours[name], colours[g]), g) for g in grounds]
            count += len(found)
            problems += [f"{mode}: {name} on {g} is {r:.2f}, needs {minimum:g}" for r, g in found if r < minimum]
            lowest[name, mode] = min(found)
        lowest[name] = minimum
    # The bar of tabs of the pane with the keyboard, where the horizon's light lies over it.
    for mode in ("dark", "light"):
        colours, share = tokens[mode], tokens["tab-light"][mode]
        for name, grounds, minimum in RULES:
            if grounds is not GROUNDS:
                continue
            for ground in ("bar", "raised", "header"):
                r = ratio(colours[name], mixed(colours["horizon"], colours[ground], share))
                count += 1
                if r < minimum:
                    problems.append(f"{mode}: {name} on {ground} under the light is {r:.2f}, needs {minimum:g}")
    for name, use in used.items():
        cells = []
        for mode in ("dark", "light"):
            colour = tokens[mode][name]
            cells.append(f'<td><i style="background:{colour}"></i><code>{colour}</code></td>')
            # Cut, not rounded: 4.499 must not read as 4.50.
            cells.append(f"<td>{int(lowest[name, mode][0] * 100) / 100:.2f} on {lowest[name, mode][1]}</td>" if name in lowest else "<td>–</td>")
        rows.append(f"<tr><td><code>{name}</code></td><td>{use}</td>{''.join(cells)}<td>{format(lowest[name], 'g') if name in lowest else '–'}</td></tr>")
    return problems, "\n".join(rows), count


def main() -> int:
    page = PAGE.read_text(encoding="utf-8")
    found = re.search(r'<script type="application/json" id="tokens">(.*?)</script>', page, re.S)
    table = re.search(r"(<!-- contrast:start -->\n)(.*?)(\n<!-- contrast:end -->)", page, re.S)
    if not found or not table:
        print("visual-design.html: no tokens or no contrast table")
        return 1
    tokens = json.loads(found[1])
    problems, rows, count = measure(tokens)
    # The figure repeats the values; the other colour in it is a terminal's background.
    known = {*tokens["dark"].values(), *tokens["light"].values(), "#282C34"}
    drawn = set(re.findall(r"#[0-9A-Fa-f]{6}\b", "".join(re.findall(r"<svg.*?</svg>", page, re.S))))
    if drawn - known:
        problems.append(f"the figure has colours that are no tokens: {sorted(drawn - known)}")
    if not problems and table[2] != rows:
        if "--write" in sys.argv[1:]:
            PAGE.write_text(page[:table.start(2)] + rows + page[table.end(2):], encoding="utf-8")
            print("table written")
        else:
            problems.append("the contrast table is not what the tokens give: run this with --write")
    print("\n".join(problems) or f"{count} pairs, none below its minimum")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
