# Inster payload stick — how to use it

Everything is **RAM-only**: unplug the stick or reboot (ignition cycle) and the car is stock again.
Keep the **ignition ON** while using anything; ignition off puts the head unit to sleep ~3 min later.

## Builds
This stick carries either the **full** build (everything, the maintainer's car) or the **release** build **NDG** (start-up
Confirm, Android Auto, hub with the dash pages; for other Inster owners). `ndg-build.conf` on the stick says which;
hub › Info › "This stick" shows it. What is in which: `builds/README.md`.

## What you can reach, and how

| Feature | How to get there | Status |
|---|---|---|
| **NDG hub** (home-screen pages) | Plug in → **Settings** (category grid) → **NDG** tile | Sidebar: **Drive** (Battery, Speed, ADAS, Climate) · **Phone** (Android Auto) · **Tweaks** · **Data** (CAN Explorer, Telemetry: full) · **Tools** (Tools, CAN TX test: full, Payloads, Wi-Fi/SSH: full, Info). Which pages exist = the build (`builds/README.md`). |
| Battery / Power page | Hub → Battery | Live kW (+draw / −regen), climate/A-C/PTC, battery heater (+ preconditioning idle/armed/heating), 12 V/electronics, SoC, range, charge info, **Energy since ignition** (Driving/Climate/Electronics/Battery care, like the car's Energy screen). All decoded from CAN by `ndg_canrx` (receive-only), read directly every 0.5 s. "unchanged N min" = the car has not sent a new value (can0 only sends on change). Drive-confirmed. |
| Speed page | Hub → Speed | Speed from can1 0x4F1 (10 Hz, = cluster within 0.3 km/h; falls back to can0 0x56E), odometer, speed-limit sign, wheel speeds, outside temp. Drive-confirmed. |
| **Tweaks** | Hub → Tweaks | Startup notice auto-Confirm (both builds), "Show CAN IDs and sources on the dashboards" (`UI_SHOW_CAN_IDS`, live), SINON row hide/show (full only, **persistent**). |
| **Tools** | Hub → Tools | Troubleshooting: Reload NDG, Restart projection, Reload home screen. Full build: a **DEBUG** group (Full recon, Telemetry check, CAN recording, Screen recording). |
| **Battery preconditioning** (full + release) | Hub → PHONE → **Preconditioning** → Start | Tells the car an ultra-fast charger is ahead (default 15 km in 15 min) like the factory navigation, counting down, so the battery warms for fast charging. Runs while driving; Stop / zero / unplug = the factory cancel. Plan: 5-30 min, Auto/5-50 km, AC/DC/ultra. Live battery state, temperatures, heater, pump. Needs the car's battery-conditioning setting on. Host-tested; not yet run on the car. `modules/precond/README.md` |
| **N Sound** (full) | Hub → DRIVE → **N Sound** | A virtual engine (8 engines) played through the media audio, following speed, torque, accelerator, brake and the regen paddles (left = downshift). Start / Stop / Demo 40 s / Test tone, engine, volume, crackle, gearbox/paddle toggles; auto-start at plug off by default. Sound only, RAM-only. Host-tested; **audio path on the car not yet checked** (try Test tone first). `modules/n-sound/README.md` |
| **Payloads page** | Hub → Tools → **Payloads** | Only YOUR scripts: drop `*.sh` into `payloads/` on the stick with a `# MENU-TITLE:` and `# MENU-DESC:` header; they appear within 30 s and run as root in the background (output `logs/<time>/u_<file>.log`). Module scripts are run by their own pages and are not listed. |
| Live kW split-screen graph (full) | bound at plug; **Settings › Theme/Layout › Split screen › Compass** | Reads the car's live power model. |
| **Android Auto page** | Hub → **Android Auto** | One place for wireless AA (Start / Stop / start automatically at plug), EV range in Maps (on/off), display size (160 / 200 / 240 dpi) and, coming, turn-by-turn on the cluster. Choices are saved on the stick in `ndg-settings.conf` (defaults: wireless auto-start off, EV model on, 240 dpi) and applied at every plug; effects are RAM-only. |
| **Wireless AA self-test** | Parked, ignition on, **no phone**, over SSH: `sh payloads/android-auto/wireless.sh` | ~1 min. PASS = `factory AA TcpServer opened :5288` in `logs/<ts>/android-auto.wireless-<hhmmss>/log.txt`. |
| **Wireless AA** | Parked, phone **BT-paired** → Hub › Android Auto › Start now (or `AA_WIRELESS_AUTO=1`) → open AA on the phone | Hotspot + factory AA server; Stop / unplug = stop. |
| AA: EV range in Google Maps (`85`) | Tap **before** the phone connects (then `77`) | On-car: injected + hooks installed; not yet exercised (needs a working AA session). |
| **Reload home screen** | Hub › Tools — use when Settings has no NDG tile | Restarts only the home-screen app via the car's own launcher (screen blinks ~5–10 s). : the app id now comes from the running app's `APPID` environment (on the car `/log_data/AppLauncher.log` does not exist, which made it refuse with rc=5). |
| ~~Revert features~~ | removed | No page depended on it; unplug or a restart reverts everything. |
| SSH dev shell (developer tool) | With Developer tools + "Start SSH at plug" on, when the car reaches a network listed in `ndg-private.conf` on the stick → `ssh root@<address from that file>` | Working. No `ndg-private.conf` = no home Wi-Fi/SSH. |
| Wi-Fi switch (developer tool) | Hub › Wi-Fi / SSH › Switch: *Home Wi-Fi + SSH* ends wireless Android Auto / CarPlay and joins the home Wi-Fi from `ndg-private.conf` (same client as at plug); *Android Auto hotspot* goes back. No reboot. | New (ported from Oldcustard's Wi-Fi switch); not yet run on the car. |
| Second Wi-Fi link (developer tool, experiment) | Switch › *Second link*, or `WIFI_DUAL=1` for every wireless AA start: wlan1 joins the home Wi-Fi next to the hotspot, so SSH works while Android Auto runs | Off by default: worked once on an IONIQ 6, and its channel changes dropped Android Auto on a drive. Not yet run on the Inster. |
| Recon (developer tool) | Tap *Full recon*, or `RECON_AUTO=1` → `logs/<time>_recon/` | Working. |
| Nav → cluster / HUD DLT dump (developer tool) | Tools › Debug › Probes › *Nav → cluster / HUD*, after a drive guided by the car's own navigation → `logs/<time>/recon.dlt-cluster-hud-*/` | New (Oldcustard's HUD investigation); scrubbed in nav mode. |
| **System logs** (for bug reports) | NDG Settings › System logs › "Capture system logs at start-up" (`SYSLOG_CAPTURE=1`, off by default), or "Capture now" | 5 min in the background from plug → `logs/<time>/system/` (`SUMMARY.txt` first): vendor app restarts / crashes with who restarted them, dmesg, the car's DLT log (filtered), new crash files. Read-only, scrubbed, ≤ 20 MB. Host-tested; not yet run on the car. `modules/syslog/README.md` |

## Results on the stick
- `logs/<date-time>/` — one folder per plug (`logs/boot<N>_up<s>s/` if the car clock was not set yet at boot; never reused).
- `logs/<time>/session.log` — everything `payload.sh` did; `runner.log` — every hub tap + its result; `<script>.log` its output.
- `logs/<time>/<module>.<action>-<hhmmss>/log.txt` — a button run's own log (a run with no plug session: `logs/<time>-<module>.<action>/`).
- `recordings/can/<time>/can_all.log` — every CAN bus (receive-only). Developer tools + `CAN_RECORD=1`, or CAN Explorer › Recording › Start.
  Analyse on the server with `ndg_canrx --replay`.
- `recordings/screen/<time>/` — screen video (`rec_*.mkv`) and snapshots.
- Everything above is scrubbed while it is written (MACs, network / phone names, serials, the CAN identifier frames,
  Android Auto street text; activation / provisioning files are never copied). `LOG_RAW=1` keeps raw identifiers for
  your own debugging. Details: `docs/PRIVACY.md`.

## Over SSH (instead of the menu)
The stick is `noexec`, so use `sh`: `cd /media/usb/1/*/payloads && sh ./android-auto/wireless.sh`.
The recon modules aren't on the stick any more (they're all inside `payload.sh`); the source is in
`dev/tooling/modules/recon/` if you want to re-run one by hand.

