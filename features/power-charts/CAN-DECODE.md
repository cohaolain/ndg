# CAN decode map (RE of AppHomeScreen 260128) — validated against on-car captures

**Where live data comes from:** the micom forwards vehicle CAN into Linux socketcan `can0`/`can1` (no bitrate/clock:
Linux does not drive these buses). AppHomeScreen's `QCANControllerListener` reads them (CAN_BCM rx; `id = can_id & 0x1FFFFFFF`,
`SQCanFrame{u32 id; u8 dlc; u8 data[8]}` so the decompile's `frame+5` = data[0]) and decodes in-process → Qt signals →
`AppPHEVModel`. Our rx-only `bin/ndg_canrx` decodes the same frames (`modules/can-rx/ndg_canrx.c`).

**Decoder family:** dispatcher `FUN_00a537c0` picks ONE decoder by the vehicle-coding field "CAN generation"
(`*(this+0x29c)`, set from a 2-bit field of the micom variant blob, `bswap(u32@+0x1b9)>>14 & 3`):
0 → `a2fe60` **2D** (`onCAN_data_received2D`), 1 → `a39580` **3DLow**, 2/3 → `a42dc0` **3DHigh**.

### ➜ The Inster is **2D** (confirmed on-car, parked/Ready)
- `can0` carries the 2D EV-gateway set: 0x56A (2.5/s), 0x56B (1.2/s), 0x56F, 0x55C/55D/55E, 0x57D, 0x57E, 0x135, 0x1DF,
  0x56E, 0x531, 0x56D, 0x1AB … — mostly **on-change** (e.g. 0x55D 9× in 90 s, 0x56E 3×). No 3DHigh ID (0x2FC, 0x326,
  0x2B7, 0x253, 0x2D8, 29-bit aliases) and no 3DLow ID (0x589/0x58D/0x591/0x593/0x52C) appears on either bus.
- `can1` (~10 Hz each): 0x109 0x130 0x140 0x153 0x164 0x200 0x201 0x202 0x220 0x251 0x2A2 0x2B0 0x340 0x381 0x386 0x38D
  0x394 0x420 0x421 0x47F 0x490 0x4F1 0x50C 0x524 0x590 0x592 0x597, plus 0x5F5 0x5D6 0x581 0x595 0x478 0x3FC 0x5F6 0x5D8
  0x57F 0x5F9 … — none of the decoders' signals except an **unrelated 0x130** (not WHL_SPD format → ignored on can1).
- `/proc/net/can/rcvlist` (NET_up5s) agrees: 2D IDs have matches, all 3DHigh filters 0 matches.
- Decoded values vs vendor UI the night before: SoC 23.5 % (UI ~20 %), range 72–73 km (UI ~61), climate 0.57–0.97 kW
  (UI ~0.8), electrics 0.21–0.26 kW (UI ~0.3), outside 11 °C (UI 11 °C) → formulas confirmed for those rows.

**Notation:** `u` = data[0..7] little-endian u64; `Bn` = data[n]. Bit fields with `>>` are code-exact transcriptions
(several are Motorola-layout signals the vendor assembles by hand). Conf: **X** = exact from code (+ **C** = confirmed
by car capture), **I** = inferred (scale/meaning not proven in code).

