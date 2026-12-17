#!/usr/bin/env python3
"""Points the website's download sections at a Mac release (docs/internals/release.md, step 10):

    python3 -I scripts/release/update-site.py build/release/cmds-X.Y.Z.dmg [--date YYYY-MM-DD] [--check]

Reads the version from the DMG's file name and its size and SHA-256 from the file, checks the version and size
against the item in site/public/download/appcast.xml (run make-appcast.sh first), and rewrites in
site/public/index.html, site/public/en/index.html and the two guide pages:
- the download and release links (releases/download/vX.Y.Z/cmds-X.Y.Z.dmg, releases/tag/vX.Y.Z),
- the download button's version and size in MB ("cmds X.Y.Z をダウンロード（DMG、N MB）", "Download cmds X.Y.Z (DMG, N MB)"),
- the file line (name, bytes with commas, date), the SHA-256 and the shasum example.

The date is today in UTC unless --date is given: the deploy writes latest.json with the GitHub release's publication
date, which GitHub gives in UTC, so a release made in the Japanese morning shows the same day in both.

The patterns match any earlier version, so nothing depends on the previous release's values. A page that lacks a
field it should have is an error and nothing is written. --check writes nothing and exits 1 when a page would change;
without --date it leaves the dates on the pages as they are, so it can check committed pages on a later day.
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
        ("file line", rf"<code>cmds-{V}\.dmg</code>（[\d,]+ バイト、(\d{{4}}-\d\d-\d\d)）",
         lambda m: f"<code>cmds-{version}.dmg</code>（{size:,} バイト、{date or m.group(1)}）"),
    ]
    en = home + [
        ("button", rf"Download cmds {V} \(DMG, [\d.]+ MB\)", f"Download cmds {version} (DMG, {mb})"),
        ("file line", rf"<code>cmds-{V}\.dmg</code> \([\d,]+ bytes, (\d{{4}}-\d\d-\d\d)\)",
         lambda m: f"<code>cmds-{version}.dmg</code> ({size:,} bytes, {date or m.group(1)})"),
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
    parser.add_argument("--date", help="date shown with the file (default: today in UTC; with --check: unchanged)")
    parser.add_argument("--check", action="store_true", help="write nothing; exit 1 when a page would change")
    args = parser.parse_args()

    dmg = Path(args.dmg)
    match = re.fullmatch(rf"cmds-({V})\.dmg", dmg.name)
    if not match:
        sys.exit(f"{dmg.name}: expected a file named cmds-X.Y.Z.dmg")
    if not dmg.is_file():
        sys.exit(f"{dmg}: no such file")
    date = args.date
    if date is not None:
        try:
            datetime.date.fromisoformat(date)
        except ValueError:
            sys.exit(f"--date {date}: expected a date as YYYY-MM-DD")
    elif not args.check:
        date = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    version = match.group(1)
    data = dmg.read_bytes()
    size, sha = len(data), hashlib.sha256(data).hexdigest()

    appcast = (SITE / "download" / "appcast.xml").read_text(encoding="utf-8")
    enclosure = re.search(rf'url="[^"]*/v({V})/cmds-{V}\.dmg" length="(\d+)"', appcast)
    if not enclosure:
        sys.exit("appcast.xml: no enclosure found")
    if (enclosure.group(1), int(enclosure.group(2))) != (version, size):
        sys.exit(f"appcast.xml offers cmds {enclosure.group(1)}, {int(enclosure.group(2)):,} bytes, not this DMG "
                 f"({version}, {size:,} bytes): run scripts/release/make-appcast.sh with it first")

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

    print(f"cmds {version}: {size:,} bytes ({size / 1048576:.1f} MB), {date or 'dates unchanged'}, SHA-256 {sha}")
    for path, text in pages.items():
        if not args.check:
            path.write_text(text, encoding="utf-8")
        print(f"{'would change' if args.check else 'updated'} {path.relative_to(ROOT)}")
    if not pages:
        print("the pages already show this release")
    return 1 if args.check and pages else 0


if __name__ == "__main__":
    sys.exit(main())
