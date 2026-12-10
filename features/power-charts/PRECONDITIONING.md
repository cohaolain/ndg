# Battery preconditioning ("Battery conditioning mode") — Inster (2D) vs Ioniq 5 (3DHigh), static RE

**Scope:** static RE only. Nothing was sent, no MICOM method was called, and the USB stick and the VM were not touched.
**Binaries:**
- **AppNavi** (`STD5W.XXX.HMC.260127.60f026f`, not stripped) from
  `firmwares/ioniq5_firmwares_output/decrypted/HU_images_navi_eu_appnavi.tar` → `Bin/AppNavi`. This is the same build tag as
  the Inster OEM `S5W_NAVI_ALL_EUR_…_260127_60f026f`. It was extracted to `tmp/navi_extract/Bin/`.
- **AppSetup** and **AppHomeScreen** (260128) from `firmwares/…/extracted/rootfs/app/bin/`.

**Addresses:** "file" = ELF vaddr = objdump address. Ghidra = file + 0x100000 for AppNavi, AppSetup and AppHomeScreen.
**Decompiles:** AppNavi is in `tmp/ghidra_navi/out/s_*.c` (sized bodies; trust these) and `n_*.c` (some are merged garbage). AppSetup is in
`tmp/ghidra_navi/out_setup/`. The Ghidra project is `tmp/ghidra_navi/proj/{navi,setup}`, imported with `-noanalysis`. Re-decompile with
`scripts/DecompSized.java <out> <fileaddr>:<size>`.
**Confidence:** **X** = exact from code. **I** = inferred. **U** = unknown. **C** = matches an on-car capture.

## 0. TL;DR

- **AppNavi decides** whether to precondition, not AppHomeScreen. The module is `FrameEthControl` (`[NEngBat_]` / `[NEng_Eth]` logs).
  It tells the car only two things:
  1. **whether the active route has an EV charging station** (as the destination or the next waypoint), and **what level of charger it is**;
  2. the **remaining distance (km) and time (min) to that station**, resent about every 5 s.

  The HU code has **no SoC, battery-temperature, outside-temperature or charger-power threshold** (X: nothing in FrameEthControl reads those).
  The BMS/VCU decides whether to heat, and how much.
- **The 2D path really exists in the firmware.** It is not 3D-only. The sender branches on the CAN-DB generation:

  | | Inster (2D, canDBGen 0) / 3DLow (1) | Ioniq 5 (3DHigh 2 / 3DH-ext 3) |
  |---|---|---|
  | "station on route" message (navi) | **0x227** | **0x0C7** (= Fidel10/WiCAN "i-precondition") |
  | remaining distance/time (navi) | **0x558** | **0x4ED** |
  | "Battery conditioning mode" setting (AppSetup) | **0x227** signal 1 (d3 b3-4) | **0x0C7** signal 3 (d3 b3-4) |
  | mode / status feedback | **0x55E** d1 b0-1 (mode), d4 b4-5 (indicator) | **0x25D** d5 b6-7 (mode), **0x2AD** d1 b4-5 (indicator) |
  | battery heater power | **0x57E** d6 **×100 W** (on-car) | **0x25D** d2 ×100 W |
  | armed/heating state (on-car) | **can1 0x4E2** d7 (0x06/0x19/0x59), **can1 0x599** d0 b2 | ? |

- **Everything goes out through `SetCANMicomRecv`** as `[ID_hi ID_lo 08 d0..d7]` on the system bus (`com.lge.car.micom /Can
  com.lge.car.micom.can`). No telematics or Ethernet path is involved. The "Eth"/"GW_P_07" names are only vendor labels for these messages.
- The car must report **Battery conditioning mode = ON (status 2)**. Our parked capture of the Inster's 0x55E has **d1 = 0x2A → d1&3 = 2 = ON** (C).
- **The Inster's 0x0C7 conclusion from MICOM-WRITE-REFERENCE §11.3 still stands:** 0x0C7 is not the 2D message.
  **0x227 is the Inster's equivalent.** The same ID also carries the mode setting.

## 1. User setting (enable) and HMI

| | Inster (gui=1, `qml_new2.0`) | Ioniq 5 (eco3 UI) |
|---|---|---|
| Screen | AppSetup → EV settings → `Q_AppSettingEV_BatteryConditionMode.qml` (checkbox bound to `modelUsm.batteryCondition`; the menu entry `E_EV_SETTING_BATTERY_CONDITION_MODE` is gated by `batteryConditionAvailable`) | AppSetup `qml_eco3.0/EVSetting/…BatteryConditionMode.qml` and AppHomeScreen `qml_eco3.0/PHEV/…/QHMI_EV_Setting_BatteryConditionMode.qml` (`AppPHEVModel.addTempSettings(E_SETTING_BATTERY_CONDITION_MODE, on?1:2)` → save to MICOM; the AppHomeScreen builder is **U**) |
| Strings (en-eu) | `STR_EV_BATTERY_CONDITIONING_MODE` "Battery conditioning mode"; `…_DEC` "Battery mode optimised for maintaining driving performance and shortening DC charging time when driving in winter." | same |
| Sender | `AppSetting_ModelUsm::setBatteryCondition(bool)` file **0x4b3d30**. The value is `on ? 2 : 1`. Branch at **0x4b3e93/0x4b3ea5**: CAN gen ∈ {2,3} → `mmusSetUSMCANMicomRecv3DHigh(0xC7, sig 3, v)` (0x542420); otherwise → `mmusSetUSMCANMicomRecvGeneral(0x227, sig 1, v)` (0x538f90) | (same AppSetup function, 3DH branch) |
| Feedback to UI | AppSetup slots `slotCR_EV_BatteryConditioning` (2D) / `slotH3rd_EV_BatteryConditioning` (3DH) | AppHomeScreen 3DH decoder `EV_BatteryConditioning` (sig 340), `xEV_WinterModeSta` |

