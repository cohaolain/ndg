# Android Auto EV range/SoC encoding — verdict + reconciliation

Companion to `aa-ev-sensor-data-wiring.md` (our HU-side `sendFuelData` RE).
Settles: what unit/encoding the AA `FuelData.range` field expects, whether our
single-byte cache read truncates it, and how a usable Inster range + SoC should
actually be fed to the phone.

Reference studied (read-only, GitHub):
- **`willemcvu/egmp-aa-ev-feat`** — "energy model + live vehicle data to Android
  Auto so Google Maps treats a Gen5W Hyundai/Kia like a native Google EV."
  Target there: 2022 Ioniq 5, NEEV.USA V015.012.260507, **GPM (Java) receiver**.
  Key files: `reference/vehicle_energy_model.proto`, `docs/ENERGY-MODEL.md`,
  `docs/DATA-SOURCES.md`, `gpm-ev/src/.../EvModelSender.java`, `test/ScaleTest.java`.
- Supporting: Jetpack Car App Library `androidx.car.app.hardware.info.EnergyLevel`;
  the `android-auto` Rust crate's `FuelLevel` proto.

---

## TL;DR verdict

1. **AA `FuelData.range` is in METRES**, not km (AA/Jetpack convention:
   `EnergyLevel.getRangeRemaining()` returns metres). fuel_level is a **percent
   0–100**. So a raw-km value in `range` is already a 1000× unit error.

2. **The reference never uses the FuelData sensor for EV range at all.** It feeds
   Google Maps through a completely different, newer channel: **`SensorBatch`
   field 23 = `VehicleEnergyModel`** — current energy and capacity in **Wh as full
   int32**, plus road-load / drivetrain-loss / charge-power / charge-time tables.
   Maps computes range and charging **server-side** from that model. There is **no
   km/metre range field** in the model; energy is Wh. This is the "model" the task
   asked about, and it sidesteps any range-field cap entirely.

3. **Our HU cannot emit that model.** `libreceiver-lib.so` (260128/260820) is the
   *classic* AA proto generation. Its `SensorBatch` has
   AccelerometerData/Compass/Speed/Fuel/Rpm/Hvac/Gear/Odometer/Diagnostics… and
   **no `VehicleEnergyModel`/energy field**. The reference's field 23 is from the
   Google-Maps-26.43 schema (`cdim`), a much later protocol our GAL stack predates.
   (Our SensorBatch field 23 is `DiagnosticsData`.) So the "right" EV channel is
   not available to us without replacing the receiver stack.

4. **Our byte-cache finding stands: `FuelData.range` is truncated to a single byte
   (0–255) on this HU.** Combined with (1), the FuelData range field is a dead end
   for a real EV range (metres → 255 m is nothing; even if a host read it as km it
   saturates for an Inster at >255 km). **SoC% via `fuel_level` is clean (0–100
   fits a byte) and is the reliable EV indicator to send.**

---

## 1. The range unit (goal 1)

- **Jetpack `EnergyLevel.getRangeRemaining()` → metres** (official Car App Library
  docs). This is the phone-side surface of the vehicle's range-remaining sensor;
  on a projection device it is fed by the AA `FuelData`/energy sensors. So the AA
  wire convention for a range-to-empty is **metres**.
- The `android-auto` Rust crate proto declares `FuelLevel { int32 fuel_level;
  int32 range; bool low_fuel; }` with no unit comment — consistent with "range is
  an int the host scales as metres", fuel_level a percent.
- The reference does not contradict this: it simply **does not put range on the
  FuelData sensor**. It judged the fuel sensor inadequate for EV routing and used
  the energy model instead (Maps derives range from Wh + physics server-side).

**Conclusion:** if anything were to use `FuelData.range`, it must be **metres**.
A km number is wrong by 1000×. But see §3 — the byte cap makes the field unusable
for EV range regardless of unit.

## 2. The real "model" the reference sends (goal 4 context)

