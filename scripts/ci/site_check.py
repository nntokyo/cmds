#!/usr/bin/env python3
"""Checks the website and the update feed before they are deployed (docs/internals/ci.md).

    python3 -I scripts/ci/site_check.py                         # offline checks
    python3 -I scripts/ci/site_check.py --release               # also download the release DMG and check it
    python3 -I scripts/ci/site_check.py --release --write-download-files site/public/download
    python3 -I scripts/ci/site_check.py --dmg build/release/cmds-X.Y.Z.dmg --write-download-files site/public/download

Offline:
- every page in site/public is well-formed HTML (tags balanced);
- site/public/download/appcast.xml carries a valid feed signature (SUPublicEDKey from project.yml), one item whose
  enclosure is https://github.com/nntokyo/cmds/releases/download/vX.Y.Z/cmds-X.Y.Z.dmg;
- the feed says who gets the version when (rollout_problems): in groups, or everyone at once as a critical update;
- every download and release link on the pages points at that version, and the byte counts shown are the
  enclosure's length.

--release (network): downloads the DMG from the GitHub release and checks its length and Sparkle signature, and that
the SHA-256 shown on the pages is the DMG's. --write-download-files DIR then writes latest.json and SHA256SUMS
(they are not committed; a deploy needs them). --dmg FILE does the same with a local copy of the release DMG and
needs no network (for when GitHub is unavailable); the date in latest.json then comes from the existing latest.json
of the same version, else today. --release --dmg-cache DIR keeps the downloaded DMG in DIR and uses it again while
its SHA-256 is still the release asset's digest (GitHub API), so CI downloads a release once, not on every run:
each download adds to the release's public download count. --built-dmg-dir DIR (with --dmg-cache) uses DIR's copy of
the DMG instead, without any download, when its SHA-256 is the release asset's digest: on the Mac that built the
release the check then never downloads. --rollout FEED only checks how that feed hands its version out (make-appcast.sh);
with --live-feed FEED, the website's feed, a version newer than that one also needs a fresh date (deploy-site.sh). Exit status 0 when every check passes, 1 otherwise.
"""
import argparse
import base64
import datetime
import email.utils
import hashlib
import html.parser
import json
import os
import re
import sys
import tempfile
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ed25519  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
SITE = ROOT / "site" / "public"
APPCAST = SITE / "download" / "appcast.xml"
REPO = "nntokyo/cmds"
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}

failures = []


def fail(message):
    failures.append(message)
    print(f"FAIL {message}")


class Balance(html.parser.HTMLParser):
    def __init__(self):
        super().__init__()
        self.stack = []
        self.errors = []

    def handle_starttag(self, tag, attrs):
        if tag not in VOID:
            self.stack.append((tag, self.getpos()[0]))

    def handle_endtag(self, tag):
        if tag in VOID:
            return
        if not self.stack or self.stack[-1][0] != tag:
            open_tag = self.stack[-1] if self.stack else None
            self.errors.append(f"line {self.getpos()[0]}: </{tag}> closes {open_tag}")
            return
        self.stack.pop()


def check_html(pages):
    for page in pages:
        parser = Balance()
        parser.feed(page.read_text(encoding="utf-8"))
        parser.close()
        for error in parser.errors[:3]:
            fail(f"{page.relative_to(ROOT)}: {error}")
        for tag, line in parser.stack[:3]:
            fail(f"{page.relative_to(ROOT)}: <{tag}> on line {line} is never closed")


def public_key():
    match = re.search(r"SUPublicEDKey:\s*(\S+)", (ROOT / "project.yml").read_text(encoding="utf-8"))
    if not match:
        sys.exit("SUPublicEDKey not found in project.yml")
    return base64.b64decode(match.group(1))


# Up to this build the feed had no rollout; an old feed must stay usable for the way back (docs/internals/release.md).
LAST_BUILD_WITHOUT_ROLLOUT = 202
ROLLOUT_HOURS = range(1, 25)
MAX_AGE_AT_DEPLOY = datetime.timedelta(hours=1)


SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
PUB_DATE = re.compile(r"(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), \d{2} [A-Z][a-z]{2} \d{4} \d{2}:\d{2}:\d{2} (?:GMT|[+-]\d{4})")


def item_fields(text):
    """The item's own elements, as Sparkle reads them: no comment, no release notes, the namespace by its URI."""
    items = ET.fromstring(text).findall("./channel/item")
    if len(items) != 1:
        raise ValueError(f"{len(items)} items, expected 1")
    return {name: [e.text or "" for e in items[0].findall(tag)]
            for name, tag in (("date", "pubDate"), ("build", SPARKLE + "version"),
                              ("interval", SPARKLE + "phasedRolloutInterval"), ("critical", SPARKLE + "criticalUpdate"))}


