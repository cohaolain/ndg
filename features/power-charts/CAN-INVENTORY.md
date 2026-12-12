# CAN inventory: Inster EV head unit `can0` / `can1` (PASSIVE analysis)

Purely static and capture-based. Nothing was transmitted, no MICOM `Set*`/`Request*` was called, and the USB stick and the VM were not touched.

**Inputs**
- Captures: `<private recordings>` (39 s) and `…/NET_<time>/can_capture.txt` (90 s). Together that is 129.2 s with the car parked, READY and climate on.
- The `/proc/net/can/rcvlist_*` and `ip -d link` output in `NET_<time>/session.log`.
- `forensics/dmesg.full`.
- AppHomeScreen 2D/3DL/3DH decoders (`tmp/ghidra_work/out/can2/`) and `CAN-DECODE.md`.
- Vendor message-name strings in `app/bin/TmsRemoteApp`, for example `Ican_CLU13_0x50C`, `Mcan_GW_HU_PE_09_0x19F` and `GW_EV_P_08_0x56D`.
- The kernel (`boot/bzImage-4.1.27-abl`, LZ4, kallsyms recovered with `extras/ioniq-5-Reverse-Engineering/tools/uk_fw/kallsyms_structural.py`).
- opendbc HEAD in `/tmp/opendbc`. Every Hyundai/Kia DBC was used: `generator/hyundai/hyundai_can.dbc` (the old `hyundai_kia_generic`), `hyundai_canfd.dbc`, `_hyundai_canfd_common.dbc`, `hyundai_palisade_2023.dbc`, `hyundai_2015_ccan.dbc`, `hyundai_2015_mcan.dbc`, `hyundai_i30_2014.dbc` and `hyundai_santafe_2007.dbc`. opendbc has no Kia EV6/Ioniq-specific DBC any more; those are folded into `hyundai_canfd`.
- Fidel10 notes (read-only).

