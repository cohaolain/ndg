# Android Auto EV sensor-data wiring (SoC / range / power → phone)

Target: `rootfs/app/lib/liblinux-head-unit.so` (AA GAL receiver glue, 653 KB, x86-64,
BuildID `1426a62b…`), `rootfs/app/lib/libreceiver-lib.so` (GAL / protobuf),
`rootfs/app/bin/AppProjection` (vendor D-Bus glue). Firmware S5W_L **260128**.
Method: Ghidra headless (blacktop/ghidra Docker) + `objdump`/`readelf`. REA NOT used.
Convention: **file offset = Ghidra addr − 0x100000**; offsets below are FILE offsets.

---

## TL;DR

1. **How it's sourced:** `LinuxSensorSource` is a **passive consumer**. It never reads
   D-Bus / CAN / shm itself. It holds a pointer to a `SensorData` cache struct embedded in
   `CAndroidAutoMain` (`CAndroidAutoMain + 0x806c0`), stored at `LinuxSensorSource + 0x90`
   by `init`. A worker thread + on-change pushes forward whatever is in that cache to the
   phone via `SensorSource::reportFuelData` → `populateFuelData` (protobuf) in
   libreceiver-lib. The cache is filled **only** by the public setters
   `CAndroidAutoInterface::{sendFuelData,setHvacData,setSpeedData,…}`, which the vendor
   glue (`AppProjection`) is expected to call over its D-Bus links to micom/appfunc.

