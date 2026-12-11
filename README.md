# NDG: open add-ons for Gen5W head units

Live battery, speed and climate dashboards, battery preconditioning, a virtual engine sound, wireless Android Auto work and
more for the Hyundai / Kia **Gen5W** infotainment unit (LG, `S5W_L`). Developed and tested on a **Hyundai Inster (EU, UNECE)**
on head-unit software **`260128`**.

![The NDG hub: Battery page](tooling/docs/img/battery.png)

- **Nothing proprietary in this repository.** No firmware, no vendor binaries, no vendor QML, no patched output. Where NDG
  changes the car's own software, the repository holds only the code that makes the change on the car, at run time, plus the
  addresses and byte patterns it checks first.
- **RAM-only.** Everything lives in the head unit's memory: tmpfs files, bind mounts over the read-only system, in-process
  patches. Switch the car off and on without the stick, and the head unit is stock again. (One opt-in exception, the
  SINON row edit, is marked below.)
- **Use at your own risk.** This modifies your own car's infotainment unit. It is not affiliated with Hyundai, Kia or LG.

## Contents
- [Screenshots](#screenshots)
- [Features and car support](#features-and-car-support)
- [What is on by default, and the developer tools](#what-is-on-by-default-and-the-developer-tools)
- [Requirements and firmware](#requirements-and-firmware)
- [Getting NDG started: launchers](#getting-ndg-started-launchers) (SINON, SCOURGE, usb2root; other mods on the car)
- [Install, use, remove](#install-use-remove)
- [Other Gen5W cars](#other-gen5w-cars)
- [How it works without shipping vendor files](#how-it-works-without-shipping-vendor-files)
- [Building from source](#building-from-source)
- [Research and documentation](#research-and-documentation)
- [Credits](#credits) · [Licence](#licence)

## Screenshots
Taken in the development VM (the car's real 260128 user space, software rendering, CAN data replayed from a real drive).
These are not synthetic telemetry. Exact odometer readings are omitted from the published Speed screenshot and drive notes;
other displayed telemetry remains example data from the replay.

| | |
|---|---|
| ![Settings tile](tooling/docs/img/settings-grid-with-tile.png) The **NDG** tile in the car's Settings | ![Battery](tooling/docs/img/battery.png) **Battery / Power**: SoC, live kW, thermal, power split, energy |
| ![Speed](tooling/docs/img/speed.png) **Speed / Chassis**: wheel speeds, steering, g-force | ![ADAS](tooling/docs/img/adas.png) **ADAS**: what the driver-assist systems report |
| ![Climate](tooling/docs/img/climate.png) **Climate**: heat pump / PTC, battery heater and chiller, coolant loop | ![N Sound](tooling/docs/img/nsound.png) **N Sound**: virtual engine sound from speed, torque and the regen paddles |
| ![Android Auto](tooling/docs/img/aa.png) **Android Auto**: wireless AA (in progress), display density, cluster turn-by-turn, Maps preconditioning, EV data to Maps | ![Preconditioning](tooling/docs/img/precond.png) **Battery preconditioning** for fast charging, counting down |
| ![Tweaks](tooling/docs/img/tweaks.png) **Tweaks**: start-up notice, SINON row | ![CAN Explorer](tooling/docs/img/canexplorer.png) **CAN Explorer** (receive-only) |
| ![Telemetry](tooling/docs/img/telemetry.png) **Telemetry** (developer tool): what the car can upload, and does it mention these tools? | ![Tools](tooling/docs/img/tools.png) **Tools**: reloads and probes |
| ![CAN TX test](tooling/docs/img/cantx.png) **CAN TX test** (developer tool, parked only, allow-list) | ![Wi-Fi / SSH](tooling/docs/img/wifi.png) **Wi-Fi / SSH** (developer tool) |
| ![Payloads](tooling/docs/img/payloads.png) **Payloads**: your own scripts from the stick | ![Info](tooling/docs/img/info.png) **Info**: car, software, build |
| ![Untested guard](tooling/docs/img/guard-untested-kona.png) On another car (here: Kona Electric), **untested** pages open behind a warning | ![Theory](tooling/docs/img/guard-theory-ioniq5.png) On 3D-High cars (here: Ioniq 5) **CAN transmit is theory**: a second opt-in |

`tooling/docs/shoot-pages.sh` regenerates these from the VM.

## Features and car support
Status is measured on the Inster. The three car columns say how each feature is rated on each kind of Gen5W car:

- ✅ **tested** on that car;
- 🟢 **expected**: same firmware binaries and self-checking, but not tried there;
- 🟡 **untested (opt-in)**: shown with an "untested" tag; the page opens behind a warning and runs only after **Try it anyway**
  (saved per stick, switch off in NDG Settings);
- 🧪 **theory (2 opt-ins)**: built from reverse engineering only and never tried on any car. It runs only after
  **Allow theory**, which sets `TRY_UNTESTED=1` and `TRY_3D_CAN=1`. This applies to the CAN transmit features on 3D-High
  cars ([`features/can-tx/3D-HIGH-TX.md`](features/can-tx/3D-HIGH-TX.md));
- 🔒 **locked**: shown for reference, always refused.

CAN transmit (cluster turn-by-turn, preconditioning) on another car:

- **2D and 3D-Low cars** (Kona, Niro, Soul, …) use the same messages as the Inster. The head unit's own navigation sends
  one set for both. These are untested and run after **Try it anyway**.
- **3D-High cars** (Ioniq 5/6, EV6) get the frames translated to the IDs and layouts the head unit's own navigation uses
  there. That is **theory**.

Either way, every frame is logged to the stick, and the transmitter (`CANService`) enforces all of this itself.

The Maps EV model sends the battery size read from the car's own battery-management message when it can. The Inster's
**charging curve is sent only on an Inster**: on other cars Maps shows the charge time as unknown rather than wrong.

<!-- SUPPORT_TABLE:BEGIN -->
| Feature | What it does | Status on the Inster | Developer tool | Inster | Kona / Niro / Soul / Ioniq Electric (NEW GUI) | Ioniq 5 / Ioniq 6 / EV6 (ECO 3.0) | On an untested car |
|---|---|---|:-:|:-:|:-:|:-:|---|
| `core` | start-up script, settings, tap runner, reload / revert tools | ✅ works on the car |  | ✅ tested | 🟢 expected | 🟢 expected | start-up script, settings and tap runner: plain shell, nothing car-specific |
| `startup-confirm` | presses the start-up safety notice's Confirm as soon as the car enables it | ✅ works on the car (timing-dependent) |  | ✅ tested | 🟢 expected | 🟢 expected | the notice screen exists in every GUI tree; if the bind is late, the notice simply stays until you press it |
| `hub` | NDG tile in Settings + the hub (Tweaks, Tools, Info) | ✅ works on the car |  | ✅ tested | 🟢 expected | 🟡 untested (opt-in) | the Settings tile is injected into the GUI tree the car runs; ECO 3.0 (E-GMP) is untested: no tile = nothing changed |
| `can-rx` | receive-only CAN decoder for the dash pages (Inster decodes) | ✅ drive-confirmed |  | ✅ tested | 🟢 expected | 🟢 expected | receive-only; it detects the CAN family (2D / 3D-Low / 3D-High) itself |
| `dash` | dash pages: Battery, Speed, ADAS, Climate (Inster decodes; on other cars shown behind an "untested" warning) | ✅ drive-confirmed (Battery, Speed, Climate); ADAS partly decoded |  | ✅ tested | 🟡 untested (opt-in) | 🟡 untested (opt-in) | decoded with the vendor's own decoders for the car's CAN family (2D, 3D-Low, 3D-High); only the Inster's are confirmed on a car, so values may be blank or wrong (display only, nothing is sent). No charge-curve reference for other cars |
| `n-sound` | N Sound: a virtual engine sound (8 engines) that follows speed, torque, pedal, brake and the regen paddles, through the media audio | 🧪 heard on the car; the "over any source" audio mode is unverified |  | ✅ tested | 🟡 untested (opt-in) | 🟡 untested (opt-in) | follows the Inster's CAN decodes; elsewhere it is likely silent or wrong; demo and test tone work anywhere |
| `android-auto` | wireless Android Auto via the car's own receiver, display size (DPI), re-arm + restart projection, Android Auto page | 🧪 in progress: the phone joins the hotspot; the hand-over to projection is not finished (wired AA is the vendor's own) |  | ✅ tested | 🟢 expected | 🟢 expected | in-process hooks check every landmark of the 260128 binaries before patching and refuse on any mismatch |
| `ev-model` | EV range + charging model for Google Maps (Inster only) | 🧪 injects on the car; not yet exercised (needs an Android Auto session) |  | ✅ tested | 🟡 untested (opt-in) | 🟡 untested (opt-in) | battery size from the car's own BMS message when we can read it (else the Inster's 49 kWh; EV_AA_CAPACITY_WH overrides). No charging curve is sent for other cars (Maps shows charge time as unknown); mass and consumption are the Inster's estimates |
| `aa-cluster-tbt` | CAN TX: Android Auto turn-by-turn on the cluster + Google Maps -> battery preconditioning | 🧪 driven on the car once: arrows, distances, bar and street names shown; lane guidance not built |  | ✅ tested | 🟡 untested (opt-in) | 🧪 theory (2 opt-ins) | CAN transmit of the cluster / preconditioning frames. Other 2D and 3D-Low cars: the same messages as the Inster (AppNavi uses one set for both), untested. 3D-High (E-GMP): THEORY, the frames are translated to the IDs and layouts the head unit's own navigation uses there (0x4CC, 0x640, 0x4E8, TP 0x6E7, 0x0C7, 0x4ED), never tried on any car |
| `precond` | Battery preconditioning: tells the car a fast charger is ahead (as its own navigation does) and counts down, so the battery warms for fast charging (Inster) | ✅ works on the car (battery armed in ~7 s, heater ~1 min later) |  | ✅ tested | 🟡 untested (opt-in) | 🧪 theory (2 opt-ins) | CAN transmit, the head unit's own navigation preconditioning messages (Inster 0x227/0x558). Other 2D/3D-Low cars: same messages, untested (they may not warm the battery; thresholds and charge curve are the Inster's). 3D-High (E-GMP): THEORY, translated to 0x0C7/0x4ED as the head unit's own navigation sends them there (and as Fidel10/WiCAN start conditioning on an Ioniq 5), never tried by us |
| `can-tx` | approved CAN transmit (allowlist, interlocks, logging) + CAN TX test page | ✅ hand tests on the car (parked) | 🔧 Debug | ✅ tested | 🟡 untested (opt-in) | 🧪 theory (2 opt-ins) | CAN transmit test page: untested on other 2D/3D-Low cars; on 3D-High the frames are translated (THEORY, never tried); the parked check reads the Inster's speed/brake messages, so on other cars it may refuse |
| `can-explorer` | CAN Explorer page, recording pause/resume, HU CAN-TX eavesdrop log | ✅ works on the car |  | ✅ tested | 🟢 expected | 🟢 expected | receive-only; the labels are the Inster's best guesses |
| `power-widget` | live kW graph in the Compass split-screen slot (dev) | 🧪 developer widget | 🔧 Debug | ✅ tested | 🟡 untested (opt-in) | 🔒 locked (3D CAN) | binds the NEW GUI Compass split-screen widget; ECO 3.0 cars have a different widget file |
| `screen` | screen video + snapshots to the stick | 🧪 VM-tested; on-car pending | 🔧 Debug | ✅ tested | 🟢 expected | 🟢 expected | vendor screenshooter + a weston frame hook; same on every car |
| `recon` | heavy recon (tap), telemetry check (60 s after plug) + Telemetry page | ✅ works on the car | 🔧 Debug | ✅ tested | 🟢 expected | 🟢 expected | read-only scans of logs and system state |
| `sinon-entry` | hide/show the SINON row in Software Information (persistent, allowed) | 📐 built; persistent change (the original is saved on the stick) |  | ✅ tested | 🟢 expected | 🟢 expected | edits the Software Information screen in every GUI tree; only useful where SINON is installed |
| `ssh` | home Wi-Fi + SSH (needs ndg-private.conf on the stick) + Wi-Fi/SSH page | ✅ works on the car | 🔧 Debug | ✅ tested | 🟢 expected | 🟢 expected | Wi-Fi client + dropbear; cars without UNECE run the vendor Wi-Fi daemon, which is paused while it runs |
| `pcap` | Wi-Fi packet capture to the stick (with ssh) | ✅ works on the car | 🔧 Debug | ✅ tested | 🟢 expected | 🟢 expected | tcpdump on the Wi-Fi link |
| `user-scripts` | Payloads page: the user's own scripts from payloads/ on the stick, run on demand | ✅ works |  | ✅ tested | ✅ tested | ✅ tested | your own scripts: whatever they do |
| `devdocs` | developer docs on the stick | – | 🔧 Debug | ✅ tested | ✅ tested | ✅ tested | documentation only |
| `carplay` | wireless CarPlay via the factory receiver and shared projection hotspot | 📐 LIVI iAP2 worker + shared RAM AP and vbtd FIFO bridge integrated; on-car test pending |  | 🟢 expected | 🟢 expected | 🟢 expected | experimental; requires Wi-Fi and the validated vbtd-51 firmware fingerprint |
<!-- SUPPORT_TABLE:END -->

The table is generated from `tooling/modules/MODULES.conf` (`python3 tooling/builds/ndgbuild.py support-table`); the
same lines are written to the stick and applied per car at start-up (`payloads/_support.sh`).

## What is on by default, and the developer tools
There is **one build**. Everything RAM-only that an owner would want is on. Anything that transmits on CAN, changes a
setting of the car, or is meant for development is off until you switch it on.

| | Default | Where to switch it |
|---|---|---|
| Dashboards (Battery, Speed, ADAS, Climate), CAN Explorer, start-up notice, Settings tile | on | – |
| N Sound, wireless Android Auto, wireless CarPlay at plug | off | their pages |
| EV model for Maps | on | Android Auto page |
| Cluster turn-by-turn from Android Auto, Maps → preconditioning, manual preconditioning | off | Android Auto page, Preconditioning page |
| CAN recording to the stick | off | `CAN_RECORD=1` |
| Untested features on another car / 3D-High theory | off | the warning on each page, NDG Settings › Untested features |
| **Developer tools**: CAN TX test page, **Telemetry page + scan**, full recon, Wi-Fi + **SSH**, screen video/snapshots, packet capture, split-screen kW widget | **off (hidden)** | NDG Settings › **Developer tools** (one switch; pages appear at once, plug-time parts from the next plug) |
| SSH | **off** | needs Developer tools **and** "Start SSH at plug" **and** your own `ndg-private.conf` on the stick |
| SINON row hide/show (**persistent**, original saved on the stick) | on tap only | Tweaks |

The Telemetry page's notes on what the head unit can upload and how it leaves the car are in
[`tooling/modules/recon/README.md`](tooling/modules/recon/README.md) ("Upload paths"). Private markers for the scan (for
example, names of your own tools) go in `ndg-private.conf` as `TELEMETRY_MARKERS=KEY:word …`.

## Requirements and firmware
- A Gen5W `S5W_L` head unit on software **`260128`** (Settings › General › Software information shows
  `…S5W_L.001.001.260128`). This is the version NDG is built and tested against, and the one the launchers below need:
  - **Don't install the November 2026 update (`260820`)** if you are on 260128: it closes SINON's install path, and NDG's
  in-process patches (Android Auto, CarPlay bridge, EV model, turn-by-turn) are pinned to 260128's binaries. On another version they
    check their landmarks and switch themselves off; the rest of NDG is unaffected.
- **Root, via one of the launchers below.** NDG itself does not root the car: it is started by a jailbreak that runs a
  script from the USB stick as root.
- A USB stick (FAT32 or exFAT).

## Getting NDG started: launchers
NDG's entry point is `payload.sh` in the stick root. Which jailbreak you can use depends on your head unit's update path:
UNECE units (most cars homologated from 2024: Inster, Ioniq 6, Niro 25MY, …) use SINON; older non-UNECE units (Ioniq 5,
EV6, …) use SCOURGE or usb2root. Check yours with the [Gen5W Quick Check](https://gen5w-check.jailbreak.guide/).
Each jailbreak is a separate project with its own risks and instructions; follow theirs, and use the steps below only for
the NDG part. NDG records which one started it (`launcher:` in `logs/<time>/session.log`).

### Download NDG

- **Latest build from `main` (updated after each successful main build):** open the [main-branch build runs](https://github.com/cohaolain/ndg/actions/workflows/build.yml?query=branch%3Amain), select the newest successful run, then download **`ndg-stick`** under **Artifacts**. GitHub downloads it as a zip containing the ready-to-copy stick layout. Sign in with an account that can access this repository; Actions artifacts are temporary and can expire.
- **Tagged release:** when one is published, its `NDG-<version>.zip` asset will be listed on [Releases](https://github.com/cohaolain/ndg/releases). A release is a versioned snapshot and does not change with ordinary pushes to `main`.

For SINON and SCOURGE, extract the chosen build zip's contents into the USB stick's root, preserving the folder layout. SINON runs `payload.sh`; SCOURGE also uses the included root-level `run_stuff.sh`. For usb2root, the build supplies the `launchers/usb2root-payload.sh` helper, but you must paste its `ndg_start()` body into usb2root's `poc.sh` and build its `VarUpgrade`; see the instructions below. A future tagged release will carry the same launcher files as the Actions artifact.

### SINON (UNECE units) · tested
[SINON](https://gitlab.com/lu.cy/sinon) on an Inster (EU, 260128) is the only combination tested on a car.
1. Install SINON on the head unit by following the [SINON wiki](https://gitlab.com/lu.cy/sinon/-/wikis/home).
2. Download the latest successful `ndg-stick` artifact as described above, or use a tagged `NDG-<version>.zip` if one is published, then unzip its contents into the root of the stick SINON runs from (so `payload.sh` sits in the root).
3. Plug it in with the car on, or leave it in: SINON runs `payload.sh` at start-up and when the stick is plugged in.
4. Optional: NDG Settings › Tweaks can hide the SINON row in Software information (the one persistent change; the
   original is saved on the stick, and "show it again" puts it back).

### SCOURGE (non-UNECE units, e.g. Ioniq 5 260128) · untested with NDG
[SCOURGE](https://github.com/nickles-lee/hkg_SCOURGE) is validated by its authors on the Ioniq 5 (260128). The first root
needs a Raspberry Pi in USB-gadget mode; see its README.
1. Root the car with SCOURGE as its README describes.
2. Download the latest successful `ndg-stick` artifact as described above, or use a tagged `NDG-<version>.zip` if one is
   published, and unzip its contents into the stick root. It contains `run_stuff.sh`, the file SCOURGE runs, which starts
   `payload.sh`.
3. Plug it in. SCOURGE runs `run_stuff.sh` once per boot (and again only when its content changes); if it finds the
   stick before the car has mounted it, NDG starts as soon as the car mounts it, so the start-up notice may already be up.
4. If you use SCOURGE's own disclaimer auto-accept or Wi-Fi/SSH packages, leave NDG's start-up confirm and SSH off.

### usb2root (non-UNECE units, e.g. Ioniq 5 260128) · untested with NDG
[usb2root](https://github.com/CloudPapi/gen5w-s5w_l-usb2root) runs a script you build into a `VarUpgrade` file when the
stick is plugged in. Its author tested it on an Ioniq 5 (260128); its update path does not exist on UNECE units.
1. Download the latest successful `ndg-stick` artifact as described above, or use a tagged `NDG-<version>.zip` if one is
   published. Copy the body of `ndg_start()` from `launchers/usb2root-payload.sh` in the downloaded archive into the
   `payload()` function of usb2root's `poc.sh`, and build `VarUpgrade` with usb2root's `encrypt_ter.py`.
2. Put `VarUpgrade` in the root of the NDG stick, next to `payload.sh`.
3. Plug it in (usb2root's README describes the engineering-menu step if it does not start by itself). NDG starts on
   plug-in, so the start-up notice may already be up. usb2root itself copies its script to `/rw_data/om` (its own
   design); NDG writes nothing persistent.

More detail per launcher: [`tooling/launchers/README.md`](tooling/launchers/README.md).

### Other modifications already on the car
NDG changes things only in RAM and checks what it patches first, but a **persistent** modification made by something else
can still get in its way, or NDG in its way:
- **Wireless CarPlay / wireless Android Auto mods** (patched `vbtd`, `iap2bt`, a hotspot or `:5288` listener of their
  own): NDG's Android Auto hooks check the exact bytes of the vendor binaries and refuse on a patched one, and two
  hotspots / AA receivers on `wlan0` will fight. Use one or the other.
- **Replaced home-screen or Settings QML** (other UI tweaks written to `/app`): NDG injects its tile into the file the car
  runs; if that file's structure changed, the tile is skipped (`session.log` says so).
- **Wi-Fi / SSH packages** (SCOURGE's, Fidel10-style installers): both sides take over `wlan0` and `wpa_supplicant`. Keep
  NDG's SSH off if another package provides it.
- **Disclaimer auto-accept tweaks**: harmless twice, but pointless; switch one off.

If something misbehaves, the `session.log` of that plug says what NDG detected, did and refused.

## Install, use, remove
1. Download the [latest successful main build](https://github.com/cohaolain/ndg/actions/workflows/build.yml?query=branch%3Amain)
   (`ndg-stick` under **Artifacts**) or a tagged release if one is available on [Releases](https://github.com/cohaolain/ndg/releases),
   then follow the matching launcher instructions above. usb2root needs its helper copied into `poc.sh`; extracting the
   archive alone does not install it.
2. Plug it in with the car on (best: before starting the car).
3. Open **Settings** and tap the green **NDG ▶** tile (top right).
4. Remove: switch the car off and on **without the stick**: everything NDG did is gone. Pulling the stick while the car
   is on only stops logging and CAN transmit; the rest keeps running from RAM until the next restart.

Settings are saved on the stick (`ndg-settings.conf`). Output on the stick, in the build's folder:

- **`logs/<time>/`**: one folder per start. It holds `session.log` (what ran, what was refused, the detected car) and
  `runner.log` (the hub's button presses). Every button run gets its own sub-folder.
- **`recordings/can/<time>/`**: CAN recordings (developer tools).
- **`recordings/screen/<time>/`**: screen videos and snapshots (developer tools).

The stick's `README.txt` has the details.

## Other Gen5W cars
All Gen5W `S5W_L` cars run the same system image. The head unit learns which car it is in from its companion
microcontroller (MICOM). NDG reads the same thing: the MICOM car type from the kernel log, or the vehicle code from the
home screen's own launch arguments (`-pvv:0x55` = Inster), plus the GUI type (`-gui:1` NEW GUI, `-gui:3` ECO 3.0).

| Car | Code | GUI | What to expect |
|---|---|---|---|
| Inster | AX | NEW GUI | tested |
| Kona Electric (incl. facelift), Niro EV / 25MY, Soul EV, Ioniq Electric, e-Niro | OS, OSPE, SG2, SG2MY25, SK3, AEPE, DE | NEW GUI | hub, start-up notice and Android Auto expected to work; dashboards, N Sound, the EV model and CAN transmit (same messages as the Inster) untested, opt-in; battery size from the car when readable, no charging curve |
| Ioniq 5, Ioniq 6, EV6 | NE, CE, CV | ECO 3.0 | the hub is injected into the ECO 3.0 Settings grid (untested: if no tile appears, nothing was changed); dashboards from the vendor's 3D-High decoder, untested; CAN transmit = **theory** (translated frames, two opt-ins) |

What fails safely: anything receive-only (wrong or blank values), the hub tile (no tile), the in-process patches (they
refuse on any byte mismatch). CAN transmit is checked inside the transmitter (`CANService`), not only in the UI:

- Inster: car type AX on the 2D family.
- Other 2D / 3D-Low cars: the owner's `TRY_UNTESTED=1`.
- 3D-High cars: `TRY_UNTESTED=1` **and** `TRY_3D_CAN=1`.

Same allow-list, payload rules, rate limits and logging in every case.

If you try NDG on another car, the most useful report is the `session.log` from `logs/<time>/` on the stick (it records
the detected car, GUI and software version, and every refusal), plus what the pages showed. Check it for anything personal
before posting it.

## How it works without shipping vendor files
| Change | How it is made on the car | What the repository holds |
|---|---|---|
| NDG tile in Settings | at plug, `payload.sh` copies the vendor Settings-grid QML to tmpfs, inserts a 25-line block before the root's closing brace, checks the result and bind-mounts it over the read-only original | the 25-line block (`hs_tile_inject.qml`) and the script |
| Start-up notice | the same, with `sed`, for the notice screens of every GUI tree | the script |
| Hub pages | our own QML, loaded from tmpfs by the tile | our QML |
| Android Auto display density, wireless AA, EV model, cluster turn-by-turn | our libraries are loaded into the running projection app (`ptrace` + `dlopen`); before patching, each checks the exported symbols and the exact bytes at every address it touches, and refuses on any mismatch | C source with the addresses and expected bytes |
| CAN transmit | `CANService`, our program, asks the head unit's MICOM service to send one frame at a time; hard allow-list, vendor payload layouts only, interlocks, every frame logged to the stick | C source, host tests |
| CAN receive | read-only CAN sockets (audited at build: no write/send calls) | C source |

The full per-strand list, with the timing races, is [`tooling/PATCHES.md`](tooling/PATCHES.md).

## Building from source
```
sh third_party/build-all.sh                          # every binary, from source, into tooling/bin/ (needs docker)
python3 tooling/builds/ndgbuild.py zips dist         # NDG-<ver>.zip, checked (syntax, QML lint, personal data)
```
- Our tools are built in `debian:jessie` (the in-process libraries must load into the car's older glibc) or statically.
- dropbear (MIT), BusyBox (GPL-2.0) and tcpdump/libpcap (BSD) are built from their upstream release tarballs
  (`third_party/`); dropbear gets one documented patch. Releases include the BusyBox source.
- `.github/workflows/build.yml` builds on every push to `main` and attaches an `ndg-stick` download to each successful
  run. Tagged releases also publish the versioned zip and BusyBox source.
- Host tests (`tooling/modules/*/test*.sh`) replay a CAN capture from a real car, which is not published.
- This repository is the working folder itself; `.gitignore` keeps private, vendor-derived and built files out, and
  `tooling/public/check_public.py` (also the pre-commit hook: `tooling/public/install-hooks.sh`) refuses a commit that
  contains a binary, a private value or a forbidden string, including text readable in screenshots.

## Research and documentation
- [`tooling/DEV-GUIDE.md`](tooling/DEV-GUIDE.md): platform, the RAM-only model, the QML injection, the live-data daemon, the VM.
- [`tooling/builds/README.md`](tooling/builds/README.md): modules, builds, settings keys.
- [`features/`](features/INDEX.md): one folder per feature with its reverse-engineering notes (CAN decode and inventory,
  preconditioning, cluster messages, Android Auto, EV model, N Mode).
- [`hidden-widgets/`](hidden-widgets/README.md): per-car segmentation of the shared image, hidden split-screen widgets.
- [`features/can-tx/3D-HIGH-TX.md`](features/can-tx/3D-HIGH-TX.md): how the 3D-High transmit theory was derived.

## Credits

This project stands on the shoulders of several excellent open-source projects and
reverse-engineering efforts. The links below are attribution and research references,
not endorsements or claims of affiliation.

### Launchers and related tools

- [SINON](https://gitlab.com/lu.cy/sinon) — launcher and payload ideas (lu.cy).
- [SCOURGE](https://github.com/nickles-lee/hkg_SCOURGE) — launcher and platform tooling (nickles-lee).
- [usb2root](https://github.com/CloudPapi/gen5w-s5w_l-usb2root) — USB workflow reference (CloudPapi).

### Gen5W research and protocol references

- [gen5w_l-s5w_l](https://github.com/MurzzZ/gen5w_l-s5w_l) — native wireless Android Auto research (MurzzZ).
- [ioniq5-gen5w-car-tweaks](https://github.com/Fidel10/ioniq5-gen5w-car-tweaks) — transport and EV-data research (Fidel10).
- [ioniq6-carplay](https://github.com/LocalPaperAI/ioniq6-carplay) — sibling-platform CarPlay research (LocalPaperAI).
- [ioniq-5-Reverse-Engineering](https://github.com/JaredReabow/ioniq-5-Reverse-Engineering) — VM and reverse-engineering tooling (JaredReabow).
- [opendbc](https://github.com/commaai/opendbc) — public CAN signal references (commaai).
- [HMG-API](https://github.com/Open-HMG/HMG-API) — Android Auto EV-model research (Open-HMG).

### Bundled third-party components

The bundled [BusyBox](third_party/), Dropbear, and tcpdump/libpcap components retain
their upstream licences. Their notices and source references are kept under
[`third_party/`](third_party/); they are not relicensed by NDG.

## Licence
NDG source is licensed under the [GNU General Public License, version 3 or later](LICENSE.md).
Third-party components retain their own licences as described above.
