# Android Auto EV energy model on the Inster — feasibility & verdict

Settles whether we can ship the full Google-Maps EV "energy model" (SoC + usable
capacity in Wh + range + charge planning) from THIS head unit, re-verifies the prior
field-map claim from the binary, and nails down exactly how the reference project
(`willemcvu/egmp-aa-ev-feat`) actually does it on the same Gen5W platform.

Supersedes the hedged conclusions in `aa-ev-range-encoding.md` / `aa-ev-sensor-data-wiring.md`.
Method: `objdump`/`readelf`/`strings` triage + field-number extraction from the embedded
constants (protobuf-lite = no descriptor, so field numbers read from the `k*FieldNumber`
OBJECTs in `.rodata`). No REA. File offset = Ghidra addr − 0x100000. Reference repo read
read-only at `/tmp/egmp_ref` (commit cloned).

Our binaries: `firmwares/ioniq5_firmwares_output/extracted/rootfs/app/lib/libreceiver-lib.so`
(2.2 MB, x86-64, GAL/protobuf), `.../liblinux-head-unit.so` (receiver glue),
`.../app/bin/AppProjection`. Firmware S5W_L **260128**. Build tag in the lib:
`projectionprotocol/0.6.9-r3 … receiver-lib/1.5`, `AAP_1.5_334_231123`.

---

## TL;DR — the owner's challenge, answered

- **"Field 23 = DiagnosticsData" (prior pass) was WRONG, but the conclusion is right and
  stronger.** In OUR `SensorBatch` the fields are **1..22 only**; DiagnosticsData is
  **field 9**, and **there is no field 23 at all**. The modern Maps channel
  `SensorBatch.field 23 = VehicleEnergyModel` simply does not exist in our proto. There is
  **no energy / Wh / capacity / road-load message anywhere** in any of our AA binaries
  (exhaustive string + symbol sweep: zero hits).
- **The reference DOES work on Gen5W — but NOT by sending through a stock channel.** It
  found the *identical* limitation on its head unit (its GAL receiver's `SensorType_IsValid`
  accepts 1..21; `SensorBatch` has no field 23; protobuf-lite drops unknown fields) and
  overcomes it by **patching the native receiver library + the Java projection manager on
  disk** (persistent `/system` mod via NEMESIS). It hand-crafts the energy-model protobuf
  bytes and smuggles them out as a raw `SensorBatch(23)` frame through a repurposed send
  path. So "it worked on the repos" = "they patched the receiver," not "they sent more data
  over an existing API."
- **Can WE do it? YES — the same mechanism is replicable on our stack, and because we're
  Linux/x86-64 with a confirmed LD_PRELOAD root landing, it can be RAM-only** (runtime code
  patch + calling the already-exported low-level marshal/queue functions), not an on-disk
  patch. It is **substantial** (not the one-liner the old fuel-shim plan implied): it needs
  (a) a runtime patch to `SensorType_IsValid`, (b) a success reply to `SensorRequest(23)`,
  (c) the SDR augmented to advertise sensor 23 + `FUEL_TYPE_ELECTRIC`, and (d) a
  **hand-marshalled raw field-23 protobuf** pushed via `MessageRouter::marshallProto` +
  `queueOutgoing` (the typed `SensorBatch` class can never carry field 23).
- **"Range in metres" is a red herring for EV routing.** AA `FuelData.range` is metres by
  the Jetpack convention and our HU byte-caps it at 255 anyway — but Maps EV routing does
  **not** use that field. With the energy model, Maps computes range + charge stops
  server-side from Wh + physics. If we ship the model, the range field is irrelevant.

---

## 1. Field-map re-verification (goal 1) — from the binary, not the prior pass

Our `libreceiver-lib.so` is protobuf-**lite** (MessageLite paths, no FileDescriptorProto
embedded, `.proto` descriptor absent). Field numbers were read directly from the
`SensorBatch::k<Name>DataFieldNumber` static-const OBJECTs in `.rodata` (addr==file off):

```
field  1 = LocationData        field  9 = DiagnosticsData     field 17 = LightData
field  2 = CompassData         field 10 = NightModeData       field 18 = TirePressureData
field  3 = SpeedData           field 11 = EnvironmentData     field 19 = AccelerometerData
field  4 = RpmData             field 12 = HvacData            field 20 = GyroscopeData
field  5 = OdometerData        field 13 = DrivingStatusData   field 21 = GpsSatelliteData
field  6 = FuelData            field 14 = DeadReckoningData    field 22 = TollCardData
field  7 = ParkingBrakeData    field 15 = PassengerData       (highest field = 22)
field  8 = GearData            field 16 = DoorData
```