### Power (→ AppPHEVModel `pwrInstant*`, filled by the slots; getters read fields 0x22c…0x240)
| Signal | Fam | Frame | Formula | Scale/unit | Invalid | AppPHEVModel | Conf |
|---|---|---|---|---|---|---|---|
| CR_Mcu_MotPwrAvn_Kw | 2D | 0x57D | `((u>>40)&0x1f)*32 + ((u>>51)&0x1f)`, signed 10-bit | 1 kW | −512 (I) | **pwrInstantDrivingKw** (+0x22c, slot stores as-is) | X, C (0 parked) |
| MCU_MG1PowerAvnKwValue | 3DH | 0x253 / 0x9425003 | `B5 + (B6&3)*256`, signed 10-bit | 1 kW | 0x1FF | pwrInstantDrivingKw = MG1+MG2 | X |
| MCU_Mg2PwrAvnKwVal | 3DH | 0x2D8 / 0xB42D503 | same | 1 kW | 0x1FF | (sum above) | X |
| CR_Ldc_PwrMon_W | 2D | 0x56A | `B0` | ×10 W | – | **pwrInstantEclectric** (+0x230) | X, C |
| LDC_PwrMonVal | 3DH | 0x257 / 0x9425502 | `B3` | ×10 W | – | pwrInstantEclectric | X |
| CR_Datc_AcnCompPwrCon_W | 2D | 0x56A | `((u>>40)&0x1f)*32 + ((u>>51)&0x1f)` | ×10 W | >800 | **pwrInstantClimateAcn** (+0x234) | X, C |
| DATC_AcnECompCnsmptPwrVal | 3DH | 0x147 / 0x5014502 | `(B4&3)*256 + B3` | ×20 W | >800 | pwrInstantClimateAcn | X |
| CR_Datc_PTCPwrCon_W | 2D | 0x56B | `B6 + (B5&3)*256` | ×10 W | >1000 | **pwrInstantClimatePTCP** (+0x238) | X, C (0–140 W) |
| DATC_PtcPwrCnsmptnVal | 3DH | 0x1B2 / 0x6C1B002 | `(B0>>6) + B1*4` | ×10 W | >1000 | pwrInstantClimatePTCP | X |
| DATC_ClmtPwrCnsmptn_W (DATC total) | 3DH | 0x92 / 0x2409002 | `((B5&0x3f)*16 + (B4>>4))` | ×20 W | – | – | X |
| DATC_ClmtPwrSum_W | 3DH | 0x427 / 0x10842701 | `B6` | raw | – | – | X |
| CR_BMS_HeatPwrMonCon_W (batt heater) | 2D | 0x57E | `B6` | ×100 W (on-car: raw 31 ↔ car Energy screen "Battery care 3.00 kW"; vendor ×10 path unreachable on Inster) | – | **pwrInstantHeat** (+0x23c) | X |
| CR_BMS_HeatPwrSum_Wh (battery-care energy) | 2D | 0x57E | `B7` | ×100 Wh (vendor table {byte 7, bit 0, len 8}; on-car: 0→1 after ~98 Wh of heating; resets at ignition) | – | (energy sum) | X, C |
| xEV_BatHeatPwrMonCon_W | 3DH | 0x25D / 0x9425A03 | `B2` | ×100 W | – | pwrInstantHeat | X |
| CR_Datc_BatteryCompPwrCon_W (batt chiller) | 2D | 0x135 | `B1` | ×40 W | >200 | **pwrInstantBattery** (+0x240) | X, C (0) |
| DATC_BattCompPwrCnsmptn_W | 3DH | 0x382 / 0xE038201 | `B7` | ×40 W | – | pwrInstantBattery | X |
| CR_LDC_LoadPwrSum | 2D | 0x56F | `B6` | ×10 Wh (on-car: +50 Wh ≙ 54 Wh integrated LDC power) | – | (energy sum) | X, C |
| LDC_LoadPwrSumVal | 3DH | 0x258 / 0x9425503 | `B0` | ×10 | – | – | X |

**pwrInstantDrivingKw ← CR_Mcu_MotPwrAvn_Kw: YES.** `qt_static_metacall` 0xce47a0 case 294 → slot `0xac0560` writes
`this+0x22c`; property 48 (`pwrInstantDrivingKw`) READ getter `0x9bc640` returns `this+0x22c`. In 3D the MG1/MG2 slots
(`0xacae00`/`0xacaeb0`) write `+0x22c = MG1 + MG2`. `onPowerConsumptionTimerTimeout` (0xab6e30) only emits the 6 NOTIFYs.
Other properties: 49 Eclectric=+0x230, 50 ClimateAcn=+0x234, 51 ClimatePTCP=+0x238, 52 Heat=+0x23c, 53 Battery=+0x240.