Navi has no UI of its own for this, apart from an engineering-mode debug overlay ("BatteryCondition Debug", `setBattConditionInfoData`).
AppHomeScreen's `dbusSlot_EVStationExistence` (see §6) only suppresses a pop-up.

### 1.1 Setting frames (AppSetup, X)
All of these are **pulsed**: the command frame, then `usleep(120000)`, then the default frame (same pattern as 0x0E8).
- **2D 0x227.** Default: `FF FF FF FF FF 03 FF FF`. Signal 1 (mode): `d3 = (v<<3) | 0xE7`.
  - ON (v=2): `02 27 08 FF FF FF F7 FF 03 FF FF`
  - OFF (v=1): `02 27 08 FF FF FF EF FF 03 FF FF`

  Other signals in the same builder: sig 0 `d2 = v<<6|0x3F`; sig 2 `d3 = v<<5|0x1F`.
- **3DH 0x0C7.** Default `00 FF 03 E0 07 00 00 00`. This equals Fidel10's IDLE `E0 07`. Signal 3 (mode): `d3 = (v<<3) | 0xE0`.
  - ON: `00 C7 08 00 FF 03 F0 07 00 00 00`

  Other signals: sig 0/1 → d2, sig 2 → d3 low bits, sig 4 → d2.

## 2. Trigger: navigation to a charging station (AppNavi `FrameEthControl`)

### 2.1 Gates (all must hold; X)
| # | Condition | Where |
|---|---|---|
| 1 | `g_AppData.EcoType (+0x14) == 4` (EV) | every entry point (`SendEVStationMessage` 0x36d9ed0, `SendBattcondRouteMessage` 0x36d95c0, `IsToVUCUpdate` 0x36cf190) |
| 2 | Platform generation (+0x24) == 5 (**Gen5W/STD5W, both our cars**) or 6 (ccNC/ccIC), **or** platform code (+0x1c) ∈ {12 pbv, 13 poip, 14 soip, 16 connc, 17 loip} | `Update` 0x36da390. Codes from `SystemVariant::applyPlatformInfo` 0x1bb4bxx: STD5W = 9/gen 5, PRM5 = 6/5, STD5 = 2/5, CCIC = 10/6, CCNC = 11/6 |
| 3 | IGN on (`CExternalNaviEngineManager::getIGNOnOff`) | same functions |
| 4 | **Battery conditioning mode = 2 (ON)** from the car: `IsBattConditioningOn` 0x36ced50 returns `getBatteryCondition()==2`. Platforms 12-14/16/17 force this ON when EV (not ours) | fed from 0x55E (2D) / 0x25D (3DH), §4 |
| 5 | The route exists, and its **destination or next unpassed waypoint is an EV charging station** (`findEvStationOnRouteForPrecondition` 0x36d6460, `getEVStationInfo` 0x36cefe0: POI category bit `0x40000008`, or sub-type 4, or a charging-station SID / recommended-station flag; category `0x40000004` is excluded) | §2.2 |

**Not checked by the HU (X, by absence in FrameEthControl):** SoC, min/max cell temperature, outside temperature, charger kW,
departure time, or any distance/time threshold. The HU clamps the values (§3.2) but never suppresses the message because of them.
Any "only if cold / only if > x km / only if SoC > y" logic is in the BMS/VCU (**I**).

### 2.2 Events that (re)evaluate the route → `SendEVStationMessage(inType)` (X)
| inType | Name (log) | Caller |
|---|---|---|
| 1 | `eBooting` (once per boot; only if IGN on and mode = 2) | `Update` 0x36da795 |
| 2 | `eIGNOn` (IGN off→on with mode ON) | `Update` 0x36da705 |
| 3 | `eEvBatteryConditioningOn` (mode OFF→ON while IGN on) | `Update` 0x36da6c2 |
| 4 | **route selected / changed** (the "set nav to a fast charger" event) | `HRouteGeneratorAdaptor::selectRoute` 0x3e4f097/0x3e4f81f, `changeRoute` 0x3e4c9fb |
| 5 | guidance **stopped / cancelled** | `HGuidanceControlAdaptor::stopGuidance` 0x36152c8, `cancelGuidance` 0x36153f9 |
| 6+n | **waypoint n arrived** | `FrameRG::updateWaypointArrived` 0x3675cc2 |

Mapping of the result (`SendEVStationMessage` 0x36d9ed0):
- `outType` 0 = no station → **status 1, connector 0**.
- `outType` 5 = destination is a station, or 6+n = waypoint n → **status 2** + connector from the POI charging-level bits:
  `level & 0xC` → **3**, `& 2` → **2**, `& 1` → **1**, otherwise 0. This is **I**: bit 0 = AC, bit 1 = DC, bits 2/3 = ultra-fast, matching the
  navi settings `EVChargingLevelAC/DC/Ultrafast`.
- `outType` 0xF (the station has been reached and nothing follows) → nothing is sent.
- inType 5 (cancel) → status 0, connector 0.

The result is queued, and the `VIEthMsgSender` thread (`ThreadProcess` 0x36dae50) sends it with `SignalPrecondMessage(false)`.

## 3. Messages to the car (exact layouts, X)

The signal flow is: `setCanSignals(type, {sigId,value}…)` → `NaviDrivingAssistManager::sendCANMessage` 0x224aa10 → type 11 = `sendHU_EV_Msg_Linux`
0x2234e00 (signals 0x320 status, 0x321 connector), type 10 = `sendHU_GW_07_Msg_Linux` 0x2235470 (signals 0x19B dist, 0x19C time).
Then `g_pVehicleSetting->vtbl[0x108]` = `CVehicleSettingImpl::sendClusterArrayData` 0x32c8fb0 → `CNaviCanComm::SendILNaviCluster`
0x2ba15c0 → `[ID_hi, ID_lo, 0x08, d0..d7]` → `CNaviCanComm::SetCANMicomRecv` 0x2ba0f50 (system bus). **Branch point:**
`SystemVariantData.canDBGen (+0x30 = SystemVariant+0xa8) < 2` (2D, 3DLow) vs ≥ 2 (3DH, 3DH-ext). `SetBitwideValue` ORs into a zeroed
buffer whose d0 = 0xFF.

