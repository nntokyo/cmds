#!/usr/bin/env python3
"""Tests of update-test.py on a defaults domain of their own: python3 scripts/release/test_update_test.py"""
import os
import plistlib
import signal
import subprocess
import sys
import time
import unittest
import uuid
from pathlib import Path

SCRIPT = Path(__file__).with_name("update-test.py")
CACHE = Path.home() / "Library" / "Caches" / "cmds-update-test"


class UpdateTest(unittest.TestCase):
    def setUp(self):
        self.domain = f"tokyo.n-n.cmds.update-test-{uuid.uuid4().hex[:8]}"
        for key, value in (("SUUpdateGroupIdentifier", "<integer>3622210907</integer>"), ("SULastCheckTime", "<date>2026-12-25T01:02:03Z</date>"),
                           ("SUEnableAutomaticChecks", "<true/>"), ("SUSkippedVersion", "<string>1 &amp; 2</string>"), ("SUData", "<data>AQID</data>"),
                           ("SUList", "<array><integer>1</integer><string>a</string></array>"), ("SUReal", "<real>1.5</real>"),
                           ("SUTable", "<dict><key>a</key><false/></dict>"), ("Other", "<string>mine</string>")):
            self.defaults("write", key, value)
        self.before = self.read()

    def tearDown(self):
        subprocess.run(["defaults", "delete", self.domain], capture_output=True)
        # `defaults delete` leaves an empty file.
        for file in [*CACHE.glob(f"{self.domain}*"), Path.home() / "Library/Preferences" / f"{self.domain}.plist"]:
            file.unlink(missing_ok=True)

    def defaults(self, verb, *rest):
        subprocess.run(["defaults", verb, self.domain, *rest], check=True)

    def read(self):
        return plistlib.loads(subprocess.run(["defaults", "export", self.domain, "-"], capture_output=True, check=True).stdout)

    def start(self, shell):
        return subprocess.Popen([sys.executable, "-I", str(SCRIPT), "--domain", self.domain, "--", "/bin/sh", "-c", shell],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    @property
    def change(self):
        d = f"defaults write {self.domain}"
        return (f"{d} SUUpdateGroupIdentifier -int 5; {d} SULastCheckTime -date '2027-01-01 00:00:00 +0000'; {d} SUNew x; {d} Other yours; "
                f"defaults delete {self.domain} SUTable; {d} SUData x; {d} SUList x; {d} SUReal x; defaults delete {self.domain} SUSkippedVersion; ")

    def wait_until_changed(self):
        end = time.time() + 20
        while time.time() < end:
            if self.read().get("Other") == "yours" and "SUSkippedVersion" not in self.read():
                return
            time.sleep(0.05)
        self.fail("the command did not run")

    def check_put_back(self):
        self.assertEqual({**self.before, "Other": "yours"}, self.read())

    def test_puts_back_every_key_and_passes_the_status_on(self):
        run = self.start(self.change + "exit 3")
        error = run.communicate()[1]
        self.assertEqual(3, run.returncode, error)
        self.check_put_back()

    def test_a_second_one_does_not_start(self):
        first = self.start(self.change + "exec sleep 60")
        self.wait_until_changed()
        second = self.start(f"defaults write {self.domain} Second yes")
        error = second.communicate()[1]
        self.assertEqual(75, second.returncode)
        self.assertIn("another update test runs", error)
        first.send_signal(signal.SIGTERM)
        first.communicate(timeout=10)
        self.assertNotIn("Second", self.read())
        self.check_put_back()

    def test_stopped_halfway(self):
        run = self.start(self.change + "exec sleep 30")
        self.wait_until_changed()
        run.send_signal(signal.SIGTERM)
        run.communicate(timeout=10)
        self.assertEqual(128 + signal.SIGTERM, run.returncode)
        self.check_put_back()

    def test_a_second_signal_while_putting_back(self):
        run = self.start(self.change + "exec sleep 30")
        self.wait_until_changed()
        for _ in range(4):
            if run.poll() is None:
                run.send_signal(signal.SIGINT)
            time.sleep(0.05)
        run.communicate(timeout=10)
        self.check_put_back()

    def test_an_old_file_is_not_used_by_itself(self):
        CACHE.mkdir(parents=True, exist_ok=True)
        file = CACHE / f"{self.domain}.plist"
        file.write_bytes(plistlib.dumps({"SUUpdateGroupIdentifier": 1}))
        os.utime(file, (time.time() - 86400,) * 2)
        run = self.start("true")
        self.assertIn("24 h old", run.communicate()[1])
        self.assertEqual(self.before, self.read())

    def test_a_command_that_is_not_there(self):
        run = subprocess.run([sys.executable, "-I", str(SCRIPT), "--domain", self.domain, "--", "/no/such/program"], capture_output=True)
        self.assertEqual(127, run.returncode)
        self.assertEqual(self.before, self.read())

    def test_a_stop_reaches_what_a_script_runs(self):
        for number in (signal.SIGINT, signal.SIGTERM):
            run = self.start(self.change + f"sleep 15; defaults write {self.domain} SULate x")
            self.wait_until_changed()
            time.sleep(0.3)
            begin = time.time()
            run.send_signal(number)
            run.communicate(timeout=30)
            self.assertLess(time.time() - begin, 10)
            self.check_put_back()
            self.defaults("write", "Other", "mine")

    def test_every_setting_deleted(self):
        run = self.start(f"defaults delete {self.domain}")
        error = run.communicate()[1]
        self.assertEqual(0, run.returncode, error)
        self.assertEqual({k: v for k, v in self.before.items() if k != "Other"}, self.read())

    def test_killed_and_put_back_by_the_next_one(self):
        run = self.start(self.change + "exec sleep 2")
        self.wait_until_changed()
        os.kill(run.pid, signal.SIGKILL)
        run.communicate()
        self.assertEqual(5, self.read()["SUUpdateGroupIdentifier"])
        after = self.start("true")
        error = after.communicate()[1]
        self.assertEqual(0, after.returncode, error)
        self.assertIn("cut off", error)
        self.check_put_back()


if __name__ == "__main__":
    unittest.main()