### Battery / range / charging
| Signal | Fam | Frame | Formula | Scale | Invalid | Feeds | Conf |
|---|---|---|---|---|---|---|---|
| CR_Bms_DisplaySoc | 2D | 0x55D | `B6` | ×0.5 % (slot) | >200 (255 passes decoder, slot rejects) | AppPHEVModel SoC (+0x140) | X, C (47→23.5 %) |
| xEV_SocDis | 3DH | 0x2FC / 0xBC2FA02 | `B7` | ×0.5 % | >200 | same slot logic | X (Fidel10: byte7/2) |
| xEV_SocDis | 3DL | 0x589 | `B7` | ×0.5 % | >200 | | X |
| CR_Vcu_DistEmpty_km | 2D | 0x56A | `((u>>48)&3)*256 + B7` | km | – | range | X, C (72–73) |
| CR_Vcu_DistEmptyAdd_km | 2D | 0x56A | `B2` | km | – | | X |
| CF_Clu_EVDTEDisp | 2D/3DL | 0x1D1 | `(B0&1)*256 + B1` | km | – | | X (not on Inster bus) |
| MM_CR_Clu_TotalDTEDisp | 2D/3DL | 0x1D1 | `(B4&7)*256 + B5` | km | – | | X |
| VCU_DteBaseVal / VCU_DteAddVal | 3DH | 0x2B7 / 0xAC2B502 | `(B1&7)*256+B0` / `(B3>>2)+(B4&3)*64` | km | – | | X |
| CLU_EVDTEDisp | 3DH | 0x316 / 0xC431501 | `(B4&0x3f)*16 + (B3>>4)` | km | – | | X |
| CLU_EVDTEDisp | 3DL | 0x52C | `(B3&0xf)*64 + (B4>>2)` | km | – | | X |
| CLU_DTEVal | 3DH | 0x226 / 0x8822501 | `B4 + (B5&3)*256` | km | – | | X |
| CF_Bms_ChgSts | 2D | 0x55E | `(u>>13)&1` | 1 = charging (slot) | – | +0x1ed | X — **reads 1 parked/unplugged on-car: meaning suspect** |
| CF_Bms_StdCha / CF_Bms_FstCha | 2D | 0x55E / 0x56A | `(u>>11)&1` / `(u>>46)&1` | flag | – | | X (FstCha 0 on-car) |
| CHRG_ChrgSta / StndChrgSta | 3DH | 0x326 / 0xC832501 | `B4&3` / `(B3>>2)&3` | 1 = charging | – | | X |
| CHRG_ChrgSta / StndChrgSta | 3DL | 0x58D | `(u>>38)&3` / `(u>>28)&3` | | – | | X |
| CR_Bms_ScChgRemainedTime_min (AC) | 2D | 0x55E | `B6*256 + B7` | min | – | | X, C (220–225) |
| CR_Bms_QcChgRemainedTime_min (DC) | 2D | 0x56A | `B3*256 + B4` | min | – | | X, C (83) |
| CR_Bms_ScChgRemainedTime_240V | 2D | 0x55D | `B2*256 + B3` | min | – | | X |
| CR_Bms_ScChgRemTime_ICCB_Dom/Euro, RealScChgRemTime | 2D | 0x56D | `B0*256+B1` / `B2*256+B3` / `B4*256+B5` | min | – | | X |
| VCRM_QckChrgRmnTimeVal | 3DH | 0x1F7 / 0x7C1F502 | `B1*256 + B0` | min | – | | X |
| VCRM_Euro/Dom/RealStndChrgRmnTimeVal | 3DH | 0x1F8 / 0x7C1F503 | `B4*256+B3` / `B2*256+B1` / `B6*256+B5` | min | – | | X |
| VCRM_StndChrgRmnTime240Val | 3DH | 0x1F9 / 0x7C1F504 | `B1*256 + B0` | min | – | | X |
| EV_QckChrgRmnTimeVal | 3DH | 0x25C | `B3*256 + B2` | min | – | | X |
| CR_Bms_TgSoc_ScChg (AC target) | 2D | 0x55E | `((B3&0x3f)<<2) + (B4>>6)` | ×0.5 % (slot: multiples of 10 %, 50–100) | >200, 255 | +0x14c | X, C (90 %) |
| CR_Bms_TgSoc_QcChg (DC target) | 2D | 0x55E | `B5` | ×0.5 % | >200, 255 | | X, C (100 %) |
| CR_Vcu_TgSocDte_ScChg / QcChg | 2D | 0x55E | `B0*4+(B1>>6)` / `B2*4+(B3>>6)` | km | 0x3FF | | X |
| CHRG_ScChgTargetSOCSync / Qc… | 3DH | 0x333 / 0xCC33003, 0x334 / 0xCC33004 | `B7` / `B0` | ×0.5 % | >200, 255 | | X |
| VCU_TgSocDteAcChgVal / DcChgVal | 3DH | 0x2B8 / 0xAC2B503 | `(B1&7)*256+B0` / `(B1>>3)+(B2&0x3f)*32` | km | 0x3FF | | X |