**Evidence tags used below**
- **V2D**: decoded by AppHomeScreen `onCAN_data_received2D` (the Inster's decoder family). Signal names and formulas are code-exact.
- **VTMS**: name or ID string in the vendor `TmsRemoteApp` logging map. This is vendor-authored but for all CAN generations, so the mapping is not always the Inster's.
- **ODBC**: opendbc-INFERRED. The Inster is not in opendbc; treat these as a hypothesis checked against our bytes.
- **F10**: a Fidel10 doc mention. Their car is an Ioniq 5, which uses the 3D/CAN-FD generation, so IDs differ.
- **X**: a cross-bus byte identity found by sample-and-hold correlation, ≥95 % agreement over the whole capture.

**Confidence**
- **High**: vendor name agrees with the bytes and the values are plausible or confirmed against the car.
- **Med**: one strong source, or an opendbc layout that fits the bytes.
- **Low**: role guessed from behaviour only.

---

## 0. Headline answers

| Question | Answer |
|---|---|
| Does `0x130` appear on `can0`? | **No.** It is only on `can1`, at 10 Hz, where it is **YRS11** (ACU yaw-rate / lateral-g sensor; counter in B6 low nibble, CRC8 in B7), not WHL_SPD. AppHomeScreen subscribes `0x130` on can0 (rcvlist: **0 matches**). AppHomeScreen **only ever binds `can0`**: all three of its CAN sockets hard-code ifname `0x306e6163` = `"can0"`. So it never sees can1, and its N-mode-gated 0x130 WHL_SPD decode is dead on this car. |
| Is can1's 10 Hz set a chassis/ADAS bus? | **Yes.** It is the classic Hyundai Gen-2 **C-CAN** message set: ESC (TCS11/TCS13/ESP11/ESP12/WHL_SPD11/VSM11), EPB11, MDPS11/12 + SAS11, ACU YRS11/12, SCC11/12 radar, LKAS11/12 + FCA11 camera, CLU11/12/13, plus VCU/BMS/OBC/DATC. It is **resampled by MICOM to 100 ms**: the native rolling counters advance **+10 per frame** for 10 ms messages (SAS11, MDPS12, ESP12, YRS11/12, VSM11), **+5** for 20 ms messages (ESP11, MDPS11, WHL_SPD11, CLU11) and **+1** for 100 ms CLU13. |
| Plausibility while parked | WHL_SPD11 FL/FR/RL/RR = **0** km/h. CLU11 Vanz = 0. TCS13 `StandStill=1`, `PBRAKE_ACT=1`. EPB11 status 2 with lamp on. YRS yaw −0.15…+0.08 °/s (noise). Lat accel 0.007–0.016 g. Long accel: **YRS12 0.030–0.040 g and ESP12 0.33–0.40 m/s² agree**, which fits a ~2° slope or sensor offset. SAS11 angle is a **constant 14.8°** with speed 0. That is not zero, but it is a plausible static wheel angle; MDPS11 `StrAng` reads 0. SCC: no set speed (255) and no target (204.6 m). FCA: no warning. Everything is consistent with a parked car. |
| Can a raw socketcan write reach the car? | **No.** The kernel driver's `ndo_start_xmit` (`micom_start_xmit`) is an 8-byte stub that returns `NETDEV_TX_OK` and forwards nothing. On top of that the interfaces are DOWN with bitrate UNSET, so `can_send()` returns `-ENETDOWN`. `/proc/net/can/stats` shows **0 transmitted frames**. The only vehicle-TX path is the **MICOM D-Bus** (`com.lge.car.micom.can.Set*`) → micommanager → SPI → MICOM firmware. See §3. |
| can0 vs can1 | **can0 = M-CAN (multimedia) HU-gateway traffic, forwarded on change.** This is `*_HU_PE_*`, `GW_EV_P_*`, DATC/CLU-to-HU, i.e. what AppHomeScreen decodes. **can1 = I-CAN, i.e. the HU's copy of the C-CAN/powertrain bus at 100 ms.** A third netdev, `can2`, exists but is silent. |

Counts: 63 IDs on can0 and **52 on can1** in the union of both captures (115 in total. The 90 s capture alone has 63 + 50; 0x599 and 0x5A3 appear only in the 39 s capture). Confidence split: **can0 High 23 / Med 20 / Low 20; can1 High 25 / Med 7 / Low 20. Total High 48 / Med 27 / Low 40.**

---

## 1. `can0`: M-CAN gateway set (event-driven; 63 IDs)

Rates are frames per 129.2 s. "ev" means on-change, delivered by MICOM. Bytes are shown as `Bn lo-hi(#distinct)`. "Last" is the last frame seen.

| ID | DLC | Rate | Last frame / changing bytes | Vendor evidence | opendbc (INFERRED) | F10 | Best guess, decoded values | Conf |
|---|---|---|---|---|---|---|---|---|
| 0x0B3 | 8 | ev 3 (burst 110 ms) | `FF 3F 0F 00…`; B1 3F/7F/FF | — (no subscriber in rcvlist) | — | — | Unknown wake/NM-style burst at start-up | Low |
| 0x0E8 | 8 | ev 3 | `00 00 03 00 FF FF 00 00` static | Subscribed on can0 by one vendor socket (`…c465c00`, the same one that takes 0x55A/0x57E/0x1AB) | — | — | Unknown EV/HU status (B2 = 3) | Low |
| 0x126 | 8 | ev 3 | `F0 80 01 00 00 00 01 02` static | Subscribed (socket `…57c000`) | — | — | Unknown status | Low |
| 0x12A | 8 | ev 7 | `00 00 00 00 00 0C 08 A0` static | VTMS `Mcan_GW_USM_PE_05_0x12A` CF_Gway_RrSeatRemindRValue / 1stRrSeatRemindRvalue | `LFA` (CAN-FD, mismatch) | — | GW_USM_PE_05: rear-seat-reminder USM values | Med |
| 0x12B | 8 | ev 7 | all 0 | V2D `CF_Vcu_RestModeRValueSet = (u>>38)&3`; VTMS `GW_USM_PE_06_0x12B` | — | — | GW_USM_PE_06: Utility/rest-mode setting = 0 | High |
| 0x12C | 8 | ev 2 | `00 00 02 00…` | V2D `CF_ISLA_AutoNMode_Sta = (u>>14)&3` (N-mode); in HomeCanThread's N-mode filter | — | — | USM/ISLA status (N-mode only, irrelevant on Inster) | Med |
| 0x12D | 8 | ev 2 | `0A 20 00 2C 05 00 00 00` | — | — | — | Unknown USM/settings frame | Low |
| 0x131 | 8 | ev 6 | `10 00 10 00…` static | Subscribed | ODBC mcan `DATC_PE_02`: DrTempDispC **22 °C**, rear/pass 14 | — | DATC set-point display: driver 22 °C | Med |
| 0x132 | 8 | ev 17 | `13 09 00 10 04 00 20 04`; **B7 02–04** | V2D `signalDATC_TempUnit`, `signal_DATC_MainBlowerDisp`; VTMS `Mcan_DATC_PE_03_0x132` | mcan `DATC_PE_03`: AutoDisp=1, OpSts=1, TempUnit=1, **MainBlowerDisp 2–4** | F10 blower | DATC_PE_03: climate ON/AUTO, blower step 2–4. **X: B7 == can1 0x5CC B7 and 0x5F9 B4** | High |
| 0x133 | 8 | ev 10 | `00 FF 03/43 00… C0` | V2D `signalRequestShowRearClimateControl` | mcan `DATC_PE_04` (AqsLevelOut 0–4) | — | DATC_PE_04: rear/AQS display flags | Med |
| 0x134 | 8 | ev 13 | `08 03 80 00 00 00 10 01` | V2D `signalDispPanelState` | mcan `DATC_PE_05` | — | DATC_PE_05: panel/seat-warmer display state | Med |
| 0x135 | 8 | ev 14 | `90 00 00 00 01 00 2A 00` | V2D `CF_DATC_TempDisp_Sts`, **`CR_Datc_BatteryCompPwrCon_W = B1×40 W`** | — | — | DATC→EV: battery-chiller power **0 W** | High |
| 0x136 | 8 | ev 2 | `… 0F 00 00` | VTMS `Mcan_BAT_01_10MS_1_0x136` BAT_SocVal / `Mcan_AVM_HU_PE_01_0x136` SVM_TypOpt | — | F10 BAT_SocVal | Ambiguous: AVM_HU_PE_01 (SVM type 0x0F) more likely than BAT_01 | Low |
| 0x138 | 8 | ev 2 | all 0 | V2D `VCMS_PwrDis`, `CF_Hud_Type`, `Nmode_Torque_Unit_CLU`, `CF_EV_DepartSet1_DefrostCtr` | — | — | Multiplexed GW_*_PE status, all zero | Med |
| 0x157 | 8 | ev 3 | `00 32 00 00 00 78 00 00` | Subscribed | mcan `GW_WARNING_PE_02`: **CF_Lkas_TsrSpeed_Display = 50** | — | Traffic-sign speed limit **50**. **X: same value on can1 0x53E LKAS12** | High |
| 0x158 | 8 | ev 3 | `… 90 04 48/49`; B7 48–49 | Subscribed | mcan `GW_CLU_PE` (inhibit P/R/N/D, all 0) | — | GW_CLU_PE. **X: B7 == can1 0x50C B3 == DTE 72–73 km** | Med |
| 0x15C | 8 | ev 3 | all 0 | V2D N-mode `MODE_*_IND2`, `G_SEL_DISP`; VTMS `Mcan_GW_HU_PE_13_0x15C C_BattMngAlert` | — | F10 C_BattMngAlert | GW_HU_PE_13: 12 V battery-management alert = 0 | Med |
| 0x15D | 8 | ev 5 | all 0 | V2D `signalENG_VOL` (N); VTMS `Mcan_GW_HU_PE_00_0x15D` door switches, DrivingModeState_New | — | F10 doors | GW_HU_PE_00: all doors closed | Med |
| 0x15E | 8 | ev 13 | `00 01 00 00 00 20 05 00` | VTMS `Mcan_GW_HU_PE_01_0x15E` C_DriveTypeOption, steering-heat state, unlock, hood, alarm, sunroof | — | F10 steering-wheel heat | GW_HU_PE_01: body status / options | Med |
| 0x164 | 8 | ev 1 | `10 00…` | V2D `signal_CF_Ldc_12VCharge` | VSM11 (C-CAN id, mismatch) | — | LDC 12 V charging flag (B0 0x10) | Med |
| 0x165 | 8 | ev 1 | all 0 | Subscribed | S_MDPS12 (mismatch) | — | Unknown GW_*_PE | Low |
| 0x166 | 8 | ev 1 | `02 00…` | Subscribed | — | — | Unknown GW_*_PE | Low |
| 0x167 | 8 | ev 2 | all 0 | Subscribed | mcan `GW_WARNING_PE_01` (PAS/LKAS sound warnings) | — | Parking-sensor/LKAS warning requests = none | Med |
| 0x169 | 8 | ev 3 | `… 40 00` | V2D `EMS_R_Gr = B6 b2-3`, `TCU_TYPE = B1 b0-1`, `Bat_SoC = B3`; VTMS `Mcan_GW_CHASSIS_PE_1_0x169` BAT_SOC, C_Inhibit_State, AVH_LAMP | mcan `GW_CHASSIS_PE_1` | F10 BAT_SOC/AVH | GW_CHASSIS_PE_1: Bat_SoC field 0 (not populated), inhibit 0 | High |
| 0x16A | 8 | ev 1 | `02 04 50 00 00 00 C3 3C` | Subscribed | mcan `GW_IPM_PE_1` (tail lamp, LCA/RCTA indicators) | — | GW_IPM_PE_1: body/IPM states | Med |
| 0x16D | 8 | ev 7 | `00 00 10 00 00 0A 00 00` | Subscribed by 3 vendor sockets | — | — | Unknown frequently-used HU-PE status | Low |
| 0x17A | 8 | ev 2 | `00 00 20 00…` | Subscribed | — | — | Unknown GW_USM | Low |
| 0x17B | 8 | ev 2 | `00 0E 48 9A 03 00 00 00` | AppHomeScreen 2D handles `0x17B` (log-only branch) | — | — | Unknown (version/config-like) | Low |
| 0x17D | 8 | ev 2 | `7F 9A 84 46 02 22 02 01` | Subscribed | — | — | Unknown (version/config-like) | Low |
| 0x17F | 8 | ev 6 | `01 55 40 00…` | VTMS `Mcan_GW_HU_PE_06_0x17F` door open/unlock, windows, FOB, brake | — | F10 doors/windows | GW_HU_PE_06: doors/windows/fob state | High |
| 0x18A | 8 | ev 3 | all 0 | Subscribed (socket with 0x580/0x0E7) | — | — | Unknown, probably camera/AVM-related | Low |
| 0x18B | 8 | ev 2 | all 0 | same | — | — | as above | Low |
| 0x19E | 8 | ev 6 | `21 21 00…` | VTMS `Mcan_GW_HU_PE_08_0x19E` seat heat/vent Drv/Ast/RL/RR | — | — | GW_HU_PE_08: seat-climate state (Drv/Ast 0x21) | High |
| 0x19F | 8 | ev 14 | `04 55 02 41 00 02 00 00` | **V2D `signalBatt_SoC = B1`**; VTMS `Mcan_GW_HU_PE_09_0x19F` Batt_SoC, warning/alert values, ICU auto-cut, C_StrgWhlHeatingOpt | — | F10 Batt_SoC | **12 V battery SoC = 85 %** | High |
| 0x1A0 | 8 | ev 7 | `… 40 00 03` | VTMS `Mcan_GW_HU_PE_10_0x1A0` window detail/act states | SCC_CONTROL (CAN-FD, mismatch) | F10 windows | GW_HU_PE_10: windows closed | High |
| 0x1AB | 8 | ev 8 | `FF FF FF FF FC 1E 04 20` | V2D `MM_CF_Vcu_EvRdy`, `CF_Vcu_Rdy`, `CF_EVSE_FAULT_FLAG`, `CF_Vcu_AvnDteCalc` (on 3DH it would be CLU_DisSpdVal) | — | F10 speed (3D meaning) | 2D VCU→HU ready/DTE-calc flags | High |
| 0x1B1 | 8 | ev 2 | `04 01 01 00 F1 06 00 00` | VTMS `Ican_DATC_02_20MS_1_0x1B1 DATC_PtcFltSta` (3-gen label) | — | F10 PTC fault | Possibly DATC PTC status | Low |
| 0x1BB | 8 | ev 4 (pair, 19 ms) | `FF FF FF FF 00…` | Subscribed (telematics socket) | — | — | Unknown, all-FF payload | Low |
| 0x1BC | 8 | ev 4 | `FF FF FF FF FF 00…` | same | — | — | Unknown | Low |
| 0x1CE | 8 | ev 2 | all 0 | Subscribed (telematics socket) | — | — | Unknown | Low |
| 0x1D0 | 8 | ev 3 | `00 00 1F 00 43 00 00 00` | V2D `MM_CF_Vcu_EvRdy`, `CF_Vcu_Rdy` | — | — | VCU→HU ready (alt. message) | Med |
| 0x1D4 | 8 | ev 5 | `80 88 06 02 08 00 00 00` | V2D 21× `Clu_Usm_*` (voice volume, welcome sound, fuel-econ unit, theme, ADAS volume…) | — | — | CLU_HU_PE: cluster USM settings | High |
| 0x1D5 | 8 | ev 2 | `D2 30 75 30 03 6C 15 09` | Subscribed | — | — | Unknown (constants/version-like). **: d7 counts down 1 per ~km driven (09→04) → km-to-destination? (I)** | Low |
| 0x1DA | 8 | ev 7 | `01 00 B1 10 00 00 07 FF` | V2D SHIFT_IND_* FB + `CF_Clu_AvgFCU`, `AvgFCL_Digit`, `TermAvgFCI`… | mcan `CLU_HU_PE_02`: **AvgFCL = 177 → 17.7** | — | Cluster average consumption **17.7 kWh/100 km**. **Same value in can1 0x50C CLU13 AvgFCI** | High |
| 0x1DF | 8 | ev 8 | `33 FF 00 00 00 00 08 01` | **V2D `signalAmbientTempC = B0−40`** | mcan `CLU_HU_PE_01` (CLU_Type…) — **wrong for this car** | — | Outside temperature **11 °C** (confirmed against the UI) | High |
| 0x2E7 | 8 | ev 2 | `00 00 00 01 00 00 01 1B` | Subscribed (telematics) | — | — | Unknown | Low |
| 0x515 | 8 | ev 2 | ASCII payload omitted | Subscribed (telematics) | CLU14 (C-CAN; mismatch, payload is text) | — | **ASCII identifier, part 1.** VIN/serial-sensitive; payload bytes and decoded text are omitted | Med |
| 0x516 | 8 | ev 2 | 8 ASCII chars | same | — | — | Identifier, part 2 | Med |
| 0x517 | 8 | ev 2 | 7 ASCII chars + 00 | same | — | — | Identifier, part 3 | Med |
| 0x531 | 8 | ev 3 | `00… 0B 00` | V2D `DATC_AmbientTemp_C = B0`, `_F = B2` | mcan `DATC_P_02` (same layout) | — | DATC ambient field B0 = 0 (unused); **B6 = 0x0B = 11** looks like the real ambient on this car | Med |
| 0x55A | 8 | ev 4 | `00 20 AC 00 0B 64 08 66` | Subscribed | `HU_AVM_PE_00` (HU→AVM, sender CLU/HU) | — | Probably an HU/AVM status echo. Low payload match | Low |
| 0x55B | 8 | ev 5 | `CA A8 10 65 00 00 00 28` | **V2D `Can2_CF_Cms_Rdy`, `VCMS_V2LMode/V2GMode`, `CHRG_V2XDischrgLimSocVal_SYNC`, `VCMS_ChgAlarm_*`, `VehChgStopOpFlag`, `CF_Cms_V2XDisOpFlag`**; VTMS `gw_ev_p_01_0x55B` | `AVM_HU_PE_00` (**mismatch**) | — | GW_EV_P_01: VCMS/V2X status | High |
| 0x55C | 8 | ev 18 | `00 00 00 3B 00 10 04 06`; B3 39–3C | V2D `CF_OBC_Rdy`, `ChgStop_Alram`, `ICCB/EVSE/GPSChg_InCurMode`, `GpsSched_ChgAir`, `ChgInCurrModSta` | — | — | GW_EV_P_02: OBC status + charge-current modes. B3 meaning TBD | Med |
| 0x55D | 8 | ev 11 | `13 44..9B 00 00 06 EA..F4 2F 00` | **V2D `CR_Bms_DisplaySoc = B6`** (×0.5), `ScChgRemainedTime_240V = B2B3`; VTMS `GW_EV_P_03` …`_120V`, `energymap` | — | F10 DisplaySoc | **SoC 23.5 %** (0x2F). **B4B5 = 1770–1780 min**: likely 120 V AC time (**X: 0x493 B6** low byte). **X: B1 == can1 0x598 B4** (energymap?) | High |
| 0x55E | 8 | ev 11 | `4F 2A 58 ED 00 C8 00 DC..E1` | V2D StdCha, ChgSts, TgSocDte_Sc/Qc, **TgSoc AC 90 % / DC 100 %**, ScChgRemainedTime (B6B7) | — | — | GW_EV_P_04: targets **AC 90 / DC 100 %**, AC time **220–225 min**. **X: B7 == can1 0x597 B1 == 0x5D8 B4** | High |
| 0x56A | 8 | 2.6/s ev | B0 13–1A, B5/B6 (A/C), B7 47–49 | V2D LDC power B0×10 W, A/C compressor W, DistEmpty, DistEmptyAdd, FstCha, DteOff; VTMS `GW_EV_P_05` | — | F10 0x56A | Electrics **190–260 W**, A/C **550–980 W**, range **72–73 km**. **X: B7 == can1 0x50C B3** | High |
| 0x56B | 8 | 0.9/s ev | B6 00–30 | V2D `CR_Datc_PTCPwrCon_W = B6+(B5&3)<<8` (×10 W); VTMS `GW_EV_P_06` econ schedule, ChgCtrMode, LowSocAlert | — | — | PTC heater **0–480 W** (tracks can1 0x5F6 B7, r = 0.994) | High |
| 0x56C | 8 | ev 1 | `05 7F 11 7F 1C 01 00 00` | V2D DepartSet1 PreCond/Temp/TempUnit, LowSoc*, RestModeWarn; VTMS `GW_EV_P_07` DepartSet1/2 | — | F10 departure | GW_EV_P_07: departure-schedule settings | High |
| 0x56D | 8 | ev 6 | `03 7A 03 52 01 9A BF 68` | V2D ICCB_Dom/Euro/Real remaining (B0B1/B2B3/B4B5); VTMS `GW_EV_P_08` + **`CR_Bms_EvEnergyCapa`** | — | F10 energy capacity | Remaining: Dom **890**, Euro/ICCB **850**, Real **410** min. **B6B7 = 0xBF68 = 48 999 → 49.0 kWh battery capacity (new)** | High |
| 0x56E | 8 | ev 3 | `00 ?? ?? ?? 00…` | V2D SPEED_UNIT, CANSpeedValue, **CF_Clu_Odometer** | mcan `GW_CLU_P`: C_Odometer (value omitted) | — | Speed 0; odometer agrees with can1 0x5B0 CLU12 (exact value and bytes omitted) | High |
| 0x56F | 8 | ev 32 | B5 02→21 rising | V2D `Mcu_Mot_Power_Wh = B0B1`, `Mcu_Gen_Power_Wh = B2B3`, **`Datc_ClimatePowSum_Wh = B4B5`**, `LDC_LoadPwrSum = B6×10` | — | — | **Climate energy counter**: 9→33 Wh in 85 s = **1.0 kW**, matching A/C power. Motor/regen Wh = 0 | High |
| 0x57D | 8 | ev 10 | `FF 3F FF 3F 00 00 02 24` | V2D SchedChg St/End Day/Hr/Min, GpsSchedUpdateRq, WinterMode, **`CR_Mcu_MotPwrAvn_Kw`**; VTMS adds `EV_Batt_Cell_Type` | — | F10 0x57D | No schedule (FF/3F); **motor kW = 0** parked; cell-type code B6/B7 | High |
| 0x57E | 8 | ev 8 | `00 00 00 3E 00 00 00 00` | V2D `BMS_HeatPwrMonCon_W` (B6), `HeatPwrSum_Wh`, `Cms_V2LEstDischgRmnTime`, `Vcu_DteV2LVal` | — | — | Battery heater 0 W; B3 = 0x3E (V2L DTE?) | Med |

## 2. `can1`: I-CAN / C-CAN mirror, 100 ms resampled (52 IDs)

27 IDs run at a fixed 10.0 Hz. Others arrive on change at up to 10 Hz, or as rare events.

**Counter notes**
- "+10/+5/+1" is the native counter step per received frame, which gives the native period (10/20/100 ms).
- "cs" means checksum/CRC.

| ID | DLC | Rate | Changing bytes | Vendor evidence | opendbc (INFERRED) + fit | F10 | Best guess, decoded values | Conf |
|---|---|---|---|---|---|---|---|---|
| 0x109 | 8 | 10 Hz | B7 low nibble (steps 14/2) | — | — | — | Unknown 10 ms powertrain message (counter only, payload 0) | Low |
| 0x130 | 8 | 10 Hz | B0,B2 data, B6 ctr (+10), B7 CRC | VTMS (B-CAN legacy name `BCAN_CLUmsg09`); AHS 2D WHL_SPD (N-mode, can0 only) | **YRS11**: counter/CRC positions fit; yaw −0.15…0.08 °/s, lat 0.007–0.016 g | — | **YRS11 yaw-rate/lat-g**, plausible | High |
| 0x140 | 8 | 10 Hz | B0 data, B3 temp, B6 ctr (+10), B7 CRC | — | **YRS12**: long acc 0.030–0.040 g, YRS_Temp 18–20, Type 2 | — | **YRS12 long-g** (agrees with ESP12) | High |
| 0x153 | 8 | 10 Hz | B6/B7 counter+cs | — | **TCS11**: no ABS/TCS/ESP activity, HAC_PAS = 1, TQI 99.6 % | — | **TCS11** (ESC status) | High |
| 0x164 | 8 | 10 Hz | B2/B3 ctr (+10) + cs | — | **VSM11** (DLC 4 in DBC, 8 here): StrTqReq 0 | — | **VSM11** ESC→MDPS | High |
| 0x200 | 8 | 10 Hz | B1 bit7, B2 23–24, B5 top bits | **VTMS `CAN VCU1 EV_0x200`: dist_km, CF_Vcu_EvRdy, CF_Vcu_GarSelDisp** | EMS20 / ADRV_0x200 (mismatch) | F10 0x200 ready/gear | **VCU1 (EV)**: READY + gear display + distance | High |
| 0x201 | 8 | 10 Hz | B0 & B7 top-2-bit counter | — | RADAR_0x201 (CAN-FD, mismatch) | — | Unknown VCU/MCU companion (payload 1) | Low |
| 0x202 | 8 | 10 Hz | B0 top bits, B5, B6 11–12, B7 | — | — | — | Unknown VCU/MCU message | Low |
| 0x220 | 8 | 10 Hz | B0/B1 accel, B5 yaw, B7 ctr+cs | — | **ESP12**: lat 0.06–0.15, **long 0.33–0.40 m/s²**, yaw ≈0, cyl pres 0 | — | **ESP12** (fits) | High |
| 0x251 | 8 | 10 Hz | B2/B3 ctr (+10)/cs | — | **MDPS12**: StrColTq ≈0, ToiUnavail = 1 | — | **MDPS12** | High |
| 0x2A2 | 8 | 10 Hz | B0 04/05 | — | CAM_0x2a2 (CAN-FD, mismatch) | — | Unknown status bit | Low |
| 0x2B0 | 8 | 10 Hz | B4 ctr (+10) + cs nibble, **B5 extra CRC byte** | — | **SAS11** (DLC 5 in DBC; 8 here with B5): **angle 14.8°**, speed 0, stat 7 | — | **SAS11 steering angle.** Static 14.8° is plausible (not 0) | High |
| 0x340 | 8 | 10 Hz | B4/B6 ctr+cs | — | **LKAS11**: HBA on, FCW opt 2, no torque request | — | **LKAS11** from the front camera (MFC) | High |
| 0x381 | 8 | 10 Hz | B1 drv-torque, B5 ctr (+5), B6 cs | — | **MDPS11**: Stat 1, DrvTq ≈0, LKAS_FUNC = 1 | — | **MDPS11** | High |
| 0x386 | 8 | 10 Hz | B1/B3 top-2-bit split counter (+5) | — | **WHL_SPD11**: **all four 0 km/h** | — | **WHL_SPD11** wheel speeds (×0.03125 km/h) | High |
| 0x38D | 8 | 10 Hz | B4/B7 ctr+cs | — | **FCA11**: status 2, TTC 2540 (none) | — | **FCA11** (forward-collision assist) | High |
| 0x394 | 8 | 10 Hz | B1/B6 ctr+cs | — | **TCS13**: **StandStill = 1, PBRAKE_ACT = 1**, ACC/AEB equipped | — | **TCS13** | High |
| 0x3FC | 8 | 2.7/s | B0 top bits, B1 6F–74 (r = 0.95 with A/C), B2 3B/3C | — | — | — | Thermal/HVAC value (refrigerant/coolant?) | Low |
| 0x420 | 8 | 10 Hz | B0 high nibble ctr | — | **SCC11**: VSetDis 255, no object (204.6 m) | — | **SCC11** radar | High |
| 0x421 | 8 | 10 Hz | B7 ctr/cs | — | **SCC12**: no request, AEB idle | — | **SCC12** | High |
| 0x435 | 8 | 0.1/s | B1, B5, B6 9A–9F | — | — | — | Thermal; **B6 has the same range as 0x5F9 B7** | Low |
| 0x45C | 8 | 1 frame | `00 00 00 80 61 20 00 00` | — | — | — | Unknown | Low |
| 0x478 | 8 | 5.2/s | B0 0E–16, B2 01–FD, B3 87/88 | — | DRIVE_MODE (CAN-FD, mismatch) | — | Unknown (MCU/inverter-ish?) | Low |
| 0x47F | 8 | 10 Hz | B1 ROL_CNT (+5), B7 cs | — | **ESP11**: AVH off, EPB request 0 | — | **ESP11** | High |
| 0x490 | 8 | 10 Hz | B5 ctr, B7 cs | — | **EPB11**: status 2, I-lamp on | — | **EPB11** (parking brake applied) | High |
| 0x493 | 8 | ev 2 | B6 EA–F4 | **VTMS `CAN BMS24_EV_0x493` CF_BMS_NormalChgForOBC, CF_Bms_FstCha, scChgRemainTime_120V** | — | F10 (charging) | **BMS24_EV**: **X: B6 == 0x55D B5** (120 V time low byte) | High |
| 0x4DE | 8 | ev 4 | B4 11–15 | — | — | — | Unknown slow status | Low |
| 0x4F1 | 8 | 10 Hz | B0 parity, B3 alive (+5) | **VTMS `Ican_CLU11_0x4F1` vanz** | **CLU11**: Vanz 0, km/h, alive cnt | — | **CLU11**: displayed speed 0 | High |
| 0x50C | 8 | 10 Hz | B3 47–49, B7 alive (+1) | **VTMS `Ican_CLU13_0x50C` CF_Clu_DTE, TripUnit, LowfuelWarn** | **CLU13**: **DTE 71–73**, AvgFCI **17.7** | F10 DTE | **CLU13**: range 72–73 km + avg consumption. **X: B3 == can0 0x56A B7** | High |
| 0x523 | 8 | 1.1/s | B2–B5 0x39–0x3E | — | GW_SWRC_PE (wheel buttons; poor fit) | — | 4 slow temperature-like bytes (raw−40 ≈ 17–22 °C?), anti-correlated with A/C power. DATC sensor temps? | Low |
| 0x524 | 8 | 10 Hz | B0 2B–2E | — | GW_HU_E_00 (BCM USM conf values) | — | BCM→HU USM config | Med |
| 0x53E | 8 | ev 3 | static | — | **LKAS12**: **TSR speed 50 (Clu + Navi)**, DAW status 5 | — | **LKAS12 traffic-sign recognition 50.** **X: can0 0x157** | High |
| 0x57F | 8 | ev 47 | B2 90–92, B7 7C–7F | **VTMS `CAN OBC1 EV_0x57F` CF_OBC_PD_Stat, EVSE_RDY, FLT, AC/DCChargingStat** | HU_MON_PE_01 (mismatch) | **F10 OBC flags** | **OBC1 (EV)**; not charging | High |
| 0x581 | 8 | 7.1/s | B0 3C–C8, B2, B4, B6 12–62 | — | — | — | HVAC/heat-pump value (r = 0.94 with A/C) | Low |
| 0x58E | 8 | ev 16 (short burst) | B2 38–3A | — | — | — | Unknown | Low |
| 0x590 | 8 | 10 Hz | B1 00–FC, B2, B6 13–1A, B7 | VTMS says `Mcan_BMS_06_100MS_4_0x590` (3-gen meaning, n/a) | — | — | B6 range = LDC W/10 (r = 0.57, not exact). Unknown EV/LDC message | Low |
| 0x592 | 8 | 10 Hz | B7 top bits ctr | — | LABEL11 (meaningless) | — | Unknown status | Low |
| 0x594 | 8 | ev 3 | B5 34–35, B6 21–24 | **VTMS `CAN BMS1_0x594` CR_Bms_Soc_Pc** | — | F10 CR_Bms_Soc_Pc | **BMS1**: **BMS (raw) SoC ≈ B5×0.5 = 26–26.5 %** vs display 23.5 % (scale inferred) | Med |
| 0x595 | 8 | 7.4/s | B2/B3 B2–B3, B4B5 int16 −167…−86, B6 B7–C5 | — | — | — | BMS fast message. B2/B3 ×0.02 V = **3.56/3.58 V** (max/min cell?). B4B5 signed (current?). B6 shared with 0x5D8 | Low |
| 0x597 | 8 | 10 Hz | B0 bit7, B1 DC–E1 | — | — | — | EV/OBC charge-info. **X: B1 == AC remaining time low byte (0x55E B7)** | Med |
| 0x598 | 8 | ev 3 | B4 5D–9B | — | — | — | BMS. **X: B4 == can0 0x55D B1** | Med |
| 0x599 | 8 | 1 frame | `08 00 2F 8C 0A 1C 0E 0B` | — | — | — | BMS/EV (B2 0x2F = display-SoC raw?). **: d0 bit2 = battery heating active (1 exactly while the heater ran)** | **High** |
| 0x5A3 | 8 | 1 frame | `43 6D 92 00 78 51 9D 5B` | — | — | — | Unknown | Low |
| 0x5B0 | 8 | 1 frame | `?? ?? ?? 00…` | **VTMS `Ican_CLU12_0x5B0` CF_Clu_Odometer** | **CLU12**: value omitted | F10 odometer | **CLU12 odometer agrees with 0x56E; exact value and bytes omitted** | High |
| 0x5CC | 8 | ev 4 | B7 02–04 | **VTMS `DATC_HU_PE_02_0x5CC` DispUnit, FrDefLed, MainBlwDisp** | — | — | DATC: blower 2–4. **X: == can0 0x132 B7** | High |
| 0x5D6 | 8 | 8.6/s | B0/B1 B2–B3, B2B3 = 0x595 B4B5 | — | mcan CLU_HU_P_01 (poor fit) | — | BMS companion of 0x595 (same values) | Low |
| 0x5D8 | 8 | 1.7/s | B4 DC–E1, B6 B7–C5 | **VTMS `CAN BMS22_EV_0x5D8` CR_BMS_DisplaySOC, scChgRemainedTime_Min, CF_Bms_Flt, StdCha, ChgSts** | — | F10 0x5D8 | **BMS22_EV**: **B1 0x2F → 23.5 %**, AC time **220–225 min** | High |
| 0x5DE | 8 | ev 12 | B3–B6 0x39–0x3E | — | — | — | Same temp-like bytes as 0x523 | Low |
| 0x5F5 | 8 | 9.6/s | **B2 04–18**, B3, B4 ctr, B7 cs | — | — | — | **E-compressor (DATC/EAC): B2×40 W tracks A/C power, r = 0.998 (new, 10 Hz)** | Med |
| 0x5F6 | 8 | 2.4/s | B0, B1, B6, **B7 00–0C** | — | — | — | **PTC heater: B7×40 W = 0–480 W, r = 0.994 with 0x56B (new)** | Med |
| 0x5F7 | 8 | ev 2 | B0 42/50 | — | — | — | Unknown thermal | Low |
| 0x5F9 | 8 | 0.6/s | B0/B1 (r = 0.99 with A/C), B4 02–04, B7 9A–9F | — | — | — | HVAC: B4 == blower step (**X: can0 0x132 B7**); B0/B1 refrigerant pressure/temperature? | Med |

---

## 3. TX / writability (static only; nothing was tested)

### 3a. The socketcan netdevs are RX-only mirrors created by the MICOM driver
- dmesg shows `CAN device driver interface`, `can: raw`, `broadcast manager`, `netlink gateway (… max_hops=1)`, and `MICOM I> … optCanDB : Generation2 … optUNECE : 1`. There is no SJA1000/M_CAN/MCP251x/vcan driver: `lib/modules/4.1.27-abl/modules.builtin` has only `can-dev`, `can`, `can-raw`, `can-bcm`, `can-gw` and **`drivers/lge/micom/micom.ko`**.
- In `micom_spi_probe` the kernel calls `alloc_candev` ×3 and `register_candev` ×3 (`can%d`), giving **can0, can1 and can2**. `ip -d link` confirms all three: `state STOPPED, clock 0, bitrate UNSET`, DOWN.
- **RX path**, from the kallsyms-recovered disassembly. MICOM SPI messages → `micom_can_handle_event` (0xffffffff81403dda):
  - type **0x8701 → priv+0x100 (can2)**
  - **0x8801 / 0x828A → priv+0xF8 (can1)**
  - else → **priv+0xF0 (can0)**

  `micom_ext_can_handle_event` sends 0x8881/0x8882 → can1 and everything else → can0. Both then call `alloc_can_skb` + `netif_receive_skb`. This works while the interface is DOWN, which is why DOWN/STOPPED links still deliver frames.
- **TX path:** `micom_start_xmit` (ndo_start_xmit) @ 0xffffffff81403092 is exactly `push rbp; xor eax,eax; mov rbp,rsp; pop rbp; ret`. It **returns NETDEV_TX_OK and does nothing**: no SPI write, and the skb is not even freed. `micom_can_open` → `open_candev` requires a bitrate, and none is set. With the link DOWN, `can_send()` returns `-ENETDOWN` before any local loopback. `/proc/net/can/stats` at capture time shows **`0 transmitted frames`**.

  **Conclusion: a raw/BCM write on can0/can1/can2 cannot reach a vehicle bus.** At most, if root could bring a link up, can-core local echo would spoof RX to other local sockets on the head unit, for example AppHomeScreen's UI. can-gw (built in) only shuffles frames between these same no-op netdevs.
- **Debug RX injector (local only):** micom has file nodes under a `can_debug` directory: `can_id`, `can_dlc`, `can_interface` (0/1/2), `can_data`, `can_put` (`can_put_fops`). `can_put_write` → `can_packet_put` → `alloc_can_skb` + `netif_receive_skb` injects a *received* frame into can0/1/2.
  - It does **not** transmit to MICOM.
  - The exact path (debugfs vs sysfs) is not confirmed.
  - Dev note: this could feed synthetic `0x57D`/`0x56A` frames to AppHomeScreen for offline power-chart UI testing with zero vehicle TX. Untested.

### 3b. AppHomeScreen (260128)
- `CQCANController_CANTxRx::Initialize_raw_socket` @ Ghidra 0xa27570:
  - `socket(PF_CAN, SOCK_RAW, CAN_RAW)` bound to **"can0"** (literal `0x306e6163`)
  - `CAN_RAW_FILTER` built from a QList (mask 0x7FF for IDs < 0x10000, else 0x1FFFFFFF)
  - `CAN_RAW_RECV_OWN_MSGS = 1`, `SO_RCVBUFFORCE`
- `FUN_00a26ee5` region: `socket(PF_CAN, SOCK_DGRAM, CAN_BCM)` + `connect("can0")`. The BCM socket is **never written**: no `RX_SETUP`/`TX_SETUP`, and the only `write@plt` call in the whole binary is `Can_send_data`.
- `HomeCanThread::open_port("can0")` uses a raw socket with the N-mode filter {0x16E, 0x17E, 0x15C, 0x1EF, 0x12C, 0x1DA} (2D only).
- **TX:** `Can_send_data` (0xa26670) `write(fd, can_frame, 16)` ← `CQCANController_ApplnTxRx::Send_data_to_can_raw` (0xa25500) ← Qt slot connected to signal **`QCANControllerListener::Can_data_send(SQCanFrame)`**.

  The moc emitter for that signal (Ghidra 0xcbdd50, `stubs.tsv` #1) has **no callers**; it is referenced only from the moc index table at 0xcc92d8. `Can_filter_bcm_msg` (0xcbdda0) is the same. **So AppHomeScreen never transmits on socketcan; the TX path is dead code.** Even if it did, §3a makes it a no-op.
- AppHomeScreen's real vehicle "writes" go to MICOM over D-Bus: `PHEVHandle::mmusSet…PHEVCANMicomRecv{General,2,3DHigh,3Low}` for charge current/location, V2G/V2L, date/time, charge+climate schedule. It also references `SetCANMicomRecv`, `SetBCANMicomRecv`, `SetCCANMicomRecv`, `SetCANIDMsgRequest`, `SetExtMMCanTxReq` and `SetCANTPSENDMsg`.

### 3c. Other vendor binaries with PF_CAN sockets
All are `socket(0x1d, SOCK_RAW, CAN_RAW)`. String presence was checked in `app/bin`.

| Binary | Interfaces (strings) | `write`/`send` on a CAN fd? | Role |
|---|---|---|---|
| TmsRemoteApp | can0, can1, can2 (3 sockets) | **no write calls in binary** | Telematics remote-service CAN logger. Owns the big `Ican_*/Mcan_*_0x…` name map |
| TmsVcrmApp | can1 | **no write calls** | VCRM telemetry collector. Probably the can1 socket that subscribes ~130 IDs incl. 3D 29-bit aliases (rcvlist `…738f6000`) |
| MOFManager | can1 | 1 `write`, which is file I/O (`dummyVin`) | Online-service manager (odometer etc.). Reads `/sys/module/micom/parameters/optCanDBGen` |
| AppScomoDM | can0 | 5 writes (file/log paths) | OTA/SCOMO; `mcanReadPort` |
| TmsFgApp | can2 + many sockets | 2 writes (not CAN-specific) | Digital-key `dksCanTpHandler` sends via **MICOM `SetCANTPSENDMsg`** |
| AppHomeScreen | can0 only | dead (see 3b) | HMI decoder |

rcvlist shows 6 catch-all (`rx_all`) sockets on each of can0 and can1, plus ~10 filtered sockets. Owners were not captured: the next capture should add `ls -l /proc/*/fd | grep socket` plus `/proc/net/can/raw`.

### 3d. The real TX surface: MICOM D-Bus (`com.lge.car.micom`, `/Can`, iface `com.lge.car.micom.can`)
- Source: `introspect.com.lge.car.micom.txt`, all `ay` in.
  - **Raw frame TX**: `SetCANMicomRecv`, `SetBCANMicomRecv`, `SetCCANMicomRecv`. Per Fidel10 the payload is 11 bytes: `[ID_hi, ID_lo, DLC, d0..d7]`.
  - **Field TX**: `SetCANFixedMicomRecv(canid ay, startbit i, size i, data i)`.
  - **ISO-TP**: `SetCANTPMicomRecv`, `SetCANTPSENDMsg`.
  - **External/ID TX**: `SetExtMMCanTxReq` (M-CAN), `SetExtICanTxReq` (I-CAN), `SetCANIDMsgRequest`, `SetTPIDMsgRequest`, `NavigationTxMessageRequest`, `SetVehicleInfoMsg`.
  - **Enable/wake**: `SetEtcMmCanEnable`, and `SetMMCANEnable` (ihu).
  - **Diagnostics**: `SetDTCSendMsg`, `SetDTCRequest`, `AskDTCClearRequest`.
  - **TMU**: `SetTMURemoteCANWakeUp`.
  - **Readers**: `AskCANICANMicomReq`, `AskCANMMCANMicomReq`, `AskExtICanReq`, `AskExtMMCanReq`, `AskTMUCANDATA`.
  - **RX signals**: `NotifyMCANEachMsg`, `NotifyICANEachMsg`, `NotifyBCANEachMsg`, `NotifyICANRxExtMsg`, `NotifyExtMMCanRxEvent`.
- Bus naming implies MICOM can TX on **M-CAN** (`SetCANMicomRecv`/`ExtMM`), **I-CAN** (`ExtICan`), **B-CAN** (`SetBCANMicomRecv`) and possibly **C-CAN** (`SetCCANMicomRecv`). Whether the MICOM firmware honours arbitrary IDs, or has its own whitelist, is **unknown** (MICOM firmware not analysed).
- **Access control:** `micommanager_userspace` resolves the caller's `/proc/<pid>/exe` basename against a hard-coded process list (vbtd, AppNavi, **`CANService`**, AppScomoDM, *_fw_updater…; strings around file 0x4f680–0x4f8f0). Fidel10's daemon passes by naming its helper **`CANService`**. **This is the only path by which anything on the head unit can put a frame on a vehicle bus.** Flag for `../exploit/` (not pursued here).
- **Fidel10 TX IDs** (all via `SetCANMicomRecv`, on an Ioniq 5 / 3D):
  - **0x0C7**: BMU precondition start/stop burst (WiCAN "i-precondition")
  - **0x4E8**: cluster TBT distance/flag
  - **0x4CC**: cluster icon request, `data[0] = 0x02`
  - **0x4A2**: charge door open (`FF…` then `DF`) / close (`…EF`), frames copied from TmsRemoteApp

  **None of these IDs appear in our Inster RX captures**, so we cannot confirm they mean the same on a 2D/Generation2 car. Some vendor socket does subscribe `0x0C7` on can0 (rcvlist, 0 matches). Do **not** reuse their TX.

---

## 4. Topology (best estimate)

```
 Vehicle side (native rates, ECUs)                    MICOM (companion MCU)        Linux (head unit, 260128)
 ------------------------------------------------    ---------------------        ----------------------------------------
 C-CAN / P-CAN (ESC, MDPS/SAS, ACU, SCC radar,  ─┐
   front camera, CLU, VCU, BMS, OBC, DATC; 10-    │  "I-CAN" receive (gateway-  ── SPI type 0x8801/0x828A/0x888x ──> can1
   100 ms native)  → CGW filters to I-CAN ────────┘   filtered), resampled to 100 ms                                   (10 Hz mirror)
 M-CAN (multimedia: CLU/DATC/AVM/USM *_HU_PE_*,  ──── "M-CAN"/MM-CAN receive,      ── SPI other types ──────────> can0
   CGW gateways GW_HU_PE_*, GW_EV_P_* EV summary)      forwarded ON CHANGE                                             (event-driven)
 B-CAN (body: BCM/SMK/doors/lamps) ─ seen only via CGW gateway msgs (GW_HU_PE_00/06/08/10, GW_IPM_PE_1) on can0
 (third channel)                                       SPI type 0x8701 ──────────────────────────────────────────> can2 (silent)
 Diagnostics / UDS / ISO-TP ─────────────── MICOM-only (SetCANTPSENDMsg / DTC methods on D-Bus)
 TX:  any bus  <── MICOM firmware <── micommanager_userspace (D-Bus, process-name whitelist) <── apps / "CANService"
      socketcan write ──> micom_start_xmit = no-op  (never leaves the SoC)
```

- **can0 ≈ M-CAN.** Vendor names are `Mcan_GW_HU_PE_*`, `Mcan_DATC_PE_03`, `GW_EV_P_01…10`, `GW_USM_PE_05/06`. opendbc `hyundai_2015_mcan.dbc` fits 0x131–0x134, 0x157, 0x167, 0x169, 0x16A, 0x1DA and 0x56E. This is what AppHomeScreen's 2D decoder reads. The Inster reports `optCanDB : Generation2`, which matches decoder family **2D**.
- **can1 ≈ I-CAN.** This is the HU-facing copy of the C-/P-CAN set: Gen-2 names `VCU1 EV`, `BMS1/22/24`, `OBC1 EV`, `CLU11/12/13`, plus the full ESC/MDPS/ACU/SCC/LKAS family, which fits opendbc `hyundai_can.dbc` byte for byte with counters and checksums. The 100 ms resampling (counter steps) shows MICOM, not a transparent bridge.
- **Fidel10 contrast.** On the Ioniq 5 (3D / CAN-FD architecture), I-CAN shows up on `can0` with 3D IDs (0x2FC, 0x326, 0x036). On the Inster (2D) none of those appear. The bus-to-netdev mapping is CAN-generation dependent.
- **Not reachable from Linux:**
  - native-rate frames (everything is ≤10 Hz)
  - any C-CAN message MICOM/CGW does not forward, e.g. 0x1AD gear (only while driving?) or MCU torque
  - per-cell BMS data, pack voltage/current (unless 0x595 is current, which is unconfirmed)
  - 29-bit and CAN-FD frames (none seen)
  - UDS/diagnostic responses (MICOM-mediated only)
  - B-CAN raw (only via CGW summaries)
  - any TX except through MICOM D-Bus

---

## 5. New / interesting

1. **can1 is a full chassis/ADAS mirror at 10 Hz that AppHomeScreen never reads.** It carries wheel speeds (0x386), steering angle (0x2B0), yaw/lat/long-g (0x130/0x140/0x220), brake/EPB/standstill (0x394/0x490), SCC radar state (0x420/0x421), camera LKAS/FCA/TSR (0x340/0x38D/0x53E) and MDPS torque (0x251/0x381). A rx-only reader can use all of it; `ndg_canrx` currently follows AppHomeScreen and only decodes can0.
2. **Better power sources for power-charts (on can1, about 10 Hz, instead of on-change can0):**
   - **0x5F5 B2 ×40 W = A/C compressor power** (r = 0.998 vs 0x56A)
   - **0x5F6 B7 ×40 W = PTC heater** (r = 0.994 vs 0x56B)
   - Instantaneous drive kW is still only 0x57D (can0, on change). Look for it on can1 in a drive capture (0x109/0x201/0x202/0x478/0x595 candidates).
3. **Energy counters:** 0x56F B4B5 = climate Wh, which rose at 1.0 kW and agrees with A/C power. B0B1 is motor Wh and B2B3 regen Wh (0 parked); B6 ×10 is LDC load. These give cumulative per-category energy for free.
4. **Battery capacity: 0x56D B6B7 = 48 999 Wh (49.0 kWh).** Also AC remaining times for ICCB Dom 890 / Euro 850 / Real 410 min, plus a 120 V time on 0x55D B4B5 (1770–1780 min, mirrored on 0x493).
5. **Cross-bus confirmations:**
   - odometer agrees on 0x56E and 0x5B0 (exact value and payload bytes omitted)
   - range 72–73 km on 0x56A, 0x158 and 0x50C
   - avg consumption **17.7** on 0x1DA and 0x50C
   - TSR **50** on 0x157 and 0x53E
   - blower step on 0x132, 0x5CC and 0x5F9
   - AC time on 0x55E, 0x597 and 0x5D8
   - display SoC 0x2F on 0x55D and 0x5D8
6. **12 V battery SoC = 85 %** (0x19F B1, vendor `Batt_SoC`). Likely **BMS raw SoC 26–26.5 %** (0x594 B5×0.5) vs display 23.5 %. Candidate cell-voltage bytes 0x595/0x5D6 (0xB2/0xB3 ×0.02 = 3.56/3.58 V).
7. **can0 0x515–0x517 broadcast a VIN/serial-like ASCII identifier.** Treat these payloads as sensitive in shared logs; bytes and decoded text are omitted here.
8. **Kernel:** socketcan TX is a stub, so writes are harmless but useless. There is a local **RX-injection debug node** that could drive the HMI with synthetic frames for testing. `can2` exists and is silent.
9. **0x1DF B0 is ambient temperature on this car**, not `CLU_Type` as opendbc's mcan DBC claims. This is a concrete example of opendbc mapping being wrong for the Inster.

## 5b. Added from the drive + preconditioning recording (`RECORDING-drive1.md`)
| Bus | ID | Finding | Conf |
|---|---|---|---|
| can1 | **0x4E2** | d7 = preconditioning state: 0x06 idle, 0x19 armed (nav to charger), 0x59 heating; 0x07 (S1, 10 min) unknown. d0-d3 track SoC-related values (like 0x56D d1-d3) | High (1 cycle) |
| can1 | **0x599** | d0 bit2 = battery heating active | High |
| can1 | 0x4DD | d2 bit0 + d6 bit4 set while heating | Low |
| can0 | 0x0BF | d0 FF→80→00 pulse 0.7 s after arming | Low |
| can0 | 0x55E | d4 bits 4-5 = conditioning indicator, 1 while heating | **Confirmed** |
| can0 | 0x57E | d6 ×100 W heater, d7 ×100 Wh battery-care energy | **Confirmed** |
| can0 | 0x56F | d6 ×10 Wh electronics energy | **Confirmed** |
| can1 | 0x4F1 | speed ≡ can0 0x56E within 0.3 km/h, at 10 Hz → default speed source | **Confirmed** |
| can0 | all 2D frames | sent ONLY on change (0x57D gaps up to 1224 s parked) — a quiet frame means "unchanged" | **Confirmed** |

## 6. What the next captures would resolve
- **Drive capture** (moving, accelerating, regen, R/N/D; ideally `candump`-equivalent on both buses plus socket owners):
  - 0x57D motor kW sign/scale and the −512 invalid
  - which can1 message carries instantaneous motor torque/power (0x109/0x201/0x202/0x478 are prime suspects)
  - 0x595 B4B5 as signed battery current (it should swing hard)
  - WHL_SPD11 scale, SAS11 sign, YRS/ESP12 under cornering, CLU11 Vanz vs 0x56E speed
  - 0x200 gear-display codes and 0x1AD gear (absent while parked)
  - SCC/LKAS/FCA state changes
  - whether 0x0B3/0x109/0x2A2 carry drive data
- **Charging capture (AC, then DC if possible):**
  - 0x57F OBC flags, 0x493/0x5D8/0x597 charge flags and times
  - 0x55E ChgSts semantics (currently reads 1 while unplugged)
  - 0x56A FstCha, 0x56D remaining-time choice
  - 0x594 BMS SoC rising vs display SoC (to fix the scale)
  - 0x595/0x5D6 current/voltage signs, 0x598/0x590 roles
  - 0x55B V2X/VCMS alarm fields
  - battery heater on 0x57E B6 (2D ×10 vs ×100 question)
  - 0x135 chiller power under DC fast-charge cooling
- **Both:** log `/proc/<pid>/fd` → socket inode → owner, to attribute the rx_all/rx_fil sockets (TmsRemoteApp/TmsVcrmApp/MOFManager/AppScomoDM).

> **Update:** the separate 90 s `can_capture.txt` is replaced by always-on `NET_<ts>/can_all.log` (all buses, rotating 50 MB); first 90 s = `awk '$1<90000' can_all.log`.
