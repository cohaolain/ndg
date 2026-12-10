# What NDG changes on the car — by strand, when, and the races

Everything is RAM-only (tmpfs, bind mounts over read-only files, process memory, iptables, runtime systemd masks)
except the SINON row (`modules/sinon-entry`, explicitly allowed). Unplug runs the watchdogs; a start-up without the stick
= factory. "Auto" = started by `payload.sh` at plug; "tap" = only from the hub. Which strands ship in which build
(NDG full / NDG release): `modules/MODULES.conf`, table in `builds/README.md`.

## Inventory

| Strand | Target (vendor thing we change) | Mechanism | When | Race (what must happen first) |
|---|---|---|---|---|
| Startup notice | AppStandbyClock Confirm screens (6 QML files) | bind-mount modified copies (auto-press Timer) | auto, **first step** (`STARTUP_CONFIRM=1`) | bind before the notice is first drawn; loses if SINON starts late |
| Hub | AppHomeScreen `Screen_HomeScreen_Submenu_Setup.qml` (Settings grid) of the GUI tree the car runs (`-gui:1` qml_new2.0, `-gui:3` qml_eco3.0, `-gui:2` qml_genesis; all three if AppHomeScreen is not up yet) | bind-mount copy + tile/Loader; pages from `/tmp/.ndg_hs` | auto, **second step** | bind before Settings is **first opened** after the home screen starts; else tile missing until "Reload home screen" |
| ~~Old payload menu~~ | ~~AppSetup `qml_new2.0/` (whole tree)~~ | **removed (both builds)**: no tree copy, no AppSetup kill | – | – |
| Split-screen kW (full only) | Compass widget screen (gui=1) | bind-mount our panel | auto, with the hub bind | bind before Compass is first shown in split-screen |
| Wireless AA | AppProjection (native helper, DPI), vbtd (SPP bridge), wlan0 (AP), iptables, supplicantmanager (masked) | ptrace dlopen ×2, wpa_supplicant AP, firewall | auto if `AA_WIRELESS_AUTO=1`, else tap | AppProjection must be up (76 waits); must own wlan0 (home Wi-Fi skipped) |
| AA DPI | AppProjection `getTargetDensity` immediate | in-memory patch via the native helper | with wireless AA | before the phone connects (density sent at connection) |
| EV model | AppProjection / libreceiver-lib (5 GOT/vtable slots) | ptrace dlopen `ev_aa_model.so` | auto (`AA_EV_MODEL=1`) | before the phone connects (sensor list once per connection): **wired AA at start-up can win** |
| Cluster TBT + Maps precond (full only) | AppProjection (nav endpoint) + CAN TX via MICOM D-Bus | ptrace dlopen `aa_nav.so` + `CANService nav-follow` | auto if `AA_CLUSTER_TBT=1` or `AA_PRECOND=1/2` | before the phone connects (same as EV model) |
| CAN TX hand tests (full only) | MICOM `SetCANMicomRecv` | `CANService` (allowlist, parked interlock) | tap | none (parked, explicit) |
| CAN RX + recording | none (read-only sockets) | `ndg_canrx` | auto, both builds; recording on in full, off in release (`CAN_RECORD`) | none |
| HU CAN-TX eavesdrop (module can-explorer: full + release) | system D-Bus policy (RAM-only: a root-only, listen-only rule for SetCANMicomRecv / SetCANTPMicomRecv / SetCANFixedMicomRecv / SetBCANMicomRecv / SetCCANMicomRecv loaded via ReloadConfig, the bound system.conf copy unmounted at once) | `dbus-monitor` eavesdrop -> `NET_<ts>/hu_can_tx.log` | auto | policy stays until reboot or the next bus reload |
| Battery preconditioning mode (module precond: full + release) | MICOM `SetCANMicomRecv` 0x227 + 0x558 | `CANService precond-timer` (explicit Start tap, Inster/2D, fresh data, cap 60 min, vendor cancel at end/Stop/unplug) | tap (PHONE › Preconditioning) | none |
| Home Wi-Fi + SSH (full only; networks/key from `ndg-private.conf` on the stick) | wlan0, supplicantmanager (masked), `/etc/shells` (bind), root home (bind), iptables | wpa_supplicant client, dropbear | auto unless AA auto-start | ~50 s when home Wi-Fi isn't in range (no longer blocks anything after it) |
| Battery preconditioning (both builds) | MICOM `SetCANMicomRecv` 0x227 + 0x558 (the factory nav frames) | `CANService precond-timer` (TIMER interlock: fresh data + Inster; moving allowed) | tap (45 start / re-target, 46 stop) | none; the car's battery-conditioning setting must be on |
| N Sound (full) | nothing of the vendor's: our own synth + `aplay` into the media dmix (`main_mixer`, hw:0,2) | `/tmp/.ndg_nsound_bin/ndg_nsound \| aplay` (reads the CAN fast feed) | tap, or auto if `NSOUND_AUTO=1` | needs the audio stack (waits ≤ 120 s for mediamanager + card) and `ndg_canrx` (silent until the feed is live) |
| Screen video | weston (frame hook) | ptrace dlopen `ndg_wrec.so` + gst encoder | tap | none |
| Screen snapshots | none (vendor screenshooter) | `weston-screenshooter` | tap | none |
| Projection / home-screen restarts | AppProjection / AppHomeScreen | vendor ApplicationLauncher D-Bus terminate+launch | tap | unloads our AppProjection helpers (63 re-arms them) |
| Sources | our own decoder config | `/tmp/.ndg_src.conf` written at every plug (can1 permanent; the switch taps are gone) | auto | none |
| SINON row | `Q_AppSettingSysInfoVersion.qml` (**persistent**) | text edit, `/` remounted rw briefly | tap | none |