### Vehicle
| Signal | Fam | Frame | Formula | Scale | Invalid | Conf |
|---|---|---|---|---|---|---|
| CANSpeedValue (CF_Clu_DisplaySpeed) | 2D/3DL | 0x56E | `(B5&1)*256 + B6` | 1, unit per SPEED_UNIT | – | X, C (0 parked) |
| CF_Clu_SPEED_UNIT | 2D/3DL | 0x56E | `(u>>45)&3` | 0 = km/h (I) | – | X, C (0) |
| CF_Clu_Odometer | 2D/3DL | 0x56E (3DL also 0x593) | `B1*65536 + B2*256 + B3` | ×0.1 (km I) | 0xFFFFFF | X; on-car reading agreed with the cluster (exact value omitted) |
| CLU_DisSpdVal | 3DL | 0x591 | `B6*4 + (B7>>6)`; unit `B3&3` | ×0.5 km/h | 0x3FF | X |
| CLU_DisSpdVal | 3DH | 0x1AB | `B6 + ((u>>54)&0xc)` (vendor-exact; looks like a vendor bug for >127 km/h); unit `(u>>30)&3` | ×0.5 | – | X (0x1AB means VCU flags in 2D!) |
| CLU_OdoVal | 3DH | 0x227 / 0x8822502 | `B3*65536 + B2*256 + B1` | ×0.1 | 0xFFFFFF | X |
| WHL_SPD_FR/FL/RR/RL | 2D | 0x130 | `(B0&0x3f)*256+B1` / `(B2&0x3f)*256+B3` / `(B4&0x3f)*256+B5` / `(B6&0x3f)*256+B7` | 0.03125 km/h (I) | – | X layout; vendor only decodes when an N-mode flag is set; Inster `can1` 0x130 is a different message |
| signalAmbientTempC / F | 2D | 0x1DF | `B0` / `B1` | °C = raw − 40 (climate model `sub eax,0x28`); valid raw 1..100 (F 1..180) | 0 / 0xFF | X, C (0x33 → 11 °C) |
| DATC_AmbientTemp_C / F | 2D/3DL | 0x531 | `B0` / `B2` | assumed same as 0x1DF | 0 | X layout, I scale (B0 = 0 on-car) |
| GEAR_TYPE / SCU_POS_ACT | 2D | 0x1AD | `(u>>48)&0xf` / `(u>>3)&0x1f` | raw codes | – | X layout, I meaning; 0x1AD not seen on-car (parked) |
| CR_Hcu_MotGenPwr / HCU_MtrGenPwrVal | 2D / 3DH | 0x163 / 0x22D | `B0&0x3f` / `(u>>9)&0x3f` | gauge segment (<36) | – | X |


