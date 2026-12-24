# iap2bt and libcpaac.so: origin, licence and NDG changes

Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI)

`iap2bt` (this crate) and `libcpaac.so` (`../cpaac/`) are GPL-3.0-or-later (full text: `LICENSE`).

## Upstream

- **LIVI** (https://github.com/f-io/LIVI, GPL-3.0-or-later, by Lasse Heitgres): the iAP2 stack
  (`livi-helper-stack`, `iap2-link`, `iap2-csm`, `iap2-mfi`, `livi-wifi`), pinned in `Cargo.toml` at rev
  `a8eba1d94744a70e6b3a9587a4735382a3824611`.
- **ioniq5-mods `iap2-bridge` share** (GPL-3.0-or-later): the `iap2bt` daemon around LIVI, the
  shared-`vbtd` SPP/FIFO approach, the cluster/HUD decoder (`hud.rs`), NowPlaying (`nowplaying.rs`) and the
  `cpaac.c` media-audio / Siri / calls shim. Its own notes on what that share replaced or left out are in its
  `SHARE-NOTES.md`.
- **addioCable-HyundaiCarplay** (https://github.com/LocalPaperAI/addioCable-HyundaiCarplay,
  GPL-3.0-or-later): the copy this one is taken from, `third_party/ioniq5-mods/iap2-bridge/src` and
  `vendor/cpaac.c` at commit `32c17d7` (2026-12-16), including its fixes up to then: long-route TBT, Inster
  2D profile, walk-away reconnect, the c55119b boot-race / bounded ConnectSPP retries / stale-session
  hardening, the AppProjection-restart tunnel notice in `cpaac.c`, and the 32c17d7 phone-switcher trigger.

### Ported later from addioCable (2026-12-21)

Hand-ported into `main.rs`, `vbtd.rs` and `nowplaying.rs` (nothing else from these commits):

- `f8d2758`: NowPlaying dedupe (elapsed-only `0x5001` ticks no longer re-sent to AppProjection, whose
  NowPlaying handler can double-free on long drives); car-side `ConnectSPP` gated on the AirPlay receiver
  being ready; wlan0 MAC as the receiver `deviceID` fallback; `DisconnectSPP(uuid)` of a stale SerialPort
  before `ConnectSPP` and on `Ok(6)` (already connected). Not ported: its HUD/cluster, hudshim and
  flight-recorder parts, and the switcher's Wi-Fi tunnel teardown.
- `177770e`: bounded D-Bus calls and a pruned vbtd discovery (no walk of every well-known alias and media /
  phonebook sub-object), D-Bus / receiver polling only while idle, a biased main loop, stalled BT sessions
  closed (45 s before CarPlayStartSession, 60 s after), stale SPP FIFO records purged before a new
  `ConnectSPP`, the stale-SerialPort teardown done synchronously before the next `ConnectSPP` (not when the
  session ends), retries capped at 4. Not ported: its non-Linux build guards and `hud.rs` changes.

NDG differences in the port: the shim is optional here, so `cpaac.pk` is only required, and the wlan0 MAC
only used, while the framework bind is in place and `cpaac.off` is not set; the receiver's listen state is
read from `/proc/net/tcp{,6}` (TCP connect only as a fallback) instead of connecting to it every few seconds;
and the receiver gate gives up after 60 s of not-ready in a row, so a receiver it cannot see never blocks
CarPlay for good.

### Ported later from addioCable (2026-12-24)

Hand-ported into `hud.rs`, `navrec.rs` and `ev.rs` (nothing else from these commits):

- `a98ba24` (turn order, re-routes): `Route::primary_and_list_base` / `active_current`. The maneuver shown
  is always the first of the phone's current list, after a leading "proceed to the route" stub; the two
  maneuvers after it follow the first index for Google Maps (which lists this turn and the next one) and
  the last index for Apple Maps (which lists the parts of one junction together). A fresh calculation
  (state 3) drops the old route's maneuvers, lanes, list and distance; a re-route (state 5) keeps the list
  and the distance, so an update that returns to state 1 without them resumes at once; a maneuver table
  that restarts at index 0 during a re-route replaces the old one; an empty list while guiding is ignored
  (from its `ba4da03`, which the above builds on); with no list but a distance, the first maneuver that is
  not the stub is shown. The look-ahead index no longer overflows at the end of the table. Not ported: the
  near-mode `0x20` / `0x21` roundabout codes (NDG's CANService already sends them), the on-ramp / change
  of highway arrows by exit angle, and everything for upstream's own UART frames.
- `fd944f9` (iPhone distance units): the phone's unit as a type of its own (`navrec::PhoneUnit`, Apple's
  0-based numbers), a unit named in the distance text winning over the unit field, the miles / kilometres
  guess for a bare number, and the built-in navigation's steps of 10 for small distances
  (`quantize_small`, at most 990, yards up to about 995 yd and miles from there). Not ported: its
  `0x4CC` / `0x63E` / `0x640` / `0x115` frame changes (near-turn unit byte, rounded metres in the frames)
  and the cluster-unit fallback from CAN, which belong to CANService here.
- `ddfe9ee` (Apple Maps arrival charge): the charging model's energy axis (param 26) ends at the
  `batteryMaxWh` (param 23) of the very status update it is added to. Not ported: the learned usable
  capacity and its 500 Wh steps, the per-car profiles, localisation, the vehicle page, and all else.

NDG differences in the port: this copy never read the iPhone's unit field as an Android Auto one (the
record's `disp_unit` was already mapped from Apple's numbers) and never showed the last index of the list or
wiped the list on a re-route, so those upstream regressions were not here; what is ported is the part that
was missing (stub, grouped junctions, stale routes, units told from the text) plus tests that pin the rest.
The distance goes out in the guidance record (`disp_e3` / `disp_unit`), not in a frame: the phone's own text
is passed on as it is, and kept across updates that leave it out for as long as it fits the metres; only when
the phone sends metres and a unit but no text are the metres rounded here, in the phone's unit. Feet are
given as yards. The battery is the fixed 77.4 kWh of the model, and `batteryWh` was already the percentage of
it, so the axis fix changes nothing that is sent today: it makes the three values unable to drift apart.

