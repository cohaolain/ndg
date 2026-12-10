# EV model publishing — VehicleEnergyModel into Google Maps

**Status: 🧪 v2 — loads into the RUNNING AppProjection via `ndg_inject` (no restart); host-tested
against the real `libreceiver-lib.so` + car glibc; on-car runtime UNTESTED** (needs AA + phone).
v1 (LD_PRELOAD via `/tmp/session_appmgr.env` + AppProjection restart) never loaded on-car: the vendor
launcher ignores that env file ("up but shim NOT mapped").

## What
Feed Google Maps an EV energy model so it does trip-range + charge-stop planning. Our AA receiver (AAP 1.5)
predates the `VehicleEnergyModel` channel, so we patch the receiver RAM-only to emit it. Rides AppProjection
→ works **wired USB and wireless**.

## How it works (v2; all addresses validated vs `libreceiver-lib.so` sha256 `124796e1…`)
`85-aa-ev-model.sh` stages `ndg_inject` + `ev_aa_model.so` to an exec-capable tmpfs (`/run/.ndg_ev_bin`) and
dlopen()s the shim into the live AppProjection. The constructor validates 7 exported symbols (dlsym == base+RVA),
7 prologues and every slot's current value, then swaps **5 pointers** (original kept, `disarm` restores):

| slot (lib vaddr) | original | why this slot |
|---|---|---|
| GOT `0x416bd0` | `SensorType_IsValid` `0x1146b0` | only called via PLT (3 parsers incl. `SensorRequest` @0x170ff2) → type 23 valid, no .text write |
| GOT `0x4181e0` | `SensorSource::handleSensorRequest` `0xde9f0` | sole caller `routeMessage` @0xe0117 via PLT → reply SUCCESS for 23 |
| `_ZTV12SensorSource`[7] `0x40a920` | `addDiscoveryInfo` `0xdad10` | add 23 to the sensor set (this+0x28) **just before discovery is built** |
| `_ZTV12SensorSource`[0]/[1] `0x40a8e8`/`0x40a8f0` | D1 `0xe0ad0` / D0 `0xe0b60` | forget the object before it is freed (sender lifecycle) |

A worker thread sends the `VehicleEnergyModel` (SensorBatch field 23, frame `80 03 BA 01 …`) every 5 s via
`MessageRouter::queueOutgoing` `0xd33d0`, only while the sensor channel is open (this+0x08, the same gate
`sendSensorBatch` uses). At discovery it also adds FuelType ELECTRIC(10) and connectors {2 Type2, 5 CCS2} **only
if the head unit advertises none** (`EV_AA_FUEL_FIX=0` / `EV_AA_CONNECTORS=0` to disable).
Data: SoC from session D-Bus `/PhevInterface get_bat_state` (refreshed every 30 s) × `EV_AA_CAPACITY_WH` (49000).
Control FIFO `/tmp/ev_aa_model.cmd` (`status|arm|disarm|reload|soc N`), config `/tmp/ev_aa_model.conf`, log
`/tmp/ev_aa_model.log` (copied to the stick by a background watcher). LD_PRELOAD still works (same code path).

## Timing (discovery)
AA advertises sensors once per connection. **Tap 85 before the phone connects** → the first connection carries
sensor 23 (no replug). If a phone is already projecting when it loads, that session cannot learn it → replug /
toggle AA once (85 detects this: wired AOA `18d1:2d0x` or established `:5288`, and says so).

## On-car success markers (shim log)
`landmarks VALIDATED` → 5× `HOOK INSTALLED` → `ARMED:` → (phone connects) `SENSOR 23 ADVERTISED` →
`PHONE REQUESTED sensor 23` → `sensor channel N OPEN` → `ENERGY MODEL SENT #1: … Wh of 49000 Wh (soc=…%)`.

## Code / refs
`dev/tooling/`: `bin/ev_aa_model.so`, `modules/ev-model/{ev_aa_model_shim.c,build_ev_aa_model.sh,85-aa-ev-model.sh}`,
injector `bin/ndg_inject` (`modules/aa-wireless/native/ndg_inject.c`) · evidence `../evidence/aa-energy-model-feasibility.md`,
`dev/tooling/evidence/aa-ev-model-shim-deltas.md`, `../evidence/aa-ev-range-encoding.md`.

