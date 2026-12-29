# NDG: open engineering (reverse engineering needed)

## Timeout fallback cleanup (2026-12-30)

- Done: reap the deadline sleeper after successful commands; stop the verified isolated command group on expiry.
- Done: preserve command exit statuses and the existing `timeout` command path; refuse unverified isolation before
  starting the target. Deliberately detached processes are outside the timeout group.
- Done: use one shared packaged helper from payload startup and modules; expose helper revision 20261230.1 in
  both existing startup logs.
- Tests: `python3 tooling/modules/test_timeout_fallback.py --shell sh` and `--shell dash` cover success, rapid
  completion, descendant cancellation, exit statuses, unavailable isolation, invalid duration, the existing path,
  both entry points, packaged/RAM paths, and startup revision logging.
- In progress: independent review. No vehicle commands, firmware builds, commits, or pushes were performed.

## Wireless projection AP country

The AP country override is documented and host-tested. Confirm on more non-Portugal vehicles whether selecting the
operating country improves reconnect stability, and verify the setting across a full reboot and a longer drive.

## Profile: Driver Attention Warning (DAW) and Speed-limit warning

The Profile page (module `profile`, untested; applied on command only) can save Leave / Off / On for both, but:

- **Read-back (what the car has now):** not decoded.
  - DAW: the vendor signal `0x53E CF_Lkas_Daw_USM` exists in the CAN DB, but on the Inster it did not follow the setting in
    the settings-actuation capture. Find the real echo: diff recordings taken while toggling DAW in the car's own settings
    menu (Driving assistance › Driver attention warning), like the existing `USM echo:` signals on 0x17B / 0x17D / 0x1D4 / 0x134.
  - Speed-limit warning: no read-back at all yet. Same method (toggle Off / Warning / Assist, note the times, diff).
  - If no recording toggles them with timestamps, a new capture is needed: CAN recording on, toggle each one several times
    parked, write down the times.
- **Write (switching them):** gated off (`PROFILE_USM_SEND=0` in `modules/profile/apply.sh`). Speed-limit frame
  `0x06B [80 20 08 .. d7]` is capture-confirmed; the DAW frame `0x065` is static RE only. Needs a capture of the head unit's
  own toggle, then maintainer approval and an allowlist entry in the CAN sender (`modules/can-tx/ndg_cantx.c`).

Findings 2026-12-17 (existing recordings):
- The settings-actuation capture is the only one that has the head unit sending 0x065 / 0x06B (AppSetup asks the MICOM).
  0x06B d7 bits 6:5 confirmed (Warning 0x40, Off 0x20, Assist 0x60). Real 0x065 presses use d1 bits 1:0, d2 bits 3:2,
  d6 and d7: **the d1 bits 4:2 layout in `profile/apply.sh` is never seen, probably wrong.**
- No bus byte answers the three speed-limit changes: its echo is likely not on the buses we record.
- DAW echo: weak candidates only (0x126 B1 bits 7:6, 0x17D B6 & 3, 0x53E B4 bits 3:2); each also flips without a request.
- The lost `USM echo:` labels survive as strings in next's prebuilt `ndg_canrx`: recover them into `candb_ours.tsv`.
- **Timestamp bug:** `hu_can_tx.log` lines can be ~35 s late (the `while read` + `/proc/uptime` stamping loop in
  `payload.sh` falls behind on busy plugs). Fix before the next capture: stamp in the reader process, or write HU-TX markers
  into the CAN recording from `ndg_canrx`.
- Capture that settles it: parked, recording on, each item toggled 4 times ~10 s apart, times noted (or spoken on a screen
  recording).

## Steering-wheel trigger for "apply profile"

Goal: run Profile › Apply from the wheel. A long press of the **star (★) key** opens the head unit's "custom button" settings
(the shortcut the star key runs); hook that instead of (or as) the shortcut.

- Find how the head unit receives wheel keys (CAN frame from the clock spring / MICOM key event, then which app handles
  the star key and its long press). Ghidra: the app that opens the custom-button menu on a long press, and the key code.
- Then: an NDG listener (receive-only) that sees star long-press, or a custom-button target we can register, and taps
  `profile.apply`.

