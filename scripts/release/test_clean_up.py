#!/usr/bin/env python3
"""Tests of clean-up.py in a folder of their own: python3 scripts/release/test_clean_up.py"""
import importlib.util, shutil, subprocess, tempfile, unittest
from pathlib import Path

spec = importlib.util.spec_from_file_location("clean_up", Path(__file__).with_name("clean-up.py"))
clean_up = importlib.util.module_from_spec(spec)
spec.loader.exec_module(clean_up)


class Leftovers(unittest.TestCase):
    def test_only_large_things_of_other_versions(self):
        names = ["cmds-0.9.0-9.xcarchive", "cmds-0.10.0-10.xcarchive", "notarized-0.9.0-9", "notarized-0.9.0-9.log", "dmg-0.9.0-9", "cmds-0.9.0.dmg",
                 "cmds-0.9.0-8.dmg", "first-cmds-0.9.0-9.xcarchive", "companion-0.9.0", "companion-0.9.0.xcarchive", "CmdsCompanion-0.9.0.xcarchive",
                 "notes-0.9.0.html", "companion-cmds-0.9.0.xcarchive", "before-0.9.0", "ExportOptions.plist", "commit-0.9.0-9.txt", "cmds-0.11.0.dmg"]
        self.assertEqual([name for name, _, _ in clean_up.leftovers(names, {"0.10.0", "0.11.0"})],
                         ["cmds-0.9.0-8.dmg", "cmds-0.9.0-9.xcarchive", "cmds-0.9.0.dmg", "dmg-0.9.0-9", "first-cmds-0.9.0-9.xcarchive", "notarized-0.9.0-9"])

    def test_versions_are_numbers(self):
        self.assertLess(clean_up.number("0.9.0"), clean_up.number("0.10.0"))


@unittest.skipUnless(shutil.which("zstd"), "needs zstd")
class Pack(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="cmds-clean-up-"))
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "a.c").write_text("int main(void) { return 0; }\n")
        self.folder = self.root / "0.9.0"
        self.folder.mkdir()
        subprocess.run(["/usr/bin/cc", "-g", "-c", "-o", self.root / "a.o", self.root / "a.c"], check=True)
        subprocess.run(["/usr/bin/cc", "-o", self.root / "a", self.root / "a.o"], check=True)
        subprocess.run(["dsymutil", self.root / "a", "-o", self.folder / "a.dSYM"], check=True)
        self.index = self.root / "index.tsv"

    def test_packed_copy_has_the_same_files_and_is_named(self):
        uuid = clean_up.uuids(str(self.folder / "a.dSYM"))[0]
        before = {p.relative_to(self.folder): p.read_bytes() for p in self.folder.rglob("*") if p.is_file()}
        self.assertIn("packed", clean_up.pack(str(self.folder), str(self.index)))
        self.assertFalse(self.folder.exists())
        self.assertEqual(clean_up.index_rows(str(self.index)), [[uuid, "a.dSYM", "0.9.0.tar.zst"]])
        unpacked = subprocess.run(["zstd", "-q", "-dc", self.root / "0.9.0.tar.zst"], capture_output=True, check=True).stdout
        subprocess.run(["tar", "-xf", "-", "-C", self.root], input=unpacked, check=True)
        self.assertEqual(before, {p.relative_to(self.folder): p.read_bytes() for p in self.folder.rglob("*") if p.is_file()})

    def test_an_archive_stays_until_its_symbols_are_known_and_kept(self):
        archive = self.root / "cmds-0.9.0-9.xcarchive"
        (archive / "dSYMs").mkdir(parents=True)
        why = lambda kept: clean_up.why_it_stays(str(archive), ".xcarchive", set(), kept)
        self.assertIn("no dSYMs", why(set()))
        shutil.copytree(self.folder / "a.dSYM", archive / "dSYMs" / "a.dSYM")
        kept = set(clean_up.uuids(str(self.folder / "a.dSYM")))
        self.assertIn("not kept: a.dSYM", why(set()))
        self.assertEqual(why(kept), "")
        next((archive / "dSYMs").rglob("DWARF/*")).write_bytes(b"broken")
        self.assertIn("not kept: a.dSYM", why(kept))

    def test_a_disk_image_stays_when_github_has_another(self):
        image = self.root / "cmds-0.9.0.dmg"
        image.write_bytes(b"image")
        self.assertIn("GitHub", clean_up.why_it_stays(str(image), ".dmg", {"sha256:0"}, set()))
        self.assertEqual(clean_up.why_it_stays(str(image), ".dmg", {"sha256:" + clean_up.sha256(str(image))}, set()), "")

    def test_an_index_row_counts_only_with_its_file(self):
        clean_up.pack(str(self.folder), str(self.index))
        self.assertEqual(len(clean_up.packed_uuids(str(self.root))), 1)
        (self.root / "0.9.0.tar.zst").unlink()
        self.assertEqual(clean_up.packed_uuids(str(self.root)), set())

    def test_what_has_no_symbols_or_was_packed_before_stays(self):
        other = self.root / "notes"
        other.mkdir()
        (other / "a.txt").write_text("x")
        self.assertIn("stays", clean_up.pack(str(other), str(self.index)))
        (self.root / "0.9.0.tar.zst").write_text("earlier")
        clean_up.pack(str(self.folder), str(self.index))
        self.assertTrue(other.exists() and self.folder.exists())
        self.assertEqual((self.root / "0.9.0.tar.zst").read_text(), "earlier")


if __name__ == "__main__":
    unittest.main()