2. **Is EV already wired on 260128? NO.** `AppProjection` imports and calls only
   `setSpeedData`, `setCompassData`, `setLocationData`, `setGpsSatelliteData`,
   `sendDrivingData`, `sendNightModeData` (+ input/audio/video/pairing). It does **not**
   import `sendFuelData`, `setHvacData`, `setRpmData`, `sendOdometerData`,
   `setEnvironmentData`, `setGearData`, `sendTirePressureData`, `sendParkingBrakeData`,
   `sendTollCardData`, `sendDoorData`, `sendPassengerData`, `sendOdometerData`. So the
   **fuel/EV cache is never updated** — the phone only ever receives the zero-initialised
   `FuelData` sent once at `sendInitialSensorData`. EV SoC/range is absent from the AA
   sensor channel today. (The `CALLBACK_BATTERY_STATUS_NOTIFICATION` battery callback is
   the connected **phone's** battery coming *in* over GAL — not vehicle data — a red herring.)

3. **The infrastructure fully supports EV.** `CAndroidAutoMain::init` builds the sensor
   service descriptor with a **`FuelType` set** and a **`vector<EvConnectorType>`**
   (`emplace_back<EvConnectorType>`); libreceiver advertises
   `SensorSourceService::kSupportedFuelTypes` / `kSupportedEvConnectorTypes`. So the GAL
   layer exposes an EV-capable fuel sensor to the phone. Nothing is driving it.

4. **Plan:** our root daemon already has SoC/range/power from session D-Bus
   `com.lge.hkmc.avn.appfunc.appphev /PhevInterface` (get_bat_state / get_distance_to_empty /
   get_motor_power_kw). Publish those to a tmpfs file, and inject a RAM-only `LD_PRELOAD`
   shim into `AppProjection` that interposes the already-called
   `CAndroidAutoInterface::setSpeedData` to capture the live interface `this`, then
   periodically calls the **existing exported** `CAndroidAutoInterface::sendFuelData(AAPFuelData const&)`
   with `fuel_level = SoC%` (and `range = DTE`, see byte caveat). No CAN TX, no new D-Bus
   client in the AA process, no persistence.

---

## 1. Data-flow mechanism (decompiled)

### 1a. The cache and the passive reader
`LinuxSensorSource::init(SensorInfo const&, SensorData*)` @ **0x3af20**:
```
*(SensorData **)(this + 0x90) = param_2;      // store the cache pointer
// copy advertised sensor-type id set from SensorInfo(+0x10 rb-tree) into this+0x60
GalReceiver::registerService(*(this+8)); Thread::start();   // worker thread
```
Caller `CAndroidAutoMain::init(unsigned int)` @ **0x4eba0** constructs it:
```
*(LinuxSensorSource**)(this + 0x80108) = this_01;                 // the LinuxSensorSource
LinuxSensorSource::init(this_01,
      (SensorInfo*)(this + 0x80358),       // advertised sensor descriptor
      (SensorData*)(this + 0x806c0));      // <-- the live cache == CAndroidAutoMain+0x806c0
… sendInitialSensorData(this);            // one-shot push of the (zeroed) cache
```

`LinuxSensorSource::reportFuelData()` @ **0x39f80** — reads the cache and forwards.
Raw loads (objdump, confirms **widths**):
```
movzbl 0xc(%rax),%esi    ; arg: fuel_level   = BYTE  SensorData+0x0c   (CAndroidAutoMain+0x806cc)
mov    0x10(%rax),%edx   ; arg: rangePresent = DWORD SensorData+0x10
movzbl 0x14(%rax),%ecx   ; arg: range        = BYTE  SensorData+0x14   (CAndroidAutoMain+0x806d4)
mov    0x18(%rax),%r8d   ; arg: lowFuelPresent = DWORD SensorData+0x18
movzbl 0x1c(%rax),%r9d   ; arg: low_fuel_warning = BYTE SensorData+0x1c
call   SensorSource::reportFuelData(bool,int,bool,int,bool,bool)
```
Gated by `isHandled(this, 6)` (sensor-type 6 = FUEL) @ **0x394f0** and endpoint-present.
`isHandled(this,0xc)` guards HVAC, etc.

### 1b. The protobuf sink (libreceiver-lib.so)
`SensorSource::reportFuelData(bool,int,bool,int,bool,bool)` → `SensorSource::populateFuelData(FuelData*, …)` @ **0xdacb0**:
```
if (fuelLevelPresent) { FuelData.has|=1; *(int*)(fd+0x20) = fuel_level; }  // field fuel_level
if (rangePresent)     { FuelData.has|=2; *(int*)(fd+0x24) = range;     }   // field range
if (lowFuelPresent)   { FuelData.has|=4; *(bool)(fd+0x28) = low_fuel_warning; }
```
i.e. the standard Android Auto `FuelData { fuel_level, range, low_fuel_warning }` sensor
message. libreceiver symbols confirm EV support: `SensorSourceService::kSupportedFuelTypes…`,
`…kSupportedEvConnectorTypes…`, `FuelType_IsValid`, `EvConnectorType_IsValid`,
`BatteryStatusNotification`, `Range`, `FuelData`.

### 1c. The public ingress (what AppProjection *should* call)
`CAndroidAutoInterface::sendFuelData(AAPFuelData const&)` @ **0x6ace0** (exported):
```
cam = *(CAndroidAutoMain**)this;          // interface's member 0 is the Main*
if (cam) CAndroidAutoMain::sendFuelData(cam, param_1);
```
`CAndroidAutoMain::sendFuelData(AAPFuelData const&)` @ **0x46cc0**:
```
*(u64*)(this+0x806cc) = *(u64*)param;        // cache[0x0c..0x13] = AAPFuelData[0x00..0x07]
*(u64*)(this+0x806d4) = *(u64*)(param+8);    // cache[0x14..0x1b] = AAPFuelData[0x08..0x0f]
*(u32*)(this+0x806dc) = *(u32*)(param+0x10); // cache[0x1c..0x1f] = AAPFuelData[0x10..0x13]
if (this+0x80108) LinuxSensorSource::sendFuelData(...);   // -> logs + reportFuelData(), pushes now
```
So one `sendFuelData` call updates the live cache **and** immediately pushes to the phone.

### Reconstructed `AAPFuelData` (0x14 bytes)
Derived from the copy above + the byte/dword load widths in `reportFuelData`:
```c
struct AAPFuelData {          // sizeof 0x14
  int32_t fuelLevel;      // +0x00  percent 0-100  (only low byte reaches the proto)  <- SoC
  int32_t rangePresent;   // +0x04  bool
  int32_t range;          // +0x08  (only low byte reaches the proto -> 0..255)       <- DTE
  int32_t lowFuelPresent; // +0x0c  bool
  int32_t lowFuelWarning; // +0x10  bool
};
```
(`fuelLevelPresent` is not in the struct; it is taken from endpoint presence and is
effectively true whenever a projection session is up.)

**Byte-width caveat (important):** the HU's SensorData cache stores `fuel_level` and
`range` as **single bytes** (`movzbl`). `fuel_level` = SoC% fits 0-100 cleanly. `range`
is **capped at 0-255** of whatever unit — if the unit is km, an Inster at high charge
(~300-355 km WLTP) will **saturate at 255**; if meters, range is unusable. SoC% is
therefore the reliable EV indicator; treat `range` as best-effort and verify its unit/cap
at runtime. `low_fuel_warning` (bool) works and can be driven as a "low battery" flag.

---

## 2. Native-support verdict: NOT wired on 260128

`readelf -sW AppProjection | grep CAndroidAutoInterface` (UND imports = direct calls):

Present: `setSpeedData`, `setCompassData`, `setLocationData`, `setGpsSatelliteData`,
`sendDrivingData`, `sendNightModeData`, `setSystemInfo`, `sendKey/Touch/RotateEvent`,
`sendPairingState/AuthData`, `setAASettingStatus`, `setAudioMuteStatus`,
`sendNaviFocusChange`, `sendAudio/VideoFocusChange`, `requestByeByeMessage`,
`setInstanceI*CB`, `init`, `deinit`.

**Absent:** `sendFuelData`, `setHvacData`, `setRpmData`, `sendOdometerData`,
`setEnvironmentData`, `setGearData`, `sendDoorData`, `sendTirePressureData`,
`sendParkingBrakeData`, `sendTollCardData`, `sendPassengerData`.

AppProjection strings corroborate: it processes CAN speed (`NotifySpeedValueEvent`) and
gear (`gearInfoReceived`) only; there is no fuel/battery/SoC/range handling. Therefore
the vehicle's EV SoC/range is **not** fed to the AA FuelData sensor. The GAL descriptor
still advertises an EV-capable fuel sensor (FuelType/EvConnectorType built in
`CAndroidAutoMain::init`), so the phone would accept the data if we send it.

One open runtime check: whether sensor-type **6 (FUEL)** is in the advertised set that
`isHandled(6)` gates on (built into `SensorInfo` at `CAndroidAutoMain+0x80358` at
construction, config-driven). The presence of the FuelType/EvConnectorType descriptor
population makes this very likely, but confirm it (below). If it is *not* advertised, the
shim must additionally insert `6` into the handled-set rb-tree at `LinuxSensorSource+0x60`
after `init`, or into `SensorInfo+0x10` before `init`.

---

## 3. Wiring plan (RAM-only, passive, no CAN TX)

### Data source (already have)
Root daemon reads session D-Bus `com.lge.hkmc.avn.appfunc.appphev` object `/PhevInterface`:
`get_bat_state` (SoC %), `get_distance_to_empty` (DTE), `get_motor_power_kw` (kW). Passive.
Publish the latest tuple to a tmpfs file, e.g. `/tmp/phev_aa.bin` (atomic write), as
`{int soc; int dte_km; int flags;}`. (Power has no AA FuelData field; it can only ride the
RPM channel — `setRpmData` — as a proxy if desired, otherwise it is HMI-only.)

### Injection point (exact)
Interpose inside the **AppProjection** process (it owns the `CAndroidAutoInterface`):

- **Capture the instance:** interpose the symbol
  `_ZN21CAndroidAutoInterface12setSpeedDataEdbbbi`
  (`CAndroidAutoInterface::setSpeedData`, off **0x6b040** in the lib; already called
  continuously by AppProjection while projecting). On first call, stash its `this`
  pointer, then tail-call the real symbol (`dlsym(RTLD_NEXT, …)`).
- **Push EV data:** from a 1 Hz timer thread in the shim, build `AAPFuelData`
  `{ fuelLevel=soc, rangePresent=1, range=min(dte_km,255), lowFuelPresent=1,
  lowFuelWarning=(soc<=15) }` and call the exported
  `_ZN21CAndroidAutoInterface12sendFuelDataERK11AAPFuelData`
  (`CAndroidAutoInterface::sendFuelData`, off **0x6ace0**), resolved via
  `dlsym(RTLD_DEFAULT, …)` on the already-loaded liblinux-head-unit.so, passing the
  captured `this`. That alone updates the cache (`CAndroidAutoMain+0x806cc…`) and pushes
  `FuelData` to the phone through the existing `reportFuelData`→`populateFuelData` path.

No need to touch `CAndroidAutoMain`/`LinuxSensorSource` internals directly — the public
`sendFuelData` does the whole propagation. This is exactly the call AppProjection omits.

### Getting the shim into AppProjection (RAM-only)
Reuse the already-confirmed `/tmp/session_appmgr.env` → `EnvironmentFile` → `LD_PRELOAD`
root landing (see memory `root-exec-sinks-and-recompile.md` /
`appsetup-qml-bridge.md` context): write `LD_PRELOAD=/tmp/aa_ev.so` into the env file and
restart `AppProjection`; the wireless-AA session re-inits and the shim loads. Everything
is tmpfs/runtime and reverts on reboot. (Alternative: ptrace-attach the running
AppProjection, `dlopen` the shim, and have its constructor do the same capture+timer — no
restart, but more fragile.)

### Runtime verification
- Confirm FUEL is handled: watch the HU DLT/stderr `[AA-Sensor] … Low fuel warning: …`
  line emitted by `LinuxSensorSource::sendFuelData` (off 0x3a010) on each push; if it logs
  and the phone's energy gauge moves, type 6 is advertised. If the log never appears,
  `isHandled(6)` is false → add `6` to the handled set (`LinuxSensorSource+0x60`).
- Confirm the `range` unit/cap empirically (byte-width caveat §1c). If km and it saturates
  at 255, rely on `fuel_level` (SoC%) as the user-visible EV state and leave range coarse.

---

## Key offsets (file offsets, 260128)

liblinux-head-unit.so:
| Symbol | file off |
|---|---|
| `LinuxSensorSource::isHandled(int)` | 0x394f0 |
| `LinuxSensorSource::reportFuelData()` | 0x39f80 |
| `LinuxSensorSource::sendFuelData()` | 0x3a010 |
| `LinuxSensorSource::init(SensorInfo&,SensorData*)` | 0x3af20 |
| `CAndroidAutoMain::sendFuelData(AAPFuelData&)` | 0x46cc0 |
| `CAndroidAutoMain::setRpmData(int)` | 0x47070 |
| `CAndroidAutoMain::sendInitialSensorData()` | 0x48f40 |
| `CAndroidAutoMain::init(unsigned)` | 0x4eba0 |
| `LinuxController::batteryStatusNotificationCallback(int,int,bool)` | 0x649d0 |
| `CAndroidAutoInterface::sendFuelData(AAPFuelData&)` | 0x6ace0 |
| `CAndroidAutoInterface::setSpeedData(d,b,b,b,i)` | 0x6b040 |
| `CAndroidAutoInterface::setRpmData(int)` | 0x6b830 |

Layout: `CAndroidAutoMain+0x80108` = `LinuxSensorSource*`;
`CAndroidAutoMain+0x80358` = `SensorInfo` (advertised descriptor);
`CAndroidAutoMain+0x806c0` = live `SensorData` cache (fuel sub-fields +0x0c/+0x10/+0x14/+0x18/+0x1c);
`CAndroidAutoInterface+0x00` = `CAndroidAutoMain*`.

libreceiver-lib.so:
| Symbol | file off |
|---|---|
| `SensorSource::populateFuelData(FuelData*,b,i,b,i,b,b)` | 0xdacb0 |
