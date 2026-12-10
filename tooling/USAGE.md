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
| **Wireless AA self-test** | Parked, ignition on, **no phone**, over SSH: `sh payloads/android-auto/wireless.sh` | ~1 min. PASS = `factory AA TcpServer opened :5288` in `RESULT_76-*/log.txt`. |
| **Wireless AA** | Parked, phone **BT-paired** → Hub › Android Auto › Start now (or `AA_WIRELESS_AUTO=1`) → open AA on the phone | Hotspot + factory AA server; Stop / unplug = stop. |
| AA: EV range in Google Maps (`85`) | Tap **before** the phone connects (then `77`) | On-car: injected + hooks installed; not yet exercised (needs a working AA session). |
| **Reload home screen** | Hub › Tools — use when Settings has no NDG tile | Restarts only the home-screen app via the car's own launcher (screen blinks ~5–10 s). : the app id now comes from the running app's `APPID` environment (on the car `/log_data/AppLauncher.log` does not exist, which made it refuse with rc=5). |
| ~~Revert features~~ | removed | No page depended on it; unplug or a restart reverts everything. |
| SSH dev shell (developer tool) | With Developer tools + "Start SSH at plug" on, when the car reaches a network listed in `ndg-private.conf` on the stick → `ssh root@<address from that file>` | Working. No `ndg-private.conf` = no home Wi-Fi/SSH. |
| Recon (developer tool) | Tap *Full recon*, or `RECON_AUTO=1` → `logs/<time>_recon/` | Working. |

## Results on the stick
- `logs/<date-time>/` — one folder per plug (`logs/boot<N>_up<s>s/` if the car clock was not set yet at boot; never reused).
- `logs/<time>/session.log` — everything `payload.sh` did; `runner.log` — every hub tap + its result; `<script>.log` its output.
- `logs/<time>/<module>.<action>-<hhmmss>/log.txt` — a button run's own log (a run with no plug session: `logs/<time>-<module>.<action>/`).
- `recordings/can/<time>/can_all.log` — every CAN bus (receive-only). Developer tools + `CAN_RECORD=1`, or CAN Explorer › Recording › Start.
  Analyse on the server with `ndg_canrx --replay`.
- `recordings/screen/<time>/` — screen video (`rec_*.mkv`) and snapshots.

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
- Full build only (cluster turn-by-turn): `AA_TBT_ROUNDABOUT` (1 = factory roundabout icon on the cluster when the phone gives
  the exit angle; 0 = clear the arrow at roundabouts as before), `AA_TBT_REFRESH_S` (0 = send cluster frames only on change,
  like the factory nav; N = also re-send every N s, a test aid if the cluster drops the arrow while nothing changes).
  `AA_NAV_AAP16` (1 = ask the phone for AA protocol 1.6, RAM-only one byte in the AA library, so it sends destination
  distance/ETA, lanes, waypoints; 0 = factory 1.5), `AA_NAV_DUMP` (4000 = newer guidance messages logged decoded to aa_nav.log; 0 = off).
- Current keys: `AA_WIRELESS_AUTO` (0; 1 = AA starts at plug, first thing), `AA_EV_MODEL` (1), `AA_DPI` (240; any 120-320 via
  the AA page presets + −/+), `AA_CLUSTER_TBT` (0), `AA_PRECOND` (0 off / 1 AA destination looks like a charger / 2 any AA
  destination: Maps → battery preconditioning while driving), `AA_PRECOND_CONN` (3 ultra-fast DC; 2 DC; 1 AC),
  `RECON_AUTO` (0: heavy recon only via tap 69 "Full recon"; 1 = at every plug as before), `SCREEN_INTERVAL` (3 s),
  `SCREEN_SKIP_AA` (0), reserved `CP_WIRELESS_AUTO`, `CP_DPI`.
- Battery preconditioning (both builds): `PRECOND_MIN` (15; 5,10,15,20,30), `PRECOND_KM` (0 = same as the minutes; 5-50),
  `PRECOND_CONN` (3 ultra; 2 DC; 1 AC).
- N Sound (full build): `NSOUND_AUTO` (0), `NSOUND_PROFILE` (0-7), `NSOUND_VOL` (50, 10-100 %), `NSOUND_POPS` (1; 0 off, 2 wild),
  `NSOUND_SHIFTS` (1), `NSOUND_PADDLE` (1), `NSOUND_FLY` (2; 1 light, 3 heavy), `NSOUND_SON` (1 = Sounds of Nature silent while N Sound plays: pick it as the media source so the head unit opens its audio output), `NSOUND_IDLE_S` (20 s, 0 = never), `NSOUND_MAXKMH` (0 = no limit), `NSOUND_DEV`
  (0 main_mixer, 1 media_mixer). Applied live (the synth re-reads them every 1 s).
- Reading it from another module: `sed -n 's/^CP_DPI=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf` (RAM copy made at plug).
