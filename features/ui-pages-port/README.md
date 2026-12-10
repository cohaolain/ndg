# UI pages port — Fidel10 HomeScreen pages → our gui=1 AppHomeScreen hub, RAM-only

**Status: 🧪 VM-validated end-to-end (inster-ax, fresh boot): Settings-grid tile, all 7 hub pages
(Battery/Power, Speed, Climate, Wi-Fi/SSH, Tweaks, Payloads, Info) render inside AppHomeScreen; vendor `AppPHEVModel` +
`appClimateModel` + `AppHomeModel` bind (AppNModeModel is absent on the Inster); hub tap → runner ran `99-revert-all`;
hub "Open Settings › General" → General (itemID 518) → AppSetup "NDG Payloads" menu intact; re-run (replug) re-binds
cleanly; unplug teardown leaves 0 mounts and stock vendor files. Two cosmetic fixes (Climate 255 sentinel → "--",
Wi-Fi scan header position) made after the pass, not re-screenshotted. On-car: pending.**

## What it is
An **"NDG ▶"** button in the top-right of the vendor **Settings** category grid (AppHomeScreen,
`qml_new2.0/HomeScreen/Screen_HomeScreen_Submenu_Setup.qml`). It opens a full-screen hub *inside AppHomeScreen*:

| Page | Source of data | Actions |
|---|---|---|
| Battery / Power | vendor `AppPHEVModel` (SoC, DTE, `pwrInstantDrivingKw`, battery/heat/climate/electrics W, charge targets/times) + rolling kW graph; calls `setPowerConsumptionTimer(true/false)` like the vendor screen | none |
| Speed | `AppNModeModel.curVehicleSpeed` if present (it is **missing** in the Inster's AppHomeScreen engine) + MICOM `NotifySpeedValueEvent` raw bytes via the runner (decode unverified) | none |
| Climate | vendor `appClimateModel` read-only (set temps, ambient, blower, auto) + climate kW | none (never `setCANValueControl`) |
| Wi-Fi / SSH | runner JSON: wlan0 IP/SSID/BSSID, dropbear, last cached `iw scan dump` (no new scan) | none |
| Tweaks | — | RAM-only actions via the tap channel (65 split-screen graph, 99 revert); Fidel10's CAN-TX / persistent tweaks listed as INFO with the reason |
| Payloads | runner JSON `MENU` (from payload headers) | runs payloads via the **same** `/tmp/.ndg_tap` channel; button **"Open Settings › General › NDG Payloads"** |
| Info | which vendor models resolve, runner status, uptime | none |

## How (RAM-only)
`payload.sh` section 0 (`HOMEHUB_TRY=1`): copy the pristine grid file, insert `homescreen-pages/hs_tile_inject.qml`
(~45 lines: tile + `Loader` + a `Connections`) **before the root's closing brace**, `mount --bind` that ONE file over the
vendor file, record it in `/tmp/.ndg_menu.state`. Pages live in `/tmp/.ndg_hs/` and load through the `Loader`, so a page
bug = Loader error text, not a broken grid. **AppHomeScreen is not restarted** — the grid re-reads its QML each time
Settings opens (verified in the VM). The AppSetup payload menu (Settings › General › "NDG Payloads ▶", FG/523) is
**untouched** and still set up first; both share the runner + tap channel.

Teardown: `menu_down` (re-run / replug) and both unplug watchdogs unmount everything in `/tmp/.ndg_menu.state`
(AppSetup dir bind, AppHomeScreen grid file, tap tmpfs), kill the runner + the speed `dbus-monitor`; the menu
watchdog also deletes `/tmp/.ndg_hs` (an already-open grid's tile then just fails to load).

## Learnings
- busybox awk: `getline < variable` silently produces nothing → use a literal path (same as the AppSetup inject).
- `AppPHEVModel` values in the VM are vendor "invalid" sentinels (−1 SoC/targets) → shown as "--".
- Qt caches compiled pages per URL for the life of AppHomeScreen: editing a page mid-session needs a new
  AppHomeScreen (fresh on every car boot, so irrelevant on-car).
- VM input: the usb-tablet→evbridge path scrambles coordinates (and live-stream VNC clicks share it). Drive the VM
  by writing `click X Y` / `pdrag X1 Y1 X2 Y2` to `/tmp/weston-vm-input` instead.

Evidence: `tooling/evidence/VALIDATED-homescreen-hub-*.png`.

## On-car (first real run)
- ✅ After an ignition cycle with the stick in: NDG tile in the Settings grid; Battery/Power shows real SoC 20 %, range 61 km,
  climate 0.8 kW, electrics 0.3 kW, charge targets 100/90 %; Climate shows live appClimateModel values. Info: AppPHEVModel,
  appClimateModel, AppHomeModel ok; AppNModeModel missing (as expected on Inster).
- ⚠ First plug (HU already running, Settings already opened): **no tile**. AppHomeScreen caches the grid QML component after first
  use, so a later bind isn't seen until AppHomeScreen restarts. Works when payload.sh runs at boot. (Option later: one guarded
  AppHomeScreen restart after binding.)
- ❌ Runner never ran on the car ("Daemon JSON: no data", "no runner"): payload.sh executed `$HERE/ndg_runner.sh` directly and
  **the stick is mounted noexec on the car** (the VM harness used a tmpfs "stick", which allows exec — it hid this). Fixed:
  `sh "$HERE/ndg_runner.sh"`. Same root cause as the AA tap that never fired.
- ❌ Settings payload menu "Live power panel → OPEN" did nothing: EVT 487 (e-manual slot) doesn't exist on this trim. Row now
  just points to the hub's Battery/Power page.
