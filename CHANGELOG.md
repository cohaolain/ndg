# Changelog

Releases are git tags `vYYYY.MM.DD` (a second release on one day: `vYYYY.MM.DD.2`). A build shows its version on the
hub's Info page and in `session.log`: the tag, plus the commits since it and the commit hash when it is not a release
(`v2026.12.12-59-ge1f99d0`), plus `-dirty` when it was built from uncommitted changes. How to cut a release:
[`tooling/builds/README.md`](tooling/builds/README.md).

## Unreleased (since v2026.12.18)

### Highlights

- **Video apps while parked over Android Auto (YouTube), on by default.** A new "Android Auto connection" card picks the
  protocol the car asks your phone for: Stock (1.5), 1.6 (nav info for the cluster + charger preconditioning), or Latest
  (6.2) — which unlocks parked video when your phone allows it. Confirmed on the Inster.
- **Wi-Fi / SSH** joins networks without a fixed address on cars whose busybox has no DHCP client (**cheesedasher**)
- **E-GMP:** wheel speeds from 0x0A2, so N Sound and the Speed page follow the car without lag (**cheesedasher**)
- **E-GMP (IONIQ 5/6, EV6) cluster turn-by-turn and preconditioning are now on by default** — no "Untested features"
  needed. These were reverse engineered and community-tested on an IONIQ 6 (**Oldcustard**) and an EV6 (**ultragain**,
  whose battery the preconditioning heated); NDG only sends the distance, minutes and connector, and the car decides
  whether to warm. The manual CAN test page still asks for the developer opt-ins.
- **Maps preconditioning** shows the charger's power and never warms for a charger under 50 kW
- **Wireless CarPlay** fixes from a Kia Sportage on 260319 (**mtp-24**)
- **Less tied to one firmware build.** The Bluetooth bridge now finds what it needs by symbol instead of fixed addresses
  (one build covers 260128 / 260319 / 260820), and the new **260820** image — shared by the Inster, Ioniq 5, Sportage and
  Kona — is recognised (**h7io** confirmed wireless AA on a Sportage; not tested on ours). And when a build isn't in the
  table at all, the Android Auto helper and the cluster muting now fall back on their own to a path that derives what they
  need at run time — automatic, no switch; it can only improve the chances of connecting, never make them worse.