## The races, ranked by annoyance
1. **Hub tile missing** (Settings opened before the bind). * night:* fixed by order: the hub bind is now
   the second step (right after the startup notice) and the AppSetup menu is gone. Was: after the CAN section + the
   AppSetup menu (~40 s after start).
   *Fix options:* (a) bind the hub **first** (it is a one-file copy, < 1 s). (b) Drop or shrink the old AppSetup menu:
   per-file binds instead of copying the whole tree, or retire it now that the hub has a Payloads page.
   (c) Detect-and-recover: we can't see whether the grid was already built, so the button stays manual.
2. **Wired AA at start-up** (EV model / TBT need to be in before the phone's service discovery). The phone on USB can
   connect within seconds of AppProjection starting.
   *Fix options:* inject as soon as AppProjection appears (poll every 0.5 s, not 2 s). If the phone was already
   connected when we armed, do one automatic projection reconnect (setting, default off: it blanks AA for a few
   seconds).
3. **Startup notice** must be bound before it is drawn. The new uptime stamps will show the margin.
4. **Split-screen widget** if Compass was visible before the bind; re-bind button exists.

## General approach (proposal)
- **Order by deadline:** cheap binds with a "before first show" deadline first (notice, hub, widget), then injections
  with a "before phone connects" deadline, then everything else in the background. No blocking step before these.
- **Verify, then recover:** each patch writes a one-line status (armed / too late / failed) to the session log and
  the hub (`/tmp/.ndg_status/<strand>`). Recovery is the smallest restart that fixes it, offered as a button, and
  automatic only where it is invisible.
- **Measure:** `payload.sh` now writes `@ <uptime> <step>` stamps. `analysis/payload_timeline.py NET_x/session.log`
  prints the table, including how long after boot SINON started us.

## late: HU CAN-TX capture (full build)
`payload.sh` loads a root-only D-Bus **eavesdrop** rule for `com.lge.car.micom.can` `SetCANMicomRecv` /
`SetCANTPMicomRecv` into the running system bus: a /tmp copy of `system.conf` is bind-mounted over the read-only file,
the bus reloads its config, the mount is removed at once. Listen-only (nothing is sent), RAM only: the rule stays loaded
until reboot. Why: dbus 1.8.20 has no BecomeMonitor and the stock policy silently dropped every copy, so `hu_can_tx.log`
never captured the car's own nav/precond frames.