### 3.1 "EV station on route" (HU_EV msg, type 11)
| | Inster 2D: **0x227** | Ioniq 5 3DH: **0x0C7** |
|---|---|---|
| layout | `FF 00 00 SS CC 00 00 00`, SS = status (d3 b0-2), CC = connector<<5 (d4 b5-7) | `FF 00 00 SS CC 00 00 00`, SS = status<<5 (d3 b5-7), CC = connector (d4 b0-2) |
| **station on route, ultra-fast (2,3)** | `02 27 08 FF 00 00 02 60 00 00 00` | `00 C7 08 FF 00 00 40 03 00 00 00` (= Fidel10 START apart from d0) |
| station, DC (2,2) | `02 27 08 FF 00 00 02 40 00 00 00` | `… FF 00 00 40 02 …` |
| no station on route (1,0) | `02 27 08 FF 00 00 01 00 00 00 00` | `… FF 00 00 20 00 …` |
| guidance cancelled / queue empty (0,0) | `02 27 08 FF 00 00 00 00 00 00 00` | `… FF 00 00 00 00 …` (= Fidel10 STOP) |
| invalid (7,7) (`SignalPrecondMessage(true)`) | `02 27 08 FF 00 00 07 E0 00 00 00` | `… FF 00 00 E0 07 …` (= Fidel10 IDLE) |

### 3.2 Remaining distance/time to the station (HU_GW_P_07, type 10)
Distance = `(GetRemainDistance m + 500)/1000` **km**, 11 bits, clamped to 0x7FE, 0x7FF = invalid.
Time = `GetRemainTime`, 10 bits, clamped to 0x3FE, 0x3FF = invalid. The unit is **minutes (I)**.
The values are measured to the destination (outType 5) or to waypoint n.

| | Inster 2D: **0x558** (Motorola-style) | Ioniq 5 3DH: **0x4ED** (Intel) |
|---|---|---|
| layout | d0 = FF, d5 = D>>3, d6 = (D&7)<<5 \| (T>>5)&0x1F, d7 = (T&0x1F)<<3 | d0 = FF, d5 = D&0xFF, d6 = (D>>8)&7 \| (T&0x1F)<<3, d7 = (T>>5)&0x1F |
| invalid (7FF/3FF) | `05 58 08 FF 00 00 00 00 FF FF F8` | `04 ED 08 FF 00 00 00 00 FF FF 1F` |
| example 25 km / 18 min | `05 58 08 FF 00 00 00 00 03 20 90` | `04 ED 08 FF 00 00 00 00 19 90 00` |

## 4. Feedback from the car (X unless noted)

| Meaning | Inster 2D | Ioniq 5 3DH | Navi handler (→ ExternalMessage) |
|---|---|---|---|
| **Battery conditioning mode** (0 ?, 1 OFF, **2 ON**, 3 ?) → gate #4 | **0x55E d1 & 3** (C: parked capture `4F 2A …` → 2 = ON) | **0x25D d5 >> 6** (Fidel10 reads the same bits) | `ReceiveChargingStatus` 0x2b9adc0 / `ReceiveEvBatteryConditioningForGen3High` 0x2b966f0 → msg 0x7f → `SystemConfigManager::setBatteryConditioningStatus` 0x1bc0c60 → `setBatteryCondition` |
| **Conditioning indicator** (`EVBattCondIndSta`, probably "conditioning active"; **I**) | **0x55E d4 b4-5** (capture d4 = 00 → 0) | **0x2AD d1 b4-5**. Fidel10 uses `d1 & 0x1F`: 0x15 = active, 0x05/0x01 idle, matching this field = 1/0 | stored at +0x294 (2D +0x240 path) |
| **Battery heater power** | **0x57E d6 × 100 W** (on-car: raw 31 ↔ car Energy screen 3.00 kW; navi code shows ×10, AppHomeScreen ×10/×100 by `vcmsReady`) | **0x25D d2 × 100 W** | `ReceiveBaterryHeatPower` 0x2b94090 / Gen3High handler |
| Outside temperature (context) | 0x55A d7: `(d7>>1) − 40` °C (C: 0x66 → 11 °C, matches 0x1DF) | 0x148 (DATC) | `ReceiveOutBatTemperature` 0x2ba0830 |
| Winter mode (separate setting) | 0x57D (B6>>1)&3 (`CR_Bms_WinterMode`) | `xEV_WinterModeSta` | AppHomeScreen / AppSetup only |

The 2D RX dispatcher is `ParsingReceivedCanDataForGen2` 0x2ba08d0. The 3DH dispatchers are 0x2b9f470 and 0x2b9fb40 (+29-bit aliases 0x9425A03, 0xA82AA03).
Generation select: `Can_receive_data` 0x2ba0d20 (0 = Gen2, 1 = Gen3Low, 2 = Gen3High, 3 = Gen3High-ext).

## 5. Timers, retries and cancel conditions (X)
- **Route distance/time (0x558/0x4ED):** `PeriodicDataUpdate(false)` in the thread sends a new frame when `IsToVUCUpdate` sees **≥ 5001 ms**
  since the last one (`+0xd0`) and gates 1, 3 and 4 hold. A second producer, `setHU_GW_P_07` 0x36da950, is driven by the ADAS horizon
  (`FrameADAS::SendGW_P_04_Data`). It queues samples, and those are sent **≥ 1000 ms** apart.
- **Status (0x227/0x0C7):** sent once per event (§2.2) from a queue. The thread sleeps 10 ms + 120 ms between sends.
  `Update` (from `Application::Update`) throttles edge detection to 1000 ms. There is **no retry and no acknowledgement**: `SetCANMicomRecv`'s reply only says the D-Bus call was delivered.
