# homescreen-pages — the NDG hub (tile in Settings + live pages)

**What you see:** Settings shows an extra **NDG** tile (top right). It opens a full-screen hub with a grouped,
scrollable sidebar: **Drive** (Battery/Power, Speed/Chassis, ADAS, Climate), **Phone** (Android Auto, experimental CarPlay), **Data** (CAN
Explorer, Telemetry), **Tools** (Tools, CAN TX test, Payloads, Wi-Fi/SSH, Info), **NDG Settings**, with Close pinned at the bottom.
**Which pages and cards exist is decided by the build**: the hub reads `ndg_nav.json`, generated from
`../MODULES.conf`; pages hold slots (`NdgSlot`: tweaks-startup, tweaks-system, tools, debug, settings, aa) filled with
per-module card files. Labels: `hub.debug` (setting `UI_SHOW_CAN_IDS`, NDG Settings) + `NdgText.js clean()`. See
`../../builds/README.md`.

| | | |
|---|---|---|
| ![Battery](img/battery.jpg) | ![Speed](img/speed.jpg) | ![ADAS](img/adas.jpg) |
| ![Climate](img/climate.jpg) | ![Android Auto](img/aa.jpg) | ![CAN Explorer](img/canexplorer.jpg) |
| ![Telemetry](img/telemetry.jpg) | ![Tools](img/tweaks.jpg) | ![CAN TX](img/cantx.jpg) |
| ![Payloads](img/payloads.jpg) | ![Wi-Fi/SSH](img/wifi.jpg) | ![Info](img/info.jpg) |

**CarPlay** (`NdgCarPlay.qml`) is immediately after Android Auto. It has an independent wireless auto-start toggle,
Start/Stop actions, live worker state, and shared AP channel/hidden-name settings. It starts only the in-memory CarPlay
worker when requested; the worker, shared AP lifecycle, and `iap2bt` binary are packaged in the CarPlay-enabled build.
The transport and media audio remain experimental until validated on the car.

*(VM screenshots: VM data is a replayed CAN capture.)*

## How it works
- **One vendor file is touched:** `AppHomeScreen/qml_new2.0/HomeScreen/Screen_HomeScreen_Submenu_Setup.qml` (the
  Settings category grid). `payload.sh` copies it to `/tmp/.ndg_hs/`, appends the tile + a `Loader` (from
  `hs_tile_inject.qml`), and bind-mounts the copy over the original. The pages (`Ndg*.qml`) are loaded from
  `/tmp/.ndg_hs/`, so they can be refreshed without restarting anything ("Reload NDG").
- **Data in:** pages read tmpfs JSON with `XMLHttpRequest(file://)` (Qt 5.4 allows local reads):
  `/tmp/.ndg_ui.json` (runner: menu, RUNNING, live EV values), `/tmp/.ndg_can.json` (ndg_canrx decoded values, 250 ms),
  `/tmp/.ndg_fast.json` (100 ms speed/ADAS feed), `/tmp/.ndg_canall.json` (explorer), `/tmp/.ndg_settings.conf`,
  per-feature status files.
- **Actions out:** a button **reads** `/tmp/.ndg_tap/<script>`. The runner watches atime (strictatime tmpfs) and runs
  that script in the background. Settings: read `/tmp/.ndg_tap/aa/<KEY>_<value>`, then the settings-apply script.
  AppHomeScreen never writes anything.
- Components: `NdgCard` (`help:` = "i" chip in the header with the long explanation), `NdgRow` (never overflows: the
  value elides; `prov:` = amber `?` chip, `detail:` = neutral "i" chip with the raw text behind a human value),
  `NdgProv` (the chip; `glyph: "?"` amber / `"i"` neutral), `NdgScrollHint` (put next to a Flickable/ListView:
  scrollbar + edge fades + a "More below" pill that scrolls), `NdgActionPill` (runner-tap pill with a spinner),
  `NdgToggle`, `NdgGauge`, `NdgSpark`, `NdgTabRow`, `NdgStatusFooter`.

