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