`reference/vehicle_energy_model.proto` (`VehicleEnergyModel`, SensorBatch field 23),
all energy in **Wh (int32, no truncation)**:
- `Battery`: `current_energy_wh` (field 1.3; **must be >0 or Maps drops the model**),
  `capacity_wh` (1.4; the 100 % point for Maps' battery %), reserve energy,
  outside_temp_c, air_density, power limits.
- `RoadLoad` A/B/C (N, N/(m/s), N/(m/s)²); `DrivetrainLoss`; `BatteryLoss`;
  `AuxPower` vs outside temp; `ChargePowerLimits`; `ChargeTimeTables`
  (charger-power → (headroom-to-full Wh, seconds-to-full)).
- Maps reads only current energy + capacity on-device (battery % + change metrics);
  the rest is shipped to Google's servers for range/charge-stop prediction.
- `EvModelSender.java`: re-sends every 5 s; `current_energy_wh = ENERGYMAP×2`
  (BMS available energy, 2 Wh/unit), `capacity_wh` learned as `energy / SOC`
  (≈62.9 kWh on the owner's degraded car); charge curves rescaled to learned
  capacity (`scaleTemplate`), validated in `ScaleTest.java`.
- Return channel: the phone can send `INSTRUMENT_CLUSTER_VEHICLE_ENERGY_FORECAST`
  (0x8008, arrival SOC / distance-to-empty) back to the cluster/HUD.

This is the gold-standard EV encoding. **It is Wh-based and cap-free**, which is
precisely why the reference chose it over the fuel-gauge range byte. None of it is
expressible on our current SensorBatch (§TL;DR 3).

Note the reference also confirms our "battery callback is the phone's battery"
red herring: `BatteryStatusNotification` is the connected phone's battery, not
vehicle data (same as our `aa-ev-sensor-data-wiring.md` §TL;DR).

## 3. Reconciliation with our byte-cache finding (goal 2)

Re-examined against the reference "model" (which tells us what *should* be sent):

- `CAndroidAutoMain::sendFuelData` copies the full `AAPFuelData` ints into the
  cache (`+0x806cc…`), but `LinuxSensorSource::reportFuelData` reads them back with
  **`movzbl 0xc` (fuel_level) and `movzbl 0x14` (range)** — one byte each — before
  calling `SensorSource::reportFuelData(bool,int,bool,int,bool,bool)` →
  `populateFuelData` (which then stores a full int32 whose value is already ≤255).
- The byte at +0x14 **is** the range value's low byte, not a flag/index: presence
  is a separate dword at +0x10 (`rangePresent`), warning a separate byte at +0x1c.
  So the truncation is real and specific to range (and fuel_level).
- `fuel_level` = SoC% 0–100 → the byte read is lossless. **SoC is clean.**
- `range` → whatever int we pass, only `value & 0xFF` reaches the proto. With the
  AA metre convention, that is at most 255 m; if some host misread it as km it caps
  at 255 km. **Either way it cannot carry an Inster's ~300–355 km.**

So the single-byte read is confirmed as a hard cap on `FuelData.range`, and the
reference shows the field is the wrong vehicle for EV range anyway.

## 4. Recommended encoding for our RAM-only `sendFuelData` shim (goals 3 + 4)

Source (passive, already have): session D-Bus
`com.lge.hkmc.avn.appfunc.appphev /PhevInterface` — `get_bat_state` (SoC%),
`get_distance_to_empty` (DTE km), `get_motor_power_kw`. No CAN TX.

**SoC — send it, it works:**
```
AAPFuelData.fuelLevel      = clamp(SoC%, 0, 100)   // byte-clean; Maps/AA battery gauge
AAPFuelData.lowFuelPresent = 1
AAPFuelData.lowFuelWarning = (SoC <= 15)           // "low battery" flag, bool, works
```
This drives the phone's energy/fuel gauge with a correct battery percentage — the
reliable, user-visible EV state on our stack.

**Range — do NOT put a real range on this field.**
- Leave `rangePresent = 0` (don't advertise a bogus range), because:
  - the byte cap makes any value >255 saturate, and
  - the AA unit is metres, so a km DTE is a 1000× error and a metre DTE (≤255 m)
    is meaningless.
- There is **no scaling** that fixes a byte+metre field to show hundreds of km, so
  "range in 10-km / 2-km units" does not help: the host would still interpret the
  number as metres. Treat `FuelData.range` as unusable for EV range and don't ship it.
- (If a coarse, clearly-labelled indicator were ever wanted, the only honest use of
  the byte would be `min(SoC, 255)` or a 0–100 "percent-style" proxy — not kilometres.)

**For a genuinely usable range/charge-planning to Google Maps:** the only correct
mechanism is the `VehicleEnergyModel` (Wh-based) that the reference uses — and that
channel does **not exist** in our 260128/260820 `libreceiver-lib` SensorBatch. That
is the limiting factor, not an encoding choice. Options, all out of scope for the
RAM-only fuel shim and flagged for follow-up:
  1. Accept SoC-only over FuelData now (what this shim does).
  2. Investigate whether a newer vendor AA stack / GAL update ever lands an
     energy-model field, or whether `SensorSource::reportDiagnosticsData(uchar*,
     size_t)` could carry a raw blob the phone accepts (unlikely on this GAL gen —
     our field 23 is DiagnosticsData, not the Maps `cdim` energy model).

## 5. Runtime checks to close this out

- Confirm FUEL (sensor type 6) is advertised: watch the HU log line emitted by
  `LinuxSensorSource::sendFuelData` (off 0x3a010) on each push; if the phone's
  battery gauge tracks SoC, the SoC path is proven end-to-end.
- Empirically confirm the metre interpretation once if ever curious: send
  `fuel_level=50, range=200` and observe the phone — but given the byte cap this is
  academic; keep `rangePresent=0`.

## Sources
- Reference impl: `willemcvu/egmp-aa-ev-feat` —
  `reference/vehicle_energy_model.proto`, `docs/ENERGY-MODEL.md`,
  `docs/DATA-SOURCES.md`, `gpm-ev/src/com/google/android/projection/protocol/EvModelSender.java`.
- Jetpack `androidx.car.app.hardware.info.EnergyLevel` (range remaining in metres).
- `android-auto` Rust crate `FuelLevel` proto.
- Our binaries: `work/rootfs_260820/app/lib/libreceiver-lib.so` (SensorBatch field
  set — no energy model), `firmwares/.../rootfs/app/lib/liblinux-head-unit.so`
  (byte reads in `reportFuelData`), per `aa-ev-sensor-data-wiring.md`.