- **Cancel / clear:**
  - guidance stop/cancel → status 0/0;
  - a recompute giving "no station" after a "station" result → status 1/0 **plus** an invalid 0x558 (7FF/3FF) (`cs_previous` logic 0x36d9ed0);
  - first boot without a station → invalid 0x558;
  - mode switched OFF → invalid 0x558 (via `PeriodicDataUpdate(true)`, skipped when `g_AppData+0x08` ∈ {1,6,7,13}, **U** what that field is);
  - IGN off → nothing is sent (state reset only);
  - station reached with nothing after it (outType 0xF) → no message. Whether the BMS times out is **U**.
- `PollingBattconditionData` 0x36da870 (gen-5-only mode-edge poller) has **no callers**. It is dead code in this build.
- AppSetup setting frames are pulsed: command frame, then the default frame 120 ms later.

## 6. Other paths (not the trigger)
- `RouteExternal::sendBatteryConditioning` 0x20349d0 / `checkBatteryConditioning` 0x203b640: **region 3 = CHN only** (`stringToRegion`:
  KOR 1, CHN 3, EUR 4, USA 7). It reports to `g_pAppService` (+0x350/+0x358/+0x360). It does not run on EU cars.
- `CTelematicsResponseImpl::sendDestinationState` → `CAppPHEVComm::SendEVStationExistence` 0x2be1a40 → session-bus signal
  `/PhevInterface com.lge.hkmc.avn.appfunc.appphev.phevinterface.sig_EVStationExistence(bool)`. AppHomeScreen
  `AppPHEVModel::dbusSlot_EVStationExistence` only logs "get EVStationExistence = true from Navi => pop-up not possible". This is **not** a CAN trigger.
