#!/usr/bin/env python3
"""Points the website's download sections at a Mac release (docs/internals/release.md, step 10):

    python3 -I scripts/release/update-site.py build/release/cmds-X.Y.Z.dmg [--date YYYY-MM-DD] [--check]

Reads the version from the DMG's file name and its size and SHA-256 from the file, and rewrites in
site/public/index.html, site/public/en/index.html and the two guide pages:
- the download and release links (releases/download/vX.Y.Z/cmds-X.Y.Z.dmg, releases/tag/vX.Y.Z),
- the download button's version and size in MB ("cmds X.Y.Z をダウンロード（DMG、N MB）", "Download cmds X.Y.Z (DMG, N MB)"),
- the file line (name, bytes with commas, date; today unless --date), the SHA-256 and the shasum example.

The patterns match any earlier version, so nothing depends on the previous release's values. A page that lacks a
field it should have is an error and nothing is written. --check writes nothing and exits 1 when a page would change.
Then commit the pages with the appcast; scripts/ci/site_check.py checks them against the feed.
"""
import argparse
import datetime
import hashlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "site" / "public"
V = r"\d+\.\d+\.\d+"


def fields(version, size, sha, date):
    mb = f"{size / 1048576:.1f} MB"
    link = f"releases/download/v{version}/cmds-{version}.dmg"
    common = [
        ("download link", rf"releases/download/v{V}/cmds-{V}\.dmg", link),
    ]
    home = common + [
        ("release link", rf"releases/tag/v{V}\b", f"releases/tag/v{version}"),
        ("SHA-256", r"(<dt>SHA-256</dt><dd><code>)[0-9a-f]{64}(</code>)", rf"\g<1>{sha}\g<2>"),
        ("shasum example", rf"(shasum -a 256 )cmds-{V}\.dmg", rf"\g<1>cmds-{version}.dmg"),
    ]
    ja = home + [
        ("button", rf"cmds {V} をダウンロード（DMG、[\d.]+ MB）", f"cmds {version} をダウンロード（DMG、{mb}）"),
        ("file line", rf"<code>cmds-{V}\.dmg</code>（[\d,]+ バイト、\d{{4}}-\d\d-\d\d）",
         f"<code>cmds-{version}.dmg</code>（{size:,} バイト、{date}）"),
    ]
    en = home + [
        ("button", rf"Download cmds {V} \(DMG, [\d.]+ MB\)", f"Download cmds {version} (DMG, {mb})"),
        ("file line", rf"<code>cmds-{V}\.dmg</code> \([\d,]+ bytes, \d{{4}}-\d\d-\d\d\)",
         f"<code>cmds-{version}.dmg</code> ({size:,} bytes, {date})"),
    ]
    return {
        "index.html": ja,
        "en/index.html": en,
        "guide/index.html": common,
        "en/guide/index.html": common,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("dmg")
    parser.add_argument("--date", help="date shown with the file (default: today)")
    parser.add_argument("--check", action="store_true", help="write nothing; exit 1 when a page would change")
    args = parser.parse_args()

    dmg = Path(args.dmg)
    match = re.fullmatch(rf"cmds-({V})\.dmg", dmg.name)
    if not match:
        sys.exit(f"{dmg.name}: expected a file named cmds-X.Y.Z.dmg")
    if not dmg.is_file():
        sys.exit(f"{dmg}: no such file")
    date = args.date or datetime.date.today().isoformat()
    if not re.fullmatch(r"\d{4}-\d\d-\d\d", date):
        sys.exit(f"--date {date}: expected YYYY-MM-DD")
    version = match.group(1)
    data = dmg.read_bytes()
    size, sha = len(data), hashlib.sha256(data).hexdigest()

    pages, problems = {}, []
    for name, rules in fields(version, size, sha, date).items():
        path = SITE / name
        text = before = path.read_text(encoding="utf-8")
        for label, pattern, replacement in rules:
            text, count = re.subn(pattern, replacement, text)
            if count == 0:
                problems.append(f"{name}: no {label} found")
        if text != before:
            pages[path] = text
    if problems:
        sys.exit("\n".join(problems) + "\nnothing written")

    print(f"cmds {version}: {size:,} bytes ({size / 1048576:.1f} MB), {date}, SHA-256 {sha}")
    for path, text in pages.items():
        if not args.check:
            path.write_text(text, encoding="utf-8")
        print(f"{'would change' if args.check else 'updated'} {path.relative_to(ROOT)}")
    if not pages:
        print("the pages already show this release")
    return 1 if args.check and pages else 0


if __name__ == "__main__":
    sys.exit(main())