See `DEV-GUIDE.md` for how it's built and `MANIFEST.md` for every file.

## Private file (full build only): `ndg-private.conf`
Home Wi-Fi networks (`WIFI0/1/2_SSID`, `_PSK`, `_IP`, `_GW`), `HOME_PEERS`, `STATIC_IP/GW`, `EGRESS`, `SSH_PUBKEY`. In the
stick root, put there by hand (template `tooling/private/ndg-private.conf`; no build copies it). KEY=value, read with sed,
never executed. Also on the stick: `.ndg_aa_psk` = the wireless-AA hotspot password (random, made at first plug; the phone
gets it over Bluetooth). Put the old fixed password in it to keep using that one.

## Settings on the stick (`ndg-settings.conf`)
Your choices persist **on the USB stick**, never on the car: `ndg-settings.conf` in the stick root (created from
`ndg-settings.default.conf` on first plug), read at every plug. Effects stay RAM-only; a boot without the stick is factory.
- Format: `KEY=digits` per line, `#` comments. Never executed as shell; any upper-case key is read and **kept**, so other modules
  (e.g. wireless CarPlay, `CP_*`) can add their own keys without touching NDG.
- Edited from the hub (Android Auto page → tap 62 saves to the stick), or by hand on a computer. Hub › Tools ›
  "Reload NDG" (tap 64) re-reads it without unplugging.
