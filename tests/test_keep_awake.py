import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

REPO = Path(__file__).resolve().parents[1]
SCRIPTS = REPO / "sway/scripts"


@unittest.skipUnless(sys.platform.startswith("linux"), "uses /proc")
class KeepAwakeTests(unittest.TestCase):
    """keep-awake holds, idle suspend and the status bar, with nothing real suspended."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory(prefix="keep-awake-test-")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.runtime = self.root / "runtime"
        self.runtime.mkdir()
        self.power = self.root / "power"
        binaries = self.root / "bin"
        binaries.mkdir()
        self.suspended = self.root / "suspended"
        systemctl = binaries / "systemctl"
        systemctl.write_text(f'#!/bin/sh\necho "$*" >> "{self.suspended}"\n')
        systemctl.chmod(0o700)
        self.displays = self.root / "displays"
        display_power = binaries / "display-power"
        display_power.write_text(f'#!/bin/sh\necho "$*" >> "{self.displays}"\n')
        display_power.chmod(0o700)
        self.env = {
            **os.environ,
            "DISPLAY_POWER": str(display_power),
            "XDG_RUNTIME_DIR": str(self.runtime),
            "POWER_SUPPLY_DIR": str(self.power),
            "IDLE_SUSPEND_POLL": "0.2",
            "PATH": f"{binaries}{os.pathsep}{os.environ['PATH']}",
        }

    def supplies(self, **online):
        """supplies(mains=False, battery=True): mains online flag, battery present."""
        for name, kind, value in (("AC", "Mains", online.get("mains")), ("BAT0", "Battery", online.get("battery"))):
            if value is None:
                continue
            path = self.power / name
            path.mkdir(parents=True)
            (path / "type").write_text(kind + "\n")
            (path / "online").write_text(("1" if value else "0") + "\n")

    def labels(self):
        return subprocess.run(
            ["bash", "-c", f'source "{SCRIPTS}/awake-holders.sh"; awake_labels'],
            env=self.env, capture_output=True, text=True,
        ).stdout.split()

    def hold(self, seconds=30, label="agent"):
        process = subprocess.Popen(
            [str(REPO / ".local/bin/keep-awake"), "--label", label, "--", "sleep", str(seconds)],
            env=self.env,
        )
        self.addCleanup(process.kill)
        deadline = time.monotonic() + 5
        while label not in self.labels():
            self.assertLess(time.monotonic(), deadline, "keep-awake never recorded its hold")
            time.sleep(0.05)
        return process

    def suspend(self, *arguments):
        return subprocess.Popen([str(SCRIPTS / "idle-suspend.sh"), *arguments], env=self.env)

    def test_hold_lasts_exactly_as_long_as_the_command(self):
        result = subprocess.run(
            [str(REPO / ".local/bin/keep-awake"), "--label", "build", "--", "sh", "-c",
             f'ls "{self.runtime}/keep-awake"; exit 3'],
            env=self.env, capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 3)
        self.assertTrue(result.stdout.strip().isdigit())
        self.assertEqual(self.labels(), [])
        self.assertEqual(list((self.runtime / "keep-awake").iterdir()), [])

    def test_dead_and_recycled_holders_do_not_count(self):
        holders = self.runtime / "keep-awake"
        holders.mkdir()
        (holders / "999999").write_text("1 gone\n")
        (holders / str(os.getpid())).write_text("1 recycled\n")
        self.assertEqual(self.labels(), [])
        self.assertEqual(list(holders.iterdir()), [])

    def wait_until_suspended(self):
        deadline = time.monotonic() + 5
        while not self.suspended.exists():
            self.assertLess(time.monotonic(), deadline, "never suspended")
            time.sleep(0.05)

    def test_a_held_command_blanks_the_displays_and_sleep_follows_it(self):
        self.supplies(mains=False, battery=True)
        held = self.hold()
        # It returns at once: swayidle -w waits for it, and must be free to run "cancel".
        self.assertEqual(self.suspend("start").wait(timeout=5), 0)
        self.assertEqual(self.displays.read_text(), "off\n")
        time.sleep(1)
        self.assertFalse(self.suspended.exists())
        held.kill()
        held.wait()
        # The killed wrapper never removed its file; it must still stop counting.
        self.wait_until_suspended()
        self.assertEqual(self.suspended.read_text().strip(), "suspend-then-hibernate")

    def test_coming_back_cancels_the_wait(self):
        self.supplies(mains=False, battery=True)
        held = self.hold()
        self.assertEqual(self.suspend("start").wait(timeout=5), 0)
        subprocess.run([str(SCRIPTS / "idle-suspend.sh"), "cancel"], env=self.env, check=True)
        held.kill()
        held.wait()
        time.sleep(1)
        self.assertFalse(self.suspended.exists())
        self.assertEqual(self.displays.read_text(), "off\non\n")

    def test_a_display_that_fails_does_not_stop_the_sleep(self):
        self.supplies(mains=False, battery=True)
        self.env["DISPLAY_POWER"] = "false"
        held = self.hold()
        self.assertEqual(self.suspend("start").wait(timeout=5), 0)
        held.kill()
        held.wait()
        self.wait_until_suspended()

    def test_never_suspends_without_a_battery(self):
        self.supplies(mains=False)
        self.assertEqual(self.suspend("start").wait(timeout=5), 0)
        self.assertFalse(self.suspended.exists())
        self.assertEqual(self.displays.read_text(), "off\n")

    def test_suspends_on_mains_too(self):
        self.supplies(mains=True, battery=True)
        self.assertEqual(self.suspend("start").wait(timeout=5), 0)
        self.assertTrue(self.suspended.exists())

    def test_suspends_right_away_when_nothing_is_held(self):
        self.supplies(mains=False, battery=True)
        self.assertEqual(self.suspend("start").wait(timeout=5), 0)
        self.assertTrue(self.suspended.exists())
        # The kernel turns the panel off; nothing else may touch the outputs on the way down.
        self.assertFalse(self.displays.exists())

    def test_status_bar_shows_held_commands(self):
        self.hold(label="claude")
        status = subprocess.run(
            [str(SCRIPTS / "idle-inhibit.sh"), "status"], env=self.env, capture_output=True, text=True
        )
        self.assertEqual(status.stdout, "claude", status.stderr)


if __name__ == "__main__":
    unittest.main()
