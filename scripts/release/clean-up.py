#!/usr/bin/env python3
"""Clears what releases leave in build/: run it on the main checkout after each release (docs/internals/release.md, last step).

    python3 -I scripts/release/clean-up.py            # only lists, with sizes
    python3 -I scripts/release/clean-up.py --apply

- build/release: archives, notarized apps, disk images and their folders of versions before the last two go. A disk image goes only
  when GitHub's release has the same file (SHA-256), an archive only when all its dSYMs are kept. iPhone builds
  (companion*) and small files (notes, logs, lists of options) stay.
- build/dsyms: nothing goes. The folder of a version before the last two that is not the installed one becomes VERSION.tar.zst, checked before
  the folder is removed; index.tsv names the UUIDs. scripts/symbolicate-hang.py reads both.
- Worktrees are only listed: merged and without changes, so `git worktree remove` takes them.
What is not understood stays and is named."""
import glob, hashlib, json, os, plistlib, re, shutil, subprocess, sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
VERSION = re.compile(r"\d+\.\d+\.\d+")
# What a build of the Mac app leaves: cmds-X.Y.Z-N.xcarchive, notarized-X.Y.Z-N/, dmg-X.Y.Z-N/, cmds-X.Y.Z.dmg, with "first-" and the like before it.
LARGE = re.compile(r"^(?:[a-z]+-)?(?:cmds|notarized|dmg|published|trial)-(\d+\.\d+\.\d+)(?:-\d+)?(\.xcarchive|\.dmg)?$")


def number(version):
    return tuple(int(part) for part in version.split("."))


def size(path):
    if os.path.islink(path) or os.path.isfile(path):
        return os.lstat(path).st_blocks * 512
    return sum(os.lstat(os.path.join(d, f)).st_blocks * 512 for d, _, files in os.walk(path) for f in files)


def uuids(dsym):
    """Empty when they cannot be read: whoever asks must take that as "not known"."""
    run = subprocess.run(["dwarfdump", "--uuid", dsym], capture_output=True, text=True)
    return re.findall(r"UUID: ([0-9A-F-]{36})", run.stdout) if run.returncode == 0 else []