- **Correction to prior docs:** DiagnosticsData is **field 9**, not 23. The claim "our
  field 23 is DiagnosticsData" was a mis-read. The *real* situation is cleaner: our
  SensorBatch stops at field 22. **Field 23 does not exist.**
- The complete emittable sensor set is exactly these 22 classic AA messages. There is **no
  `VehicleEnergyModel`, no `EnergyData`, no `Battery*` sensor, no Wh/capacity/road-load
  field** — confirmed by:
  - symbol sweep of every `*Data` protobuf class (only the 22 above compile in);
  - string+symbol sweep of `libreceiver-lib.so`, `liblinux-head-unit.so`, `AppProjection`,
    `libAAPMediaFramework.so` for `energymodel|vehicleenergy|_wh|roadload|drivetrain|
    chargepower|SENSOR_VEHICLE` → **zero hits** (only "package_whtelist" typo noise).
  - Only two AA libs exist in `app/lib`: `libreceiver-lib.so` and `libAAPMediaFramework.so`
    (media only). No alternate/newer GAL receiver is shipped.
- `FuelData` populate path unchanged from prior RE: `fuel_level`, `range`, `low_fuel_warning`
  only, and the HU truncates `fuel_level`/`range` to a single byte in
  `LinuxSensorSource::reportFuelData` (`movzbl`). That stands.

So: **the gap is real and binary-confirmed.** Our receiver cannot *represent* the energy
model, let alone emit it, through any typed message.

## 2. Protocol generation & where the energy model lives (goal 2)

- Our stack reports **AAP 1.5** (`AAP_1.5_334_231123`), built from `receiver-lib/1.5`,
  `projectionprotocol/0.6.9-r3`. `Controller::sendVersionRequest` writes a classic version
  blob; `handleVersionResponse() :: Phone reported version major/minor`. Reference's wired
  capture shows phones negotiating protocol 1.7 — the *link* version floats, but the
  **sensor schema is fixed by the receiver lib**, and ours is the classic 22-field schema.
- `SensorBatch.field 23 = VehicleEnergyModel` is from the **Google Maps 26.43 schema**
  (reference recovered it from `com.google.android.apps.maps` protobuf-lite descriptors;
  see `reference/vehicle_energy_model.proto`). It is a late addition to the Maps/Gearhead
  side of the GAL sensor protocol. Our 2023-era receiver-lib 1.5 predates it. The gap is a
  genuine schema-generation gap, not a config toggle.
- Our SDR plumbing *is* EV-aware at the service level (same generation as the reference):
  `SensorSourceService.kSupportedFuelTypes = field 3`,
  `kSupportedEvConnectorTypes = field 4`, `Sensor.kSensorType = field 1`;
  `FuelType_IsValid` accepts **0..12** (so `FUEL_TYPE_ELECTRIC=10` is valid),
  `EvConnectorType_IsValid` exists. What's missing is purely the **SensorBatch payload**
  message, plus the type-23 gate.

## 3. How `egmp-aa-ev-feat` actually delivers it on Gen5W (goal 3) — the precise mechanism

Reference target: 2022 Ioniq 5 **US**, `NEEV.USA V015.012.260507` (S5W_M, Telechips ARMv7,
**Android 4.4.2/Dalvik**), rooted with NEMESIS. AA stack = `HKMC_GPM.apk/.odex` (Java
projection manager) + **`/system/lib/libautoreceiver_infobank.so`** (the native Google GAL
receiver, Infobank-wrapped — the sibling of our `libreceiver-lib.so`).

It is **head-unit-side and persistent** (a NEMESIS package, md5-gated, byte-for-byte backup,
restored on uninstall). Phone side is stock Maps. The design (their `docs/RESEARCH.md` §5d,
`tools/patch_library.py`, `gpm-ev/.../EvModelSender.java`), key point verbatim:

> *"`SensorType_IsValid` accepts 1..21 only. … `SensorBatch` has no field 23, and this
> protobuf-lite drops unknown fields. The energy-model batch can't go through the existing
> `SensorBatch` path."*

So they do all of:
1. **Library instruction patch** `SensorType_IsValid`: `cmp r0,#20 → cmp r0,#22`, so a
   type-23 `SensorRequest` parses instead of being dropped.
2. **Library instruction patch** `handleSensorRequest` default branch: reply **SUCCESS**
   (0) instead of −9 for the registered type-23.
3. **Library code-segment patch** repurposing `SensorSource::reportDiagnosticsData(uchar*,
   uint)` to **tail-branch into `queueOutgoing`**, turning the existing
   `nativeReportDiagnosticsData([B)` JNI into a **raw frame sender**. Java prepends the
   message type `80 03` (SensorBatch) and passes the whole serialized energy-model payload
   as bytes. (The typed class is bypassed entirely — this is the crux.)
