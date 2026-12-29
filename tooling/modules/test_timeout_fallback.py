#!/usr/bin/env python3
"""Exercise the real shared timeout helper with real isolated processes.

Run with --shell sh and --shell dash. On macOS the setsid shim calls os.setsid;
the /proc shim reads actual kernel PGID/SID values with os.getpgid/os.getsid.
Only those Linux command interfaces are supplied; group signals are real.

Fallback cases verify the exact production selector, then select its else arm
in an in-memory copy. That copy routes setsid/cat/sleep directly to fixtures:
BusyBox standalone applets can otherwise bypass a restricted PATH. The native
path test uses the original selector and helper text, with a shell-function
timeout shim solely to observe the forwarded arguments and return status.
Production files are never rewritten by this harness.
Linux-only smoke cases force only the selector and use native setsid/cat/sleep;
they verify that the command's isolated group is empty after success or expiry.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

MODULES = Path(__file__).resolve().parent
COMMON = MODULES / "_common.sh"
HELPER = MODULES / "_timeout.sh"
PAYLOAD = MODULES.parent / "payload.sh"
SHELL = "sh"


class TimeoutTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="ndg-timeout-test-")
        self.root = Path(self.temp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = dict(os.environ, PATH=str(self.bin), TEST_DIR=str(self.root))
        self.native_block = HELPER.read_text()
        self.block = self.fallback_copy(self.native_block)
        os.symlink(SHELL, self.bin / "sh")
        self.script("setsid", "import os, sys\nos.setsid()\nos.execvp(sys.argv[1], sys.argv[1:])\n")
        self.script("cat", '''import json, os, sys
pid = int(sys.argv[1].split('/')[2])
pgid, sid = os.getpgid(pid), os.getsid(pid)
with open(os.environ['TEST_DIR'] + '/groups', 'a') as out:
    out.write(json.dumps([pid, pgid, sid]) + '\\n')
print('%d (ndg timeout) S 1 %d %d 0 0' % (pid, pgid, sid))
''')
        self.script("sleep", '''import os, sys
with open(os.environ['TEST_DIR'] + '/sleepers', 'a') as out:
    out.write(str(os.getpid()) + '\\n')
os.execv('/bin/sleep', ['/bin/sleep'] + sys.argv[1:])
''')
        self.extra = []
        self.native_groups = []

    def fallback_copy(self, source):
        """Select fallback and explicit fixture dependencies without policy edits."""
        replacements = [
            ('if command -v timeout >/dev/null 2>&1; then',
             'if false; then'),
            ('command -v setsid >/dev/null 2>&1',
             '[ -x "$TEST_DIR/bin/setsid" ]'),
            ('setsid sh -c', '"$TEST_DIR/bin/setsid" sh -c'),
            ('row=$(cat "/proc/$$/stat"',
             'row=$("$TEST_DIR/bin/cat" "/proc/$$/stat"'),
            ('sleep "$seconds" & sleeper=$!',
             '"$TEST_DIR/bin/sleep" "$seconds" & sleeper=$!'),
        ]
        for original, replacement in replacements:
            self.assertEqual(source.count(original), 1,
                             "production seam changed; review test-copy selection: " + original)
            source = source.replace(original, replacement, 1)
        return source

    def script(self, name, code):
        path = self.bin / name
        path.write_text("#!" + sys.executable + "\n" + code)
        path.chmod(0o755)

    def pids(self, filename):
        path = self.root / filename
        return [int(x) for x in path.read_text().splitlines()] if path.exists() else []

    def active(self, pid):
        result = subprocess.run(["/bin/ps", "-p", str(pid), "-o", "stat="],
                                capture_output=True, text=True)
        return result.returncode == 0 and result.stdout.strip() and not result.stdout.strip().startswith("Z")

    def wait_inactive(self, pids):
        end = time.monotonic() + 2
        while time.monotonic() < end and any(self.active(p) for p in pids):
            time.sleep(0.02)
        self.assertFalse([p for p in pids if self.active(p)], "owned process still active")

    def run_t(self, duration, command, native=False):
        block = self.block
        if native:
            block = 'timeout(){ "$TEST_DIR/bin/timeout" "$@"; };\n' + self.native_block
        return subprocess.run([SHELL, "-c", block + '\nT "$@"\n', "test", duration] + command,
                              env=self.env, capture_output=True, text=True, timeout=8)

    def tearDown(self):
        # Only task-created PIDs from the fixture wrappers are considered here.
        for pid in self.pids("sleepers") + self.pids("descendants"):
            if self.active(pid):
                os.kill(pid, signal.SIGKILL)
        for child in self.extra:
            if child.poll() is None:
                child.terminate()
            child.wait(timeout=2)
        for group in self.native_groups:
            if self.native_members(group):
                os.killpg(group, signal.SIGKILL)
        self.temp.cleanup()

    def native_members(self, group):
        """Read native Linux membership only in tests, never in production."""
        members = []
        for path in Path("/proc").glob("[0-9]*/stat"):
            try:
                fields = path.read_text().rsplit(") ", 1)[1].split()
                if int(fields[2]) == group and fields[0] != "Z":
                    members.append(int(path.parent.name))
            except (OSError, ValueError, IndexError):
                pass
        return members

    def native_smoke(self, expires):
        """Use the production commands with only branch selection overridden."""
        native_bin = self.root / "native-bin"
        native_bin.mkdir()
        os.symlink(SHELL, native_bin / "sh")
        env = dict(os.environ, PATH=str(native_bin) + ":" + os.environ["PATH"],
                   TEST_DIR=str(self.root))
        selector = "if command -v timeout >/dev/null 2>&1; then"
        self.assertEqual(self.native_block.count(selector), 1)
        block = self.native_block.replace(selector, "if false; then", 1)
        command = self.root / "native-command.sh"
        body = 'printf "%s\\n" "$$" > "$TEST_DIR/native-command.pid"\n'
        if expires:
            body += 'sh -c \'sleep 1; echo late > "$TEST_DIR/native-late"\' &\nwait\n'
        else:
            body += 'sleep 0.4\n'
        command.write_text(body)
        with open(self.root / "native-output", "w") as output:
            process = subprocess.Popen([SHELL, "-c", block + '\nT "$@"\n', "native-test",
                                        "0.3" if expires else "5", "sh", str(command)],
                                       env=env, stdout=output, stderr=output)
            self.extra.append(process)
            marker = self.root / "native-command.pid"
            end = time.monotonic() + 3
            pid_text = ""
            while process.poll() is None and time.monotonic() < end:
                try:
                    pid_text = marker.read_text()
                except FileNotFoundError:
                    pass
                # Redirection creates the file before printf publishes its PID.
                if pid_text.endswith("\n") and pid_text[:-1].isdecimal():
                    break
                time.sleep(0.01)
            self.assertTrue(pid_text.endswith("\n") and pid_text[:-1].isdecimal(),
                            (self.root / "native-output").read_text())
            pid = int(pid_text)
            group = os.getpgid(pid)
            self.assertNotEqual(group, os.getpgrp())
            self.native_groups.append(group)
            self.assertEqual(process.wait(timeout=5), 137 if expires else 0)
        end = time.monotonic() + 2
        while self.native_members(group) and time.monotonic() < end:
            time.sleep(0.02)
        self.assertEqual(self.native_members(group), [], "native timeout group still has live members")
        if expires:
            time.sleep(1.1)
            self.assertFalse((self.root / "native-late").exists())

    @unittest.skipUnless(sys.platform.startswith("linux"), "native Linux /proc/tools smoke")
    def test_native_success_cleanup(self):
        self.native_smoke(False)

    @unittest.skipUnless(sys.platform.startswith("linux"), "native Linux /proc/tools smoke")
    def test_native_expired_descendant_cleanup(self):
        self.native_smoke(True)

    def test_success_reaps_watchdog_sleeper(self):
        # Synchronize with the recorded deadline child; fixed short delays can
        # finish before a cold Python fixture starts on a busy host.
        result = self.run_t("5", ["/bin/sh", "-c",
                                 'while [ ! -s "$TEST_DIR/sleepers" ]; do /bin/sleep 0.01; done; exit 0'])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(self.pids("sleepers"), "deadline sleeper did not start")
        self.wait_inactive(self.pids("sleepers"))
        groups = [json.loads(x) for x in (self.root / "groups").read_text().splitlines()]
        self.assertTrue(all(pid == pgid == sid for pid, pgid, sid in groups))
        self.assertTrue(all(pgid != os.getpgrp() for _, pgid, _ in groups))

    def test_fast_completion_cancellation_window(self):
        for _ in range(10):
            result = self.run_t("5", ["/bin/sh", "-c", "exit 0"])
            self.assertEqual(result.returncode, 0, result.stderr)
        self.wait_inactive(self.pids("sleepers"))

    def test_timeout_stops_owned_descendants_only(self):
        unrelated = subprocess.Popen(["/bin/sleep", "5"])
        self.extra.append(unrelated)
        descendant = self.root / "descendant.sh"
        descendant.write_text('sleep 0.7\nprintf late > "$TEST_DIR/late"\n')
        parent = self.root / "parent.sh"
        parent.write_text('sh "$TEST_DIR/descendant.sh" &\nprintf "%s\\n" "$!" >> "$TEST_DIR/descendants"\nwait\n')
        result = self.run_t("0.2", ["/bin/sh", str(parent)])
        self.assertEqual(result.returncode, 137, result.stderr)
        self.wait_inactive(self.pids("sleepers") + self.pids("descendants"))
        time.sleep(0.8)
        self.assertFalse((self.root / "late").exists())
        self.assertIsNone(unrelated.poll(), "unrelated process was signalled")

    def test_command_status_is_preserved(self):
        for body, expected in [("exit 23", 23), ("exit 127", 127), ("kill -TERM $$", 143)]:
            with self.subTest(body=body):
                result = self.run_t("5", ["/bin/sh", "-c", body])
                self.assertEqual(result.returncode, expected, result.stderr)
        self.wait_inactive(self.pids("sleepers"))

    def test_missing_setsid_refuses_before_running_target(self):
        (self.bin / "setsid").unlink()
        result = self.run_t("1", ["/bin/sh", "-c", 'echo ran > "$TEST_DIR/ran"'])
        self.assertEqual(result.returncode, 125, result.stderr)
        self.assertFalse((self.root / "ran").exists())

    def test_unisolated_setsid_refuses_before_running_target(self):
        self.script("setsid", "import os, sys\nos.execvp(sys.argv[1], sys.argv[1:])\n")
        result = self.run_t("1", ["/bin/sh", "-c", 'echo ran > "$TEST_DIR/ran"'])
        self.assertEqual(result.returncode, 125, result.stderr)
        self.assertFalse((self.root / "ran").exists())

    def test_missing_proc_proof_refuses_before_running_target(self):
        self.script("cat", "import sys\nsys.exit(1)\n")
        result = self.run_t("1", ["/bin/sh", "-c", 'echo ran > "$TEST_DIR/ran"'])
        self.assertEqual(result.returncode, 125, result.stderr)
        self.assertFalse((self.root / "ran").exists())

    def test_invalid_duration_refuses_before_running_target(self):
        for duration in ("", ".", "abc", "1.2.3"):
            with self.subTest(duration=duration):
                result = self.run_t(duration, ["/bin/sh", "-c", 'echo ran > "$TEST_DIR/ran"'])
                self.assertEqual(result.returncode, 125, result.stderr)
                self.assertFalse((self.root / "ran").exists())

    def test_existing_timeout_path_is_unchanged(self):
        self.script("timeout", '''import json, os, sys
with open(os.environ['TEST_DIR'] + '/timeout-args', 'w') as out:
    json.dump(sys.argv[1:], out)
sys.exit(37)
''')
        result = self.run_t("3", ["/bin/sh", "-c", "exit 99"], native=True)
        self.assertEqual(result.returncode, 37)
        self.assertEqual(json.loads((self.root / "timeout-args").read_text()),
                         ["3", "/bin/sh", "-c", "exit 99"])
        self.assertFalse((self.root / "groups").exists())

    def test_both_entry_points_and_packaged_ram_paths(self):
        manifest = (MODULES / "MODULES.conf").read_text()
        core = manifest.split("[module core]", 1)[1].split("[module ", 1)[0]
        self.assertIn("modules/_timeout.sh@modules", core)
        self.assertIn("cp -a payload.sh ndg_runner.sh modules", PAYLOAD.read_text())
        for layout in ("source/tooling", "assembled", "ram-runtime"):
            root = self.root / layout
            (root / "modules").mkdir(parents=True)
            (root / "modules/_timeout.sh").write_text(self.block)
            for source in (COMMON, PAYLOAD):
                with self.subTest(layout=layout, entry=source.name):
                    load = next(line for line in source.read_text().splitlines()
                                if line.startswith(". ") and "/_timeout.sh" in line)
                    env = dict(self.env, CODE=str(root), NDG_MODS=str(root / "modules"))
                    result = subprocess.run([SHELL, "-c", load + '\nT 5 /bin/sh -c "exit 23"\n'],
                                            env=env, capture_output=True, text=True, timeout=5)
                    self.assertEqual(result.returncode, 23, result.stderr)
                    self.assertNotIn("if command -v timeout", source.read_text())

    def test_revision_is_visible_in_both_startup_logs(self):
        for source, prefix in ((COMMON, 'echo "== module '), (PAYLOAD, 'echo "build: ')):
            with self.subTest(entry=source.name):
                line = next(line for line in source.read_text().splitlines() if line.startswith(prefix))
                log = self.root / (source.name + ".log")
                env = dict(self.env, L=str(log), MOD="test")
                code = self.block + '\nts(){ echo now; }; id(){ echo 0; };\n' + line
                result = subprocess.run([SHELL, "-c", code], env=env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("timeout_rev=20261230.1", log.read_text())


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--shell", default="sh")
    args, remaining = parser.parse_known_args()
    SHELL = shutil.which(args.shell) or args.shell
    unittest.main(argv=[__file__] + remaining)