- `/navi/Bin/CANService` (navi's own helper, with debug info) only reads battery temperature and speed for navi (`AskBattTemp`/`SendBatteryTemp`).
  It does not send anything. Its basename is why micommanager's allowlist contains "CANService".
- AppHomeScreen's 2D PHEV builders contain no 0x227 frame. The departure-schedule precondition (0x57B `DepartSet1_PreCondSet`) and winter mode (0x0E8 d2)
  are separate features (MICOM-WRITE-REFERENCE §11.3).

## 7. Can the 2D path be triggered without navigation? (documentation only, not a proposal)
**Mechanically yes.** The only thing navigation contributes is these frames. Nothing else reaches the car: no handshake, no telematics.
The Inster equivalent of Fidel10's START is AppNavi's own frame:
`02 27 08 FF 00 00 02 60 00 00 00` (status 2 = station on route, connector 3 = ultra-fast). The 0x558 distance/time frames would follow about every 5 s,
for example `05 58 08 FF 00 00 00 00 03 20 90` for 25 km / 18 min. The "stop" frame is `02 27 08 FF 00 00 00 00 00 00 00`.

Caveats:
- (a) The car only acts if conditioning mode = ON (0x55E d1&3 = 2). The BMS/VCU applies its own SoC and temperature rules (**U**).
- (b) **0x227 also carries the mode setting** (d3 b3-4). AppNavi's frame has those bits at 0, while AppSetup's "no change" value is 3.
  How MICOM/BMS treats 0 there is **U**.
- (c) Whether the BMS also requires 0x558 to arrive (a distance/time plausibility check) is **U**.
- (d) The sender allowlist and the frame being put on M-CAN are as in MICOM-WRITE-REFERENCE §2/§11.2. AppNavi itself is evidently allowed.
- (e) 0x227/0x558 are **not** in the approved TX scope (0x4E8/0x4CC/0x0C7). On the Inster, **0x0C7 is the wrong ID**.

## 8. Branch points (by CAN generation / platform / vehicle)
| Address (file) | Binary | Branch |
|---|---|---|
| 0x2ba0d8d–0x2ba0e8c | AppNavi | RX dispatcher by canDBGen: 0 → Gen2 (0x2ba08d0), 1 → Gen3Low, 2 → Gen3High, 3 → Gen3High-ext |
| 0x2234e00 (`iStack_188 < 2`) | AppNavi | **status msg: 0x227 (2D/3DL) vs 0x0C7 (3DH)**, plus bit layout |
| 0x2235470 (`< 2`) | AppNavi | **dist/time: 0x558 vs 0x4ED**, Motorola vs Intel packing |
| 0x36ced7f–0x36cedb8 | AppNavi | `IsBattConditioningOn`: platforms 12-14/16/17 force ON (EV), others need BMS mode = 2 |
| 0x36da390 (`Update`) | AppNavi | gen 5/6 or those platforms, EcoType 4, vehicle-code 9 special case |
| 0x36da870 | AppNavi | gen-5-only poller (dead) |
| 0x20349fc / 0x203b640 | AppNavi | region 3 (CHN) RouteExternal path |
| 0x3782480 | AppNavi | `CheckCANGeneration` "V2_0" = 0, "V2_5" = 1, "V3_0" = 2, "V3_EXT" = 4 → g_AppData+0x38 |
| 0x4b3e93 / 0x4b3ea5 | AppSetup | mode setting: CAN gen 2/3 → 0x0C7 sig 3; else 0x227 sig 1 |
| 0x538f90 (case 0x227) / 0x542420 (case 0xC7) | AppSetup | frame builders + 120 ms default pulse |

## 8b. ON-CAR RESULT (one full cycle; details in `RECORDING-drive1.md` §4)
Nav to a fast charger with the mode ON, parked, 13 °C outside, SoC 67 %:
- **0x227/0x558 are NOT mirrored** onto can0/can1 (0 frames in 45 min) → the HU side is only visible through its effects / DLT.
- **The Inster BMS DOES act on it** (answers the open question below): armed after the route event ("< 1 s" was not measured — see §8c: **7.6 s** after our own 0x227)
  (**can1 0x4E2 d7 0x06 → 0x19**), heater on **60 s later** (0x4E2 d7 → 0x59, **can1 0x599 d0 b2 = 1**, can0 0x55E d4 b4 = 1,
  0x57E d6 = 30–31 → **3.0–3.1 kW** at **×100 W**), battery-care counter 0x57E d7 +1 per 100 Wh.
- **Cancel stops it within 0.2 s** (0x4E2 → 0x19 → 0x06, all flags 0, heater 0) → status 0/0 is honoured, no timeout needed.
- Indicator 0x55E d4 b4-5: **1 = actively conditioning** (was I). Mode 0x55E d1&3 stayed 2 throughout.
- Still open: 0x4E2 d7 = 0x07 (S1, 10 min, no heating); the BMS's 60 s delay rule; temperature/SoC limits.

## 8c. ON-CAR RESULT night — our own frames (CAN TX page START, DC), parked. Details: `PRECOND-TEST.md`
- **Our 0x227 (status 2, DC) + 0x558 alone reproduce the factory behaviour** (C, two runs): armed **7.6 s** after the 0x227
  (0x4E2 d7 0x19; can1 **0x4DE d0** actuator ramps 0 → 145 in 3.6 s = the audible whir), heater on **60.09 s** after arming
  (2.7 kW at SoC 49.5 % / 313 V), off **≤ 0.1 s** after the cancel. So 0x558 is not needed for arming within those 7.6 s (the
  arm fell between two 0x558 frames), and the 60 s delay is a fixed car-side timer (also 60.1 s with the real nav).
- km/min **did not change** the timing (25 km / 18 min and 8 km / 8 min identical). A re-start 0.16 s after a cancel with
  48 min did **not** arm in 32 s (cause U: post-cancel hold-off or a time-to-charger limit).
- The HU's own 0x227 remains invisible on the buses (not mirrored). `hu_can_tx.log` (eavesdrop of `SetCANMicomRecv`) was
  empty in every session because the car's dbus 1.8.20 policy drops eavesdropped copies — **fixed late, see §8d.2**.

### Connector: when does the navigation send DC vs ultra vs AC? (X from AppNavi, §2.2; on-car where noted) — superseded by the deeper §8d.1
- AppNavi sends **status 2 for any charging-station POI** that is the destination or the next waypoint — it does **not** filter
  by charger type. The connector comes from the POI's charging-level bits, highest first: **level & 0xC → 3 "ultra-fast"**,
  else **& 2 → 2 "DC"**, else **& 1 → 1 "AC"**, else 0. A station with both DC and ultra-fast plugs is sent as 3; an AC-only
  destination is still status 2 with connector **1**. (Bit meaning AC/DC/ultra is I, from the navi settings
  `EVChargingLevelAC/DC/Ultrafast`.)
- **In our recordings:** the only factory-nav run (hh:mm, "a fast charger") cannot tell us the connector — the frame is not on
  can0/can1 and `hu_can_tx.log` was empty. Most likely 2 or 3 (I). Our hand runs used **DC (2)**: identical car response.
- **Does AC (1) trigger anything?** Not tested. The setting's text ("…shortening **DC** charging time…") suggests the BMS may
  ignore AC (U). Test: START with connector AC, then none (0), each after ≥ 60 s idle; watch State (armed?) and the heater.
  Note `AA_PRECOND_CONN` defaults to 3 (ultra) for the Maps relay — fine if the car treats 2 and 3 alike (untested for 3).

### Page parameters (km / min / connector) — when do they reach the car? (X, code) — CHANGED late: now LIVE, see §8d.3
`NdgCanTx.qml` → each pick only READS a parameter file `/tmp/.ndg_tap/cantx/<group>_<v>` (atime; **no TX**) → START reads every
group again, then taps `can-tx/precond-start.sh` → `CANService precond-params` reads the newest-atime file per group **once**
(`ndg_cantx.c` `precond-params`), builds the 0x227 and 0x558 frames once and sends them unchanged until the duration ends
(`pc_run`: `d8` is fixed). So: **nothing is sent before START; changes during a run have no effect; START again = kill the
running hold (it sends the vendor cancel) + a fresh run** — on-car that cancel + immediate restart did not re-arm (above).
**Proposed CANService change (owner nav-cluster):** in `pc_run`, before each 0x558, re-read the km/min groups (`pk*`, `pt*`) and
send the new values ("0x558 now X km / Y min (page)"), without re-sending 0x227 (in AppNavi a distance change is not a route
event). Optional "countdown" (min −1 per minute, km at a picked speed) to mimic a real approach and test whether the BMS uses
km/min at all. The page would then say "km/min apply live".

### Status re-send ("0x227 re-send" option) — removed from the page
It was our own extra (`pc_run` `restat`, "0 = vendor: once"), added in case MICOM/BMS needed the status repeated. The data
answers it: one 0x227 armed the car both times; AppNavi never repeats (§5). Re-sending also risks restarting a car-side
arm/60 s timer if the BMS edge-detects (U). The page now always sends ONE 0x227 per START; the CLI keeps `restat` for experiments.

## 8d. late (precond-nav agent): connector criteria, why the HU's frames were never captured, live updates, the "wait 30 s" question

### 8d.1 How the navigation decides ultra / DC / AC (connector field of 0x227) — X unless marked
AppNavi build `STD5W.XXX.HMC.260127.60f026f` (`tmp/navi_extract/Bin/AppNavi`, not stripped). Addresses = file vaddr (objdump/nm);
Ghidra = +0x100000. Decompiles: `tmp/ghidra_precond/out/s_<addr>.c` (project copy `tmp/ghidra_precond/proj`).

1. **It is a property of the route point, not of the car, the battery or a user setting.** `FrameEthControl::getEVStationInfo`
   **0x36cefe0** reads only the CRoutePoint: `PoiCategoryType` (+0x100), `PoiSubType` (+0x104), `SID` station id (+0x108),
   `ChargingLevel` (+0x11c, u16), `RecommendEVStation` (+0x131 = 1 or 3), `bRecommendPoiStation` (+0x131 = 2 and +0x132 = 2)
   (log format `[NEngBat_][E] getEVStationInfo Ret=%d PoiCategoryType=%d PoiSubType=%d SID=%s RecommendEVStation=%d
   bRecommendPoiStation=%d ChargingLevel=%d`). **"Is a charging station"** = NOT (category & 0x40000004 == 0x40000004) AND
   (category & 0x40000008 == 0x40000008 **or** sub-type 4 **or** a non-empty station id **or** a recommended-station flag).
   The connector is then `SendEVStationMessage` 0x36d9ed0: `level & 0xC → 3 "ultra"`, else `& 2 → 2 "DC"`, else `& 1 → 1 "AC"`,
   else **0** — so a station POI **without** level data is sent as status 2 / connector **0** (`FF 00 00 02 00 …`).
2. **Where `ChargingLevel` comes from.** When a place is set as destination/waypoint, `CcosConvertUtil::convertLocationInfoToH`
   **0x2a15c20** copies the search result's `LocationInfo+0xf90` ("Charing Level", sic, in its log) into the route position as
   extra-info type **8** (5 = category, 4 = search provider, 6 = POI sub-type, 7 = station id); `ConvertRoute::SetExtraInfoType`
   **0x37581c0** case 8 writes it to CRoutePoint+0x11c (case 5 → +0x100, 6 → +0x104, 7 → +0x108, 0xb → +0x131). So the level
   is whatever the **POI record** says:
   - **Online POIs (Hyundai connected search "GPSS" and Google):** `CGPSSParser::ConvertChargerLevelInfo` **0x562a080** and
     `CGoogleParser::ConvertChargerLevelInfo` **0x4f0fd50** (identical code) go over the station's connector options and OR in a
     bit **by each connector's maximum power in kW** (option +0x20): **≥ 150 kW → 0x4 ("SuperDC" = ultra)**, **50–149 kW → 0x2
     (DC)**, **< 50 kW → 0x1 ("AC")**; they also count AC / DC / SuperDC connectors (`SetACCount`/`SetDCCount`/`SetSuperDCCount`)
     and store the bitmask with `CMatchEntity::SetChargerLevel` (+0x22c). **So "ultra" = at least one connector ≥ 150 kW; "DC" =
     best connector 50–149 kW; a 22 kW AC post *and* a 40 kW DC charger are both "AC" (1).** The connector *type* (CCS, CHAdeMO,
     Type 2) plays no part.
   - **Offline map-database POIs:** the level is a map-data attribute (charging-level category tree, `CEvChargingLevel` 0x4ed5390,
     names from the DB via `GetEvChargingLevelName` 0x4ed5d30; the V6 POI frame has an explicit SuperDC flag,
     `CMpdPoiFrameDataV6::IsAddedSuperDC` 0x583af10). Which kW the map vendor used for its classes is **U** (most likely the same
     50/150 kW classes, I). Bit 0x8 is never set by the online parsers; it is a map-data value (**U**: e.g. a "hyper/350 kW" class).
3. **User settings do not matter.** `EVChargingLevelAC/DC/Ultrafast` and the search sub-filters (`SearchFilter::setACChargerType`
   0x1e5ba10 / `setDCChargerType` 0x1e5b990 / `setDCplusChargerType` 0x1e5b910, `CIRSearchAround::FilterChargerLevel` 0x4393110)
   only filter which stations the search *shows*; nothing in FrameEthControl reads them (X by absence). No kW threshold is applied
   when sending: the 400 / 800 kW-ish floats in `CISServiceProvider::GetChargerLevelFilter` 0x5b6e980 belong to the map-symbol
   filter (EV-version dependent), not to the precondition path.
4. **Destination vs waypoints** (`findEvStationOnRouteForPrecondition` 0x36d6460, logs `…WaypointCount=%u FindGoalEvStation=%d
   WayPointArrived=%d ArrivedEvStation=%d NextEvStationExist=%d inType=%d outType=%d`): waypoints are walked **in route order**;
   the **first waypoint not yet passed** (route-point status bits `(+0x60>>1)&3 == 2`, read as "ahead", I) that is a station wins → `outType 6+n`, status 2, its connector, and
   0x558 km/min are measured **to that waypoint**. Only if no remaining waypoint is a station is the **destination** checked →
   `outType 5`. Arriving at a station waypoint (`inType 6+n`) re-evaluates: the next station waypoint / destination is sent, or
   `outType 0xF` (nothing more) → **no frame at all** (no cancel either) (arrival handling partly I). A non-station destination with no station waypoint →
   status 1 / 0 (+ 0x558 invalid if a station had been sent before).
5. **For the Maps relay / our page:** the car responded identically to DC (2) on two runs; ultra (3) is what a ≥ 150 kW stop
   sends and is untested by hand; AC (1) and none (0) are untested. `AA_PRECOND_CONN` default 3 = "a ≥ 150 kW charger".

### 8d.2 Why the connector (any HU frame) was never captured — and the fix (X; VM-verified, on-car pending)
- **On the buses:** 0 frames of 0x227, 0x558 — and of our own nav frames 0x115/0x123/0x1E7 — in **all 14** `can_all.log`
  recordings (<recording>…g, can0 + can1; can2 listens but carries nothing), although we sent 1269 frames in `NET_boot3_up5s` alone.
  MICOM puts these frames on a CAN segment the head unit's own controllers (can0 / can1) do not see. So the HU's request is only
  visible on D-Bus.
- **On D-Bus:** AppNavi sends on the **system bus**: `CNaviCanComm::SetCANMicomRecv` 0x2ba0f50 = `QDBusConnection::systemBus()` →
  `QDBusInterface("com.lge.car.micom", "/Can", "com.lge.car.micom.can")` → `call(…, "SetCANMicomRecv", QByteArray)` (strings at
  0x60ac7e5/7fb/800/93e; error text "SetCANMicomRecv systemBus not connected"). Same bus as our CANService.
- **Why `hu_can_tx.log` only ever had `NameAcquired`:** the car runs **dbus 1.8.20** (`/usr/bin/dbus-daemon` build path
  `dbus/1.8.20-r0`; started by systemd `--system --nopidfile`). 1.8 has no `BecomeMonitor` (added in 1.9.10); eavesdropping relies
  on `eavesdrop='true'` match rules **and** a policy allowing it, and the stock `/etc/dbus-1/system.conf` + `system.d/*` contain **no
  `eavesdrop="true"` rule**. In dbus 1.8 (`bus/policy.c`): (a) the monitor's receive check skips every allow-rule without
  `eavesdrop="true"` (l.1097) → denied; (b) the **sender's** send rules are also checked against the monitor (bus.c
  `bus_context_check_security_policy`), and root's `<allow send_destination="com.lge.car.micom"/>` does not match a monitor that
  does not own that name (policy.c l.990-1030) → the default `<deny send_type="method_call"/>` wins. The copy is dropped silently;
  even all of our own CANService calls were missed. So the match rule was right; the bus policy forbids it (root included).