def sha256(path):
    with open(path, "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def leftovers(names, keep):
    """The names of build/release that belong to versions not in `keep`, as (name, version, ending)."""
    found = [(name, LARGE.match(name)) for name in sorted(names)]
    return [(name, m[1], m[2] or "") for name, m in found if m and m[1] not in keep and not name.startswith("companion")]


def why_it_stays(path, ending, digests, kept):
    """Why this leftover must not go; empty when it may. `kept`: the UUIDs in build/dsyms."""
    if ending == ".dmg" and "sha256:" + sha256(path) not in digests:
        return "GitHub does not have this file"
    if ending == ".xcarchive":
        dsyms = glob.glob(os.path.join(path, "dSYMs", "*.dSYM"))
        if not dsyms:
            return "no dSYMs in it: look at it"
        missing = [os.path.basename(d) for d in dsyms if not (found := set(uuids(d))) or not found <= kept]
        if missing:
            return "dSYMs not kept: " + ", ".join(sorted(missing))
    if os.path.ismount(os.path.join(path, "mnt")):
        return "a disk image is mounted in it"
    return ""


def packed_uuids(dsyms):
    return {row[0] for row in index_rows(os.path.join(dsyms, "index.tsv")) if os.path.isfile(os.path.join(dsyms, row[2]))}


def index_rows(path):
    if not os.path.exists(path):
        return []
    with open(path) as file:
        return [line.rstrip("\n").split("\t") for line in file if line.strip()]


def pack(folder, index):
    """folder -> folder.tar.zst. The folder goes only when the packed copy unpacks to the same bytes."""
    rows = [(u, os.path.basename(d), os.path.basename(folder) + ".tar.zst")
            for d in sorted(glob.glob(os.path.join(folder, "**", "*.dSYM"), recursive=True)) for u in uuids(d)]
    if not rows:
        return "no dSYM in it: stays"
    target, part = folder + ".tar.zst", folder + ".tar.zst.part"
    if os.path.exists(target):
        return "there is a packed copy already: look at it"
    tar = subprocess.Popen(["tar", "-cf", "-", "-C", os.path.dirname(folder), os.path.basename(folder)], stdout=subprocess.PIPE)
    zstd = subprocess.Popen(["zstd", "-q", "-10", "-T2", "-f", "-o", part], stdin=subprocess.PIPE)
    before = hashlib.sha256()
    with tar.stdout, zstd.stdin:
        while block := tar.stdout.read(1 << 20):
            before.update(block)
            zstd.stdin.write(block)
    if tar.wait() or zstd.wait():
        return "could not be packed: stays"
    after, back = hashlib.sha256(), subprocess.Popen(["zstd", "-q", "-dc", part], stdout=subprocess.PIPE)
    with back.stdout:
        while block := back.stdout.read(1 << 20):
            after.update(block)
    if back.wait() or before.digest() != after.digest():
        return "the packed copy differs: stays"
    with open(index, "a") as file:
        file.writelines("\t".join(row) + "\n" for row in rows)
    os.rename(part, target)
    shutil.rmtree(folder)
    return f"packed to {size(target) / 1e6:.0f} MB"


def main():
    apply = "--apply" in sys.argv[1:]
    release, dsyms = os.path.join(ROOT, "build", "release"), os.path.join(ROOT, "build", "dsyms")
    if not os.path.isdir(dsyms):
        sys.exit("clean-up.py: no build/dsyms here; run it in the main checkout")
    answer = subprocess.run(["gh", "api", "--paginate", "repos/nntokyo/cmds/releases", "--jq", ".[] | {tag_name, draft, assets: [.assets[] | {name, digest}]}"],
                            capture_output=True, text=True)
    published = [json.loads(line) for line in answer.stdout.splitlines()]
    versions = {r["tag_name"][1:] for r in published if re.fullmatch(r"v\d+\.\d+\.\d+", r["tag_name"]) and not r["draft"]}
    if answer.returncode or len(versions) < 2:
        sys.exit("clean-up.py: the releases on GitHub could not be read: " + answer.stderr.strip()[:200])
    newest = sorted(versions, key=number)[-2:]
    digests = {a["digest"] for r in published for a in r["assets"]}
    names = os.listdir(release) if os.path.isdir(release) else []
    # A version being built is above the one before the newest, or above both.
    keep = set(newest) | {v for n in names for v in VERSION.findall(n) if number(v) > number(newest[0])}
    print("kept whole:", " ".join(sorted(keep, key=number)))

    total = 0
    index = os.path.join(dsyms, "index.tsv")
    kept = {u for d in glob.glob(os.path.join(dsyms, "**", "*.dSYM"), recursive=True) for u in uuids(d)} | packed_uuids(dsyms)
    for name, version, ending in leftovers(names, keep):
        path = os.path.join(release, name)
        why = why_it_stays(path, ending, digests, kept)
        bytes_ = size(path)
        print(f"{'STAYS ' if why else 'remove'} {bytes_ / 1e6:6.0f} MB  build/release/{name}", f"({why})" if why else "", flush=True)
        if why:
            continue
        total += bytes_
        if apply:
            shutil.rmtree(path) if os.path.isdir(path) and not os.path.islink(path) else os.remove(path)

    for name in sorted(names):
        path = os.path.join(release, name)
        if size(path) > 5e6 and not LARGE.match(name):
            print(f"STAYS  {size(path) / 1e6:6.0f} MB  build/release/{name} (not one of the names above)")

    try:
        with open("/Applications/cmds.app/Contents/Info.plist", "rb") as file:
            installed = plistlib.load(file)["CFBundleShortVersionString"]
    except OSError:
        installed = None
    for name in sorted(os.listdir(dsyms)):
        folder = os.path.join(dsyms, name)
        if not os.path.isdir(folder) or os.path.islink(folder) or name in keep or name == installed:
            continue
        print(f"pack   {size(folder) / 1e6:6.0f} MB  build/dsyms/{name}", pack(folder, index) if apply else "", flush=True)

    listed = subprocess.run(["git", "-C", ROOT, "worktree", "list", "--porcelain"], capture_output=True, text=True).stdout
    for tree in re.findall(r"^worktree (.+)$", listed, re.M)[1:]:
        git = lambda *args: subprocess.run(["git", "-C", tree, *args], capture_output=True, text=True)
        status = git("status", "--porcelain")
        merged = any(git("merge-base", "--is-ancestor", "HEAD", f"origin/{line}").returncode == 0 for line in ("master", "tenku"))
        longlived = git("branch", "--show-current").stdout.strip() in ("master", "tenku")
        if status.returncode == 0 and not status.stdout.strip() and merged and not longlived:
            holds = [n for n in ("dsyms", "release") if os.path.isdir(os.path.join(tree, "build", n))]
            if holds:
                print(f"STAYS  {tree} (move its build/{' and build/'.join(holds)} to the main checkout first)")
                continue
            print(f"merged, no changes: git worktree remove {tree}")
    print(f"{'removed' if apply else 'would remove'} {total / 1e9:.1f} GB" + ("" if apply else "; nothing was changed"))


if __name__ == "__main__":
    main()
