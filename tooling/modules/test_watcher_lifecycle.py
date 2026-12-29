#!/usr/bin/env python3
"""Host-only watcher harness: real processes/signals, mocked /proc and Wi-Fi.

Run with --shell sh and --shell dash. No network/device commands are executed.
Every child belongs to this test and is reaped; fixtures disappear afterwards.
"""
import argparse
import os
from pathlib import Path
import shutil
import shlex
import subprocess
import tempfile
import threading
import time
import unittest

HERE = Path(__file__).resolve().parent
HELPER = HERE / "_watcher.sh"
DUAL = HERE / "ssh/_wifi_dual.sh"
SHELL = "sh"
PROBE = '''
. "$HELPER"
ndg_watcher_command() { cat "$CASE_DIR/command.$1" 2>/dev/null; }
ndg_watcher_start() { cat "$CASE_DIR/start.$1" 2>/dev/null; }
ndg_watcher_configure "$CASE_DIR/state" "$WATCH_SCRIPT" "$WATCH_VERSION" "$WATCH_ACTION"
'''
RUNNER = PROBE + '''
printf '100\n' > "$CASE_DIR/start.$$"
printf 'sh\n%s\n%s\n' "$WATCH_SCRIPT" "$WATCH_ACTION" > "$CASE_DIR/command.$$"
trap 'ndg_watcher_release; rm -f "$CASE_DIR/command.$$"' EXIT
trap 'exit 0' HUP INT TERM
[ "$RUN_MODE" = stubborn ] && trap '' TERM
while [ ! -f "$CASE_DIR/go" ]; do sleep 0.01; done
if [ "$RUN_MODE" = legacy ]; then
  printf '%s %s\n' "$$" "$WATCH_VERSION" > "$CASE_DIR/state.pid"
else
  ndg_watcher_claim; rc=$?
  [ "$rc" = 0 ] || exit "$rc"
fi
printf '%s %s\n' "$$" "$WATCH_VERSION" >> "$CASE_DIR/claims"
while [ ! -f "$CASE_DIR/finish" ]; do sleep 0.05; done
'''


def function(source, name):
    """Take one top-level shell function verbatim for device-free replay."""
    start = source.index("\n" + name + "(){") + 1
    return source[start:source.index("\n}", start) + 2] + "\n"


class WatcherTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="ndg-watch-test-")
        self.root = Path(self.temp.name)
        self.children = []
        (self.root / "trusted").mkdir()
        self.trusted = self.root / "trusted/_aa_session_watch.sh"
        self.trusted.touch()
        self.dual_trusted = self.root / "trusted/_wifi_dual.sh"
        self.dual_trusted.touch()
        self.env = dict(os.environ, HELPER=str(HELPER), CASE_DIR=str(self.root),
                        WATCH_SCRIPT=str(self.trusted), WATCH_VERSION="4",
                        WATCH_ACTION="", RUN_MODE="claim")

    def tearDown(self):
        (self.root / "finish").touch()
        (self.root / "go").touch()
        for child in self.children:
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                child.terminate()
                try:
                    child.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    # Only a deliberate TERM-ignoring test child can need this.
                    child.kill()
                    child.wait(timeout=2)
            if child.stdout:
                child.stdout.close()
            if child.stderr:
                child.stderr.close()
        self.temp.cleanup()

    def spawn(self, code=RUNNER, **updates):
        env = dict(self.env, **updates)
        child = subprocess.Popen([SHELL, "-c", code], env=env,
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.children.append(child)
        (self.root / ("start.%s" % child.pid)).write_text("100\n")
        # /proc cmdline disappears on exit; promptly reap to model that on macOS.
        threading.Thread(target=child.wait, daemon=True).start()
        return child

    def run_code(self, code, **updates):
        return subprocess.run([SHELL, "-c", PROBE + code], env=dict(self.env, **updates),
                              capture_output=True, text=True, timeout=10)

    def wait_for(self, predicate, timeout=5):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if predicate():
                return
            time.sleep(0.01)
        self.fail("condition did not become true within %.1f seconds" % timeout)

    def claims(self):
        path = self.root / "claims"
        return path.read_text().splitlines() if path.exists() else []

    def start(self, **updates):
        child = self.spawn(**updates)
        (self.root / "go").touch()
        self.wait_for(lambda: any(line.startswith(str(child.pid) + " ") for line in self.claims()))
        return child

    def test_concurrent_start_has_one_permanent_worker(self):
        workers = [self.spawn() for _ in range(4)]
        (self.root / "go").touch()
        self.wait_for(lambda: sum(p.poll() is not None for p in workers) == 3)
        self.assertEqual(len(self.claims()), 1)
        self.assertEqual(sorted(p.returncode for p in workers if p.poll() is not None), [1, 1, 1])

    def test_concurrent_stale_pid_recovery_preserves_new_owner(self):
        lock = self.root / "state.lock"
        lock.mkdir()
        (lock / "99999999.3.100").mkdir()
        (self.root / "state.pid").write_text("99999999 3\n")
        workers = [self.spawn() for _ in range(4)]
        (self.root / "go").touch()
        self.wait_for(lambda: sum(p.poll() is not None for p in workers) == 3)
        self.assertEqual(len(self.claims()), 1)
        winner = next(p for p in workers if p.poll() is None)
        self.assertTrue((lock / (str(winner.pid) + ".4.100")).is_dir())

    def test_legacy_same_version_is_reused(self):
        old = self.start(RUN_MODE="legacy")
        new = self.spawn()
        self.wait_for(lambda: new.poll() is not None)
        self.assertEqual(new.returncode, 1)
        self.assertIsNone(old.poll())
        self.assertEqual(len(self.claims()), 1)
        self.assertFalse((self.root / "state.lock").exists())

    def test_unpinned_legacy_old_version_refuses_destructive_replacement(self):
        old = self.start(RUN_MODE="legacy", WATCH_VERSION="3")
        new = self.spawn()
        self.wait_for(lambda: new.poll() is not None)
        self.assertEqual(new.returncode, 2)
        self.assertIsNone(old.poll())
        result = self.run_code("ndg_watcher_stop\n")
        self.assertEqual(result.returncode, 2)
        self.assertIsNone(old.poll())

    def test_pinned_legacy_old_version_is_joined_before_replacement(self):
        old = self.start(RUN_MODE="legacy", WATCH_VERSION="3")
        (self.root / "state.pid").write_text(str(old.pid) + " 3 100\n")
        new = self.spawn()
        self.wait_for(lambda: len(self.claims()) == 2)
        self.assertEqual(old.poll(), 0)
        self.assertIsNone(new.poll())
        self.assertEqual((self.root / "state.pid").read_text().strip(), str(new.pid) + " 4 100")

    def test_locked_old_version_is_joined_before_replacement(self):
        old = self.start(WATCH_VERSION="3")
        new = self.spawn()
        self.wait_for(lambda: len(self.claims()) == 2)
        self.assertEqual(old.poll(), 0)
        self.assertIsNone(new.poll())

    def test_unrelated_live_pid_is_never_signalled(self):
        foreign = self.spawn(code="exec sleep 30")
        (self.root / ("command.%s" % foreign.pid)).write_text("sh\n/unrelated.sh\n")
        (self.root / "state.pid").write_text(str(foreign.pid) + " 3\n")
        result = self.run_code("ndg_watcher_stop\n")
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIsNone(foreign.poll())
        new = self.spawn()
        (self.root / "go").touch()
        self.wait_for(lambda: new.poll() is not None)
        self.assertEqual(new.returncode, 2)
        self.assertIsNone(foreign.poll())

    def test_identity_requires_shell_exact_script_and_action(self):
        foreign = self.spawn(code="exec sleep 30")
        fixture = self.root / ("command.%s" % foreign.pid)
        for command, expected in [
            ("cat\n/_wifi_dual.sh\nwatch\n", 1),
            ("sh\n/_wifi_dual.sh.backup\nwatch\n", 1),
            ("sh\n/_wifi_dual.sh\ndown\n", 1),
            ("sh\n%s\nwatch\n" % self.dual_trusted, 0),
            ("/bin/ash\n%s\nwatch\n" % self.dual_trusted, 0),
            ("sh\n/tmp/unrelated/_wifi_dual.sh\nwatch\n", 1),
        ]:
            with self.subTest(command=command):
                fixture.write_text(command)
                result = self.run_code('ndg_watcher_pid_matches "%s"\n' % foreign.pid,
                                       WATCH_SCRIPT=str(self.dual_trusted), WATCH_ACTION="watch")
                self.assertEqual(result.returncode, expected, result.stderr)

    def test_real_same_basename_process_is_not_signalled(self):
        unrelated = self.root / "unrelated/_aa_session_watch.sh"
        unrelated.parent.mkdir()
        unrelated.write_text("trap 'echo TERM > \"$CASE_DIR/signalled\"; exit 0' TERM\n"
                             'while [ ! -f "$CASE_DIR/finish" ]; do sleep 0.05; done\n')
        child = subprocess.Popen([SHELL, str(unrelated)], env=self.env)
        self.children.append(child)
        threading.Thread(target=child.wait, daemon=True).start()
        # Read the real child's argv through the host's process listing. This is
        # not a fabricated trusted argv: only the Linux /proc transport is mocked.
        argv = subprocess.check_output(["ps", "-p", str(child.pid), "-o", "command="], text=True)
        (self.root / ("command.%s" % child.pid)).write_text("\n".join(shlex.split(argv)) + "\n")
        (self.root / ("start.%s" % child.pid)).write_text("100\n")
        (self.root / "state.pid").write_text(str(child.pid) + " 3\n")
        result = self.run_code("ndg_watcher_stop\n")
        self.assertEqual(result.returncode, 2, result.stderr)
        contender = self.spawn()
        (self.root / "go").touch()
        self.wait_for(lambda: contender.poll() is not None)
        self.assertEqual(contender.returncode, 2)
        self.assertIsNone(child.poll())
        self.assertFalse((self.root / "signalled").exists())

    def test_reused_pid_start_time_is_never_signalled(self):
        child = self.spawn(code="exec sleep 30")
        (self.root / ("command.%s" % child.pid)).write_text("sh\n%s\n" % self.trusted)
        # The stored owner was an earlier process, even though PID and trusted
        # script path now match a new process. Its start tick must also match.
        lock = self.root / "state.lock"
        lock.mkdir()
        (lock / (str(child.pid) + ".3.99")).mkdir()
        (self.root / "state.pid").write_text(str(child.pid) + " 3 99\n")
        result = self.run_code("ndg_watcher_stop\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(child.poll())
        self.assertFalse(lock.exists())

    def test_start_tick_parser_handles_parentheses_in_process_name(self):
        parser = function(HELPER.read_text(), "ndg_watcher_start").replace(
            '"/proc/$1/stat"', '"$CASE_DIR/proc.stat"')
        fields = ["S"] + ["0"] * 18 + ["543210", "0", "0"]
        (self.root / "proc.stat").write_text("123 (name with ) parentheses) " + " ".join(fields) + "\n")
        result = self.run_code(parser + "ndg_watcher_start 123\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "543210\n")

    def test_stop_timeout_is_bounded_and_preserves_owner(self):
        old = self.start(RUN_MODE="stubborn", WATCH_VERSION="3")
        # Count the real helper's one-second waits without spending five seconds.
        result = self.run_code('sleep() { echo tick >> "$CASE_DIR/ticks"; }; ndg_watcher_stop\n')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertEqual(len((self.root / "ticks").read_text().splitlines()), 5)
        self.assertIsNone(old.poll())
        self.assertTrue((self.root / "state.lock" / (str(old.pid) + ".3.100")).exists())

    def test_empty_and_foreign_locks_fail_safely(self):
        lock = self.root / "state.lock"
        lock.mkdir()
        for foreign in (False, True):
            if foreign:
                (lock / "foreign").mkdir()
            for operation in ("claim", "stop"):
                with self.subTest(foreign=foreign, operation=operation):
                    result = self.run_code('sleep() { :; }; ndg_watcher_%s\n' % operation)
                    self.assertEqual(result.returncode, 2, result.stderr)
                    self.assertTrue(lock.is_dir())
        self.assertTrue((lock / "foreign").is_dir())

    def test_dual_off_stays_off_and_leaves_ap_untouched(self):
        source = DUAL.read_text()
        watch = function(source, "watch").replace("/sys/class/net", "$CASE_DIR/net")
        down = function(source, "wifi_dual_stop")
        (self.root / "net").mkdir()
        (self.root / "ap").write_text("projection AP unchanged\n")
        mocks = '''
I=wlan1; W0=wlan0; AA_STOPF="$CASE_DIR/aa-stop"
say() { :; }
type_of() { echo AP; }
ip4() { [ -d "$CASE_DIR/net/wlan1" ] && echo 192.0.2.1; }
up() { mkdir -p "$CASE_DIR/net/wlan1"; echo up >> "$CASE_DIR/ups"; }
down() { rmdir "$CASE_DIR/net/wlan1" 2>/dev/null; echo down >> "$CASE_DIR/downs"; }
sleep() { command sleep 0.03; }
'''
        runner = PROBE + '''
printf 'sh\n%s\nwatch\n' "$WATCH_SCRIPT" > "$CASE_DIR/command.$$"
printf '100\n' > "$CASE_DIR/start.$$"
''' + mocks + watch + "watch\n"
        worker = self.spawn(code=runner, WATCH_SCRIPT=str(self.dual_trusted), WATCH_ACTION="watch", WATCH_VERSION="1")
        self.wait_for(lambda: (self.root / "ups").exists())
        result = self.run_code(mocks + down + "wifi_dual_stop\n",
                               WATCH_SCRIPT=str(self.dual_trusted), WATCH_ACTION="watch", WATCH_VERSION="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(worker.poll(), 0)
        time.sleep(0.2)  # More than six simulated supervisor polling intervals.
        self.assertFalse((self.root / "net/wlan1").exists())
        self.assertEqual((self.root / "ups").read_text().splitlines(), ["up"])
        self.assertEqual((self.root / "ap").read_text(), "projection AP unchanged\n")
        self.assertFalse((self.root / "aa-stop").exists())
        self.assertFalse((self.root / "state.lock").exists())
        self.assertFalse((self.root / "state.pid").exists())
        self.assertIn("down) wifi_dual_stop", source)
        self.assertIn('then wifi_dual_stop; else up', source)

    def test_manifest_and_source_packaged_helper_resolution(self):
        manifest = (HERE / "MODULES.conf").read_text()
        core = manifest.split("[module core]", 1)[1].split("[module ", 1)[0]
        self.assertIn("modules/_watcher.sh@modules", core)
        scripts = [HERE / "android-auto/_aa_session_watch.sh", DUAL]
        for prefix in ("source/tooling", "packaged/payloads"):
            for script in scripts:
                target = self.root / prefix / "modules" / script.parent.name / script.name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(HELPER, target.parent.parent / "_watcher.sh")
                # Execute the actual helper-source line, with the module root
                # normally supplied by _common.sh, in both supported layouts.
                load_line = next(line for line in script.read_text().splitlines()
                                 if line.startswith(". ") and "/_watcher.sh" in line)
                target.write_text('NDG_MODS="$(dirname "$0")/.."\n' + load_line +
                                  '\ncommand -v ndg_watcher_claim >/dev/null\n')
                result = subprocess.run([SHELL, str(target)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--shell", default="sh")
    args, unittest_args = parser.parse_known_args()
    SHELL = shutil.which(args.shell) or args.shell
    unittest.main(argv=[__file__] + unittest_args)