def published_at(fields):
    """The item's date, or None when Sparkle could not read it."""
    if len(fields["date"]) != 1 or not PUB_DATE.fullmatch(fields["date"][0]):
        return None
    try:
        date = email.utils.parsedate_to_datetime(fields["date"][0])
    except (TypeError, ValueError):
        return None
    return date if date.tzinfo else date.replace(tzinfo=datetime.timezone.utc)


def rollout_problems(text, now=None, first_deploy=False):
    """What is wrong with how a feed hands its version out (#1302). Without the interval or a date Sparkle can read,
    Sparkle would silently give the version to everyone at once. `first_deploy`: the version is not on the website yet,
    so its date must be fresh: the groups are counted from it."""
    now = now or datetime.datetime.now(datetime.timezone.utc)
    try:
        fields = item_fields(text)
    except (ET.ParseError, ValueError) as error:
        return [f"not a feed Sparkle can read: {error}"]
    build, interval, critical = fields["build"], fields["interval"], fields["critical"]
    if len(build) != 1 or not build[0].isdigit():
        return [f"build number {build}: one expected"]
    if int(build[0]) <= LAST_BUILD_WITHOUT_ROLLOUT:
        return []
    problems = []
    published = published_at(fields)
    if published is None:
        problems.append("no pubDate Sparkle can read: everyone would get the version at once")
    elif published > now + datetime.timedelta(minutes=5):
        problems.append(f"pubDate {fields['date'][0]} is in the future: nobody would get the version by itself until then")
    elif first_deploy and interval and now - published > MAX_AGE_AT_DEPLOY:
        problems.append(f"pubDate {fields['date'][0]} is too old for a version not on the website yet: the groups are "
                        "counted from it, so the time between them would be shorter; put the feed of the version before back and run make-appcast.sh again")
    if critical and interval:
        problems.append("both a critical update and a phased rollout: a critical update goes to everyone at once")
    elif not critical and not interval:
        problems.append("neither sparkle:phasedRolloutInterval nor sparkle:criticalUpdate: everyone would get the version at once")
    elif interval and (len(interval) != 1 or not re.fullmatch(r"[1-9]\d*", interval[0]) or int(interval[0]) % 3600
                       or int(interval[0]) // 3600 not in ROLLOUT_HOURS):
        problems.append(f"sparkle:phasedRolloutInterval {interval}: whole hours in seconds expected, 1 to 24 hours")
    return problems


def check_rollout_rule():
    """The rule itself, on small feeds: each fault must be found."""
    now = datetime.datetime(2026, 12, 25, 12, tzinfo=datetime.timezone.utc)
    uri = SPARKLE.strip("{}")

    def feed(item, channel="", namespace=uri):
        return f'<rss xmlns:sparkle="{namespace}"><channel>{channel}<item>{item}</item></channel></rss>'
    build, date = "<sparkle:version>203</sparkle:version>", "<pubDate>Fri, 25 Dec 2026 11:30:00 GMT</pubDate>"
    phased, critical = "<sparkle:phasedRolloutInterval>14400</sparkle:phasedRolloutInterval>", "<sparkle:criticalUpdate />"
    notes = f"<description><![CDATA[{critical}{phased}]]></description>"
    old = date.replace("11:30", "02:00")
    good = [feed(build + date + phased), feed(build + date + phased.replace("14400", "3600")), feed(build + date + critical), feed("<sparkle:version>202</sparkle:version>"),
            feed(build + date + phased + notes), feed(build + old + critical)]
    bad = [feed(build + date), feed(build + phased), feed(build + critical), feed(build + date + phased + critical),
           feed(build + date + phased.replace("14400", "0")), feed(build + date + phased.replace("14400", "4h")),
           feed(build + date + phased.replace("14400", "4")), feed(build + date + phased + phased),
           feed(build + date + date + phased), feed(build + date.replace("Fri, 25", "Sat, 26") + phased),
           feed(build + date.replace("Fri", "Xyz") + phased), feed(build + "<pubDate>2026-12-25T11:00:00Z</pubDate>" + phased),
           feed(build + date + notes), feed(build + date + f"<!-- {phased} -->"), feed(build + date, channel=phased),
           feed(build + date + phased, namespace="https://example.com/"), feed(build + old + phased), "<rss>"]
    for text in good:
        if rollout_problems(text, now, first_deploy=True):
            fail(f"rollout rule: refuses {text}")
    for text in bad:
        if not rollout_problems(text, now, first_deploy=True):
            fail(f"rollout rule: accepts {text}")
    if rollout_problems(feed(build + old + phased), now):
        fail("rollout rule: refuses an old feed that is on the website already")


def is_first_deploy(text, live):
    """Whether the feed's build is higher than the one on the website (`live`: that feed's text)."""
    return int(item_fields(text)["build"][0]) > int(item_fields(live)["build"][0])


def read_appcast(key):
    raw = APPCAST.read_bytes()
    match = re.search(rb"<!-- sparkle-signatures:\nedSignature: (\S+)\nlength: (\d+)\n-->\s*$", raw)
    if not match:
        fail("appcast.xml has no feed signature (write it with scripts/release/make-appcast.sh)")
    else:
        length = int(match.group(2))
        if length != match.start() or not ed25519.verify(key, raw[:length], base64.b64decode(match.group(1))):
            fail("appcast.xml: the feed signature does not match (edited after signing? use make-appcast.sh)")
    text = raw.decode("utf-8")
    items = re.findall(r"<item>", text)
    if len(items) != 1:
        fail(f"appcast.xml has {len(items)} items, expected 1")
    enclosure = re.search(r'<enclosure url="([^"]+)" length="(\d+)"[^>]*sparkle:edSignature="([^"]+)"', text)
    version = re.search(r"<sparkle:shortVersionString>([^<]+)<", text)
    build = re.search(r"<sparkle:version>(\d+)<", text)
    minimum = re.search(r"<sparkle:minimumSystemVersion>([^<]+)<", text)
    if not (enclosure and version and build and minimum):
        fail("appcast.xml: enclosure, version, build or minimum system version missing")
        return None
    item = {
        "version": version.group(1),
        "build": build.group(1),
        "minimum": minimum.group(1),
        "url": enclosure.group(1),
        "length": int(enclosure.group(2)),
        "signature": enclosure.group(3),
    }
    expected = f"https://github.com/{REPO}/releases/download/v{item['version']}/cmds-{item['version']}.dmg"
    if item["url"] != expected:
        fail(f"appcast.xml: enclosure {item['url']}, expected {expected}")
    for problem in rollout_problems(text):
        fail(f"appcast.xml: {problem}")
    return item


def check_pages(pages, item):
    version = item["version"]
    shown_length = f"{item['length']:,}"
    for page in pages:
        text = page.read_text(encoding="utf-8")
        name = page.relative_to(ROOT)
        for v, f in re.findall(r"releases/download/v([0-9][^/\"]*)/cmds-([0-9][^\"]*?)\.dmg", text):
            if v != version or f != version:
                fail(f"{name}: download link for {v} / cmds-{f}.dmg, the appcast has {version}")
        for v in re.findall(r"releases/tag/v([0-9][0-9.]*[0-9])", text):
            if v != version:
                fail(f"{name}: release link for {v}, the appcast has {version}")
        for f, count in re.findall(r"<code>cmds-([0-9.]+)\.dmg</code>\s*[（(]([0-9,]+)", text):
            if f != version or count != shown_length:
                fail(f"{name}: shows cmds-{f}.dmg with {count} bytes, the appcast has {version} with {shown_length}")


def page_hashes(pages):
    found = set()
    for page in pages:
        found.update(re.findall(r"SHA-256</dt><dd><code>([0-9a-f]{64})</code>", page.read_text(encoding="utf-8")))
    return found


def fetch(url, dest):
    request = urllib.request.Request(url, headers={"User-Agent": "cmds-site-check"})
    with urllib.request.urlopen(request, timeout=120) as response, open(dest, "wb") as out:
        while chunk := response.read(1 << 20):
            out.write(chunk)


def release_info(version):
    headers = {"User-Agent": "cmds-site-check", "Accept": "application/vnd.github+json"}
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    url = f"https://api.github.com/repos/{REPO}/releases/tags/v{version}"
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=60) as response:
        return json.load(response)


