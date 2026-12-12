# Auto-apply profile (persistent vehicle-settings profile, re-applied at plug)

**Status: 📐 screen + settings + apply module built and host-tested; the actual vehicle-setting WRITE is RE'd and
documented but HARD-GATED OFF — nothing is sent to the car yet.** See the gate below.

## What
A user-configurable, **persistent** profile of vehicle settings that NDG re-applies **at every plug** (and when you
change it in the hub). The car turns these settings **on at startup** normally; the profile only overrides the ones you
explicitly set, and **defaults every setting to "Leave"** (don't touch it). First version covers the two the maintainer
named:
- **Driver Attention Warning (DAW)** — the coffee-cup "take a break" nag.
- **Speed-limit warning** — the over-speed / speed-limit chime.

Each is **tri-state**: **Leave** (default — the car's own behaviour), **Off** (force off at start), **On** (force on).
The schema is deliberately extensible (more USM/ADAS toggles can be added as `PROFILE_*` keys later).

Hub: **DRIVE › Profile** (`NdgProfile.qml`). Settings persist on the stick in `ndg-settings.conf` (`PROFILE_DAW`,
`PROFILE_SLW`), survive NDG reboots, and are applied by `modules/profile/apply.sh` at plug (`payload.sh`) and on change
(`core.settings-apply`).

## ⚠ Safety gate — why nothing is sent to the car yet
Turning DAW / speed-limit warning **off** is **not** an NDG-side tweak: it means **sending a vendor USM (user-settings)
frame to the vehicle over CAN via MICOM `SetCANMicomRecv`**, with **new CAN IDs (0x065 / 0x06B)** that are **outside the
`dev/AGENTS.md` CAN-TX allowlist**, and these are **safety functions**. Per the standing rules that needs the
maintainer's **explicit written approval** and a **vendor-toggle capture** confirming the exact on-wire frame first.

So, right now, the apply module (`modules/profile/apply.sh`) is **hard-gated** (`PROFILE_USM_SEND=0`, a code constant,
**never** a user setting). It:
1. reads the user's profile,
2. reads the **current** DAW setting off the bus (receive-only — `0x53E CF_Lkas_Daw_USM`, always allowed),
3. **logs the exact frame it would send**, and
4. records that it **did not send it**.

The hub page says the same in plain language next to each toggle ("saved but not sent to the car yet"). No `profile`
build sends any safety frame on **any** car. The sender is intentionally **not wired** to a transmitter: when approved,
it will live in `modules/can-tx` with the new IDs added to the hard allowlist, parked-only, every frame logged — and
only then is `PROFILE_USM_SEND` set, under that approval.

## How DAW / speed-limit OFF actually works (RE)
Full objdump-verified reverse-engineering of AppSetup's own write path is in
[`USM-DAW-SPEEDLIMIT-RE.md`](USM-DAW-SPEEDLIMIT-RE.md). In short (confidence tags there):
- The Settings app sets a `modelUsm.*` property → `AppSetting_USMHandle::mmusSetUSMCANMicomRecvGeneral` builds an
  11-byte `SetCANMicomRecv` buffer `[IDhi, IDlo, 0x08, d0..d7]` and emits it.
- **DAW OFF** = **ID 0x065**, data `d5=0x0C, d6=0x30` (`d6 = busCode<<4`, OFF = busCode 3).
- **Speed-limit warning OFF** = **ID 0x06B**, data `d0=0x80, d1=0x20, d2=0x08, d7=0x20` (`d7 = busCode<<5`, OFF =
  busCode 1).
- **Not knowable statically (why the gate):** (1) the **true on-wire 11-bit M-CAN IDs** — micommanager may remap
  0x065/0x06B before transmit; (2) the GW re-encoding between the HU frame and the `0x53E` echo. Both need a live
  **vendor-toggle capture** (toggle the setting in the car's Settings with the stick in; `hu_can_tx.log` records it).

The read side is confirmed from the maintainer's own recordings — see
[`RECORDING-daw-tsr.md`](RECORDING-daw-tsr.md): `CF_Lkas_Daw_USM` (0x53E) and `CF_Lkas_TsrSpeed_Display` (0x157) decode
correctly, so the page can show the current DAW state and (once un-gated) confirm a change took effect.

## Files
- `tooling/modules/profile/apply.sh` — the gated apply module (tap `profile.apply`; reads tri-state profile + the bus
  DAW value; logs the intended frame; sends nothing while gated).
- `tooling/modules/homescreen-pages/NdgProfile.qml` — the **DRIVE › Profile** page: tri-state Leave/Off/On rows
  (`NdgTabRow`), with the gate clearly shown.
- `tooling/modules/MODULES.conf` — `[module profile]`: page `DRIVE | 35 | Profile`, keys `PROFILE_DAW` / `PROFILE_SLW`
  (`0,1,2`, default 0 = Leave).
- `tooling/payload.sh` (`# >>> mod:profile`) — applies at plug if any override is set.
- `tooling/modules/core/settings-apply.sh` (`# >>> mod:profile`) — applies on a hub change.
- `features/profile/USM-DAW-SPEEDLIMIT-RE.md`, `features/profile/RECORDING-daw-tsr.md` — the RE + the recording analysis.

## Host test (done)
`modules/profile/apply.sh` with `PROFILE_DAW=1` (force off) on a 2D/Inster mock: logs
`DAW -> OFF would send SetCANMicomRecv ID 0x065 [.. 0C 30 00]` then `NOT SENT - the USM write is gated off … The car's
settings are unchanged`, and exits 0. Confirms: it reads the profile + the bus state, documents the frame, and
transmits nothing.

## To un-gate (the remaining work, needs the maintainer)
1. **Approval** to add 0x065/0x06B (DAW/speed-limit USM) to the `dev/AGENTS.md` CAN-TX allowlist, parked-only, logged.
2. **A vendor-toggle capture** (toggle DAW off↔on and speed-limit off↔on in the car's own Settings, stick in) to pin
   the real on-wire ID + OFF value — see `USM-DAW-SPEEDLIMIT-RE.md` §capture.
3. Then: wire the sender in `modules/can-tx` (CANService allowlist + the parked interlock), set `PROFILE_USM_SEND=1`
   under that approval, add an "applied / confirmed on the bus" check using `0x53E`, and drive-test.