## Pages: Android Auto, ADAS, Speed, Tools (ui-pages, night)
Rules for these pages: nothing leaves its card on 1920x720 (labels/values elide, long help text sits behind the card's
"i" chip); a page that scrolls shows a scrollbar, a bottom fade and a "More below" pill; status lines are human words,
with the script / CANService text one tap away behind an "i" chip.
- **Android Auto** (`NdgAA.qml`, ![](img/aa.jpg) / scrolled ![](img/aa_scrolled.jpg) / "i" tip ![](img/aa_tip.jpg)): six cards in two columns.
  *Wireless Android Auto* (Off / Starting… / Waiting for the phone / Phone connected / Couldn't start; Start now, Stop,
  start-automatically toggle `AA_WIRELESS_AUTO`, and two experimental workarounds, OFF by default and TBD whether needed: "Skip the first-use notice" `AA_NOTICE_SKIP` and "Bring Android Auto to the front on connect" `AA_AUTO_OPEN`). *Turn-by-turn on the cluster* (`AA_CLUSTER_TBT`; Off / Starts at the
  next plug-in / Waiting for Android Auto / Waiting for guidance / Guidance found, starting… / Showing on the cluster /
  Paused: a CAN TX test is sending / Not running; rows Next turn, Street, Destination). *Battery preconditioning from
  Google Maps* (`AA_PRECOND` Off / Chargers / Any destination; Off / Waiting for guidance / Destination isn't a charger /
  Battery warming for the charger / Cancelled). *EV range in Google Maps* (`AA_EV_MODEL`). *Display size* (`AA_DPI`
  presets + − / + stepper 120-320). *Applying changes* (`AA_AUTO_RECONNECT`). Settings: read
  `/tmp/.ndg_tap/aa/<KEY>_<v>`, then tap the settings-apply script (unchanged). Cards sit in a 2-column Grid: the cluster
  and preconditioning cards hide when `hub.feat("aa-cluster-tbt")` is false (release build without CAN TX) and the
  grid closes the gap.
- **ADAS** (`NdgAdas.qml`, ![](img/adas.jpg)): the animated car now steers the right way. `steer` (can1 0x2B0
  SAS_Angle) is **+ = left**, checked on the evening drive: with |steer| > 60° the right-rear wheel is faster
  (a left turn) whenever steer > 0 (201 samples, mean +1.35 km/h) and slower whenever steer < 0 (381 samples, −1.62).
  QML rotation is clockwise-positive, so the car and its front wheels rotate by −angle (the old `+steer/15` turned the
  car right on a left turn). Steering text reads "12° L". History and All-signals lists have scroll hints.
- **Speed** (`NdgSpeed.qml`, ![](img/speed.jpg)): wheel/steering diagram was already correct (`rotation: -steer`,
  front wheels `-steer/ratio`); unchanged apart from rows that now elide.
- **Tools** (now `NdgTools.qml`; `NdgTweaks.qml` is the new Tweaks page; sidebar entry "Tools", ![](img/tweaks.jpg)): grouped
  TROUBLESHOOTING (Reload NDG, Restart projection, Reload home screen), RECORDING (CAN recording Pause/Resume, Screen
  recording Video / Snapshots), STARTUP (press the safety notice's Confirm automatically, `STARTUP_CONFIRM`). Every
  tile/card/section shows only when its script is on the stick (it is in the runner's MENU), and the recording cards
  also need the build feature (`hub.feat("can-explorer")` / `hub.feat("screen")`, keys in `MODULES.conf`), so a release
  build shows only what it carries. Removed: the "New can1 power sources" toggle, the "Live kW graph in split-screen" card and the
  "Re-bind widget" button.

## Race / limits
- AppHomeScreen builds the Settings grid **once, on first open**. If Settings was opened before the bind (late plug),
  the tile is missing until AppHomeScreen restarts: hub › Tools › "Reload home screen".
- AppHomeScreen **caches** compiled pages per file URL: a changed page shows after "Reload home screen", not just
  "Reload NDG", once it has been opened.
- Car JS runs in the interpreter (`QV4_FORCE_INTERPRETER=1`): keep per-tick work small. `Item.top` is FINAL; don't
  declare a `top` property (that broke the ADAS page once).

## Persistence
RAM only: tmpfs + one bind mount. Unplug → the menu watchdog unbinds and deletes `/tmp/.ndg_hs`.
