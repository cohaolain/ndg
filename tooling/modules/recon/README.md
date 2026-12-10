# recon — read-only probes + the telemetry check

![Telemetry page](img/telemetry.jpg)

- **Telemetry check** (`recon/telemetry-scan.sh`, at every plug + "Scan now"): counts mentions of SINON / NDG / our
  tools in every log the car can upload (DLT → Standard_Log.zip, VCRM spool, crash logs, audit). Read-only. Finding:
  ApplicationManager's watchdog writes a process list into DLT that names our tools.
  - **Speed (rewrite).** The old loop ran one `grep -c` per marker per file: 9 full passes over ~550 MB
    (526 × ~1 MB DLT files + 37 MB audit), ≈5 GB of busybox grep, ~12 min per run on-car (hh:mm→hh:mm, hh:mm→hh:mm,
    hh:mm→hh:mm, hh:mm→hh:mm), and overlapping runs wrote the same `/tmp/.ndg_telemetry.json.tmp` (two of tonight's
    JSONs are corrupt: `"cats":[,` / missing head). Now: one `grep -o -i -H -E 'a|b|…'` pass per batch of files + one
    awk tally; a per-file cache keyed by `path|size|mtime` (`/tmp/.ndg_telem.cache`, copied to the stick as
    `.ndg_telem.cache` so a reboot does not rescan unchanged files); newest files first; a time budget
    (`TELEM_BUDGET`, default 150 s; DLT gets 2/3 of it so the small sources always run) with a 60 s watchdog per batch;
    files it had no time for are reported as `pending` and the next run continues; nice 19 + ionice idle; single
    instance (`flock`; a second start exits at once). Host timing on a 556 MB fixture built from real DLT/audit data,
    with the car's own busybox: old 100 s → new 22 s cold, 0.2 s when nothing changed, 0.6 s after 10 DLT files rotated.
    On-car estimate: ~12 min → ~2.5 min for a first full scan, seconds afterwards.
  - Counts are now **occurrences** (`grep -o`), not matching lines; "NDG" includes our CANService path. Checked equal
    to GNU `grep -a -o -i` on the fixture. ⚠ busybox 1.23 `grep -o -F -e a -e b` is broken (prints only the first
    pattern's first hit per line), hence `-E`.
  - Output: `/tmp/.ndg_telemetry.json` (same `cats[].hits` keys; new `dur/scanned/cached/pending` at top level and per
    category) + `/tmp/.ndg_telemetry_prog.json` (live progress, rewritten per batch). The page shows "scanning <source>
    · N files read · elapsed of max" while it runs (also for the plug-time run, which the runner doesn't list) and
    "last scan … took … · N not scanned yet" after.
  - Still open: VCRM `*.zip` are grepped raw (compressed), so hits there only come from stored names / stored members.
- **Full recon** (`recon/full-recon.sh`, on demand; or `RECON_AUTO=1` at every plug): re-runs `payload.sh` in
  recon-only mode. It covers USB-serial, crash forensics, CAN inventory, D-Bus introspection, MICOM live data,
  projection readiness and the telemetry snapshot, written to `logs/<ts>_recon/`.
  It took ~90 s and used to block every plug.
- The other `NN-*.sh` here are the original standalone probes those sections came from (not shipped to the stick).

## Upload paths: which logs leave the car, how, and how sure we are
Source: strings + scripts of **our 260128 build** (`app/bin/TmsVcrmApp`, `MOFManager`, `app/lib/libmofgen2.so`,
`app/share/TmsVcrmApp/script/*.sh`, `AppLogExtractor`) plus the on-car listings in `<private recordings>`. No
upload has been observed on the wire (the head unit showed no default route at any plug). Everything goes TmsVcrmApp →
MOFManager (the only process with TLS) → HTTPS to Hyundai's VCRM; server requests arrive over MQTT (topics below).
The page shows each row's mechanism as a badge (server pull / car pushes / not uploaded); tap a row for the details.

| Page row (dirs scanned) | Mechanism | Trigger | Sent as | Evidence | Confidence |
|---|---|---|---|---|---|
| DLT system log (`/log_data/dltlog`) | **server pull** | MQTT `/vcrm/avn/fulllogreq` with a TID | `sysLog.zip`/`System_Log.zip`, `zip -P` (password), only the newest N files (`makesystemzip.sh`) → `/vcrm/avn/fulllog` | `vcrmSystemLog`: `ReceiveOrderSystemLog`, `MakeSystemDltLog`, `/log_data/dltlog`, `/space/dltlog`; 408 → retry next ACC-on | medium-high |
| Telematics DLT (`/log_data/telematics`) | **server pull** | same request ("tmslog + syslog") | `tmsLog.zip` | `[sys] tmslog`, `D_VCRM_FULLLOG_TMSLOG_ZIP_PATH` | medium-high |
| VCRM error captures (`/log_data/vcrm/err*`) | **server pull** | MQTT `/vcrm/avn/errlogreq` | `Error_Log.zip`/`Err<N>Log.zip` (split) → `/vcrm/avn/errlog` | `vcrmErrorLog`: `ReceiveOrderErrorLog`, `MakeErrorLogData`, `/log_data/vcrm/err%1`; on only `err6` had data (4 DLT files, 3.8 MB) | medium-high (what fills errN not traced) |
| VCRM outbound spool (`/log_data/vcrm/vcrmservice_data`) | **car pushes** | periodic / per trip / per event, per provisioned service; offline → `*_retry.dat`, flushed at next ACC-on | category zips → `/vcrm/drv/*`, `/infobigdata/*` | `D_VCRM_*_ZIP/_RETRY`, `startRetryTimer`, `Send is 408 fail(Next AccOn Retry Case)`; all spool dirs EMPTY on | high (that it's the queue); which services are on: unknown |
| VCRM standard log (`/log_data/standarddlt`) | **car pushes** | timer while ACC/IGN on + LTE registered, only if `VCRMStdLog` is provisioned | `Standard_Log.zip` → `/vcrm/avn/stdlog` | `vcrmStandardLog`: `timerCnt`, `transmissionflag`, `vcrmStdLogProvStatus`, `makestdlog.sh`; content = VCRM's own records (CCS-1 log start, CCS-13 LTE signal + lat/lon, SYS-1/SYS-35), **not** the system log | medium (dir never seen in our listings) |
| Crash backtraces (`/log_data/backtrace`, `MOFManager_backtrace.log`) | **not uploaded** (no path found) | – | local; engineering-mode "copy log to USB" (`AppLogExtractor`) | written by each app's own signal handler; not referenced by TmsVcrmApp upload code / MOFManager / libmofgen2 | medium (absence) |
| Kernel crash (ramoops) | **server pull** | with the error-log request | ERR5 summary (`makeErr5.sh`: count + time) + `/log_data/ramoops` in `Error_Log.zip` | `MakeErr5summaryFile`, `/log_data/ramoops` in the `[err]` code | medium |
| Audit log (`/log_data/audit`) | **not uploaded** (no path found) | – | local | only in `auditd.conf`, the update script and `AppLogExtractor` | medium (absence) |
| MOF debug logs (`/log_data/mof`) | **not uploaded** (no path found) | – | local (MOF's own `mofgen2.N`) | no upload topic; MOF provisioning has `LOG.target`/`LOG.file` (meaning not traced) | low-medium |

Corrections to earlier notes:
- The DLT system log is **not** `Standard_Log.zip`. That zip is VCRM's own short records from `/log_data/standarddlt`.
  The big DLT ring only leaves the car as `sysLog.zip`, and only when the server asks for it.
- `exploit/evidence/dataact-vs-actual-telemetry-diff.md` says MOF has a `cate_exception` crash-upload category. That
  string isn't in our build: the match was `__cxa_allocate_exception` (a C++ runtime symbol). `Process %s got signal %d`
  is MOFManager's own crash handler. (That file is outside this area; this is flagged to the coordinator, not edited.)
- The car's `provision.db` is an all-zero template. The real provisioning is in `provisionInformation.dat` and
  `provisionTable.dat`, which are encrypted, so we don't know which push services are actually enabled.

Word-boundary brackets cost +48 % scan time, so they aren't used. The cache file is now `.ndg_telem2.cache` (11 counts
per file), and a v1 cache is ignored. Timing is unchanged. On a 515 MB fixture with the car's busybox: 20.8 / 20.7 s
cold vs 21.6 / 24.2 s for the previous regex, and 0.19 s warm.