4. **Java/GPM smali patch**: set `supported_fuel_types={ELECTRIC(10)}`,
   `supported_ev_connector_types={COMBO_1(4),J1772(1)}`, register sensor 23, and run
   `EvModelSender` every 5 s: build `SensorBatch{23: VehicleEnergyModel}` from a Base64
   **template blob** (recovered from Maps, seeded from a Ford Mach-E sample) with live
   values patched in — current energy = `ENERGYMAP×2 Wh`, capacity learned as `energy /
   SOC`, outside temp, cold-weather road-load bump.

Data source on their car is binder (`HEVManager.getHEVStatus`, nav battery packet
`EV_AVLBL_ENRG`) — all **read-only, no CAN TX**. Maps only reads `current_energy_wh`
(**must be >0 or it drops the model**) and `capacity_wh` on-device; the rest (road-load,
drivetrain, charge curves) ships to Google's servers for range/charge-stop prediction.

It does **not** bundle a newer receiver `.so`, and it is **not** phone-side. It patches the
*same generation* of receiver we have. That is the whole trick, and it is exactly what maps
onto our situation.

## 4. VERDICT for the Inster (goal 4) — CAN, RAM-only, with the exact method

**CAN.** Every function the reference reached by on-disk patching is **present and exported**
in our `libreceiver-lib.so`, and our platform (Linux/x86-64 + confirmed `/tmp/session_appmgr.env`
→ `LD_PRELOAD` landing into `AppProjection`) lets us do it **RAM-only / non-persistent**.
Our stock bounds, confirmed by disassembly:

| Site (our lib, file off) | Stock behaviour | Need |
|---|---|---|
| `SensorType_IsValid` 0x1146b0 | `sub $1; cmp $0x15; setbe` → types **1..22 valid**, 23 rejected | runtime-patch `0x15`→`0x16` so 23 parses |
| `SensorSource::handleSensorRequest` 0xde9f0 / `sendSensorResponse(int)` 0xde910 | type-23 request → failure/no-SUCCESS | force SUCCESS reply for 23 |
| `SensorSource::addDiscoveryInfo` 0xdad10 | advertises the stock sensor set + fuel/connector fields | add `Sensor{sensor_type=23}` + `FUEL_TYPE_ELECTRIC(10)` to the SDR |
| `SensorSource::sendSensorBatch(SensorBatch const&)` 0xdac00 | typed; **cannot carry field 23** (no slot; lite drops unknowns) | **do not use for 23** |
| `MessageRouter::marshallProto(ushort,MessageLite&,IoBuffer*)` 0xd3500 + `MessageRouter::queueOutgoing(uchar,void*,size_t)` 0xd33d0 / `ChannelManager::queueOutgoing` 0xe90c0 | low-level, type-tagged, encrypted send | **hand-marshal** `[80 03][field-23 submessage]` and push here |
| `FuelType_IsValid` 0xfa0d0 | 0..12 → ELECTRIC(10) already valid | no change |

So OUR energy-model shim (RAM-only, passive, no CAN TX):

1. **Land** `/tmp/aa_ev.so` into `AppProjection` via the known `EnvironmentFile`→`LD_PRELOAD`
   path (reverts on reboot). Constructor does the runtime patches below under `mprotect`.
2. **Capture the session pointers** the way the prior fuel shim does: interpose
   `CAndroidAutoInterface::setSpeedData` (0x6b040 in liblinux-head-unit) to grab the live
   `CAndroidAutoMain*`, then walk to the `SensorSource` / `MessageRouter` / channel.
3. **Patch gates in memory:** `SensorType_IsValid` cmp-immediate `0x15→0x16`; patch the
   `handleSensorRequest` default to reply SUCCESS for 23. (Byte-level, reversible.)
4. **Advertise:** ensure the SDR carries `Sensor{sensor_type=23}` and
   `supported_fuel_types=[ELECTRIC]` (hook `SensorSource::addDiscoveryInfo`, or re-encode the
   SDR buffer before send). Needed or Maps never asks for sensor 23.
5. **Emit the model:** on a 5 s timer, build the **raw `VehicleEnergyModel` protobuf bytes**
   (schema = reference `vehicle_energy_model.proto`; `battery.current_energy_wh` **>0**
   mandatory, `capacity_wh`, outside temp, and a static/Ford-seeded road-load+charge-curve
   template rescaled to capacity), wrap as `SensorBatch` field 23
   (`tag 0xBA 0x01` = (23<<3)|2, length-delimited), prepend message type `0x8003`, and push
   via the exported `MessageRouter::marshallProto`+`queueOutgoing` (or `ChannelManager::
   queueOutgoing`) on the captured channel. This is the Inster analogue of the reference's
   patched-`reportDiagnosticsData` raw path — we don't even need to repurpose
   `reportDiagnosticsData`, since the marshal/queue primitives are exported directly.

