#!/usr/bin/env python3
"""Turn libghostty's key encoder tests into a fixture for the own engine (#1047).

Reads vendor/ghostty/src/input/key_encode.zig and writes every call of `kitty`, `legacy`, `encode`,
`KittySequence.encode` and `ctrlSeq` with its expected bytes to
Packages/CmdsCore/Tests/CmdsCoreTests/VTFixtures/key-encode.json. VTKeyEncoderTests replays them, so the
Swift encoder is held to the exact bytes libghostty's own tests require. Fails if a call is left over.

Usage: scripts/vt/convert-key-encode-tests.py [ghostty source dir]
"""
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "vendor/ghostty"
OUT = ROOT / "Packages/CmdsCore/Tests/CmdsCoreTests/VTFixtures/key-encode.json"


def zig_string(text, i):
    """Parse a Zig string literal at text[i] == '"'; return (bytes, next index)."""
    assert text[i] == '"'
    i += 1
    out = bytearray()
    while text[i] != '"':
        c = text[i]
        if c != "\\":
            out += c.encode()
            i += 1
            continue
        e = text[i + 1]
        if e == "x":
            out.append(int(text[i + 2:i + 4], 16))
            i += 4
        elif e == "u":
            end = text.index("}", i)
            out += chr(int(text[i + 3:end], 16)).encode()
            i = end + 1
        else:
            out += {"n": b"\n", "r": b"\r", "t": b"\t", "\\": b"\\", '"': b'"', "'": b"'"}[e]
            i += 2
    return bytes(out), i + 1


def skip(text, i):
    """Skip blanks, commas and // comments."""
    while True:
        if text[i] in " \t\r\n,":
            i += 1
        elif text.startswith("//", i):
            i = text.index("\n", i)
        else:
            return i


def value(text, i):
    """Parse a Zig value: struct literal, string, char, enum literal, bool or integer."""
    i = skip(text, i)
    if text.startswith(".{", i):
        i += 2
        fields = {}
        while True:
            i = skip(text, i)
            if text[i] == "}":
                return fields, i + 1
            m = re.compile(r"\.([a-z_0-9]+)\s*=\s*").match(text, i)
            assert m, text[i:i + 60]
            fields[m.group(1)], i = value(text, m.end())
    if text.startswith("&.{", i):
        end = text.index("}", i)
        return {"bytes": [int(x, 0) for x in text[i + 3:end].split(",") if x.strip()]}, end + 1
    if text[i] == '"':
        b, i = zig_string(text, i)
        while True:
            j = skip(text, i)
            if not text.startswith("++", j):
                return {"bytes": list(b)}, i
            more, i = zig_string(text, skip(text, j + 2))
            b += more
    if text[i] == "'":
        if text[i + 1] == "\\":
            ch = {"\\": "\\", "'": "'", "t": "\t", "n": "\n", "r": "\r"}[text[i + 2]]
            return ord(ch), i + 4
        end = text.index("'", i + 1)
        return ord(text[i + 1:end]), end + 1
    m = re.compile(r"\.([a-z_0-9]+)|(true|false)\b|(0x[0-9a-fA-F]+|\d+)|(case\.[a-z_]+|[a-z_]+)\b").match(text, i)
    assert m, text[i:i + 60]
    if m.group(4):
        return {"loop": m.group(4)}, m.end()
    if m.group(1):
        return {"enum": m.group(1)}, m.end()
    if m.group(2):
        return m.group(2) == "true", m.end()
    return int(m.group(3), 0), m.end()