def sha256_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as file:
        while chunk := file.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def cached_release_dmg(item, cache_dir, built_dir=None):
    """The release DMG in cache_dir: kept when it is still the release's asset, else downloaded. A copy in built_dir
    (where the release was built) with the asset's digest is used as it is: the same bytes, no download."""
    name = f"cmds-{item['version']}.dmg"
    dmg = Path(cache_dir) / name
    digest = None
    try:
        assets = release_info(item["version"]).get("assets", [])
        digest = next((a.get("digest") for a in assets if a.get("name") == name), None)
    except (OSError, ValueError) as error:
        print(f"release asset digest unavailable ({error}); downloading")
    for copy in [dmg] + ([Path(built_dir) / name] if built_dir else []):
        if digest and copy.is_file() and f"sha256:{sha256_file(copy)}" == digest:
            print(f"release DMG from {copy} (same digest as the release asset, not downloaded)")
            return copy
    dmg.parent.mkdir(parents=True, exist_ok=True)
    for old in dmg.parent.glob("cmds-*.dmg"):
        old.unlink()
    fetch(item["url"], dmg)
    return dmg


def release_date(version, offline):
    existing = SITE / "download" / "latest.json"
    if offline:
        try:
            data = json.loads(existing.read_text(encoding="utf-8"))
            if data.get("version") == version:
                return data["date"]
        except (OSError, ValueError, KeyError):
            pass
        return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
    return release_info(version)["published_at"][:10]


