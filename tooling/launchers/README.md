# Launchers: starting NDG from other jailbreaks

NDG's entry point is `payload.sh` at the stick root. **SINON** (revised-updater `S5W_L` cars) and its sister project
**ERIS** (legacy-updater cars, same author) both run `payload.sh` from the stick root directly, so neither needs a bridge
file. Two older legacy-updater jailbreaks, **SCOURGE** and **usb2root**, start scripts differently; the files here bridge
them. NDG records which launcher started it (`LAUNCHER=` in `/tmp/.ndg_car.conf`, `launcher:` in `session.log`) and hides
SINON-only tweaks when SINON is not installed. SINON and ERIS set no launcher env var, so NDG detects them by their
install footprint (`/etc/systemd/system/{sinon,eris}.service` or `/app/share/{sinon,eris}/…`); SCOURGE and usb2root set
`NDG_LAUNCHER` from the bridge files below.

## Get the files
See [Download NDG](../../README.md#download-ndg) for the latest main build link, tagged release location, and access notes.

For SINON, ERIS and SCOURGE, extract the build archive contents to the USB stick root. usb2root uses the helper in `launchers/` as an input when building its own `VarUpgrade`; it is not installed by extracting the NDG archive. A future tagged release will contain the same stick files as the Actions artifact.

| Jailbreak | For which head units (their own docs) | What it runs | NDG file | Status with NDG |
|---|---|---|---|---|
| SINON | revised-updater `S5W_L` (tested: Inster, 260128) | `payload.sh` (stick root), at boot / plug | – | the reference launcher, used on the car |
| ERIS | legacy-updater `S5W_L`, SINON's sister project (ERIS: Ioniq 5 260128 confirmed, 260820 in VM) | `payload.sh` (stick root), at boot / (re)mount | – | runs our entry point directly like SINON; never run on a car by us |
| SCOURGE | older legacy-updater alternative; Ioniq 5 260128 validated (initial root needs a Pi in USB-gadget mode); EV6 260128 work in progress | `run_stuff.sh` (stick root), early boot, once per boot per content (md5-gated), **synchronously** | `run_stuff.sh` (shipped at the stick root) | contract checked against SCOURGE's loader source; never run on a car |
| usb2root | older legacy-updater alternative; Ioniq 5 260128; the exploit ERIS is built on; its `TER` VarUpgrade path is absent on revised-updater units | your `poc.sh` `payload()`, encrypted into `VarUpgrade`, when the stick is plugged in | `launchers/usb2root-payload.sh` (paste into `payload()`) | checked against usb2root's `poc.sh`; never run on a car |

## Notes per launcher
- **SINON:** put the extracted stick layout on the USB drive SINON watches. It runs root-level `payload.sh` at boot and on plug-in.
- **ERIS:** install ERIS per its own wiki, then put the extracted stick layout on the drive. Its runtime (`eris.service` →
  `/app/share/eris/eris`) runs root-level `payload.sh` from the stick root at boot and whenever the stick is (re)mounted,
  one script at a time, detached. It passes no arguments and sets no env var (so NDG falls back to footprint detection and
  reports `launcher: eris`); it does not read `run_stuff.sh` or `launchers/usb2root-payload.sh`. A `recover.sh` at the root
  would take precedence in the first 30 s of boot, but NDG ships none. ERIS writes its own `ERIS.log` to the stick root.
- **SCOURGE:** put the extracted stick layout on its USB drive. Root-level `run_stuff.sh` is included and launches `payload.sh` using SCOURGE's loader contract.
- **usb2root:** from the extracted layout, use `launchers/usb2root-payload.sh`; copy its `ndg_start()` body into `payload()` in usb2root's `poc.sh`, then create and place usb2root's `VarUpgrade` as its own README describes. Keep the NDG files, including `payload.sh`, at the USB root.
- **SCOURGE** runs `run_stuff.sh` in the foreground and logs its output to `/rw_data`, so NDG's launcher returns at once
  and starts NDG detached. At early boot SCOURGE may find the stick before the car has mounted it: it mounts it itself
  (`/run/initial_root_usb`) and unmounts it when `run_stuff.sh` returns, and its md5 gate will not run us again from the
  car's mount. The launcher then waits (detached, up to 6 min) for the car to mount the same stick (same `NDG_VER`) and
  starts NDG from there; the start-up notice may already be up by then. SCOURGE ships its own disclaimer auto-accept
  and Wi-Fi/SSH packages: if those are installed, leave NDG's start-up confirm and SSH off to avoid two of each.
- **usb2root** runs on plug-in, from the car's own mount, so the start-up notice may already be up. Its bootstrap copies
  `poc.sh` to `/rw_data/om/boot.sh` (usb2root's design, not NDG's); NDG itself writes nothing persistent.
  usb2root plugs in after the head unit is up, and Settings may already have been opened that boot. AppHomeScreen
  caches the Settings grid on first open; on the eco3.0 QML tree (Ioniq 5) a grid cached before the bind is never
  re-read, so the NDG tile stays hidden until AppHomeScreen restarts. `ndg_start()` therefore waits for the hub bind
  and then runs NDG's `reload-homescreen.sh` once per boot, **only while parked** (gear P, speed < 1 km/h from NDG's
  own can-rx feed; skipped if the car is moving or the feed is unavailable, so the 5-10 s screen restart never happens
  while driving). Tested on Ioniq 5 EU `260128`: no tile after the grid was opened before the bind, tile after the
  reload; tile without reload on a fresh boot where Settings was not opened before plug-in.
  ERIS is preferred for these cars going forward (it needs no reload), and this step may change to reload only when the
  tile is really missing.

All four run NDG as root with the same RAM-only behaviour.
