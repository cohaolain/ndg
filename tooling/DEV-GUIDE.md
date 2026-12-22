# Inster (Gen5W S5W_L) — Developer Guide

**Scope: DEVELOPMENT only.** This documents how to build and extend on-car tooling, UI, live-data
surfaces and Android-Auto features on an *already-accessible* Gen5W head unit, treated as a dev target.
It deliberately does **not** cover how access is obtained, nor telemetry/credential topics — those live
elsewhere. Everything here is **RAM-only and reboot-reversible** by design (see §2).

Target: Hyundai Inster EV, EUR, firmware `AX_E.EUR.S5W_L.001.001.260128`.

---

## 1. Platform at a glance
- **SoC/OS:** Apollo Lake x86-64, Linux 4.1.27-abl, SMACK **enforcing** (the car's audit log shows real denials, none in
  bring-up mode). NDG runs as root with label `_`: files another app must write get label `*`; files an app creates carry
  its label (e.g. `App::projection`).
- **UI:** Qt **5.4.1** QML on Wayland/weston (ivi-shell). Apps are supervised by **ApplicationManager /
  AppLauncher**, *not* systemd (so `systemctl restart <app>` is invalid — kill the pid; AM respawns it).
- **Key apps:** `AppHomeScreen` (home + split-screen widgets), `AppSetup` (Settings detail screens),
  `AppProjection` (CarPlay/Android Auto), **AW plugins** under `/app/plugins/*` (one per split-screen widget).
- **Vehicle data:** the **MICOM** companion MCU is the sole CAN gateway (over SPI). Live EV data is exposed
  on the **session D-Bus** by `appphev` → object `/PhevInterface` (`get_bat_state`=SoC, `get_distance_to_empty`,
  `get_motor_power_kw`, …). **Read these passively — never send on CAN.**
- **USB on car:** mounts `noexec` at `/media/usb/1/<UUID>/` (e.g. `…/EBD4-FA7A/`). You can't `./script` off
  it — run `sh script` (shell reads the file; it isn't exec'd). Output goes to `logs/<time>/session.log` + `logs/<time>/<module>.<action>-<hhmmss>/`.

## 2. The non-persistence model (golden rule)
Nothing touches persistent storage. Allowed: **tmpfs** (`/tmp`, and note `/etc/passwd`→`/tmp/passwd`,
`/run`, `/dev/shm`), **`/proc/<pid>/mem`** byte-patches, **`mount --bind`** overlays over the read-only
`/app` (the underlying file is never written), and **USB** output. Forbidden: any write under `/app`,
`/rw_data`, `/etc` (real), `/log_data`, `/Data`, `/update`, `/system`. A reboot or USB-unplug reverts
everything (the payload arms a kill-switch on the USB mount). This is why we never need to defeat `/app`'s
signature check — we overlay, we don't edit.

## 3. Build-specific facts you must know (Qt 5.4.1 on this firmware)
- **Screen QML loads from disk by path** — no `qrc`, no `.qmlc`/`.jsc` cache. So a `mount --bind` over a
  `.qml` file **is** picked up (after the app reloads it). Verified for AppSetup and AW plugins.