## Reference projects (external)
- **hmg-api** / `egmp-aa-ev-feat` — the receiver-patch pattern this is modelled on: patch the GAL receiver's
  validator to accept sensor type 23, stub the request handler, hand-marshal the energy-model protobuf, and
  register the sensor as ELECTRIC with live SoC/energy. We do the equivalent **RAM-only** (LD_PRELOAD) instead
  of their on-disk ARM patch. (URL: see the energy-model evidence doc / memory `carplay-aa-projection-feasibility`.)
- **MurzzZ/gen5w_l-s5w_l** — https://github.com/MurzzZ/gen5w_l-s5w_l : our exact platform; EV/projection patches to cross-check offsets.
- **LocalPaperAI/ioniq6-carplay** — https://github.com/LocalPaperAI/ioniq6-carplay : sibling Gen5W projection stack.
- AA bring-up (prerequisite) lives in `../aa-wireless/README.md`.

## Validation / open (honest)
- ✅ Offsets/slots EXACT in the binary. GLIBC deps ≤2.17. Host test: real libreceiver-lib + car ld-linux/glibc,
  fake SensorSource built like liblinux-head-unit → inject, real-vtable discovery contains `0a 02 08 17`,
  SensorRequest(23) via real `routeMessage` → `80 02 08 00`, energy-model frames, disarm/arm/revert restore all slots.
- ⚠ UNTESTED on-car at runtime. Assumptions to confirm on a wired-USB-AA test:
  `get_bat_state` unit (SoC% vs state); the exact `VehicleEnergyModel` wire bytes Maps accepts; whether Maps
  activates on first connect vs a replug; the Inster pack capacity + E-GMP road-load/charge-curve (currently
  Ioniq-5 placeholders). `FuelData.range` is metres+byte-capped → unused (Maps derives range from the Wh model).

## On-car (late): SoC in Maps WORKS; "Unknown charge time" → fixed model (not yet on-car)
Cause: the frame (ported from the E-GMP mod) did not follow Google's VehicleEnergyModel v1.2 schema
(public copy: kangrio/CarService-AOSP `proto/energy_model.proto`; Open-HMG projection-ev-routing `docs/ENERGY-MODEL.md`):
- **field 8 ChargingCurves was missing** — that is where Maps' charge-time tables live
  (`8.1 { 1 input_power_watts, 2 repeated { 1 energy_to_full_wh, 2 time_to_full_secs } }`);
- we sent the Ioniq 5 800 V DC curve as **field 4, which is MaxRegenPower**;
- **field 1.2 is mass_kilograms**, we sent a reserve-Wh number there.
New frame (2.4 KB): 1 VehicleInfo {mass 1500 kg, level Wh, capacity Wh, air density, outside temp, peak motor 85 kW,
max charge 85 kW}, 2 road load, 4 regen limit (60 kW → 10 kW near full), **8.1 Inster charge tables for 9 charger powers**
(350/150/100/50/25 kW DC, 11/7.4/3.7/2.3 kW AC; 29 points each, headroom descending as Open-HMG verified on-car).
Inster model: **EVKX "INSTER Long Range" DC curve** (80 kW peak, 10→80 % 30.9 min, 0→100 % 65.7 min, 46 kWh in, 5 % loss; pasted by the maintainer), OBC 10.5 kW. Car's own BMS estimates for comparison (CAN 0x56A DC / 0x55E AC "time to target"): 23.5 %→100 % DC 83 min, 68 %→100 % DC 72 min (EVKX: 55 / 38.5 min); AC 23.5→90 % 225 min, 68→90 % 100 min (≈ 6–8 kW average, i.e. not an 11 kW assumption).
The charge prediction itself runs on Google's servers; whether Maps now shows times needs an on-car check.
A shim already mapped in AppProjection keeps the old code until an ignition cycle.