Findings 2026-12-17:
- Wheel keys reach the apps as the MICOM D-Bus signal `NotifyKeySWRCEvent(ay)` (also `NotifyKEYPressCounterEvent`): a
  receive-only hook can use the same eavesdrop as the `hu_can_tx` tap. AppSetup owns the custom button
  (`customKey()`, persistence key `APP_SETTING_SWRC_CUSTOM_KEY`); ApplicationManager's `UserInputHandler` dispatches keys.
- Nothing on CAN identified as the star key. can0 0x05B B0 looks like a key event (code, then 0F idle ~0.2 s later): unknown.
- **`candb_ours.tsv` correction:** can0 0x0BF B0 is the volume knob (FF idle; 01-03 up 1-3 steps, 80-82 down), not a
  precond pulse. 0x0B2 is probably the second (tune) knob, same encoding.
- Capture that settles it: `dbus-monitor` on the MICOM signals with CAN recording on; star short x5, long x3 (until the
  menu opens), then volume and mode as references, ~5 s apart, times noted.

## Cluster lane guidance

Fixed 2026-12-17 (CANService rebuilt from recovered source): the odd "30 m" strip and the strips popping up on long
stretches were AppNavi's free-drive lane guidance, which CANService used to yield to. While AA / CarPlay guides it now
treats them as overwrites (our clear or our lanes re-sent between cycles), and navi_mute.so silences AppNavi's cluster
frames altogether (AA_NAVI_MUTE=1). `AA_TBT_NATIVE_LANES=1` restores the old yield. Needs a drive to confirm.

## On-car checks for the 2026-12-17 build

- Home Wi-Fi + SSH at plug (DEBUG_TOOLS=1, SSH_AUTO=1) after the move to modules/ssh/_home_wifi.sh; Wi-Fi / SSH ›
  Switch: home <-> AA hotspot; WIFI_DUAL second link; DLT dump after a drive with the car's own navigation.
- Rebuilt CANService (beckershoff port): dry-run only so far. On 3D-High: AA_TBT_FORCE_CLASSIC, AA_TBT_FAR3D (Ioniq 5).
- E-GMP N Sound: gear and kW load; NSOUND_PIPE_MS if it stutters.

- Wireless AA fast start (AA_FAST_START=1): S2 inject / ListenSPP / phone connected uptimes (was ~93 / ~103 s, aim
  ~50 / ~60 s); "S2b shims before ListenSPP" line; first session has nav + EV model. Fallback: switch it off, replug.
- navi_mute on the Inster: arms (AppNavi build-id matches the 260127 landmarks) or refuses cleanly; no AppNavi strips.
- Lanes: no flicker when Maps has lanes; no stray strips on straights.
- Precond: Maps-started preconditioning shown on the Preconditioning page; Stop for this route / Resume.
- N Sound: Punch Medium at 100 % vs AA at 15; cruise quieter (Loudness and cruising card).
- Battery page: power line back to green after regen; chart labels readable.
- CarPlay audio shim premount (CP_WIRELESS_AUTO=1): "audio shim premount: bound ... at uptime N" before AppProjection
  starts; cpaac.log shows "loaded into pid"; AA and CarPlay both work without a restart. Hub start with AA loaded:
  one projection restart, then AA re-armed.
- Settings toggles (untested features, developer tools, ...): page updates within ~2 s; runner.log shows
  core.settings-apply finishing in a second or two (was 9-25 s).
- CarPlay (untested, off by default): audio shim engages only if the framework sha matches (log shows the sha).
- Hotspot name shows the car's name only after AA started once (/tmp/.ndg_aa_ssid written at AA start): write it at plug.

## Rebuilt from recovered source, untested on the car

aa_nav.so, ndg_aa_native.so, ndg_vbtd_bridge.so are now built from recovered source (on the stick from 20261217-1546). The
previous prebuilt copies are in tooling/private/prebuilt/retired/next-e5db889/ if wireless AA or cluster TBT regress.
test_canrx.sh now SKIPs the cases that need the captures lost in the wipe (19 synthetic checks pass); test_cantx.sh still
has 25 failing cases (lost captures, or still expecting main's behaviour). Re-record a capture (parked + AC charge + a short
drive) into a private test-captures folder and rebase both.

## E-GMP fast data