## NDG changes (2026-12, rebuilt 2026-12-17 after the source was lost)

1. **No raw UART output.** `hud.rs` decodes and logs the phone's route guidance only. Its micom UART writer
   and the libhudshim flag file are removed; `hud_tty` / `hud_own` are read and ignored ("hud: hud_tty=...:
   ignored - raw UART output is disabled in this build (NDG)"). Nothing in this crate opens `/dev/ttyS*`;
   `build_iap2bt.sh` refuses a binary that names one. The upstream `libhudshim.so` and its micom-service
   restarts are not used.
2. **Guidance record for CANService** (`navrec.rs`, config `nav_record=`): the phone's directions as a RAM
   JSON record in the Android Auto record's numbering (format in `navrec.rs`). NDG's CANService builds,
   checks, rate-limits and logs every cluster frame from it.
3. **RAM-only defaults:** no `/rw_data` or `/dev/ttyS1` default anywhere (config path `/run/iap2bt/ndg.conf`,
   `ev_soc_file` empty, `sniff` writes to `/tmp`); the phone-switcher HTTP trigger is off unless
   `switch_port=` is set.
4. `cpaac.c`: its framework copy is loaded from RAM (`/run/.ndg_cp_fw/`, compile-time `CPAAC_FW_REAL`),
   not `/rw_data`.

## Not included

Hyundai / LG / Apple files (the car's `vbtd`, `libCarPlayAppFramework.so`, GStreamer, firmware) are never
copied into the repository or the stick; the shim is built against Debian's glibc and loads the car's own
framework at run time.

### NDG's own change: the car from cars.json (2026-12-24)

- `src/cars_gen.rs` is generated from `tooling/modules/ev-model/cars.json` by `gen_cars.py` (do not edit it).
- `ev.rs`: `select()` picks the car (config keys `ev_cartype`, `ev_pvv`, `ev_cap_wh`); battery size, plug powers, the
  charging model's power axis and (with `wh_per_km`) the consumption model come from that entry. Without those keys
  every byte is as before (the IONIQ 5 77.4 kWh reference). `read_soc` also reads NDG's CAN state file.
- Untested on a car; `worker.sh` only sets `ev=1` with Untested features on.

## Ported later from addioCable (2026-12-24): cpaac.c

Hand-ported into `../cpaac/cpaac.c` from upstream `vendor/cpaac.c` (nothing else from these commits):

- `2970278`, `fb1b575` (prompts and chimes at double speed, crash mid-drive): a mono Opus alert / alt-audio
  stream written to the framework's stereo 48 kHz device is upmixed, and resampled when the rates differ, in
  `snd_pcm_writei` / `snd_pcm_mmap_writei`; the playback device is `AudioStreamContext+0x80` (`+0x78` is the
  capture one); `snd_pcm_delay` is scaled for a resampled handle. Not ported: the 48 kHz-only Opus offer for
  those entries (`cpaac.altopus48` / `cpaac.altopusall`) and the backtrace collection.
- `9044d20` (Android Auto silent after the fix above): no `snd_pcm_hw_params_*` hook is added here at all, so
  there is no symbol version to get wrong; the two compile-time diagnostic hooks that forward to a `*_near`
  function (`CPAAC_ALSA_WRITE_HOOKS=1`, off) now resolve `@ALSA_0.9.0rc4` with `dlvsym`, as upstream.
- `3b8d8f2` (pairing session): the pair-verify session the data-stream keys are derived from is retained
  (`CFRetain`) while it is kept, and used under a lock. Not ported: its vehicle-state lanes (not in this copy).
- `c6014b6` (session teardown): `AirPlayReceiverSessionTearDown` without streams forgets the tracked session
  before libAirPlay frees it, not only `AirPlayReceiverSessionPlatformFinalize`.
- `2970278` (light / dark): CarPlay follows the car's Day/Night UI theme (`/tmp/GUI_THEME_NIGHT` /
  `/tmp/GUI_THEME_DAY`, polled at 1 Hz during a wireless session; `/info` `nightMode`; the framework's
  `SetNightMode` calls answered with it). Not ported: the `iap2vs` / `ui_sync` part and the Ultra panels.

Not applicable: the screen / main-audio swap in `CpFrameworkModeChanges` (upstream v1.1.16, `73792d3`) fixes
code upstream added in `311e389`, after the `32c17d7` this copy is taken from; nothing here calls
`CarPlayAppFrameworkChangeModes` or `RequestUI`.

NDG differences in the port:

- The device's channel count and rate are not learned from hooked `snd_pcm_hw_params_set_channels` /
  `set_rate` / `set_rate_near` calls (which see every ALSA user in the process, Android Auto included) but
  read from the CarPlay framework's own `DeviceALSA::getChannels()` / `getSampleRate()`, found by name in the
  library `AudioStreamPrepare` lives in, after checking the object's vtable is `DeviceALSA`'s. A handle is
  converted only while a CarPlay stream that needs it is prepared on it, `snd_pcm_close` forgets it, and the
  first write checks the device's frame size. With no such stream the write hooks are one atomic load and the
  real call.
- The resampler advances by `stream rate / device rate` exactly (no rounded 16.16 step, so no drift), does
  its interpolation in 64 bits (a full-scale swing overflowed 32), waits (bounded) for a full non-blocking
  device, and leaves its state untouched when a write fails with nothing taken.
- Run-dir switches: `cpaac.noupmix` (no conversion) and `cpaac.theme` (`vehicle`, `sensor`, `dark`, `light`).
- The theme poll starts with the first wireless session and never forces light before AppProjection has
  given a sensor value when neither the car's theme files nor `cpaac.theme` decide.