## Appendix: signal → decoder site → frame ID (first auto-extraction; superseded by the tables above — note
`CR_Bms_ScChgRemainedTime_min` is really 0x55E, not 0x138, and the `id=None` 3D rows are resolved above)
```
NotifySpeedValueEvent                    sig#  3 stub=FUN_00cbddf0
signalDATC_TempUnit                      sig# 39 stub=FUN_00cbeb50 fn_00a2fe60.c:4412 id=0x132 fn_00a42dc0.c:4082 id=None fn_00a39580.c:537 id=None
signalCR_Ems_EngOilTemp                  sig# 47 stub=FUN_00cbee50 fn_00a2fe60.c:3735 id=0x15f
signalTEMP_ENG                           sig# 48 stub=FUN_00cbeeb0 fn_00a2fe60.c:3773 id=0x15f
signalWHL_SPD_RR                         sig# 75 stub=FUN_00cbf8e0 fn_00a2fe60.c:4787 id=0x130
signalWHL_SPD_RL                         sig# 76 stub=FUN_00cbf940 fn_00a2fe60.c:4762 id=0x130
signalWHL_SPD_FR                         sig# 77 stub=FUN_00cbf9a0 fn_00a2fe60.c:4712 id=0x130
signalWHL_SPD_FL                         sig# 78 stub=FUN_00cbfa00 fn_00a2fe60.c:4737 id=0x130
signalAmbientTempC                       sig#110 stub=FUN_00cc0600 fn_00a2fe60.c:1137 id=0x1df
signalAmbientTempF                       sig#111 stub=FUN_00cc0660 fn_00a2fe60.c:1154 id=0x1df
signalCF_Clu_SPEED_UNIT                  sig#157 stub=FUN_00cc17e0 fn_00a2fe60.c:1444 id=0x56e fn_00a42dc0.c:2655 id=None fn_00a39580.c:3350 id=None fn_00a39580.c:4239 id=None
signalCF_Clu_Odometer                    sig#158 stub=FUN_00cc1840 fn_00a2fe60.c:1516 id=0x56e fn_00a39580.c:3441 id=None fn_00a39580.c:4423 id=None
signalCANSpeedValue                      sig#159 stub=FUN_00cc18a0 fn_00a2fe60.c:1476 id=0x56e fn_00a42dc0.c:2716 id=None fn_00a39580.c:3553 id=None fn_00a39580.c:4321 id=None fn_00a39580.c:4327 id=None
signalDATC_AmbientTemp_C                 sig#161 stub=FUN_00cc1960 fn_00a2fe60.c:1374 id=0x531 fn_00a39580.c:3624 id=None
signalDATC_AmbientTemp_F                 sig#162 stub=FUN_00cc19c0 fn_00a2fe60.c:1377 id=0x531 fn_00a39580.c:3632 id=None
signal_CF_Vcu_DteOff                     sig#166 stub=FUN_00cc1b20 fn_00a2fe60.c:1604 id=0x56a
signal_CR_Vcu_DistEmpty_km               sig#167 stub=FUN_00cc1b80 fn_00a2fe60.c:1655 id=0x56a
signal_CR_Bms_DisplaySoc                 sig#168 stub=FUN_00cc1be0 fn_00a2fe60.c:2360 id=0x55d
signal_CF_Vcu_LowSocLp                   sig#172 stub=FUN_00cc1d60 fn_00a2fe60.c:2251 id=None
signal_CF_Vcu_LowSocAlert                sig#173 stub=FUN_00cc1dc0 fn_00a2fe60.c:2257 id=None
signal_CF_Ldc_12VCharge                  sig#174 stub=FUN_00cc1e20 fn_00a2fe60.c:3257 id=0x164
signal_CF_Bms_ChgSts                     sig#176 stub=FUN_00cc1ee0 fn_00a2fe60.c:2425 id=0x55e
signal_CR_Vcu_TgSocDte_ScChg             sig#177 stub=FUN_00cc1f40 fn_00a2fe60.c:2450 id=0x55e
signal_CR_Vcu_TgSocDte_QcChg             sig#178 stub=FUN_00cc1fa0 fn_00a2fe60.c:2476 id=0x55e
signal_CF_Vcu_AvnDteCalc                 sig#179 stub=FUN_00cc2000 fn_00a2fe60.c:497 id=0x1ab
signal_CR_Bms_ScChgRemainedTime_min      sig#182 stub=FUN_00cc2120 fn_00a2fe60.c:5684 id=0x138
signal_CR_Bms_QcChgRemainedTime_min      sig#183 stub=FUN_00cc2180 fn_00a2fe60.c:1595 id=0x56a
signal_CR_Bms_ScChgRemTime_ICCB_Dom      sig#184 stub=FUN_00cc21e0 fn_00a2fe60.c:2021 id=0x56c
signal_CR_Bms_ScChgRemTime_ICCB_Euro     sig#185 stub=FUN_00cc2240 fn_00a2fe60.c:1997 id=0x56c
signal_CR_Bms_RealScChgRemTime           sig#186 stub=FUN_00cc22a0 fn_00a2fe60.c:2046 id=0x56c
signal_CR_Vcu_DistEmptyAdd_km            sig#187 stub=FUN_00cc2300 fn_00a2fe60.c:1584 id=0x56a
signal_DATC_TempUnit                     sig#188 stub=FUN_00cc2360
signal_CF_Clu_1DC_PwrCsp_DrvHis          sig#193 stub=FUN_00cc2540 fn_00a2fe60.c:3001 id=0x5d2
signal_CR_LDC_LoadPwrSum                 sig#194 stub=FUN_00cc25a0 fn_00a2fe60.c:2784 id=0x56f
signal_CR_BMS_HeatPwrSum_Wh              sig#195 stub=FUN_00cc2600 fn_00a2fe60.c:2599 id=0x57e
signal_CR_Ldc_PwrMon_W                   sig#197 stub=FUN_00cc26c0 fn_00a2fe60.c:1581 id=0x56a
signal_CR_Mcu_MotPwrAvn_Kw               sig#198 stub=FUN_00cc2720 fn_00a2fe60.c:2882 id=0x57d
signal_CR_Datc_AcnCompPwrCon_W           sig#199 stub=FUN_00cc2780 fn_00a2fe60.c:1630 id=0x56a
signal_CR_Datc_PTCPwrCon_W               sig#200 stub=FUN_00cc27e0 fn_00a2fe60.c:2198 id=None
signal_CR_BMS_HeatPwrMonCon_W            sig#201 stub=FUN_00cc2840 fn_00a2fe60.c:2596 id=0x57e
signal_CR_Datc_BatteryCompPwrCon_W       sig#202 stub=FUN_00cc28a0 fn_00a2fe60.c:5046 id=0x135
signal_CR_EV_SchedChgSt_Day              sig#205 stub=FUN_00cc29c0 fn_00a2fe60.c:2828 id=0x57d
signal_CR_EV_SchedChgSt_Hr               sig#206 stub=FUN_00cc2a20 fn_00a2fe60.c:2831 id=0x57d
signal_CR_EV_SchedChgEnd_Min             sig#207 stub=FUN_00cc2a80 fn_00a2fe60.c:2834 id=0x57d
signal_CR_EV_SchedChgEnd_Day             sig#208 stub=FUN_00cc2ae0 fn_00a2fe60.c:2840 id=0x57d
signal_CR_EV_SchedChgEnd_Hr              sig#209 stub=FUN_00cc2b40 fn_00a2fe60.c:2843 id=0x57d
signal_CR_EV_SchedChgSt_Min              sig#210 stub=FUN_00cc2ba0 fn_00a2fe60.c:2846 id=0x57d
signal_CR_EV_ChgCtrMode                  sig#219 stub=FUN_00cc2f00
signal_CR_EV_DepartSet1_TempSet          sig#229 stub=FUN_00cc32c0 fn_00a2fe60.c:1923 id=0x56c
signal_CF_EV_DepartSet1_TempUnit         sig#230 stub=FUN_00cc3320 fn_00a2fe60.c:1895 id=0x56c
signal_CF_DATC_TempDisp_Sts              sig#244 stub=FUN_00cc3860 fn_00a2fe60.c:5032 id=0x135 fn_00a39580.c:406 id=None
signal_CF_OBC_GPSChg_InCurMode           sig#248 stub=FUN_00cc39e0 fn_00a2fe60.c:319 id=0x55c
signal_VCMS_PwrDis                       sig#249 stub=FUN_00cc3a40 fn_00a2fe60.c:5660 id=0x138
signal_CF_OBC_ChgStop_Alram              sig#251 stub=FUN_00cc3b00 fn_00a2fe60.c:267 id=0x55c
signal_CR_Bms_TgSoc_ScChg                sig#254 stub=FUN_00cc3c20 fn_00a2fe60.c:2503 id=0x55e
signal_CR_Bms_TgSoc_QcChg                sig#255 stub=FUN_00cc3c80 fn_00a2fe60.c:2508 id=0x55e
signal_CR_Vcu_GpsSched_ChgAir            sig#256 stub=FUN_00cc3ce0 fn_00a2fe60.c:336 id=0x55c
signal_CR_Hcu_MotGenPwr                  sig#261 stub=FUN_00cc3ec0 fn_00a2fe60.c:3832 id=0x163
signal_MM_CR_Clu_Soc_Seg                 sig#263 stub=FUN_00cc3f80 fn_00a2fe60.c:2931 id=0x5d0 fn_00a42dc0.c:6807 id=None fn_00a39580.c:2496 id=None
signal_CF_Clu_EVDTEDisp                  sig#266 stub=FUN_00cc40a0 fn_00a2fe60.c:896 id=0x1d1
signal_CF_Clu_GasDTEDisp                 sig#267 stub=FUN_00cc4100 fn_00a2fe60.c:845 id=0x1d1
signal_MM_CR_Clu_TotalDTEDisp            sig#268 stub=FUN_00cc4160 fn_00a2fe60.c:870 id=0x1d1 fn_00a39580.c:1747 id=None
signal_CR_Bms_ScChgRemainedTime_240V     sig#269 stub=FUN_00cc41c0 fn_00a2fe60.c:2342 id=0x55d
signal_CLU_EVDTEDisp                     sig#270 stub=FUN_00cc4220 fn_00a42dc0.c:7131 id=None fn_00a39580.c:3697 id=None
signal_HCU_MtrGenPwrVal                  sig#271 stub=FUN_00cc4280 fn_00a42dc0.c:602 id=None fn_00a39580.c:1962 id=None
signal_CLU_DTEVal                        sig#274 stub=FUN_00cc43a0 fn_00a42dc0.c:315 id=None
signal_CLU_OdoVal                        sig#275 stub=FUN_00cc4400 fn_00a42dc0.c:5625 id=None
signal_CLU_SocSegmentVal                 sig#280 stub=FUN_00cc45e0 fn_00a42dc0.c:6437 id=None
signal_xEV_SocDis                        sig#285 stub=FUN_00cc47c0 fn_00a42dc0.c:7362 id=None fn_00a39580.c:4062 id=None
signal_HCU_SchedChgEndDayVal             sig#319 stub=FUN_00cc5480 fn_00a42dc0.c:1228 id=None fn_00a39580.c:3831 id=None
signal_HCU_SchedChgEndHrVal              sig#320 stub=FUN_00cc54e0 fn_00a42dc0.c:1231 id=None fn_00a39580.c:3835 id=None
signal_HCU_SchedChgEndMinVal             sig#321 stub=FUN_00cc5540 fn_00a42dc0.c:1242 id=None fn_00a39580.c:3860 id=None
signal_HCU_SchedChgStrtDayVal            sig#322 stub=FUN_00cc55a0 fn_00a42dc0.c:1245 id=None fn_00a39580.c:3806 id=None
signal_HCU_SchedChgStrtHrVal             sig#323 stub=FUN_00cc5600 fn_00a42dc0.c:1256 id=None fn_00a39580.c:3801 id=None
signal_HCU_SchedChgStrtMinVal            sig#324 stub=FUN_00cc5660 fn_00a42dc0.c:1259 id=None fn_00a39580.c:3775 id=None
signal_DATC_AcnECompCnsmptPwrVal         sig#332 stub=FUN_00cc5960 fn_00a42dc0.c:2060 id=None
signal_DATC_PtcPwrCnsmptnVal             sig#333 stub=FUN_00cc59c0 fn_00a42dc0.c:2438 id=None
signal_xEV_BatHeatPwrMonCon_W            sig#338 stub=FUN_00cc5ba0 fn_00a42dc0.c:5891 id=None
signal_xEV_BatHeatPwrSum_Wh              sig#339 stub=FUN_00cc5c00 fn_00a42dc0.c:5885 id=None
signal_VCU_SchedChgSet_OpModeSta         sig#361 stub=FUN_00cc6440
signal_VCU_SchedClimateSet_TempVal       sig#366 stub=FUN_00cc6620 fn_00a42dc0.c:6092 id=None
signal_VCU_SchedClimateSet_TempUnitTyp   sig#369 stub=FUN_00cc6740 fn_00a42dc0.c:8365 id=None
signal_VCU_SchedChg_StDayDispSta         sig#371 stub=FUN_00cc6800 fn_00a42dc0.c:148 id=None
signal_VCU_SchedChg_StHrDispVal          sig#372 stub=FUN_00cc6860 fn_00a42dc0.c:151 id=None
signal_VCU_SchedChg_StMinDispVal         sig#373 stub=FUN_00cc68c0 fn_00a42dc0.c:154 id=None
signal_VCU_SchedChg_EndDayDispSta        sig#374 stub=FUN_00cc6920 fn_00a42dc0.c:157 id=None
signal_VCU_SchedChg_EndHrDispVal         sig#375 stub=FUN_00cc6980 fn_00a42dc0.c:160 id=None
signal_VCU_SchedChg_EndMinDispVal        sig#376 stub=FUN_00cc69e0 fn_00a42dc0.c:163 id=None
signal_VCU_GpsSched_ChgClimateEnSta      sig#377 stub=FUN_00cc6a40 fn_00a42dc0.c:166 id=None
signal_VCU_LowSocAlertSta                sig#379 stub=FUN_00cc6b00 fn_00a42dc0.c:5256 id=None
signal_VCU_DteOffDispSta                 sig#380 stub=FUN_00cc6b60 fn_00a42dc0.c:5268 id=None
signal_VCU_DteBaseVal                    sig#381 stub=FUN_00cc6bc0 fn_00a42dc0.c:3353 id=None
signal_VCU_DteAddVal                     sig#382 stub=FUN_00cc6c20 fn_00a42dc0.c:3328 id=None
signal_VCU_AvnDteOnCalcSta               sig#383 stub=FUN_00cc6c80 fn_00a42dc0.c:3357 id=None
signal_VCU_TgSocDteAcChgVal              sig#384 stub=FUN_00cc6ce0 fn_00a42dc0.c:3189 id=None
signal_VCU_TgSocDteDcChgVal              sig#385 stub=FUN_00cc6d40 fn_00a42dc0.c:3240 id=None
signal_VCU_LowSocDispPcVal               sig#391 stub=FUN_00cc6f80 fn_00a42dc0.c:3576 id=None
signal_VCU_MxPwrMdSta                    sig#395 stub=FUN_00cc7100 fn_00a42dc0.c:3450 id=None
signal_VCU_MxPwrMdSegVal                 sig#396 stub=FUN_00cc7160 fn_00a42dc0.c:3444 id=None
signal_VCU_MxPwrMdOSD                    sig#397 stub=FUN_00cc71c0 fn_00a42dc0.c:8406 id=None
signal_VCU_EcoModSpdLmt_SetSpdVal        sig#398 stub=FUN_00cc7220 fn_00a42dc0.c:3098 id=None
signal_VESS_ChgGuideMdLvlSt              sig#405 stub=FUN_00cc74c0 fn_00a42dc0.c:6621 id=None
signal_CHRG_ScChgTargetSOCSync           sig#409 stub=FUN_00cc7640 fn_00a42dc0.c:4172 id=None
signal_CHRG_QcChgTargetSOCSync           sig#410 stub=FUN_00cc76a0 fn_00a42dc0.c:4644 id=None
signal_DATC_BattCompPwrCnsmptn_W2        sig#413 stub=FUN_00cc77c0 fn_00a42dc0.c:1991 id=None
signal_DATC_BattCompPwrCnsmptn_W         sig#414 stub=FUN_00cc7820 fn_00a42dc0.c:4098 id=None
signal_DATC_ClmtPwrSum_W                 sig#418 stub=FUN_00cc79a0 fn_00a42dc0.c:8249 id=None
signal_DATC_BattPwrSum_Wh2               sig#419 stub=FUN_00cc7a00 fn_00a42dc0.c:6751 id=None
signal_CHRG_V2XDischrgLimSocVal_SYNC     sig#424 stub=FUN_00cc7be0 fn_00a42dc0.c:2284 id=None
signal_VCMS_ChgAlarm_Stat                sig#425 stub=FUN_00cc7c40 fn_00a42dc0.c:3034 id=None
signal_VCMS_ChgAlarm_Subcode             sig#426 stub=FUN_00cc7ca0 fn_00a42dc0.c:3022 id=None
signal_VCMS_ChgInCurrModSta              sig#427 stub=FUN_00cc7d00 fn_00a42dc0.c:4478 id=None
signal_MCU_Mg2PwrAvnKwVal                sig#429 stub=FUN_00cc7dc0 fn_00a42dc0.c:3642 id=None
signal_LDC_PwrMonVal                     sig#430 stub=FUN_00cc7e20 fn_00a42dc0.c:5341 id=None
signal_LDC_LoadPwrSumVal                 sig#433 stub=FUN_00cc7f40 fn_00a42dc0.c:1430 id=None
signal_DATC_TempDispSta                  sig#434 stub=FUN_00cc7fa0 fn_00a42dc0.c:4854 id=None
signal_CF_OBC_ChgInCurrModSta            sig#435 stub=FUN_00cc8000 fn_00a2fe60.c:355 id=0x55c
signal_Sdc_ChrgPwrLvDis                  sig#437 stub=FUN_00cc80c0 fn_00a42dc0.c:1493 id=None
signal_Sdc_TtlChrgPwrDis                 sig#438 stub=FUN_00cc8120 fn_00a42dc0.c:1525 id=None
signal_DATC_ClmtPwrSum_Wh                sig#439 stub=FUN_00cc8180 fn_00a42dc0.c:6725 id=None
signal_DATC_ClmtPwrCnsmptn_W             sig#440 stub=FUN_00cc81e0 fn_00a42dc0.c:1965 id=None
signal_OBC_AcPwrDis                      sig#447 stub=FUN_00cc8480 fn_00a42dc0.c:5136 id=None
signal_CR_Vcu_LowSocDispPcVal            sig#448 stub=FUN_00cc84e0 fn_00a2fe60.c:2272 id=None
signal_CR_Vcu_LowSocDispSt1PcVal         sig#449 stub=FUN_00cc8540 fn_00a2fe60.c:2277 id=None
signalBat_SoC                            sig#455 stub=FUN_00cc8780 fn_00a2fe60.c:3984 id=0x169
signalBatt_SoC                           sig#456 stub=FUN_00cc87e0 fn_00a2fe60.c:4268 id=0x19f
signal_ICU_BS2SoC                        sig#457 stub=FUN_00cc8840 fn_00a42dc0.c:5201 id=None fn_00a39580.c:1131 id=None
signal_BAT_SocVal                        sig#458 stub=FUN_00cc88a0 fn_00a42dc0.c:2234 id=None
signalGEAR_TYPE                          sig#466 stub=FUN_00cc8ba0 fn_00a2fe60.c:579 id=0x1ad
signal_VCMS_V2LEstDischgRmnTime          sig#471 stub=FUN_00cc8d70 fn_00a42dc0.c:7836 id=None
signal_VCU_DteV2LVal                     sig#472 stub=FUN_00cc8dd0 fn_00a42dc0.c:7234 id=None
signal_Can2_CHRG_V2XDischrgLimSocVal_SYNC sig#476 stub=FUN_00cc8f50 fn_00a2fe60.c:1224 id=0x55b
signal_Can2_VCMS_ChgAlarm_Stat           sig#477 stub=FUN_00cc8fb0 fn_00a2fe60.c:1230 id=0x55b
signal_Can2_VCMS_ChgAlarm_Subcode        sig#478 stub=FUN_00cc9010 fn_00a2fe60.c:1227 id=0x55b
signal_Can2_VCMS_VehChgStopOpFlag        sig#479 stub=FUN_00cc9070 fn_00a2fe60.c:1233 id=0x55b
signal_CR_Cms_V2LEstDischgRmnTime        sig#481 stub=FUN_00cc9130 fn_00a2fe60.c:2647 id=0x57e
signal_CR_Vcu_DteV2LVal                  sig#482 stub=FUN_00cc9190 fn_00a2fe60.c:2623 id=0x57e
```

## Implementation + what the next capture must confirm
- `ndg_canrx` decodes every row marked for 2D/3DL/3DH above, reports `FAM` (from family-unique IDs) and per field
  `<F>`, `<F>_OK` (decoded at least once — frames are on-change), `<F>_SRC` (`fam:frame`), `<F>_AGE` (ms).
  `--replay <capture> <state.json>` decodes a `can_capture.txt` offline (same code path; used for the host tests).
- Still to confirm on a **driving** capture: KW sign (regen negative?) and −512 invalid; SPD scale/unit while moving;
  0x1AD gear codes (P/R/N/D) — not transmitted while parked; CF_Bms_ChgSts meaning (1 while unplugged); odometer
  0x56E value vs the cluster (exact value omitted); 2D heater ×10 vs ×100 (`vcmsReady`); 0x531 ambient (B0=0 on-car, B6=0x0B=11 —
  the real DATC ambient may sit in B6 on this car). A **charging** capture: ChgSts/FstCha, remaining times, BATW/HEATW.

> **Update:** the separate 90 s `can_capture.txt` is replaced by always-on `NET_<ts>/can_all.log` (all buses, rotating 50 MB); first 90 s = `awk '$1<90000' can_all.log`.