**Data source (passive, no CAN TX):** session D-Bus
`com.lge.hkmc.avn.appfunc.appphev /PhevInterface` → `get_bat_state` (SoC%) at minimum;
prefer an available-energy (ENERGYMAP-equivalent) signal if one is exposed, else set
`current_energy_wh = capacity_wh × SoC/100` with capacity assumed (Inster ~ nominal) and
optionally learned over time like the reference. Maps only needs `current>0` + `capacity`
on-device, so SoC + a capacity constant already satisfies routing; the rest of the model is
calibration that rides along to Google's servers.

**Feasibility caveats (honest):**
- This is real work: hand-marshalled protobuf + runtime patching of two gate sites + SDR
  augmentation + pointer capture. It is **not** the "just call `sendFuelData`" plan. But
  it is strictly RAM-only and reversible, and all primitives are exported.
- Runtime offsets are build-specific (260128). The cmp-immediate patch and symbol lookups
  must be re-derived per build (we have 260128 here).
- The energy-model template values (road-load, charge curves) are vehicle-specific; a
  Ford-seeded template is enough to make Maps turn routing on (reference proved Maps accepts
  non-Ford senders), refined later from Inster BMS data.
- Not witnessable on the current live VM (no app-manager/systemd, AppProjection context
  incomplete — see AGENTS.md §0b walls); this is a static-RE feasibility verdict.

**If one insisted on "no code patching at all":** then it is **CANNOT** — the typed
`SensorBatch` has no field 23 and lite protobuf discards unknowns, and `SensorType_IsValid`
rejects 23, so with zero binary/runtime modification the energy model cannot leave this HU.
The feasibility hinges entirely on the (RAM-only) gate patch + raw send, exactly as the
reference's (on-disk) patch does.

## 5. "Range in metres" clarified (goal 5)

- AA `FuelData.range` is **metres** (Jetpack `EnergyLevel.getRangeRemaining()` → metres);
  a km value is a 1000× error. Our HU additionally byte-caps it (0..255). So the FuelData
  range field is useless for an EV's hundreds-of-km range **regardless of unit**.
- But this is moot for Maps EV routing: **Maps does not derive EV range from `FuelData.range`.**
  It uses the `VehicleEnergyModel` (Wh + physics) and computes range + charge stops
  server-side. The reference explicitly abandoned the fuel sensor for exactly this reason.
- Therefore: if we ship the energy model (§4), ignore `FuelData.range` entirely. `fuel_level`
  (SoC%, byte-clean) can still be sent over FuelData as a simple battery-gauge indicator,
  independent of the routing model.

## Key offsets (260128, file offsets)

`libreceiver-lib.so`:
`SensorType_IsValid` 0x1146b0 · `FuelType_IsValid` 0xfa0d0 · `EvConnectorType_IsValid` 0xfa110 ·
`SensorSource::sendSensorBatch` 0xdac00 · `::addDiscoveryInfo` 0xdad10 ·
`::reportDiagnosticsData(uchar*,m)` 0xdc330 · `::sendSensorResponse(int)` 0xde910 ·
`::handleSensorRequest` 0xde9f0 · `::routeMessage` 0xe00b0 ·
`MessageRouter::marshallProto(t,MessageLite&,IoBuffer*)` 0xd3500 ·
`MessageRouter::queueOutgoing(h,Pv,m)` 0xd33d0 · `ChannelManager::queueOutgoing` 0xe90c0.
SensorBatch field numbers in `.rodata` at 0x1b4174..0x1b41cc (table §1).

`liblinux-head-unit.so`: `CAndroidAutoInterface::setSpeedData` 0x6b040 (pointer capture) ·
`CAndroidAutoInterface::sendFuelData` 0x6ace0 (SoC-only gauge path, §5).

## Sources
- OUR binaries, firmware 260128 (paths above).
- Reference `willemcvu/egmp-aa-ev-feat` (read-only): `docs/RESEARCH.md` (§2 wire format,
  §4 native-lib findings, §5/§5d patch design), `docs/DATA-SOURCES.md`,
  `reference/vehicle_energy_model.proto`, `tools/patch_library.py`,
  `gpm-ev/src/.../EvModelSender.java`. Built on NEMESIS + HMG Leafia Plus; cites
  aa-proxy-rs (`src/ev.rs`, `src/protos/ev.proto`) for the SDR/sensor-23 handshake.
- Jetpack `androidx.car.app.hardware.info.EnergyLevel` (range in metres).