- The defaults file `ndg-settings.default.conf` is generated per build from `modules/MODULES.conf` (`key =` lines);
  `# [choices]` in it = what the hub offers. `CAN_RECORD` (full 1, release 0), `UI_SHOW_CAN_IDS` (full 1, release 0).
- `AA_NOTICE_SKIP` (0; 1 = skip AA's first-use notice in RAM) and `AA_AUTO_OPEN` (0; 1 = bring AA to the front when the phone
  connects if it doesn't by itself): both off by default, TBD whether needed; both builds.
- Full build only (cluster turn-by-turn): `AA_TBT_LIST` (1 = also send the factory TBT list frames 0x507/0x3CA + its name
  text, item 1 only from Android Auto (the phone sends one step), items 1-3 from CarPlay; 0 = off), `AA_TBT_LIST_WAYPOINTS` (0 default; 1 = items 2/3 of that list show the
  next stops still ahead on the Android Auto route, from the phone's per-stop distances: 72 stop, 6D charging stop, 71 the
  destination, each distance from the item before; a stop not beyond the next turn is skipped; no stops from the phone =
  item 1 only; the turn frames, bar, lanes and street text are unchanged; hub: AA page, cluster card, "Show upcoming stops in
  the cluster's turn list"; CarPlay keeps its own steps; 3D-High as one 0x63E under the THEORY opt-ins), `AA_TBT_ARRIVAL` (1 = the
  factory arrival icon 71 for the destination step; 0 = no arrow for it), `CP_CLUSTER_TBT` (UNTESTED, needs `TRY_UNTESTED=1`
  too: 1 = CarPlay's Apple Maps guidance on the cluster through CANService, the same frames and rules as Android Auto), `AA_TBT_LANES` (1 = the phone's lane guidance on the cluster's lane
  strip, TP 0x4E1 + 0x4CF + the lane point in 0x123; icons reverse-engineered, verify on the car; 0 = off), `AA_TBT_ROUNDABOUT` (1 = factory roundabout icon on the cluster when the phone gives
  the exit angle; 0 = clear the arrow at roundabouts as before), `AA_TBT_REFRESH_S` (fallback keep-alive, used only when the
  HU CAN-TX listener is not running: N = re-send every N s; with the listener running, frames go on change like the factory nav and
  are re-sent when another app overwrites them), `AA_TBT_APPNAVI` (1 = the factory navigation's own cluster byte layout; 0 = the
  older layout from the first drive).
  `AA_NAV_MODE` (the "Android Auto connection" card; 2 = latest, the default): the AA protocol version the receiver asks the
  phone for (RAM-only one byte in the AA library, wired + wireless). `0` stock (factory 1.5); `1` = 1.6 (rich guidance:
  destination distance/ETA, lanes, waypoints — feeds the cluster destination page and Maps → charger preconditioning); `2` =
  latest, the newest the phone knows (6.2), which also unlocks parked video apps such as YouTube (the phone must allow it; at
  this mode the message types the car's 1.5 receiver cannot handle are logged as `UNHANDLED` in aa_nav.log and discarded
  instead of ending the session). Applies from the next phone connection. `AA_NAV_DUMP` (4000 = newer guidance messages
  logged decoded to aa_nav.log; 0 = off). `AA_NAV_VER=M.m` (developer) pins a specific version above 1.7 at mode 2.
- Current keys: `AA_WIRELESS_AUTO` (0; 1 = AA starts at plug, first thing), `AA_EV_MODEL` (1), `AA_DPI` (240; any 120-320 via
  the AA page presets + −/+), `AA_CLUSTER_TBT` (0), `AA_PRECOND` (0 off / 1 AA destination looks like a charger / 2 any AA
  destination: Maps → battery preconditioning while driving), `AA_PRECOND_CONN` (3 ultra-fast DC; 2 DC; 1 AC),
  `AA_NAV_MODE` (2 = latest, the default; 0 stock 1.5 / 1 = 1.6 rich guidance / 2 latest 6.2 + parked video),
  `RECON_AUTO` (0: heavy recon only via tap 69 "Full recon"; 1 = at every plug as before),
  `TELEMETRY_AUTO` (0: telemetry check on demand only), `SCREEN_INTERVAL` (3 s),
  `SCREEN_SKIP_AA` (0), reserved `CP_WIRELESS_AUTO`, `CP_DPI`.
  `AA_EV_CAP_WH` (0 = auto: the car's BMS value, else cars.json's default variant, else 49 kWh; or a battery size in Wh for the Maps EV model; the size picks the car's variant),
  `BAT_PSRC` (Battery page gauge: 0 auto = pack, else motor labelled "motor only"; 1 pack only; 2 motor). Both on the
  Android Auto page.
- Battery preconditioning (both builds): `PRECOND_MIN` (15; 5,10,15,20,30), `PRECOND_KM` (0 = same as the minutes; 5-50),
  `PRECOND_CONN` (3 ultra; 2 DC; 1 AC).
- N Sound (full build): `NSOUND_AUTO` (0), `NSOUND_PROFILE` (0-7), `NSOUND_VOL` (50, 10-100 %; 75 = the old 100), `NSOUND_POPS` (1; 0 off, 2 wild),
  `NSOUND_SHIFTS` (1), `NSOUND_PADDLE` (1), `NSOUND_FLY` (2; 1 light, 3 heavy), `NSOUND_SILENCE` (0; 1 = Sounds of Nature silent while N Sound plays: pick it as the media source so the head unit opens its audio output with no music playing), `NSOUND_IDLE_S` (20 s, 0 = never), `NSOUND_MAXKMH` (0 = no limit), `NSOUND_DEV`
  (0 main_mixer, 1 media_mixer). Applied live (the synth re-reads them every 1 s).
- Reading it from another module: `sed -n 's/^CP_DPI=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf` (RAM copy made at plug).