- **Fix (payload.sh "HU CAN-TX capture" block; RAM-only, listen-only):** load ONE extra root-only policy:
  `<policy user="root">` allow root to send `com.lge.car.micom.can` `SetCANMicomRecv` / `SetCANTPMicomRecv` method calls (to an
  eavesdropper; root may already send them to MICOM) + allow root to receive exactly those two members with `eavesdrop="true"`.
  Loaded by binding a /tmp copy of `system.conf` (+ that policy) over the read-only file, `ReloadConfig` (exactly what
  `dbus.service`'s `ExecReload` does; SIGHUP as fallback), and **unmounting at once**; the policy lives in the daemon until reboot or
  the next reload. No other user, member or service is widened; nothing is sent by us. Our process label is `_` like the
  dbus-daemon's (session.log `onlycap=[] attr=[_]`), so SMACK does not block the read.
  The monitor now also watches `SetCANTPMicomRecv` (street / destination text on 0x49B).
- **VM test** (`tmp/ghidra_precond/vm/dbt.sh`): a private dbus-daemon (the VM's dbus 1.8.20 binary) running the **car's own**
  `system.conf` + `system.d`, the micom D-Bus simulator owning `com.lge.car.micom`, two `dbus-monitor`s (the payload's narrow match
  and a broad `type='method_call',eavesdrop='true'`). Stock policy: calls delivered (method_return) but **0** captured by either
  monitor. After bind + ReloadConfig + umount: the narrow monitor captured `SetCANMicomRecv [02 27 08 FF 00 00 21 …]` and
  `SetCANTPMicomRecv`, the broad monitor saw **only** those two (an `AskCANMMCANMicomReq` call stayed invisible), and the
  already-running monitor started receiving without a restart.
- **Verify on the car:** `session.log` must say `hu_can_tx: eavesdrop policy loaded into the system bus (pid N, ReloadConfig; …)`.
  Then any CAN TX page send (or the Maps relay) must appear in `NET_*/hu_can_tx.log` as `method call sender=:1.x -> dest=com.lge.car.micom
  … member=SetCANMicomRecv` + `array of bytes [ 02 27 08 ff 00 00 02 40 … ]`, and `hu_can_tx.senders` must resolve one sender to
  `CANService`. Then set navigation to a charger: the AppNavi line gives the real connector (d4 = 0x60 ultra / 0x40 DC / 0x20 AC /
  0x00 none) and the exact route-event → 0x227 time.

### 8d.3 Live parameter updates (implemented; `ndg_cantx.c` `pc_run`, taps 53/54, page)
the maintainer expected "a START after another START updates the params". Now it does, the way the navigation behaves along a route:
- While a START runs (`CANService precond-params`), the page's picks are **re-read every 1 s** (stat only, no atime change).
  **km / min changed → the next 0x558 carries the new values at once** (still ≥ 1 s apart), **no 0x227, no cancel** (in AppNavi a
  changing distance/time is not a route event). **Connector / status changed → ONE new 0x227** (= AppNavi on a route change), no
  cancel in between. Status 1 ("no station") → 0x227 1/0 + ONE 0x558 invalid, then no km/min (vendor `cs_previous`).
- **START tapped while a run is active = UPDATE:** tap 53 no longer kills the run; it writes a token to `/tmp/.ndg_cantx.pc_update`,
  the run re-reads everything incl. 0x558 period and duration and **restarts its timer** (cap 30 min per update), logs
  `precond live: UPDATE <token>`; the tap waits ≤ 3 s for that line and only starts a fresh run if the old one had already ended.
- Unchanged safety: every frame through `tx()` (hard allowlist, vendor payload rules, PARKED interlock per frame, rate limits,
  USB log); STOP = SIGTERM → the vendor cancel; interlock lost → ONE exempt cancel. Bad picks (e.g. status 1 + a connector) are
  ignored and logged; the run keeps its values. The CLI `precond` mode is unchanged (fixed values).
- Page: the START button reads **UPDATE (live)** while a run is active; the sender log shows `live · km/min → 8 / 8`,
  `live · connector → ultra (one new 0x227)`, `UPDATE · timer restarted`.
- Tests: `test_cantx.sh` §4d (9 new: frame sequence 0x227 DC → ultra → status 1 → cancel only at STOP; km/min → next 0x558; bad
  picks ignored; UPDATE token; rate limits) → **143/143**; `test_dbus_mock.sh` (4 new: the real taps 53 → 53 again → 54 against a
  mock micommanager: same pid, acknowledged, `02 40, 02 60, 00 00`, 0x558 25/18 then 8/8) → **28/28**; `build_cantx.sh` audit
  PASS, sha pinned in `_cantx.sh`.

### 8d.4 "Why wait 30 s before restarting?" — withdrawn
The advice came from ONE run (night §2: cancel + start 0.16 s apart **with 48 min**, not armed in 32 s); the two runs that armed used
18 and 8 min. The data cannot separate "post-cancel lock-out" from "48 min is too far ahead". The page and tap texts no longer
tell anyone to wait; with live updates a restart is rarely needed anyway. **Quick on-car test (parked, mode ON, ~6 min):**
1. **Lock-out?** START (DC, 8 km / 8 min) → wait for State "armed" (~8 s) → STOP → **at once** START again (same values). Armed
   within ~10 s = no lock-out. Not armed in 30 s = lock-out (then repeat with a 10 s and a 30 s gap to size it).
2. **Too far ahead?** After ≥ 60 s idle: START with **48 min**. Not armed in 30 s → then lower min to 8 with the page's −5/−1
   buttons **without STOP** (live: only 0x558 changes). If it now arms, the BMS reads 0x558 and has a time-to-charger window
   (bisect 18…48 min later); if not, 0x558 alone does not re-trigger (press UPDATE after a connector change to send a new 0x227).
3. Optional, same session: connector AC, then none, each after ≥ 60 s idle (does AC/none arm at all?).

## 8e. ON-CAR: factory nav to 400 / 150 / 50 / 22 kW chargers, captured byte-exact (`PRECOND-NAV-CHARGERS.md`)
- First working `hu_can_tx.log` (the §8d.2 fix works on the car). AppNavi sent `FF 00 00 02 60` (400 kW), `02 60` (~150 kW),
  `02 40` (50 kW), `02 20` (22 kW): **the connector rule of §8d.1 is confirmed**. 0x558 every 5.0–5.3 s, the first one 1.6–4.2 s
  after the 0x227. Each route change = ONE new 0x227, no cancel in between. Cancel order: 0x558 invalid, then 0x227 0/0.
- The car: armed ≈ 7.8 s after the 0x227, heater at arm + 60.16 s (2.7 kW). Changing 3 → 3 → 2 **kept heating** (no re-arm).
  **Connector 1 (AC) stopped the run within about 0.1 s, exactly like a cancel. The car rejects AC.** Never send 1 by hand or
  from the relay.
- No charge-setting frames in this capture (toggles happened after the stick was pulled). AppSetup may use
  `SetCANFixedMicomRecv`, which the eavesdrop does not yet cover. The relay did not recognise "Testvale Plaza, Testvale". The
  spec for better detection (all destinations, a user list, an offline site list with kW, extra keywords, never AC) is in the
  linked doc §4.

## 9. What an on-car capture must confirm
Record with CAN Explorer (rx-only) while parked/Ready, with **Battery conditioning mode ON**. Set navigation to a DC fast charger
(destination, then separately as a waypoint), then cancel guidance. Repeat with the mode OFF and with an AC-only destination.
1. Does **0x227** (`FF 00 00 02 60/40 …`) and **0x558** (about every 5 s, decreasing distance/time) appear on can0? MICOM's own TX may not be mirrored (§11.2).
   If it is not, use DLT: `[NEngBat_]` / `[NEng_Eth]` logs (`SendEVStationMessage … EVRouteChargingStationStatus=%d EVChargingStationConnectorType=%d`,
   `SignalBattcondMessage Ret=%d …`, `[SetSignal Error][NaviService_VI] [GW_P_07] Send Fail!!!`) and MMUS accept lines for the AppNavi PID.
2. Feedback: 0x55E d1&3 (stays 2), **0x55E d4 b4-5** (expect 0 → 1 when conditioning starts), **0x57E d6** heater power (×100 W — confirmed),
   **can1 0x4E2 d7** (idle 0x06 / armed 0x19 / heating 0x59) and **can1 0x599 d0 b2** (10 Hz, confirmed),
   0x57D/0x56B and can1 0x5F6 (PTC) for contrast. Note the cell temperature if any source turns up. Note any cluster/HU "Battery conditioning" indication.
3. Toggle the Battery conditioning mode setting once while recording: expect a 0x227 pulse `FF FF FF F7/EF FF 03 FF FF` followed 120 ms later by `FF FF FF FF FF 03 FF FF`.
   That confirms d3 b3-4 and that 0x227 reaches the bus.
4. Check whether conditioning starts with distance below or above a threshold, at what SoC and temperature, and whether it stops on cancel (status 0) or only on timeout.

## 10. Open questions
- Meaning of mode values 0 and 3 (0x55E d1&3, 0x25D d5>>6). Meaning of the indicator values (1 = active?).
- The 0x227 d3 b3-4 = 0 in navi frames versus 3 in AppSetup defaults. Do MICOM, the gateway or the BMS treat 0 as "no request"?
- Time unit of 0x19C (minutes assumed). The connector/level bit semantics (assumed bit 0 AC, bit 1 DC, bits 2-3 ultra-fast).
- ~~Whether the Inster BMS consumes 0x227/0x558 at all.~~ **Answered: yes** — nav to a fast charger armed and ran the
  battery heater (§8b); our own 0x227 + 0x558 do the same (§8c). Whether 0x558 is required at all is still U (it was always sent).
- ~~Does connector 1 (AC) arm the car?~~ **: AC stops an active run like a cancel (§8e).** AC/0 from idle and the restart-after-cancel question (§8d.4) remain.
- Which code sets `batteryConditionAvailable` (the menu visibility) in AppSetup on 2D. The AppSetup 2D table decoder at 0x573479 handles 0x55E.
- The AppHomeScreen (eco3) builder for `E_SETTING_BATTERY_CONDITION_MODE` was not resolved. The Inster uses AppSetup.
- `g_AppData+0x08` (blocks the invalid-on-mode-off frame for values 1/6/7/13) and vehicle code 9 in `Update`.
- 3DH navi also parses **RX 0x0C7** as "ChargingTimeType5". 0x0C7 appears to be used both ways on 3DH buses.
