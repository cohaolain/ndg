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