def main():
    text = (SRC / "src/input/key_encode.zig").read_text()
    tests = text[text.index('test "KittySequence: backspace"'):]
    cases = []
    name = None
    pending = None  # (kind, args) waiting for its expectation
    pos = 0
    token = re.compile(
        r'test "([^"]+)"'
        r'|try (kitty|legacy|encode)\(&writer,'
        r'|var seq: KittySequence = '
        r'|try seq\.encode\(&writer\);'
        r'|expectEqualStrings\('
        r'|(?:const seq = |testing\.expect\()ctrlSeq\(')
    count_calls = 0
    while True:
        m = token.search(tests, pos)
        if not m:
            break
        pos = m.end()
        s = m.group(0)
        if m.group(1):
            name = m.group(1)
        elif m.group(2):
            event, pos = value(tests, pos)
            if event == {"loop": "event"}:
                # `const event: key.KeyEvent = .{...};` earlier in the same test.
                start = tests.rindex("test ", 0, pos)
                decl = tests.index("const event: key.KeyEvent = ", start, pos)
                event, _ = value(tests, decl + len("const event: key.KeyEvent = "))
            opts, pos = value(tests, pos)
            pending = {"test": name, "kind": m.group(2), "event": event, "options": opts}
            count_calls += 1
        elif s.startswith("var seq"):
            seq, pos = value(tests, pos)
            pending = {"test": name, "kind": "sequence", "sequence": seq}
            count_calls += 1
        elif s.startswith("try seq.encode"):
            pass
        elif s.startswith("expectEqualStrings") and re.match(r"(case\.)?expected,", tests[skip(tests, pos):]):
            # `for (cases) |case|` over a table; the expectation is `case.expected` or
            # `std.mem.print(&expected_buf, "FORMAT", .{case.FIELD})`.
            start = tests.rindex("test ", 0, pos)
            table = tests.index("const cases = [_]Case{", start) + len("const cases = [_]Case{")
            rows = []
            while True:
                table = skip(tests, table)
                if tests[table] == "}":
                    break
                row, table = value(tests, table)
                rows.append(row)
            if tests.startswith("case.expected", skip(tests, pos)):
                expect = lambda row: row["expected"]["bytes"]
            else:
                m = list(re.finditer(r'std\.mem\.print\(\s*&expected_buf,\s*', tests[:pos]))[-1]
                fmt, after = zig_string(tests, m.end())
                field = re.compile(r",\s*\.\{case\.([a-z_]+)\}").match(tests, after).group(1)
                expect = lambda row, fmt=fmt, field=field: list(fmt.replace(b"{}", str(row[field]).encode()))
            for row in rows:
                case = json.dumps(pending)
                for field, v in row.items():
                    case = case.replace(json.dumps({"loop": "case." + field}), json.dumps(v))
                case = json.loads(case)
                case["expected"] = expect(row)
                cases.append(case)
            count_calls += len(rows) - 1
            pending = None
        elif s.startswith("expectEqualStrings"):
            expected, pos = value(tests, pos)
            assert pending, f"{name}: expectation without call"
            pending["expected"] = expected["bytes"]
            # `actual[1..]`: the test compares the output from its second byte on.
            compared = re.compile(r",\s*(writer\.buffered\(\)|actual\[(\d+)\.\.\])\)").match(tests, pos)
            assert compared, (name, tests[pos:pos + 40])
            if compared.group(2):
                pending["skip"] = int(compared.group(2))
            loop = re.search(r'"loop": "([a-z_]+)"', json.dumps(pending))
            if loop:
                # `for ([_]bool{ false, true }) |name|`: one case per value.
                assert f"for ([_]bool{{ false, true }}) |{loop.group(1)}|" in tests[tests.rindex("test ", 0, pos):pos], (name, loop.group(1))
                for flag in (False, True):
                    cases.append(json.loads(json.dumps(pending).replace(f'{{"loop": "{loop.group(1)}"}}',
                                                                         json.dumps(flag))))
                count_calls += 1
            else:
                cases.append(pending)
            pending = None
        else:
            args = []
            for _ in range(4):
                v, pos = value(tests, pos)
                args.append(v)
            rest = tests[pos:tests.index("\n}", pos)]
            first = re.search(r"== null|@as\(u8, (0x[0-9a-fA-F]+|\d+)\)", rest)
            expected = None if first.group(0) == "== null" else int(first.group(1), 0)
            cases.append({"test": name, "kind": "ctrlSeq", "key": args[0], "utf8": args[1],
                          "unshifted": args[2], "mods": args[3], "expected": expected})
            count_calls += 1
    assert pending is None, pending
    assert len(cases) == count_calls, (len(cases), count_calls)
    OUT.parent.mkdir(exist_ok=True)
    OUT.write_text(json.dumps({"source": "ghostty src/input/key_encode.zig tests (MIT)", "cases": cases},
                              indent=1, sort_keys=True) + "\n")
    print(f"{len(cases)} cases -> {OUT.relative_to(ROOT)}")


main()
