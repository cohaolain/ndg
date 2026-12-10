# Payload launching menu — on-screen module runner

**Status: 🧪 VALIDATED IN VM** (renders + tap→execute). On-car: pending (the DBus-hang that blocked it is fixed).

## What
An "NDG Payloads" entry in **Settings › General** listing every `payloads/*.sh`; tap one to run it as root
(results to USB). Live status header.

## How it works (anchors validated against firmware)
- Bind a `Q_BoderMain`-rooted menu QML over `Screen_AppSettingFG.qml` (✓ exists); inject a tappable trigger
  before the root brace of `Screen_AppSetting_Main.qml` (✓ exists) calling `QML_Handler.qmlSendEvtKey(523)`
  (✓ QML_Handler present; 37 qmlSendEvtKey callsites in AppSetup qml).
- Tap writes `RUN:<script>:<nonce>` into the QML `LocalStorage` sqlite; `ndg_runner.sh` greps it and runs the module.
- `MENU_TRY=1` binds it; kill AppSetup → ApplicationManager respawns with our QML.

## Code / refs
`dev/tooling/`: `ndg_runner_menu.qml`, `ndg_runner.sh`, `payload.sh` (MENU BOOTSTRAP) ·
memory `appsetup-qml-bridge` · VM shots in `evidence/VALIDATED-baked-menu-*`.

## Validation / open
- VM: rendered, tap ran a module (rc captured). Async XHR status works (SYNC XHR is unsupported on this Qt build).
- On-car: a prior run **hung at DBus-introspection** (busybox has no `timeout` → `T` was a no-op) BEFORE this
  section — fixed (shell-watchdog `T` + dbus `--reply-timeout`). Should now appear; confirm live.
- A QML parse error crash-loops AppSetup to appLaunchCnt[10] — keep the QML valid.

## On-car run (evening) — findings + fixes
Logs: `<private recordings>`, `NET_up5s`, `NET_<time>`.
- **Menu renders on the real car** ✅ — but only ~2 min after plug-in: the bootstrap was section 7f, after
  the 45 s WLAN wait + D-Bus/MICOM recon. AppManager shows Settings›General being opened 5× (hh:mm:ss–hh:mm:ss) before it was up.
  **Fix:** menu bootstrap moved to the top of `payload.sh` (section 0), with its own unplug watchdog.
- **Settings›General broken (hh:mm)** — root cause: the stick re-enumerated (dmesg `usb 1-1: USB disconnect` at +82 s, back at +85 s)
  so SINON ran `payload.sh` a 2nd time (hh:mm:ss) while run 2's bind was live. Run 3's `rm -rf /tmp/.ndg_qml` emptied the
  **live** bind, the re-bind failed `ENOENT`, then AppSetup was killed and respawned with no QML. (Verify printed
  "bind live: 1" from run 2's mount, and an empty button count.) Reboot/ignition cycle restores it.
  **Fix:** re-entrant bootstrap (tear down any previous menu first, stage from pristine `/app`, refuse to bind a gutted tree),
  `/proc/mounts` check instead of `mountpoint`, and a single-instance wait for the recon part.
- **Tap → runner never fired** — AA tap ~hh:mm–hh:mm: no `payloads/*.sh.log`, no `RESULT_75*` dir. Suspect: LocalStorage path
  `$HOME/.local/share/AppSetup/QML/OfflineStorage` with `HOME=/etc/xdg/weston` is writable in the VM (rw `/`) but **not on
  the car**, so `openDatabaseSync` threw silently. **Fix (unverified on-car):** shadow the nearest existing ancestor with a
  tmpfs copy and pre-create the tree; menu header now shows LocalStorage/tap errors in red; runner logs to `NET_*/runner.log`.
- Also: ignition went OFF at hh:mm:ss (HU sleep hh:mm) — the session would have been cut anyway.
- Unexplained, probably vendor power-management: AppSetup SIGTERM at hh:mm:ss during a non-ignition wake (no payload running).

### Follow-up (late) — tap channel replaced, VM re-validated
- LocalStorage + `/etc/xdg/weston` tmpfs-shadow idea **dropped** (too invasive). New channel: strictatime tmpfs
  `/tmp/.ndg_tap/<script>`; menu READS the file (async XHR), runner polls atime. AppSetup writes nothing.
- VM (inster-ax, rebooted clean): bootstrap run 3× back-to-back (replug case) → 1 bind, 27 files, button present,
  old runner killed each time. Menu shows MENU-TITLE/DESC rows; tap on "Revert features" → `done:99-revert-all.sh:rc=0`.
- Found + fixed: busybox awk `printf "%s%s"` crashed every loop in the runner (glibc dump ~4.5 KB/s into runner.log).
- Not seen this round: the "Live power panel" row (487) — VM AppEURadio/QSG render thread crash-looped (swrast).
