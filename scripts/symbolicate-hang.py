"""Names cmds' frames in a hang report (#714). The hang watchdog's reports (`sample` of a release build) show
`???  (in cmds)  load address L + 0xOFF  [0xADDR]` for the app's own frames: this finds the dSYM whose UUID matches
the report's tokyo.n-n.cmds binary image (build/dsyms/, kept by scripts/release/keep-dsyms.sh, packed ones too, else Spotlight) and
replaces each such frame with what `atos` gives for it.

usage: python3 scripts/symbolicate-hang.py REPORT [--dsym PATH] > symbolicated.txt"""
import glob, os, re, subprocess, sys, tempfile

args = sys.argv[1:]
if not args or args[0].startswith("-"):
    sys.exit(__doc__)
report = open(args[0], encoding="utf-8", errors="replace").read()
image = re.search(r"^\s*(0x[0-9a-f]+)\s+-\s+0x[0-9a-f]+\s+\+?tokyo\.n-n\.cmds \(([^)]*)\) <([0-9A-F-]+)>", report, re.M)
if not image:
    sys.exit("symbolicate-hang.py: no tokyo.n-n.cmds binary image in the report")
load, version, uuid = image.group(1), image.group(2), image.group(3)

def uuids(dsym):
    out = subprocess.run(["dwarfdump", "--uuid", dsym], capture_output=True, text=True).stdout
    return re.findall(r"UUID: ([0-9A-F-]+)", out)

dsym = None
if "--dsym" in args:
    if args.index("--dsym") + 1 >= len(args):
        sys.exit("symbolicate-hang.py: --dsym needs a path")
    dsym = args[args.index("--dsym") + 1]
    # Another binary's dSYM (the CLI's is also DWARF/cmds) would give believable, wrong names.
    if uuid not in uuids(dsym):
        sys.exit(f"symbolicate-hang.py: {dsym} is not the dSYM of this build (UUID {uuid})")
else:
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "dsyms")
    candidates = glob.glob(os.path.join(root, "*", "cmds.app.dSYM"))
    found = subprocess.run(["mdfind", f"com_apple_xcode_dsym_uuids == {uuid}"], capture_output=True, text=True).stdout
    candidates += [line for line in found.splitlines() if line.endswith(".dSYM")]
    dsym = next((c for c in candidates if uuid in uuids(c)), None)
    # Older versions are packed (scripts/release/clean-up.py): index.tsv names UUID, dSYM and file. Unpacked for this run only.
    index = os.path.join(root, "index.tsv")
    rows = [line.rstrip("\n").split("\t") for line in open(index)] if dsym is None and os.path.exists(index) else []
    for _, _, packed in [row for row in rows if row[0] == uuid][:1]:
        unpacked = tempfile.TemporaryDirectory(prefix="cmds-dsym-")
        zstd = subprocess.Popen(["zstd", "-q", "-dc", os.path.join(root, packed)], stdout=subprocess.PIPE)
        tar = subprocess.run(["tar", "-xf", "-", "-C", unpacked.name], stdin=zstd.stdout)
        zstd.stdout.close()
        if zstd.wait() or tar.returncode:
            sys.exit(f"symbolicate-hang.py: {packed} could not be unpacked (brew install zstd)")
        dsym = next((c for c in glob.glob(os.path.join(unpacked.name, "**", "cmds.app.dSYM"), recursive=True) if uuid in uuids(c)), None)
if dsym is None:
    sys.exit(f"symbolicate-hang.py: no dSYM with UUID {uuid} (cmds {version}); it was not kept for that build")
dwarf = glob.glob(os.path.join(dsym, "Contents", "Resources", "DWARF", "*"))
if not dwarf:
    sys.exit(f"symbolicate-hang.py: no DWARF file in {dsym}")
binary = dwarf[0]

frame = re.compile(r"\?\?\?  \(in cmds\)  load address 0x[0-9a-f]+ \+ 0x[0-9a-f]+  \[(0x[0-9a-f]+)\]")
addresses = sorted(set(frame.findall(report)))
names = {}
for start in range(0, len(addresses), 500):
    batch = addresses[start:start + 500]
    result = subprocess.run(["atos", "-o", binary, "-arch", "arm64", "-l", load] + batch, capture_output=True, text=True)
    lines = result.stdout.splitlines()
    if result.returncode != 0 or len(lines) != len(batch):
        sys.exit(f"symbolicate-hang.py: atos failed ({result.returncode}): {result.stderr.strip()[:300]}")
    # atos gives the address back when it has no name for it: those frames keep their original text.
    names.update((address, line) for address, line in zip(batch, lines) if not line.startswith("0x"))
sys.stderr.write(f"cmds {version}, {uuid}: {len(names)} of {len(addresses)} addresses named from {dsym}\n")
def named(match):
    name = names.get(match.group(1))  # atos: "symbol (in cmds) + 12 (File.swift:3)"
    if name is None:
        return match.group(0)
    return f"{name if '(in cmds)' in name else name + '  (in cmds)'}  [{match.group(1)}]"
sys.stdout.write(frame.sub(named, report))