E-GMP head units see can0 only (cheesedasher's 240710 Ioniq 5: can1/can2 silent), all of it on change. 0x0A2 (four wheel
speeds, ~20 Hz while moving) now feeds the Speed page / N Sound and the 3D-High parked check. Still missing: a brake bit
(none in his 2026-12-19 drive; 0x465 / 0x382 never changed) and a fast torque / pedal frame.

## Android Auto helper on firmware 240710 (per-firmware tables)

ndg_aa_native.c has a 240710 entry in APPFW[] (cheesedasher's byte report of 2026-12-20, plus our own fixes: the route
slot 0x75690 rather than his 0x750d0, the read call 0x7D2E0 with its target wildcarded). Passes on 260128 in the emulator;
**not yet run on 240710**. From his first log on it, pin into the table: the derived CAAPCtrl vtable (logged
"derived"), the head-unit vtable (logged "from the symbol"), and which landmark group, if any, fails. Still wanted from him:
- AppProjection's build-id (`readelf -n`), so the table can be keyed by it.
- vbtd-51 on 240710: no offsets needed (bridge resolves by symbol since d700140) and an unlisted vbtd-51 is now tried
  with TRY_UNTESTED=1. Its hash (1ce5bcb4..) joins EXP_VBT / PROJ_VBT_HASHES / bridge-ensure.sh once his vbtd.log shows
  "landmarks VALIDATED" and a phone links (the slot / event layout is not checked at run time).
- navi_mute on 240710: the plain-overload hook and a landmark-keyed entry (sites 0x2431022 / 0x2ad20f8, PLT / GOT and
  the senders derived at run time) are in; host test test/navi_mute_landmark_test.sh. From his first log: the
  "landmark-keyed" line (derived PLT / GOT should be 0x10c3800 / 0x6352240 if his file offsets equal the addresses) and
  the AppNavi build-id (`readelf -n`, a0b7a1dc..), so the entry can be keyed by it like 260319 / 260127.

## Preconditioning on E-GMP

- precond-timer (the manual button) now re-sends its 0x227 / 0x0C7 when another app's route state contradicts it, like the
  Maps relay (ultragain #4). Host-tested only: wants an EV6 / Ioniq 5 run with a factory-navigation route started mid-countdown.
- 3D-High preconditioning runs with TRY_UNTESTED=1 alone (EV6-confirmed frames); confirm on an Ioniq 5 (cheesedasher).
- CarPlay: write the 0xF0 channel-open record in ndg_vbtd_bridge.c's poll_thread (mtp-24's suggestion) and drop
  cp-marker.sh's FIFO write; about 2 of 3 cold starts still stall after the iAP2 negotiation on his Sportage.

## Contributors' work not yet ported

- Issue #3 (Ioniq 5 AU, 240710): EV model end-to-end confirmed; 240710 already a "try" tier in _support.sh.
- cheesedasher's fork (a199166): 0x0A2 is ported (as wheel speeds + fast speed); his 0x465 brake candidate is not (it never
  changed on his drive).
