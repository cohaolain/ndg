# On-car recordings — DAW / speed-limit read-side + what was (and wasn't) captured

Source: the maintainer's own stick (mounted read-only; copied locally for analysis, stick unmounted). `recordings/can/`
holds several `ndg_canrx` sessions (2026-12-10 → 2026-12-12), plus `logs/<ts>/hu_can_tx.log` (the HU→MICOM
`SetCANMicomRecv` eavesdrop). ~139 MB of CAN RX across the sessions.

Recording format: `can_all.log` lines `<t_ms> canN <ID> <dlc> <bytes>`, epoch in the header line (same as
`power-charts/RECORDING-drive*.md`). Decoder: `ndg_canrx` fields are little-endian u64 of the 8 data bytes
(`u = sum(d[k]<<8k)`), exactly as `candb_gen.h` masks them. Confidence: **C** confirmed on this data · **H** high ·
**I** inferred · **U** unknown.

## 1. DAW setting is readable on the bus (confirms the read side for the profile screen)
`0x53E` LKAS12 carried 341 frames in one drive. Decoding the documented fields:
- **`CF_Lkas_Daw_USM = (u>>37)&0x7` = 0** throughout — the DAW **setting** as the GW echoes it (on/normal here; the
  maintainer had DAW on). This is the 3-bit field the profile page reads to show the current DAW state. **[C]**
- `CF_LkasDawStatus = (u>>40)&0x7` cycled **5 / 4 / 0** — the live attention status (not the setting). **[C]**

So the profile page can show "DAW: currently on" from `0x53E`, and (once the write is approved + captured) confirm a
change took effect by watching this field. It does **not** prove the HU→GW write value (that is the RE doc's job).

## 2. Speed-limit (TSR) is readable too
`0x157` GW_WARNING_PE_02 carried 452 frames. `CF_Lkas_TsrSpeed_Display = B1` showed real road limits
**30 / 50 / 60 / 80 km/h** over the drive, and `CF_Lkas_TsrStatus = (B0>>2)&0x3` was mostly 0 with brief 3s. **[C]**
This is the input side (what the camera reads); the **warning on/off** is the USM setting in the RE doc, not visible as
a distinct on-bus setting field here.

## 3. No turn-by-turn / USM frames were captured this time (expected)
- `hu_can_tx.log`: the populated sessions (47k / 94k lines) are almost entirely the routine HU→MICOM chatter
  (`0x2A4`, `0x12F`, `0x54F`, `0x11F`, …). **No `0x115 / 0x123 / 0x1E7 / 0x227 / 0x558` (nav / precond) and no `0x065 /
  0x06B` (DAW / speed-limit USM)** appear — the maintainer didn't run native navigation or toggle those Settings during
  these runs, and the nav path only emits when guidance is active. **[C]** This matches the long-standing note in
  `aa-cluster-tbt/README.md` ("hu_can_tx captured nothing for nav in most sessions").
- The CAN RX recordings likewise carry **no** `0x115/0x1E7/0x227` (those are HU→vehicle M-CAN TX, not on the RX buses
  captured here). So this batch gives **no fresh AppNavi TBT reference frames** — the TBT flicker fix
  (`fix/tbt-cluster-flicker`) therefore rests on the existing AppNavi RE + the "Drive 1 / Round 3" captures, not on new
  data. **[C]**

## 4. What a next capture should get (the two open items)
To un-gate the DAW / speed-limit write and to give the TBT work fresh reference frames, one short session with the
full build + stick in:
1. **Toggle DAW off↔on and Speed-limit off↔on in the car's Settings** → `hu_can_tx.log` records the two
   `SetCANMicomRecv` frames → pins the real on-wire ID + the OFF value (see `USM-DAW-SPEEDLIMIT-RE.md` §capture).
2. **Drive a short route under native navigation** through a couple of junctions and one lane strip → `hu_can_tx.log`
   records AppNavi's own `0x115/0x123/0x1E7/0x1E8` + lane TP `0x4E1/0x4CF` → confirms the TBT frames and unblocks lane
   guidance (`aa-cluster-tbt/README.md` "Lane guidance").

(How to re-run the decode: `gcc -O2 -o /tmp/ndg_canrx_host tooling/modules/can-rx/ndg_canrx.c` then
`--timeline <can_all.log> 1000`, or a short awk over `0x53E`/`0x157` as above.)
