# History

Append new entries; preserve earlier records.

## 2026-12-30 — Timeout fallback cleanup (local review)

- Base: develop `a5b0bdca39504ae22aa39c35445edbf679ed738d`; no watcher-lifecycle branch changes included.
- The no-`timeout` fallback leaked deadline sleepers after success and allowed descendants to continue after expiry.
- Added an isolated supervisor, runtime process-group/session verification, timer cancellation/reaping, and
  group-scoped timeout cleanup. The existing `timeout` command path remains unchanged.
- Retained capability evidence: the EU260128 vendor-userspace report
  `evidence/vm-bringup/dbus-automount-findings.md` records `/usr/bin/setsid` working; the associated serial-console
  report records the vendor startup script using `setsid`. These were pre-existing local reports, not new probes.
- A separate 2026-12-12 physical-unit capture receipt verifies the custom installed BusyBox `setsid` applet. The
  implementation does not assume that custom installation exists: it resolves `setsid` and checks isolation at runtime.
- Compatibility: absent `setsid` or an unverifiable `/proc` identity returns 125 before running the target. Timeout
  cleanup covers descendants in the isolated group; deliberate creation of another session is outside that group.
- Runtime cost: an invocation subshell and isolated supervisor, plus one `/proc` stat read through `cat`, are added
  per fallback call. There are no process-tree scans, periodic polls, or persistent daemons. The one deadline sleeper
  is cancelled and reaped promptly on success. The existing `timeout` command path has no added cost.
- Added host-only process tests. No live vehicle changes, firmware builds, commits, or pushes.

## 2026-12-30 — Shared entry-point coverage and visible helper revision

- The identical defect was confirmed in `payload.sh`; moved the timeout policy into `modules/_timeout.sh`, sourced
  by both payload startup and `_common.sh`, and included it in the core build manifest.
- Added `timeout_rev=20261230.1` to the existing module-start and payload-build log lines. This identifies the helper
  revision and does not claim a new firmware release.
- Added entry-point, source/packaged/RAM-path, and startup-log tests. The timeout policy itself is unchanged from
  the preceding candidate; the complete review patch was regenerated for this expanded scope.

## 2026-12-30 — Explicit fallback selection in the host harness

- Linux BusyBox standalone applets bypassed PATH isolation and selected its compiled-in timeout during fallback
  tests. The harness now checks the exact production selector and selects the fallback in an in-memory test copy,
  with explicit fixture paths for setsid/cat/sleep. The separate native-path test retains the original selector.
- Only the test harness and this record changed; production timeout behavior and revision are unchanged.
- Added Linux-only smoke paths with only fallback selection forced and native setsid/cat/sleep, checking complete
  success cleanup and cancellation of a delayed descendant independently of the fixture-routed cases.
- Corrected the native-smoke fixture to wait for a complete numeric PID line within its existing deadline;
  shell redirection can create the marker before printf writes it. Production timing and behavior are unchanged.