- On the car: ndg_inject now falls back to a worker thread parked in poll/epoll/select/nanosleep (>= 256 KiB stack)
  when the main thread is busy (ultragain #4, vbtd-51 in futex). Host-tested only; watch S7 in session.log. The futex
  fallback from #4 was not taken (the heap lock is a futex: deadlock risk). startup-confirm under usb2root: documented
  as a limit (the notice is compiled before NDG starts).

- Oldcustard / gschuurman resident (persistent) install: opt-in, untested-flagged; combine gschuurman's installer UI with
  Oldcustard's guards (fw pin, crash-loop, disabled file, stick wins); never CAN TX without a stick.
- addioCable 32c17d7 / f311a26: CarPlay phone switcher QML, wired-or-wireless popup text (need an app reload on-car).

## Open from the 2026-12-24 issue pass

- Wired Android Auto after a projection restart (konwin #8, EV6 + USB wireless adapter): the restarted AppProjection never
  switched the phone to accessory mode again and ApplicationManager looped on show-timeouts. settings-apply.sh no longer
  restarts for a wired session; Tools > Restart projection still does. To find out: does a plain cable behave the same,
  does an ignition cycle clear it, and would re-authorising the USB device (sysfs `authorized` 0 -> 1) make the phone
  reconnect once the helpers are armed (that would also apply settings at boot when the adapter is plugged in first).
- Hotspot country (PR #17): in the 4359 CLM blob PT and AU allow the same channels, widths and powers; they differ in one
  flag (0x20, set for PT / DE, clear for AU / GB / ES; probably the EU energy-detect rule, unconfirmed). Stock connmand
  sets DE on EU / Turkey cars, MX on Russia / Mexico, else leaves the nvram default (GB/0). So default PT on a non-EU car
  is not what stock does: pick the country from the car's region (/tmp/GENERAL_REGION/*, /tmp/country_code_*,
  /sys/module/micom/parameters/country; check on a car first). Our "ap: radio:" log line gets nothing from `iw` on the
  car: use `wl chanspec` / `wl curpower`.
- Non-electric cars (#18): the hub hides the battery pages from MICOM's ECO type; the i30 N's value is not known yet
  (wants his session.log "car:" line). ADAS lane-keeping state and engine rpm / torque need a CAN recording from that car.
- Kona (#11): the Charging curve page said "no charge seen since plug-in" during a DC session; wants his canrx.log /
  a recording of a charge.


## From addioCable v1.2.x (2026-12-24 comparison)

Ported, untested, behind "Untested features": the ping clock / 15 s ping timeout / 120 s receive timeout (`AA_LINK_FIX`,
ndg_aa_native), the hotspot radio settings (projection-ap.sh `radio_pre`) and the Bluetooth auto-connect pause
(wireless.sh `bt_page`). On the emulator (260128) the helper found and armed all five slots (ping x3, receive timeout, audio window); nothing has run with a phone.
- Car test: one wireless drive with Untested features on. Look for "link fix:" in native.log, "ap: radio (untested
  settings)" and "Bluetooth auto-connect paused" in the module log; check the home-Wi-Fi client still scans after Stop and
  the phone's Bluetooth reconnects after a walk-away. Is `setAutoConnectableAttribute` kept across a reboot? (Looks like
  run-time state in vbtd, not proven.)
- Not ported yet: closing a dead :5288 session at once when the phone leaves the hotspot (TCP_INFO + no stations);
  waiting for AP + IP + DHCP before inviting the phone (compare with S5-S8 first).
- EV model live values ported 12-24 (`AA_EV_LIVE`, with Untested features), host-tested only. Open: no SoH signal known
  for the Inster; on 2D the aux values have no age limit (do 0x56A / 0x5F5 repeat?); the 72.6 road load was fitted
  upstream together with a drivetrain-loss table we do not send; its motor 160 kW / OBC 10.9 kW figures need checking;
  the aux-by-temperature table is upstream's single table, not per car.
- CarPlay ports done 12-24 (audio upmix / resampler, theme, teardown, turn order, units), none run on a car. Open:
  - iap2bt `ev.rs` hard-codes the IONIQ 5 77.4 kWh pack and plugs: wrong for the Inster and every other car. Take the
    capacity / connectors from ev-model's `cars.json` profile.
  - Small-distance rounding in steps of 10 and near-turn yards on 3D-High (addioCable fd944f9) belong in `ndg_cantx.c`
    (`imp_disp`, `list_dist`, the near 0x4CC frame's unit byte). Shared with Android Auto's validated path: car test first.
  - cpaac's `snd_pcm_delay` smoothing applies to every handle in AppProjection, Android Auto's too if it calls it.
  - The upmix reads the playback device at AudioStreamContext +0x80 (guarded by a vtable check); the pooled 48 kHz
    devices being 2-channel is addioCable's claim, not checked here.

## Apple Maps EV data from cars.json (untested)

The CarPlay bridge now takes the car from `ev-model/cars.json` (`CP_EV`, with Untested features). To check on a car:
the bridge log's "ev: car … battery … plugs …" line, that Apple Maps offers charging stops with a sensible arrival
charge, and that the charge level follows the car. Open points: the consumption model is the IONIQ 5 table scaled by
`wh_per_km` (only the Inster has one; the 10 values' speed axis is not known, so a car's own road load cannot be used
yet); cars without a curve keep the IONIQ 5 charging powers; plugs are always CCS2 + Type 2.

## Stick check

`ndg-files.lst` is an existence / non-empty check only (no sizes or hashes: reading every file from the stick at each
plug costs boot time). A file cut short but not empty is not caught. Consider a size check for the scripts alone.