def check_release(pages, item, key, write_dir, local_dmg=None, cache_dir=None, built_dir=None):
    if local_dmg:
        data = Path(local_dmg).read_bytes()
    elif cache_dir:
        data = cached_release_dmg(item, cache_dir, built_dir).read_bytes()
    else:
        with tempfile.TemporaryDirectory() as tmp:
            dmg = Path(tmp) / "cmds.dmg"
            fetch(item["url"], dmg)
            data = dmg.read_bytes()
    if len(data) != item["length"]:
        fail(f"release DMG is {len(data)} bytes, the appcast says {item['length']}")
    if not ed25519.verify(key, data, base64.b64decode(item["signature"])):
        fail("release DMG: the appcast's Sparkle signature does not match it")
    sha = hashlib.sha256(data).hexdigest()
    hashes = page_hashes(pages)
    if hashes != {sha}:
        fail(f"pages show SHA-256 {sorted(hashes)}, the release DMG has {sha}")
    print(f"release DMG {local_dmg or item['url']}: {len(data)} bytes, sha256 {sha}")
    if write_dir and not failures:
        out = Path(write_dir)
        out.mkdir(parents=True, exist_ok=True)
        name = f"cmds-{item['version']}.dmg"
        (out / "SHA256SUMS").write_text(f"{sha}  {name}\n", encoding="utf-8")
        latest = (
            "{\n"
            f'  "version": "{item["version"]}",\n'
            f'  "build": "{item["build"]}",\n'
            f'  "file": "{item["url"]}",\n'
            f'  "size": {len(data)},\n'
            f'  "sha256": "{sha}",\n'
            f'  "minimumSystemVersion": "{item["minimum"]}",\n'
            '  "architectures": ["arm64"],\n'
            '  "notarized": true,\n'
            f'  "date": "{release_date(item["version"], bool(local_dmg))}"\n'
            "}\n"
        )
        (out / "latest.json").write_text(latest, encoding="utf-8")
        print(f"wrote {out / 'latest.json'} and {out / 'SHA256SUMS'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--release", action="store_true", help="download and check the release DMG")
    parser.add_argument("--dmg", metavar="FILE", help="check this local copy of the release DMG (no network)")
    parser.add_argument("--write-download-files", metavar="DIR", help="with --release or --dmg: write latest.json, SHA256SUMS")
    parser.add_argument("--dmg-cache", metavar="DIR", help="with --release: keep the DMG in DIR and download it only when the release asset changed")
    parser.add_argument("--built-dmg-dir", metavar="DIR", help="with --dmg-cache: use DIR's copy of the DMG when it has the release asset's digest")
    parser.add_argument("--rollout", metavar="FEED", help="only check how this feed hands its version out (make-appcast.sh)")
    parser.add_argument("--live-feed", metavar="FEED", help="with --rollout: the feed on the website now (deploy-site.sh); a newer version needs a fresh date")
    args = parser.parse_args()
    check_rollout_rule()
    if args.rollout:
        text = Path(args.rollout).read_text(encoding="utf-8")
        try:
            first = bool(args.live_feed) and is_first_deploy(text, Path(args.live_feed).read_text(encoding="utf-8"))
        except (ET.ParseError, ValueError, IndexError) as error:
            fail(f"cannot read the website's feed or the new one: {error} (to put an older version back: deploy-site.sh --way-back)")
            return 1
        for problem in rollout_problems(text, first_deploy=first):
            fail(f"{args.rollout}: {problem}")
        return 1 if failures else 0
    if args.write_download_files and not (args.release or args.dmg):
        parser.error("--write-download-files needs --release or --dmg")
    if args.dmg_cache and not args.release:
        parser.error("--dmg-cache needs --release")
    if args.built_dmg_dir and not args.dmg_cache:
        parser.error("--built-dmg-dir needs --dmg-cache")

    pages = sorted(p for p in SITE.rglob("*.html"))
    key = public_key()
    check_html(pages)
    item = read_appcast(key)
    if item:
        check_pages(pages, item)
        if (args.release or args.dmg) and not failures:
            check_release(pages, item, key, args.write_download_files, args.dmg, args.dmg_cache, args.built_dmg_dir)
    if failures:
        print(f"{len(failures)} problem(s)")
        return 1
    print(f"site OK: {len(pages)} pages, appcast {item['version']} ({item['build']})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
