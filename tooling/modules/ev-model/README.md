# ev-model — EV range + charging model for Google Maps (Android Auto)

![Android Auto page](img/aa.jpg)

**What you see:** hub › Android Auto › "EV range in Google Maps" (`AA_EV_MODEL`, default on). Maps shows arrival SoC
and plans charge stops with charge-time estimates.

**How:** `ev-model/arm.sh` injects `bin/ev_aa_model.so` into the running AppProjection (no restart). It swaps 5
validated pointers in libreceiver-lib, each checked against its original first, so the car advertises sensor 23
(Google Vehicle Energy Model v1.2) and answers it: mass, 49 kWh per 100 displayed SoC % (was 46; measured ~500 Wh per displayed % + CAN 0x56D), displayed SoC (session-bus `/PhevInterface`),
regen, and 9 charger tables built from the EVKX curve (80 kW peak; modelled DC 10→80 % 31 min, 11 kW AC 10→100 % 4.4 h).

**Race / timing:** the sensor list is exchanged **once per phone connection**, so it must be loaded before the
phone connects. `payload.sh` starts it at plug and waits up to 240 s for AppProjection. A phone that is already
connected needs one reconnect. **Persistence:** process memory only; restoring the pointers = disarm in place.
Docs: `features/ev-model-publishing/`.

**Per-car data:** `cars.json` (→ `gen_cars.py` → `cars_gen.h`, built into the .so). A car is picked by its MICOM car type
(`CARTYPE`, else `PVV`, from `/tmp/.ndg_car.conf`) or `EV_AA_CAR`; the battery size (the `AA_EV_CAP_WH` setting, also read
as `EV_AA_CAPACITY_WH`, else the BMS value via CAN) picks the variant. Variants: Inster 49 kWh (tested) and 42 kWh
(estimate), IONIQ 5 Long Range 77.4 kWh (community, from marcelkantor: road load and 800 V curve from Open-HMG's
projection-ev-routing; not calibrated), EV6 Long Range 74.0 kWh (community) and Standard Range 58 kWh (estimate); the EV6
has no charging curve yet.
To add a car or a curve, edit `cars.json` with a published source and open a pull request.
**SoC:** the cluster value from `ndg_canrx` (floored like the cluster, Oldcustard), else D-Bus `get_bat_state`; junk
doubles from 3D-High cars are rejected (Oldcustard, ultragain). The last valid SoC is used for 2 min, then no model.
Build: `build_ev_aa_model.sh` (docker debian:jessie, or `CAR_LIBS=<car /lib>` against the car's own glibc, Oldcustard).