- **Synchronous XHR is NOT supported** (`XMLHttpRequest.open(url,false)` throws "Synchronous ... not
  supported"). **Use async**: `open(url,true)` + `onreadystatechange`→`DONE`. `file://` reads work async.
- **`FolderListModel` `file://` directory reads work** (this is how the menu lists modules).
- **busybox has no `timeout` applet** → never rely on an external `timeout`. Use dbus-send's own
  `--reply-timeout`, or the shell-watchdog `T()` in `_common.sh`/`payload.sh`.
- `/bin/sh` → `/bin/bash`. `/etc/shells` exists at runtime and gates which login shells are accepted.

## 4. Injecting your own UI — the QML bridge
### 4a. Into AppSetup (Settings detail screens)
AppSetup screens are **coupled to vendor C++**: the root must be the vendor base type **`Q_BoderMain`**, and
they rely on context singletons (`AppSettingModel`, `ConstantModel`, module `HMIEVENTS`). A standalone/foreign
QML silently fails to instantiate. Validated recipe (see `ndg_runner_menu.qml`, `ndg_power_panel.qml`):
1. Write your screen rooted in `Q_BoderMain` (imports: `QtQuick 2.0`, `Qt.labs.folderlistmodel 2.1`,
   `"components"`, `"components/common"`, `HMIEVENTS 1.0`; size from
   `ConstantModel.SCREEN_WIDTH/HEIGHT`; put content **below y≈180** to clear the title bar).
2. `mount --bind` it over `qml_new2.0/Screen_AppSettingFG.qml`.
3. **Trigger:** inject a tappable item **before the root's closing `}`** of `qml_new2.0/Screen_AppSetting_Main.qml`
   (the "General" screen) that calls `QML_Handler.qmlSendEvtKey(523)` (= EVT_SETTING_TO_FG → your FG screen).
   Insert with `awk '/^}$/&&!d{...}'` — **never** between `id:` and the `readonly property` block (parse error).
4. Kill `AppSetup`; AM respawns it with your QML. **Caution:** a QML parse error crash-loops AppSetup until
   AppLauncher gives up at `appLaunchCnt[10]` (Settings dead till reboot). Test the QML carefully.

### 4b. Into AppHomeScreen (split-screen / "AW" widgets)
Split-screen widgets are **AW plugins** (`/app/plugins/<Name>/`). Each `main.qml` is a plain
`Item{width:640; height:fullSize?720:630}` containing `Loader{ source:"<RelativeScreen>.qml" }` — the inner
screen is a **relative-path disk QML read fresh** (bind-mountable, same as AppSetup, **no `Q_BoderMain`
needed** — a plain `Item` is the contract). Recipe (`power-widget/widget.sh` + `power-widget/roll_our_own_aw_panel.qml`):
- Bind your plain-`Item` QML over a **benign plugin's gui=1 screen**, e.g.
  `/app/plugins/CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml` (benign plugins branch on
  `guiThemeType===1` and ship a NEW-GUI screen; reference **zero** plugin context so compose can't abort).
- Place that widget in a split-screen slot via **Edit-Widgets** on the car → its inner `Loader` re-reads your
  file. Uses only `listWidget[].sourceInput` — never `ssSet`/`item16`/`wt.itz`, so nothing persists.
- **Do NOT** resurrect the vendor `ElectricityUse` plugin (AW plugin 41): on gui=1 its ECO3-only scene
  context is absent → QtQuick compose SIGABRTs → AppHomeScreen boot-loop (persisted via `wt.itz`). Roll your
  own instead.

## 5. Live data → your UI (the daemon pattern)
`ndg_runner.sh` (runs as root) is the bridge:
- **Telemetry:** every ~1 s it reads `/PhevInterface` (SoC/range/kW) *passively* and writes
  `/tmp/.ndg_ui.json` (tmpfs). Your QML polls it with an **async XHR** `Timer` (see `ndg_power_panel.qml`:
  kW/SoC + a Canvas power-vs-time graph). HP from `int(kW*1.341)` (use `print int()` — busybox awk crashes on
  `printf "%d"` of a float).
- **On-tap runner:** `payload.sh` mounts a `strictatime` tmpfs at `/tmp/.ndg_tap` with one file
  per `payloads/[0-9]*.sh`. A tap = the menu **reads** `/tmp/.ndg_tap/<script>` via async XHR; the daemon polls
  `stat -c %X` and runs `$PAYDIR/<script>`, rc back into the JSON. AppSetup writes nothing. (The old
  QtQuick.LocalStorage channel never fired on-car: its DB sits under AppSetup's HOME=`/etc/xdg/weston`, writable in
  the VM but not on the car.) Busybox awk also crashes on `printf "%s%s"` — avoid awk printf entirely. And `awk -f FILE` crashes every time
  ("free(): invalid pointer", found in the VM on the car's busybox 1.23.2): inline programs only. `check_awk.py` flags both.

## 6. The payload framework
- `payload.sh` — one-shot session run on each plug: WiFi + dev shell (SSH; `modules/ssh/_home_wifi.sh`, sourced), read-only recon sections, then the
  menu bootstrap. Flags at top: `MENU_TRY=1` (bind menu+daemon), `PROJECTION_TRY=0`.
- `payloads/*.sh` — menu-runnable modules; `payloads/_common.sh` is the shared header (sets `$OUT`/`$L` on the
  USB, the `sec/run/T` helpers with the busybox-safe watchdog, and the session-bus address via
  `/tmp/session_appmgr.env` or `/proc/<app>/environ`). **Conventions:** source `_common.sh`; log to `$L`;
  stay non-persistent; anything that seizes a resource or transmits says so in its MENU-DESC and is only ever started by a tap or a setting.
- **Gating:** a hub tap or a stick setting is the consent; the old `-DANGER` suffix and `/tmp/NDG_OK` arming are gone.
- **Deploy:** `./deploy-to-stick.sh` (host-side; `BUILD=full|release`, `--to DIR`) assembles the build from
  `modules/MODULES.conf` and verifies md5s. (The AppSetup menu in 4a is retired from both builds since;
  the recipe stays valid as RE knowledge.) See `MANIFEST.md`
  for the file-by-file list + per-module persistence/needs.

## 7. Android Auto development
- **Stack:** AAP **1.5** (`projectionprotocol 0.6.9`), libs `libreceiver-lib.so` / `liblinux-head-unit.so`,
  app `AppProjection`. Covers **wired USB and wireless** (connman SoftAP). Wireless bring-up =
  AppSetup wifi-nop + 5 GHz SoftAP + BT-SPP; **vbtd needs no patch** (clean-state accept; the gate is
  auto-connect-only). `attic/75-aa-wireless.sh (superseded)` is the empirical bring-up test (logs where it stalls).
- **EV energy into Google Maps** (trip range + charge planning): Maps uses AA `SensorBatch` **field 23 =
  `VehicleEnergyModel`** (energy in Wh), which **our AAP-1.5 receiver predates** (its SensorBatch is fields
  1..22). So you can't send it over the typed API — you **patch the receiver**, RAM-only
  (`ev_aa_model.so` + `ev-model/arm.sh`): `mprotect`-patch `SensorType_IsValid` (cmp `0x15`→`0x16`), inject
  type 23 into the live discovery `std::set<int>`, and a 5 s thread hand-marshals the `VehicleEnergyModel`
  bytes pushed via the exported `MessageRouter::queueOutgoing`. Data = `/PhevInterface` SoC × capacity
  (`EV_AA_CAPACITY_WH`, default 49000). Offsets + wire format in `evidence/aa-ev-model-shim-deltas.md`.
  **`FuelData.range` is metres + byte-capped — ignore it; Maps derives range from the Wh model.**

## 8. The VM dev environment
- **`extras/ioniq-5-Reverse-Engineering/work/vm/inster-ax/`** — the full-fat 260128 rootfs booted as the
  Inster (car type 0x55, new GUI), live-streamed. Launch `run-ax.sh` (MODE=setup gives an interactive root
  console on `/tmp/axcon.sock`; MODE=run uses the realui harness). **No NIC** (can't test AA/networking);
  **swrast** software rendering (intermittent diagonal-stripe corruption + `QSGRenderThread`/`LocationManager`
  segv — VM-only, relaunch if a boot renders badly).
- **Drive it:** `vmtest/realui/host/vmctl.py` (a root shell on guest ttyS1) for commands; **QMP** at
  `/tmp/qmp-ax.sock` for `screendump` (1920×720 ppm), `input-send-event` (abs tablet 0..32767) and `send-key`.
  Bind-mount test QML, kill the app, navigate via QMP clicks, `screendump`, `convert` to png to inspect.
- The boot modal ("Switching to user mode") must be dismissed; the HMI-ASSIST in the harness drives HOME keys
  to reach the home screen (~t=250–360 s after boot).

## 9. Quick reference
- **AppSetup wifi-off nop** (for projection): `base+0x3B021B`, `E8 50 C0 48 00` → `90 90 90 90 90`.
- **Nav event:** `QML_Handler.qmlSendEvtKey(523)` = EVT_SETTING_TO_FG → `Screen_AppSettingFG.qml`.
- **Daemon JSON** (`/tmp/.ndg_ui.json`): `{"SoC":%,"kW":,"HP":,"DTE":km,"RUN":"<status>","HIST":[kW,…]}`.
- **EV shim offsets** (`libreceiver-lib.so`, file==vaddr): `SensorType_IsValid 0x1146b0` (cmp imm @0x1146c9),
  `handleSensorRequest 0xde9f0`, `sendSensorResponse 0xde910`, `MessageRouter::queueOutgoing 0xd33d0`,
  `addDiscoveryInfo 0xdad10`; SensorSource layout +0x09 channel, +0x10 router, +0x28 `set<int>`.
- **Evidence docs:** `evidence/` (ssh-setup-and-findings, aa-ev-model-shim-deltas, roll-our-own-splitscreen-widget)
  and `extras/ioniq-5-Reverse-Engineering/evidence/` (aa-energy-model-feasibility, vbtd-aa-spp-gate,
  energy-splitscreen-applyinfo-crash-fix, aa-ev-range-encoding, …).

*(Access/boot/telemetry topics are intentionally out of scope here.)*
