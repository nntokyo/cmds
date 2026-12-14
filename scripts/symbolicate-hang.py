"""Names cmds' frames in a hang report (#714). The hang watchdog's reports (`sample` of a release build) show
`???  (in cmds)  load address L + 0xOFF  [0xADDR]` for the app's own frames: this finds the dSYM whose UUID matches
the report's tokyo.n-n.cmds binary image (build/dsyms/*/, kept by scripts/release/keep-dsyms.sh, else Spotlight) and
replaces each such frame with what `atos` gives for it.

usage: python3 scripts/symbolicate-hang.py REPORT [--dsym PATH] > symbolicated.txt"""
import glob, os, re, subprocess, sys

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

dsym = args[args.index("--dsym") + 1] if "--dsym" in args else None
if dsym is None:
    root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "build", "dsyms")
    candidates = glob.glob(os.path.join(root, "*", "cmds.app.dSYM"))
    found = subprocess.run(["mdfind", f"com_apple_xcode_dsym_uuids == {uuid}"], capture_output=True, text=True).stdout
    candidates += [line for line in found.splitlines() if line.endswith(".dSYM")]
    dsym = next((c for c in candidates if uuid in uuids(c)), None)
if dsym is None:
    sys.exit(f"symbolicate-hang.py: no dSYM with UUID {uuid} (cmds {version}); it was not kept for that build")
binary = glob.glob(os.path.join(dsym, "Contents", "Resources", "DWARF", "*"))[0]

frame = re.compile(r"\?\?\?  \(in cmds\)  load address 0x[0-9a-f]+ \+ 0x[0-9a-f]+  \[(0x[0-9a-f]+)\]")
addresses = sorted(set(frame.findall(report)))
names = {}
for start in range(0, len(addresses), 500):
    batch = addresses[start:start + 500]
    out = subprocess.run(["atos", "-o", binary, "-arch", "arm64", "-l", load] + batch,
                         capture_output=True, text=True).stdout.splitlines()
    names.update(zip(batch, out))
sys.stderr.write(f"cmds {version}, {uuid}: {len(addresses)} addresses from {dsym}\n")
def named(match):
    name = names.get(match.group(1), "???  (in cmds)")  # atos: "symbol (in cmds) + 12 (File.swift:3)"
    return f"{name if '(in cmds)' in name else name + '  (in cmds)'}  [{match.group(1)}]"
sys.stdout.write(frame.sub(named, report))