- **Faster Wireless AA start:** NDG no longer waits on the USB stick while it starts or applies settings (up to 35 s each time)
- **Cluster turn-by-turn** shows the roundabout exit arrow that newer Google Maps sends (it showed no turn)
- **Stick inserted after start-up:** wireless AA no longer restarts itself once (about 45 s lost)
- **ERIS launcher:** legacy-updater cars (e.g. Ioniq 5) can now start NDG with [ERIS](https://gitlab.com/lu.cy/eris),
  SINON's sister project — just unzip onto the stick, same as SINON
- **Smoother wireless projection:** 80 MHz hotspot, video-tuned connection, one app restart for CarPlay + AA
  add-ons; CarPlay long-drive crash fixed (from **LocalPaperAI**'s addioCable)

### Details

#### New

- **Video apps while parked over Android Auto (YouTube), on by default** — a new **Android Auto connection** card on the
  Android Auto page, a three-way choice (`AA_NAV_MODE`), replacing the old developer "1.7 experiment" and "newest protocol"
  switches:
  - **Stock** — the factory protocol 1.5. No rich guidance (the cluster turn-by-turn and the Maps charger preconditioning
    have nothing to read at this setting).
  - **1.6** — asks the phone for protocol 1.6: destination distance / ETA, lanes and waypoints. This is what feeds the
    cluster turn-by-turn and Google Maps → battery preconditioning (charger detection).
  - **Latest** *(default)* — asks for the newest version the phone knows (6.2 as of Android Auto 18.2), which unlocks
    parked video apps such as YouTube. Your phone also has to allow it (Android Auto settings then show "Parked video
    playback available"). Confirmed on the Inster: 6.2 negotiated, session stable, YouTube usable while parked.

  The car's Android Auto receiver is Google's library version 1.5, which answers a message type it does not know with
  "unexpected message" — and the phone then ends the session. At Latest, NDG instead logs each such message (`UNHANDLED`
  lines in `aa_nav.log`: channel, type, length and the first few of each kind) and discards it, so the session survives;
  on the Inster the only message the 1.5 receiver could not handle was the phone's energy-forecast update, discarded with
  no ill effect. The version byte is RAM-only (wired and wireless) and is agreed when the phone connects, so a change
  applies from the next connection. If Android Auto will not start or misbehaves on your car/phone, drop back to 1.6 or
  Stock; Latest also adds some load while video plays. `AA_NAV_VER=M.m` (developer) pins a specific version above 1.7 at
  Latest, to find which step a phone breaks on.
- **N Sound brightness** (`NSOUND_BRIGHT`, N Sound page › Loudness and cruising; off by default, not yet heard on a car):
  the engine could sit at full level and still be quieter than music, because most of that level was in lows that door
  speakers and road noise hide. Brightness (Low / Medium / High) trims those lows and opens the exhaust so the level goes
  to the range that is heard: on the demo up to +4 dB at 400-1500 Hz and +11 dB at 1.5-5 kHz, at the same peak and with
  no more saturation. Engines only.
- **ERIS launcher support (legacy-updater `S5W_L` cars, untested on a car by us):** ERIS is SINON's sister project by the
  same author; its runtime runs `payload.sh` from the stick root as root at boot and on every (re)mount, so NDG runs on it
  exactly as under SINON with no extra files or build step. payload.sh now detects it (service / binary at
  `/etc/systemd/system/eris.service`, `/app/share/eris/eris`) and records `launcher: eris`; SCOURGE and usb2root are
  documented as older alternatives for the same cars (usb2root is the exploit ERIS builds on). Which jailbreak a unit
  needs follows its updater path (revised → SINON, legacy → ERIS) per the [Gen5W Quick Check](https://gen5w-check.jailbreak.guide/).
- **Cluster turn-by-turn in miles / yards on E-GMP (3D-High) cars (untested, off by default):** with `AA_TBT_UNITS` set
  to 0 or 2, when the phone's navigation shows imperial units,
  the far-turn distance and the destination distance go to the cluster in miles with a decimal (yards below about
  0.2 mi), using the unit encoding **thewillwilson** decoded from an IONIQ 5's own navigation in LocalPaperAI's
  **addioCable**. New setting `AA_TBT_UNITS` (1 always metric, the default; 0 follow the phone; 2 always imperial). The near-turn
  distance stays in metres (that frame has no unit field); 2D clusters (Inster) stay metric until their imperial code is
  known. Host-tested, not yet on a car.
- **One projection-app restart for CarPlay and Android Auto** (`CP_AA_PRELOAD`, default on; untested on a car): when
  CarPlay's audio shim restarts the projection app, the shim also loads the Android Auto helpers this plug needs
  (wireless start, EV model, cluster turn-by-turn) as soon as the app's receiver libraries are up. The start-up scripts
  wait for that and only arm them, instead of patching each one into the running app afterwards. Without the CarPlay
  shim nothing changes.
- **80 MHz projection hotspot** (`PROJ_AP_WIDE`, default on): the shared Android Auto / CarPlay hotspot asks for 802.11ac
  80 MHz instead of 20 MHz (about four times the link rate for the video); if the head unit does not bring it up that way
  it restarts at 20 MHz by itself. From addioCable.
- **Connection tuned for video** (`AA_NET_TUNE`, default on): a large receive buffer on Android Auto's video connection
  (set again if the head unit shrinks it), no send delay, quick acknowledgements and Wi-Fi video priority; the kernel's
  buffer limits raised to match, and the Wi-Fi chip's channel-interference hopping off (the hotspot's channel is fixed).
  From addioCable.
- **Charger power on the Android Auto and Preconditioning pages**: when Google Maps marks a stop as a charging station
  the pages show its power (for example "180 kW · 48 km · 45 min away"). A charger under 50 kW is never warmed for; the
  pages say "under 50 kW: not warmed".
- **Wireless Android Auto link fixes** (untested, off by default: needs "Untested features"; `AA_LINK_FIX=0` keeps them
  off). From addioCable, which found these on the same factory library; not seen on our car yet. The ping check uses
  the monotonic clock (a head-unit time correction of more than 3 s no longer ends a healthy session), its timeout is
  15 s instead of 3 s while the session is wireless, and the phone connection's receive timeout is 120 s instead of 5 s.
  Audio packets no longer wait for each acknowledgement one by one (window 1 -> 16; only where the factory value is
  found in place, and not on a cable session).
  The slots are found by name in the running library, so no firmware table is involved; the helper's log says what it
  armed.
- **Hotspot radio settings** (untested, off by default: needs "Untested features" and `AA_NET_TUNE` on). From addioCable:
  Wi-Fi Direct scanning off, U-APSD power save off, no off-channel scans while the hotspot runs, and on a European head
  unit on channels 149-161 a 40 MHz hotspot instead of 80 MHz (80 MHz there reaches into the 5.8 GHz road-toll band).
  The chip's settings are put back when the hotspot stops.
- **No Bluetooth search for an absent second phone during a wireless session** (untested, off by default: needs
  "Untested features"). From addioCable: the head unit's Bluetooth auto-connect is paused while a phone is connected
  over Wi-Fi and switched back on when the session is lost or ends.
- **Wireless Android Auto: faster start after boot.** The head unit's two cores are fully busy for minutes after boot,
  so the start's own steps ran several times slower than written. Now: the wait for a settled projection app counts real
  seconds (its "8 s" watch took 17 to 22 s on the car), a refused status query no longer waits out its 3 s limit, and the
  session-arming answer is polled four times a second. With the stick in at boot the helper is already inside the
  projection app when it first starts, so the settle watch is skipped altogether in that case. Untested, off by default (needs "Untested features";
  `AA_START_PRIO=0` keeps it off): the start runs at a higher priority (nice -10) until it listens for the phone.
- **One car file for Google Maps and Apple Maps** (the CarPlay side is untested, off by default: needs "Untested
  features"; `CP_EV=0` keeps it off). `tooling/modules/ev-model/cars.json` now also builds the CarPlay bridge's car table
  (`gen_cars.py` writes `cars_gen.rs` next to `cars_gen.h`). The bridge picks the car as the Android Auto model does
  (car type, else PVV, then the battery size setting) and gives Apple Maps that car's battery size, plug powers and DC
  charging curve, and the charge level from the car. Its consumption model stays the IONIQ 5 one unless the car's entry
  has the new optional `wh_per_km` (set for the Inster from its rated consumption: an estimate). Before, the bridge had
  one hard-coded IONIQ 5 77.4 kWh profile and sent no EV data at all.
- **The stick says when an update was cut short.** Each build lists its files (`ndg-files.lst`); at every plug NDG checks
  that they are all on the stick. If some are missing or empty (the stick was pulled before the copy finished),
  `session.log` gets one "STICK INCOMPLETE" line with the count and the first missing file, and the hub's Info page shows
  "UPDATE INCOMPLETE … install again" in the Build row. Modules used to fail one by one with unrelated-looking errors.
- **EV model: live values for Google Maps** (untested, off by default: needs "Untested features"; `AA_EV_LIVE=0` keeps
  them off). After addioCable. With the switch off the model sent is byte for byte the old one.
  - The measured outside and battery temperature and whether the climate is running; a value the car has not reported
    is left out instead of a fixed 15 °C.
  - The live auxiliary draw (cabin heating / A-C, 12 V electronics, battery heater), smoothed so short spikes do not
    cause reroutes. Works on the Inster and on E-GMP cars, from what the Battery page already decodes.
  - IONIQ 5: usable capacity follows the battery's state of health while the DC peak power stays. No state-of-health
    signal is known for the Inster, which keeps the capacity its BMS reports.
  - A car's own DC charging curve keeps its peak power when the capacity differs from the curve's pack.
- **IONIQ 5 Long Range 72.6 kWh variant** (community, unverified): 68.0 kWh usable, its own road load (a cold-weather
  blend with the live values above). Pick "Ioniq 5 Long Range (early, 72.6)" as the battery size.
- **CAN decode:** outside temperature on 3D-High cars (0x226, IONIQ 5 also 0x31C) and battery state of health on the
  IONIQ 5.
- **CarPlay fixes from addioCable** (CarPlay is untested on a car and stays behind "Untested features"):
  - Navigation prompts and alert chimes no longer play at double speed or crash the projection app mid-drive: mono
    prompt audio is converted to the stereo 48 kHz the car's device expects (`cpaac.noupmix` turns it off). No ALSA
    parameter call is hooked, so Android Auto audio is not touched.
  - Light / dark follows the car's own Day / Night theme, not the raw light sensor (`cpaac.theme`: vehicle, sensor,
    dark, light).
  - A dropped Wi-Fi session is forgotten before the head unit frees it, and the pairing session is kept alive while
    in use (two crash fixes).
  - Cluster directions: the turn the phone is counting down to is always the one shown, a "head to the route" step is
    skipped, and a new route leaves no steps of the old one behind. An iPhone set to miles is passed on as miles and
    yards, and the distance no longer drops out on updates that carry only metres.
  - Apple Maps EV routing: the charging model's energy scale always matches the battery size sent with it.
- **Android Auto start on firmware the table does not know** (automatic, no switch): when the native helper does not
  recognise the `AppProjection` build, it now falls back on its own — it finds what the wireless start needs at run time
  (the controller from its type information, the start slot by name, the structure layout checked against the head-unit
  library's own symbols) and refuses by itself if anything does not match. This only helps: a build in the table is driven
  exactly as before. The first-use notice, auto-open and navigation priority still need a known firmware. The Bluetooth
  bridge is tried on an unlisted `vbtd-51` behind "Untested features": it finds what it needs by symbol name, byte-checks
  the receive handler and stops unless that validates. It does not check the layout of vbtd's connection table, which is
  the same on the three builds compared so far; on a build where it differs, wireless Android Auto / CarPlay should simply
  not link (untested).
  This is what lets firmware 240710 attempt a wireless start. When a start is refused only because of files this
  switch covers, the Android Auto / CarPlay status now says to switch on "Untested features" instead of a bare
  "firmware differs".
- **CarPlay phone switcher** (`CP_SWITCHER`, off by default, also needs "Untested features"; untested on a car): the CarPlay page lists the phones paired with
  the car while CarPlay runs; tap one to move CarPlay to it (the current session ends first). The list lives in RAM, and
  phone addresses never reach the page or the logs. After addioCable's switcher.
- **Cluster turn-by-turn without AppNavi's flicker on firmware 240710** (navi_mute, #3): its AppNavi sends through the
  plain QDBusAbstractInterface::call overload; the shim now hooks that one too. That AppNavi is recognised by its
  build-id plus its landmarks (its two call sites, their PLT stub and GOT slot, the senders found by name). Every
  address is range-checked first, so a mismatch leaves it inert. Host-tested, not yet on a car.
- **3D-High wheel speeds:** can0 0x0A2 (four wheels, ×0.03125 km/h, about 20 Hz while moving) feeds the Speed page's
  wheel speeds and the fast speed N Sound uses; the cluster's 0x1AB updates only every 100-600 ms. Found and checked on an
  Ioniq 5 drive by cheesedasher.
- **3D-High parked check** for the CAN TX test page: all four wheel speeds under 5 km/h (E-GMP has none of the Inster's
  can1 speed / brake frames, and no brake bit was found).
- **Android Auto helper on firmware 240710 (wired mode, untested on a car):** ndg_aa_native now keeps a table of
  AppProjection landmarks per firmware and picks the entry by its onStartAAPInterface prologue and string; 240710's
  comes from cheesedasher's byte report. The CAAPCtrl vtable is found at run time from its C++ typeinfo (on 260128 it
  agrees with the old fixed address). First-use notice skip, auto-open, aastate and navigation priority can now run
  there. Wireless start still refuses on 240710 (the vbtd bridge has 260128 addresses only).
- **Load sampler** (`sysmon.log` in each plug folder, SYSMON=1, on by default): every 10 s the CPU split, the busiest
  processes, USB-stick writes and dirty pages; on a stall (the sampler woke 400 ms late, two or more tasks blocked, or
  heavy I/O wait) a HOT line naming every blocked task and what it waits on. Read-only, kept in RAM and appended to the
  stick every 30 s. Added after a drive where N Sound fell 70 s behind and the hub scrolled slowly while the CAN
  logs paused for minutes, with nothing to show which process or write was responsible.
- **`S5W_L` firmware 260820 — one image across the Hyundai Inster, Ioniq 5, Kia Sportage and Kona (community-reported,
  not yet on our car):** added to the validated-build allowlists for wireless Android Auto, the EV energy model and
  cluster turn-by-turn, in the "try" firmware tier like 240710 (recognised, but refuses on any byte mismatch). The four
  cars ship the same image; in `libreceiver-lib` every ev-model and cluster landmark is byte-for-byte the already-validated
  builds, so the shims pin them exactly as before, and the AppProjection wireless-start landmarks were confirmed against the
  firmware's own binaries (the Sportage offsets and report are **h7io**'s, #13; the Inster is #16).

- **IONIQ 5 in the Android Auto EV model** (**marcelkantor**, #20): a Long Range 77.4 kWh profile, so Google Maps gets
  the car's battery size, consumption and charging curve instead of the generic estimates. Run on an IONIQ 5 EU RWD on
  260820. The road-load and 800 V curve figures are from Open-HMG's projection-ev-routing; arrival estimates are not
  calibrated yet, and other pack sizes use this entry until they have their own.
- **A car that is not electric gets no battery pages** (untested on such a car; i30 N report, #18): when the head unit
  reports a non-electric car type, the hub leaves out Battery / Power, Preconditioning and N Sound. A car whose type is
  not known keeps every page.

#### Changed

- **Less background CPU while driving.** The head unit has two cores, and on a long drive they were pegged, with our own
  shell poll loops among the busiest tasks — which showed up as general lag and made N Sound stutter. Two changes: the
  telemetry self-check (it greps roughly half a gigabyte of the car's own logs) no longer runs on its own 60 s after
  every plug — it is on the Telemetry page to tap when you want it, with `TELEMETRY_AUTO=1` to opt the old automatic run
  back in; and the Android Auto session-state watcher that feeds the hub pages now runs at idle priority, so it yields
  to the head unit's own apps, N Sound and projection instead of competing with them. Behaviour is unchanged otherwise.
- **ADAS event log: the front camera's other status fields.** Besides the lane-system warning code, the CAN decoder now
  logs the camera's fusion state, forward collision assist fail info and status, speed limit sign recognition status and
  driver attention warning status when they change (layouts from opendbc's `hyundai_can.dbc`; they fit the Inster's
  frames, the value meanings are not published). When the camera reports itself unavailable, e.g. a misted windscreen
  on a cold morning, all of them change at once and the cluster shows one warning per function.
- **Hotspot country documented** (**JaredReabow**, PR #17): the Android Auto / CarPlay hotspot uses Portugal's radio rules
  unless `COUNTRY=<two letters>` is set in `ndg-projection.conf` on the stick; the Android Auto README says how to set it,
  read it back and undo it, and a host test covers the setting. On an Australian IONIQ 5 wireless Android Auto stopped
  reconnecting after switching from `PT` to `AU` (one eight-minute trial; whether that holds elsewhere is open).
- **Wireless Android Auto stays discoverable until you stop it** (**JaredReabow**, PR #19): a start from the hub gave up
  after 5 minutes without a phone and took the hotspot and the Bluetooth service down, so a phone arriving later found
  nothing until Android Auto was started again. It now waits until the phone connects or Stop is tapped, as the
  automatic start at plug already did (`PJ_WAIT=<seconds>` still sets a limit). After the first minute it checks every
  5 s instead of every second. On his IONIQ 5 a start was still waiting 10 hours later; Stop during the wait and a new
  pairing after a long wait are not yet tried on a car.
- **No automatic Android Auto restart for a phone on the USB cable.** "Reconnect automatically" (Android Auto page)
  restarts the projection app when a feature or the display size is switched on during a session. With a phone on the
  cable, or a wireless adapter in the USB port, it no longer does: the hub says to replug the cable or adapter instead.
  See Fixed for why. Wireless sessions restart as before.
- **Wireless Android Auto Bluetooth bridge resolves vbtd-51 by symbol:** vbtd-51's code addresses differ between
  firmware builds (unlike `libreceiver-lib`, which is byte-identical), so the bridge now finds each landmark from
  vbtd-51's own exported symbols and byte-checks the receiver handler before hooking, instead of one build's fixed
  addresses. One build serves 260128 / 260319 / 260820; an unknown or changed vbtd-51 is still refused.
- **A new firmware now says so clearly.** When a build's `libreceiver-lib` / `liblinux-head-unit` is not one of the
  validated set, the Android Auto EV model and cluster turn-by-turn already refuse to touch it — the hub now says this is
  a *new firmware build* and shows its hash to report, instead of a bare "differs" line.
- **The Android Auto native helper's generic mode is now an automatic fallback.** The helper normally patches
  `AppProjection` from a per-build address table; when the build is not in the table, it now derives what it needs from
  the app's own C++ type information at run time (wireless start only; `native.log` shows "GENERIC mode") instead of
  giving up. No switch — a recognised build is still driven from the table exactly as before, so this can only improve
  the chances of connecting. `AA_NATIVE_GENERIC=1` is now a developer knob that forces the generic path on a recognised
  build too, to exercise it on a known car.
- **navi_mute's firmware-agnostic path is now an automatic fallback too.** navi_mute normally finds the car's navigation
  D-Bus call through a per-firmware address table (one entry per build). When the AppNavi build has no table entry, it now
  falls back to an A/B path that finds the Qt D-Bus `call` GOT slot from its resolved address and hooks it, then drops
  frames purely by method name + CAN ID + the "phone is guiding" gate — no call sites, PLT, offsets or build-id. It drops
  strictly fewer frames than the table path, so it only helps; the pinned table stays the default on a recognised build.
  `navi_mute.log` shows "GENERIC". `NAVI_MUTE_GENERIC=1` is now a developer knob that forces the A/B path on a recognised
  build too.
- **usb2root: the NDG tile appears without a manual restart** (**thewillwilson**, PR #10; Ioniq 5 / 6, EV6): if Settings
  was opened before NDG started, the launcher reloads the home screen once per boot, only while parked. ERIS is the
  preferred launcher for these cars and needs no reload.
- **N Sound is louder at the top of its volume range.** 100 % was already the loudest the output can go, yet it sounded quiet
  in the car: the level sat in lows that road noise covers. Sub-bass under 50 Hz, which no car speaker plays, is now always
  removed, and above 75 % the lows are trimmed so the level goes to the range that is heard. 75 % is the old 100 %. On the
  demo the new 100 % is a little over 1 dB louder at the same peak, and brighter. (A first version also drove the engines
  harder at the top of the range: on the car that sounded distorted, so it is off.)
- **N Sound: Electric+ always plays without punch.** Punch removed its low hum and turned the chord pad harsh.
- **Cluster turn-by-turn: "continue onto <road>" steps show the straight-on arrow**, as Maps draws them. They showed "route
  active, no turn" (670 m of it on one drive, with Maps showing the arrow and lanes).
- **CarPlay:** the car opens CarPlay on the phone 1 s after its Bluetooth connects (was 3 s), as addioCable does.
- **3D-High (E-GMP) cluster turn-by-turn and preconditioning run by default — no opt-ins.** The automatic follower, the
  Maps preconditioning relay and the manual Preconditioning timer now translate to the frames AppNavi sends (cluster
  0x4CC etc., preconditioning 0x0C7 / 0x4ED) on an IONIQ 5/6 or EV6 with nothing switched on; NDG only sends the
  distance, minutes and connector and the car decides whether to warm (the translated 0x0C7 / 0x4ED started an EV6's
  battery heater, ultragain, #4; cluster frames matched to an IONIQ 6, Oldcustard). Only the manual CAN TX test page
  still asks for the developer opt-ins (`TRY_UNTESTED=1` + `TRY_3D_CAN=1`).
- **Wireless Android Auto: a session that drops mid-drive now leaves its evidence in the log.** While the phone is
  connected NDG used to stop copying the helper's logs 20 s after the first connect, so a report of "it cuts out every
  minute or so" could not say why. Each loss is now written to the module's `log.txt` (the helper's and the Bluetooth
  bridge's lines, the hotspot's station events, signal and retry counters, the Wi-Fi driver's kernel lines) and
  `dlt_aa_drop.txt` (the head unit's own reason: a ByeBye from the phone, a ping timeout, a TCP or framing error), with
  each return noted; `native.log` / `vbtd.log` are copied again at every loss and once a minute while they grow.
- **Wireless Android Auto start is now timed step by step.** Every bring-up mark in the log carries the gap since the
  previous one (`### up=102.5 +8.7s S9 PHONE_TCP_CONNECTED`), and when the phone connects (or the wait times out) the log
  prints an ordered breakdown of every step's duration with the slowest called out — so where the ~20–45 s to a connected
  phone goes is readable straight from `log.txt`, no stopwatch needed.

#### Fixed

- **Timeout fallback cleanup:** on units without a `timeout` command, successful calls now cancel and reap their
  deadline sleeper. Expired calls stop their isolated command group, including descendants that stay in that group.
  The fallback requires `setsid` and verifies its own process group/session through `/proc` before running the target;
  missing or unverifiable isolation returns 125. The existing `timeout` command path is unchanged.
  Both payload startup and module scripts use the same packaged helper. Their existing startup logs report
  `timeout_rev=20261230.1`, a helper revision rather than a firmware release version.
- **Head unit close to frozen after changing an Android Auto setting with a USB phone connected** (EV6 with a wireless
  adapter in the USB port, **konwin**, #8): NDG restarted the projection app to apply the change, the restarted app never
  took the USB phone back, and the home screen's requests to show Android Auto then timed out one after another (10 s
  each), holding up every other screen change until a reset. NDG no longer restarts the app for a USB phone (see Changed).
- **No battery level in Google Maps on E-GMP cars after the first minute** (same report): these cars send the battery
  level only when it changes, and the EV model dropped a value older than 30 s, so Maps got no model for most of a
  session. A value from the running decoder is now used whatever its age on these cars. Not yet confirmed on a car.
- **The manual preconditioning timer keeps the battery heating when the car's own navigation interferes** (EV6,
  **ultragain**, #4): the factory navigation sent its own "route, no charger" message mid-countdown and the heater
  switched off while NDG's countdown went on. The timer now notices another app's message and sends its request again,
  as the Google Maps relay already did. Host-tested; never seen on the Inster.
- **Battery page: coolant outlet temperature missing on the Kona** (**GitUser-25**, #12): the page read it from a frame
  the Kona does not send; it now falls back to the frame the Preconditioning and Climate pages already use.
- **Wireless CarPlay did not start when Android Auto got going first.** Both start at plug and share one staged copy of
  BusyBox; CarPlay rewrote that file in place, which fails while Android Auto's DHCP server is running from it, and the
  CarPlay worker then stopped ("staging busybox failed"). It now writes a new file and renames it over the old one.
- **CarPlay:** no more projection crash on long drives (song progress no longer re-sent to the car several times a
  second), quicker first connection, and the car no longer connects before the CarPlay receiver is up (e.g. after the
  reverse camera) or gets stuck on a stale Bluetooth link. Ported from **LocalPaperAI**'s addioCable.
- **navi_mute missed an AppNavi that started late:** it waited 4 minutes for the factory navigation at plug, then gave
  up, so a stick inserted later, or a factory navigation not running yet, was never muted. It now keeps looking for
  AppNavi for the whole drive and loads when it starts. It also runs with CarPlay cluster guidance alone
  (CP_CLUSTER_TBT=1), as payload.sh already assumed. Found by cheesedasher.
- **Stalls of 20-35 s in wireless Android Auto start-up and settings changes:** every module section header ran a global
  `sync`, which on a busy boot (or while the stick was being written) blocked until the whole stick was flushed. A cold
  boot sat in it twice before ListenSPP; re-arming after a projection restart, three times. The flush now runs in the
  background (one at a time), and so do the 10 s log copies of the cluster turn-by-turn and EV model watchers.
- **Privacy:** the phone's serial number (the WifiVersionResponse string Android Auto sends over Bluetooth) and the
  projection hotspot's key (on the shared-AP command line and in the WifiInfoResponse dump) were written to the logs
  even with LOG_RAW=0. The serial is now hashed (sn#…) and the key is shown as <secret> in every mode.
- **Cluster turn-by-turn, newer maneuver types:** Google Maps now sends androidx's roundabout enter / exit (43-46) and
  ferry left / right (47-50) types, past the 43 the receiver knew. A roundabout exit (44) became "no turn" on the cluster
  at the junction after a clockwise roundabout. Exits now show the slight-left / slight-right arrow (no exit angle comes with
  them, so there is no roundabout icon), enters with an angle get the roundabout icon, and ferries stay without an arrow.
  The first fix did not reach the cluster: the receiver still dropped every type above 42 before the follower saw it, and its
  name table was 8 entries short. Both fixed after a drive where the exit again showed "no turn".
- **Stick inserted after start-up, with wireless CarPlay on:** CarPlay restarts the projection app once for its audio shim
  and then re-armed every Android Auto piece, though the start-up script had already launched them. The EV model and
  the nav receiver were armed twice (two log copiers ran side by side all drive), and the second wireless AA start
  stopped the first in mid bring-up (about 45 s lost). Now the plug-time launches wait for the CarPlay restart and nothing
  is re-armed; each log watcher replaces the previous one.
- **N Sound switched on while driving** starts in the gear that speed would be in (it started in 1st at 80 km/h: 32
  rev-limiter hits and six upshifts in its first second).
- **CAN recording only with Developer tools:** the hub hides the recorder switch when Developer tools are off, but a
  CAN_RECORD=1 left over from a test kept recording on every plug, unseen, and the constant stick writes slowed wireless
  Android Auto's start to minutes. Plug-time recording now needs DEBUG_TOOLS=1 too (as the CAN Explorer's own Start
  already did), and switching Developer tools off pauses a running CAN recording and stops screen recordings.
- **Battery / Power page values blinking:** while recording, ndg_canrx flushed the recording to the stick (fsync) every
  10 s in its receive loop; on a busy stick that could take seconds, the live data file stopped changing, and the hub
  pages, which treat 3 s without a change as stale, blanked their values. The flush now runs in a background thread.
- CAN recorder Start no longer prints "No such file or directory" for processes that end while it looks for ndg_canrx.
- **Home Wi-Fi without a fixed address:** DHCP never worked on cars whose busybox lacks `udhcpc` (the Inster's too; a
  fixed `WIFI0_IP` hid it). NDG now uses its own busybox for it (#7, cheesedasher). The second link (WIFI_DUAL) had the
  same bug.
- **Wireless CarPlay** (mtp-24, PR #6, Kia Sportage NQ5 on 260319): the iAP2 worker learns the Bluetooth channel (it
  dropped every frame), the hotspot's DHCP server starts (it was called by a name busybox does not know), the car's IPv6
  CarPlay firewall chain is hooked for wlan0, the audio shim accepts the 260319 framework, car-initiated iAP2 links are
  bridged, and the phone is asked to connect after a cold boot.
- **SSH on the projection hotspot** can be switched on again. Its switch never saved (the setting had no allowed
  values for the hub), and the Projection settings card stayed hidden when Show CAN ids was off. With Developer tools
  on, the switch is on the Android Auto page again as well as on Projection settings › Advanced.

- The turn-by-turn follower's process check no longer writes a "No such file" line to the log when the follower has
  already exited.

#### Thanks

cheesedasher (Ioniq 5 AU on 240710: the DHCP report, the 0x0A2 wheel speeds, a timed drive recording), mtp-24 (wireless
CarPlay on a Kia Sportage NQ5, 260319), ultragain (the EV6 preconditioning test this relies on), h7io (260820 across the
S5W_L cars and the Sportage wireless-AA offsets, #13 / #16), LocalPaperAI (addioCable: the CarPlay fixes, 80 MHz hotspot
and video-tuned connection), thewillwilson (usb2root home-screen reload, PR #10; the imperial-unit encoding),
JaredReabow (projection-hotspot country, PR #17; wireless Android Auto waiting for the phone until stopped, PR #19),
marcelkantor (IONIQ 5 on 260820: on-car validation and the EV-model profile, #20), konwin (the EV6 USB-adapter report
and logs, #8), GitUser-25 (Kona reports, #11 / #12), n-oersch (i30 N report, #18).

## v2026.12.18 (18 December 2026)

### Highlights

**Android Auto**
- On out of the box: wireless at plug, Maps EV range, cluster turn-by-turn, preconditioning for charging stops
- Starts faster and more reliably (**ultragain**)
- New **Navigation priority** menu: the car's navigation and Android Auto / CarPlay can guide at the same time, or
  either can win

**Cluster directions**
- Much steadier on the Inster, with lanes, arrival and upcoming stops
- The car's own navigation no longer draws over them (**Oldcustard**)
- 3D-High matched to the IONIQ 6 (**Oldcustard**); EV6 confirmed (**ultragain**)

**Hub**
- Settings apply in about a second (was up to 25 s)
- Maps preconditioning shows on the Preconditioning page and can be stopped there
- Battery: regen in its own colour · N Sound: punch, quieter cruising, I5 turbo, E-GMP gear and power (**beckershoff**)

**Safer**
- Logs scrubbed as written: MACs, phone and network names, serials, VIN, street names
- usb2root: one session per plug (**ultragain**, **beckershoff**) · addioCable paused when ours starts, removable

**More cars:** Kia Ceed SW (**gschuurman**), IONIQ 6 on 260319 (**Oldcustard**), Ioniq 5 AU on 240710
(**cheesedasher**), EV6 decodes (**ultragain**)

**Also:** CarPlay groundwork on **LocalPaperAI**'s addioCable bridge (untested, hidden) · developer tools: Wi-Fi switching, nav message dump (**Oldcustard**)

Big thanks to **Oldcustard**, the biggest outside contribution so far. Still RAM-only: unplug the stick and the car is
back to factory.

### Details

#### New

- **addioCable on the same car** is detected. When NDG's wireless Android Auto or CarPlay starts, it stops addioCable
  for that boot with addioCable's own `off` (nothing deleted). Projection settings shows it and has a two-tap
  **Remove** that runs addioCable's own uninstall.
- **Wireless CarPlay** (off by default, untested on a car): the `iap2bt` bridge is built from addioCable's iap2-bridge
  on LIVI. It shares the Android Auto hotspot and Bluetooth bridge, so both can be enabled and the phone that connects
  wins. The `libcpaac` audio shim gives CarPlay audio and Now Playing. It is mounted at plug, before the projection app
  starts, so no restart is needed. Starting CarPlay from the hub after Android Auto loaded restarts phone projection
  once and re-arms Android Auto.
- **Wireless Android Auto fast start** (`AA_FAST_START`, on): the helper is injected as soon as the projection app is
  stable, not after a fixed wait. The navigation and EV shims are armed before the phone is invited, and a ListenSPP
  keepalive keeps the phone's Bluetooth invitation registered.
- **One hotspot for Android Auto and CarPlay**: named after the car, with channel and hidden-name settings. A guard
  re-adds the address and restarts the DHCP server if either goes away (Oldcustard).
- **Preconditioning from Google Maps now shows on the Preconditioning page** (moved to DRIVE): when Maps (or the car's
  own navigation) has started it, the page shows it as active and can stop it for this route.
- **Cluster turn-by-turn**:
  - lane guidance, a far-turn hold, the arrival icon and stops in the turn list;
  - the factory navigation's own byte layout;
  - on 3D-High cars, route state, lanes, TBT cards and destination matched to an IONIQ 6's own frames (Oldcustard);
  - `navi_mute` silences the car's own navigation on the cluster while Android Auto guides (`AA_NAVI_MUTE`).
- **Developer Wi-Fi tools** (Wi-Fi / SSH page, Switch tab; need developer tools): switch between the projection
  hotspot and home Wi-Fi + SSH, a second Wi-Fi link (`WIFI_DUAL`, off) and a DLT dump of the cluster / HUD navigation
  messages (Oldcustard).
- **3D-High cluster options** (beckershoff): `AA_TBT_FORCE_CLASSIC` sends the classic cluster messages instead of the
  translated ones, and `AA_TBT_FAR3D` uses the far-turn distance layout seen on an Ioniq 5 (off: it contradicts the
  IONIQ 6 capture).
- **N Sound on E-GMP cars** (beckershoff): reacts to the gear selector and uses drive power as the load;
  `NSOUND_PIPE_MS` adds a buffer if the sound stutters.
- **Navigation priority** (`AA_NAV_FOCUS`): chooses which navigation wins when both the car's and Android Auto's guide.
- **Profile** (untested): Driver Attention Warning and speed-limit warning, applied on command.
- **System log capture** for bug reports (`SYSLOG_CAPTURE`). Logs scrub MACs, network and phone names and serials
  unless `LOG_RAW=1`.
- **N Sound**: volume, headroom, punch (loudness shaping), a quieter cruise, an I5 turbo, crackle volume, buffer and
  priority settings, and an option to silence Sounds of Nature while it plays.
- **Battery page**: the power chart shows regen in its own colour; power source setting (`BAT_PSRC`). Maps EV model: a battery size setting (`AA_EV_CAP_WH`) and a
  3D-High state-of-charge source.
- **Kia Ceed SW (MY20)**: detection and the `cd` build, which has Android Auto wireless on by default (gschuurman).
- **Firmware**: 260319 (IONIQ 6) accepted with the same hook landmarks. 240710 (Ioniq 5, Australia) is in the "try"
  tier after an owner's tests.
- **Licences** on every stick (`LICENSES/`), with credits and contributors in the README.
- **Versions**: builds carry a git release string (tag, commits since, hash, `-dirty`) and their build time.

#### Changed

- New defaults: wireless Android Auto at plug, cluster turn-by-turn (`AA_CLUSTER_TBT`) and Maps preconditioning for
  charging stops (`AA_PRECOND=1`) are on; the EV range model already was. They apply to a new stick or one whose
  `ndg-settings.conf` has no value for them yet.
- Navigation priority (Projection settings) is named for what it is: one setting for Android Auto and CarPlay
  ("AA/CarPlay wins", not "AA wins" / "Maps").
- CarPlay carries the "untested" tag in the sidebar, like Profile, when Untested features shows it.
- Hub reorganised: Projection settings (navigation priority, SSH), Battery page power moved to NDG Settings, and the
  untested features flag (`untested` in MODULES.conf).
- 3D-High CAN transmit is still behind two opt-ins, but owners have now tried it: cluster turn-by-turn on an IONIQ 6,
  and cluster turn-by-turn and preconditioning on an EV6.
- Every shipped binary builds from source again. CANService, the CAN decoder, the EV model, N Sound, the Android Auto
  helpers and the vbtd bridge were recovered from binaries after a data loss.

#### Fixed

- Settings toggles took 9–25 s to apply, and a switch could flip back meanwhile. They now apply in about a second.
- A toggle could still flip back for a moment when the save took more than 4 s (Untested features: on, off, on, then
  Profile vanished). A pick now stays shown until the saved settings agree (at most 20 s), and the sidebar follows it
  at once.
- HU CAN-TX and audio taps lagged up to about 35 s (a byte-at-a-time read loop).
- Lanes: the stray "30 m" strips and strips on long straights came from the car's own navigation. They no longer show
  while Android Auto guides.
- CAN decoder: the 22 settings-echo decodes are back.
- Plug-lock race on start-up (beckershoff); a launcher that re-runs the payload while the stick is in no longer
  restarts the session when the stick's USB id can't be read (beckershoff).
- Android Auto helper start: when the target's main thread is busy (seen on an EV6: vbtd-51 waiting in futex), the
  injector now uses another of its threads that is parked in a wait call instead of giving up (ultragain's finding).
- Startup notice: documented that the auto-press can't work when usb2root starts NDG (it starts after the notice is
  compiled).
- Startup notice: its evidence marks came out garbled (the car's shell misread one line), so the Confirm and Profile
  notices shared one set.
- Speed page showed the odometer twice; the Android Auto page had large empty cards at the bottom.
- Android Auto and CarPlay no longer fight over the Bluetooth bridge. CarPlay keeps its logs when the car is switched
  off.

#### Thanks

Oldcustard (IONIQ 6 / fw 260319: 3D-High cluster frames, lanes, TBT cards, `navi_mute`, the shim gate, the hotspot and
DHCP guards, the Wi-Fi switch and DLT dump), beckershoff (plug-lock race fix, Android Auto wireless hardening, IONIQ 5 3D-High CAN, E-GMP N Sound, classic cluster
messages), gschuurman (Kia
Ceed), ultragain (EV6 tests and live preconditioning findings, #4), cheesedasher (fw 240710 and usb2root reports, #3), Sobuno (the usb2root
duplicate-start report), LocalPaperAI / addioCable (the CarPlay bridge this builds on).
