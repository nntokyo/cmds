#!/usr/bin/env python3
"""Tests of update-test.py on a defaults domain of their own: python3 scripts/release/test_update_test.py"""
import importlib.util
import os
import plistlib
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import uuid
from pathlib import Path

SCRIPT = Path(__file__).with_name("update-test.py")
CACHE = Path.home() / "Library" / "Caches" / "cmds-update-test"


# A program in the place of cmds in an app: it writes a setting when it is asked to quit, as cmds does. `stubborn`: it does not quit.
PROGRAM = r"""
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
static volatile sig_atomic_t asked;
static void ask(int number) { asked = 1; }
int main(int count, char **arguments) {
    signal(SIGTERM, ask);
    if (count > 2) while (1) pause();
    while (!asked) usleep(20000);
    usleep(300000);
    char line[300] = "defaults write ";
    strlcat(line, arguments[1], sizeof line);
    strlcat(line, " SUUpdateGroupIdentifier -int 7", sizeof line);
    return system(line);
}
"""


class UpdateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.place = tempfile.TemporaryDirectory()
        cls.program = Path(cls.place.name) / "cmds.app/Contents/MacOS/cmds"
        cls.program.parent.mkdir(parents=True)
        subprocess.run(["/usr/bin/cc", "-x", "c", "-", "-o", str(cls.program)], input=PROGRAM, text=True, check=True)

    @classmethod
    def tearDownClass(cls):
        cls.place.cleanup()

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

    def copy(self, *more, feed=True):
        """A running program that looks like a copy of cmds with a test feed, in a session of its own as `open` starts it."""
        env = {"PATH": "/usr/bin:/bin", "HOME": str(Path.home())}
        if feed:
            env["CMDS_UPDATE_FEED_URL"] = f"{self.domain}/appcast.xml"
        process = subprocess.Popen([str(self.program), self.domain, *more], env=env, start_new_session=True)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        time.sleep(0.3)
        return process

    def start(self, shell, *options):
        return subprocess.Popen([sys.executable, "-I", str(SCRIPT), "--domain", self.domain, *options, "--", "/bin/sh", "-c", shell],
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

    def installer(self, domain):
        """A running program that looks like Sparkle's installer with an update that waits for the app `domain` to quit."""
        program = Path(self.place.name) / "Sparkle.framework/Versions/B/Autoupdate"
        program.parent.mkdir(parents=True, exist_ok=True)
        if not program.exists():
            shutil.copy(self.program, program)
        process = subprocess.Popen([str(program), domain, "waits"], start_new_session=True)
        self.addCleanup(process.wait)
        self.addCleanup(process.kill)
        time.sleep(0.3)
        return process

    def test_does_not_start_while_an_update_waits(self):
        self.installer(self.domain)
        run = self.start(self.change, "--installer-limit", "0.5")
        error = run.communicate()[1]
        self.assertEqual(77, run.returncode, error)
        self.assertIn("waits to be installed", error)
        self.assertEqual(self.before, self.read())

    def test_waits_for_the_installer_of_the_test_before(self):
        installer = self.installer(self.domain)
        run = self.start(self.change)
        time.sleep(1)
        self.assertIsNone(run.poll())
        self.assertEqual(self.before, self.read(), "the command ran before the installer was gone")
        installer.kill()
        installer.wait()
        error = run.communicate(timeout=10)[1]
        self.assertEqual(0, run.returncode, error)
        self.check_put_back()

    def test_another_apps_installer_does_not_matter(self):
        self.installer(f"{self.domain}.other")
        run = self.start(self.change, "--installer-limit", "0.5")
        error = run.communicate()[1]
        self.assertEqual(0, run.returncode, error)

    def test_puts_back_also_while_an_update_waits(self):
        self.installer(self.domain)
        saved = CACHE / f"{self.domain}.plist"
        saved.write_bytes(plistlib.dumps({key: value for key, value in self.before.items() if key.startswith("SU")}))
        subprocess.run(["/bin/sh", "-c", self.change], check=True)
        run = subprocess.run([sys.executable, "-I", str(SCRIPT), "--domain", self.domain, "--", "true"], capture_output=True, text=True)
        self.assertEqual(0, run.returncode, run.stderr)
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

    def test_a_copy_left_behind_is_ended_before_the_settings_are_put_back(self):
        for stopped in (False, True):
            run = self.start(self.change + ("exec sleep 30" if stopped else "sleep 2"))
            self.wait_until_changed()
            copy = self.copy()
            other = self.copy(feed=False)
            if stopped:
                run.send_signal(signal.SIGTERM)
            threading.Thread(target=copy.wait).start()
            error = run.communicate(timeout=30)[1]
            self.assertEqual(128 + signal.SIGTERM if stopped else 0, run.returncode, error)
            self.assertIn(f"asking {copy.pid} to quit", error)
            self.assertIsNotNone(copy.poll())
            self.assertIsNone(other.poll(), "a cmds without a test feed is left alone")
            self.check_put_back()
            other.kill()
            self.defaults("write", "Other", "mine")

    def test_a_copy_that_does_not_quit(self):
        run = self.start(self.change + "sleep 2", "--quit-limit", "1")
        self.wait_until_changed()
        copy = self.copy("stubborn")
        error = run.communicate(timeout=30)[1]
        self.assertEqual(76, run.returncode, error)
        self.assertIn(f"still running: {copy.pid}", error)
        self.check_put_back()
        self.defaults("write", "SUUpdateGroupIdentifier", "<integer>7</integer>")
        second = self.start(f"defaults write {self.domain} Second yes")
        self.assertIn(f"process {copy.pid}", second.communicate()[1])
        self.assertEqual(75, second.returncode)
        copy.kill()
        copy.wait()
        after = self.start("true")
        self.assertIn("cut off", after.communicate()[1])
        self.assertEqual(0, after.returncode)
        self.check_put_back()

    def test_a_program_that_only_names_a_copy_is_left_alone(self):
        text = f"{self.program} CMDS_UPDATE_FEED_URL={self.domain}"
        named = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)", text], start_new_session=True)
        self.addCleanup(named.wait)
        self.addCleanup(named.kill)
        run = self.start("true")
        error = run.communicate()[1]
        self.assertEqual(0, run.returncode, error)
        self.assertIsNone(named.poll())

    def test_an_installed_cmds_is_never_a_copy(self):
        module = importlib.util.module_from_spec(spec := importlib.util.spec_from_file_location("update_test", SCRIPT))
        spec.loader.exec_module(module)
        paths = {1: "/Applications/cmds.app/Contents/MacOS/cmds", 2: str(Path.home() / "Applications/cmds.app/Contents/MacOS/cmds"),
                 3: "/tmp/cmds.app/Contents/MacOS/cmds", 4: "/bin/sh"}
        module.ps = lambda *arguments: (paths if "-Ax" in arguments else
                                        {int(pid): f"{paths[int(pid)]} CMDS_UPDATE_FEED_URL=https://x" for pid in arguments[2].split(",")})
        self.assertEqual([3], module.copies(module.DOMAIN))
        module.ps = lambda *arguments: {}
        with self.assertRaises(SystemExit):
            module.copies(module.DOMAIN)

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
