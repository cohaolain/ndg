# ndg_canrx state keys: battery, thermal, driver-only, power accounting (d battery-data, e thermal-power)

Published in `/tmp/.ndg_can.json` like every other key: `<KEY>`, `<KEY>_OK`, `<KEY>_SRC`, `<KEY>_AGE`. **The keys below are
`null` (with `_OK` 0) until their frame has been seen**, so a consumer can tell "unknown" from 0. Older keys (KW, SOC, ...)
keep their old behaviour (0 + `_OK` 0). Byte numbers: B0 = first data byte. Little-endian = low byte first.

| Key | Meaning | Source frame (bus, ID, bytes) | Scale | Conf. |
|---|---|---|---|---|
| `BATT_KW` | total pack power, **+ = out of the pack (driving, climate, 12 V, heater), − = into the pack (charging, regen)** | computed `BATT_V × BATT_A / 1000` | kW, 0.01 | **High** |
| `BATT_V` | pack voltage | can1 0x595 B6B7, unsigned LE | ×0.1 V | **High** |
| `BATT_A` | pack current, + = discharge | can1 0x595 B4B5, **signed** LE | ×0.1 A | **High** |
| `BT_MIN` / `BT_MAX` | battery (module) temperature min / max | can1 0x5D6 B4 / B5, signed | °C | Med |
| `BT_INLET` | coolant temperature, read as **inlet** | can1 0x598 B6, signed (frame sent on change) | °C | Med (name inferred) |
| `BT_OUTLET` | 2nd coolant temperature, read as **outlet** (extra key) | can1 0x595 B0, signed | °C | Low |
| `BT_HEATER` | battery heater power | can1 0x598 B3 ×100, or can0 0x57E B6 ×100 (same value, whichever came last) | W | **High** |
| `BT_CHILLER` | battery chiller on (0/1) = `BT_CHILLW` > 0 | can0 0x135 B1 | 0/1 | Med (never seen on) |
| `BT_CHILLW` | battery chiller power (extra key) = existing `BATW` | can0 0x135 B1 ×40 (vendor `CR_Datc_BatteryCompPwrCon_W`) | W | Med |
| `CV_MIN` / `CV_MAX` | lowest / highest cell voltage (extra keys) | can1 0x595 B2 / B3 | ×0.02 V | Med |
| `KW1` | motor power, 10 Hz (extra key; `KW` is the on-change can0 0x57D) | can1 0x524 B6B7, signed LE | ×1/64 kW | Med-High |
| `DRV_ONLY` | climate "driver only" on (0/1) | can0 0x132 B4 bits 2-3 == 1 | 0/1 | **High (vendor-exact)** |
| `OTHER_KW` | **Other / unaccounted** = `BATT_KW` − (motor + A/C + PTC + LDC + battery heater), smoothed (EMA, τ 3 s). ≈ 0 parked; = drivetrain loss when driving; = −(charger power) when charging | computed at every can1 0x595 frame (`_SRC` `pack-minus-known`) | kW, 0.01 | **High** (parts), see "Power accounting" |
| `DLOSS_KW` | the expected `OTHER_KW` while driving (drivetrain + inverter loss model fitted on 6 drives); 0 standing still. `OTHER_KW − DLOSS_KW` ≫ 0 = something unaccounted | model: 0.20 + 0.293·√motor⁺ + 0.0076·motor⁺ − 0.032·regen + 0.0148·km/h, same smoothing (`_SRC` `model`) | kW | Med (model) |
| `AC_RPM` | A/C compressor speed | can1 0x5F6 B0B1, unsigned LE | rpm | Med |
| `AC_ON` | A/C compressor running (0/1) = `AC_RPM` > 0 (else `ACW` > 0) | can1 0x5F6 | 0/1 | High |
| `PTC_ON` | cabin PTC heater on (0/1) = `PTCW` > 0 (selected source) | can1 0x5F6 B7 / can0 0x56B | 0/1 | Med (as `PTCW`) |
| `COOL_ACT` | **battery coolant pump** speed command (raw); 0 off, 145 when preconditioning arms, 104 while the battery heater runs | can1 0x4DE B0 (frame sent on change) | raw 0-255 | value **High**, meaning Med-High (pump, see below) |
| `COOL_T1` / `COOL_T2` | coolant temperature in / out (the same values as `BT_INLET` / `BT_OUTLET`, from the frame that also carries the pump) | can1 0x4DE B1 / B2, signed | °C | Med (names inferred) |

| `DRIVE_MODE` | drive mode: 0 Normal, 1 Sport, 2 Eco, 8 Eco+ (15 = invalid, not published) | can0 0x15D B7>>4 (vendor AppSetup 2D `DrivingModeState_New` {7,4,4}), or the can0 0x05B B0&15 change event (instant) | code | **High (vendor-exact)** |
| `REGEN_LVL` | regen level 1-3, **4 = i-PEDAL**, 15 = Smart Cruise on / not READY | can1 0x202 B2>>4 (10 Hz) | code | Med (ours, drive data; `features/drive-controls/README.md`) |
| `MOTOR_NM` | motor torque, − = regen | can1 0x201 B3B4 signed LE ×0.1 | "Nm" (scale assumed) | Med |

Drive keys added e from the drive-controls agent's analysis (DB lines in `candb_ours.tsv`); fast feed `p`: `rgl`
Fast feed `p` also has `ap` (accelerator raw, can1 0x200 B4; 0 foot off … ~127 at full load; Low-Med) and `brk` (driver braking 0/1, can1 0x394 TCS13 B6 bit 7; Med), −1 until seen. Added for N Sound (`modules/n-sound`), fast feed only (no DB keys).
(regen level, −1 unknown) and `tq` (torque). The Battery page header shows "Drive Sport · regen i-PEDAL · 45 Nm".

**Regen "Auto" (smart regen) vs level 0 (round 3): not distinguishable on can0/can1 — no `REGEN_AUTO` key.**
Recording `<recording>/NET_<time>` (car parked in READY the whole 56 min; the maintainer toggled Auto ↔ level 0 until ~hh:mm = t ≈ 1390 s,
recording start hh:mm:ss). 0x202 B2>>4 went 3 → 4 → 3 → 2 → 1 → **0** at 1138-1144 s, stayed 0 until 1448 s, stepped 0…4 by paddle
1448-1513 s, then stayed 0 to the end. Level 0 had never appeared in the driving recordings (only 1-4, F). A bit-level search of
every frame on both buses (`dev/tmp/thermal_an/bitchg.py`, window 1100-1530 s against a quiet 700-1090 s baseline) finds nothing that
changes with the toggles except HVAC/steering noise; the other 0x202 bytes are B0 = 0x02 + a 2-bit counter (bit 6) + a slow
periodic bit 5 (~3 min cycle, unrelated), B5 bit 7 time-based. The head unit has no 2D decoder for it either: `SmartRegen_*` exists
only in the 3DHigh decoder and AppSetup's 2D USM (`setUsmEcoSmartRegeneration`, `NavigationBasedSmartRegeneration`) is the settings
switch, which was not touched (no AppSetup frame in `hu_can_tx.log`). So the cluster's "AUTO" comes from a frame the head unit does
not receive. The Battery page shows level 0 as "0 / Auto". **Test that could settle it:** drive with Auto vs level 0 and compare the
lift-off torque (`MOTOR_NM`, 0x201) behind a lead car: Auto adds radar-based regen, level 0 coasts.

**Capacity for the Maps EV model:** energy out of the pack (∫ V×A) per **displayed** SoC %, edge to edge of the 0.5 %
steps: 55.0 → 49.0 % = 2.996 kWh (499 Wh/%), 62.0 → 57.5 % = 2.274 kWh (505 Wh/%). That is ≈ 49-50 kWh per 100 displayed %,
the same as the BMS's own `CR_Bms_EvEnergyCapa` (0x56D, 48999 Wh). The EV model used 46 kWh (EVKX's "0→100 % energy in" estimate),
which made Maps think ~6 % less energy was on board; it now uses **49000 Wh** (`EV_AA_CAPACITY_WH` still overrides). The Battery
page's "capacity 49.0 kWh" (0x56D) was already right. Short spans in other recordings (≤ 2 %) are too coarse to use.

**State JSON `"TH"`** (cycling history for the Climate page, also usable by any page): `{"dt":2,"n":k,"ac":"…","ptc":"…","bh":"…","pump":"…"}`,
one character per 2 s slot (max level in the slot), oldest first, up to 120 slots (4 min). Levels `'0'` off … `'9'`: ac = 1 + W/500,
ptc = 1 + W/700, bh (battery heater) = 1 + W/700, pump = 1 + raw/32 (104 → 4, 145 → 5). ~500 B.

**Fast feed `"p"` additions:** `okw` = `OTHER_KW`, `ook` 1 = it is fresh (< 3 s), `dlk` = `DLOSS_KW`.

Charging curve (not a key): `/tmp/.ndg_chg.json`, see "Charging curve" below.

## Evidence

Recordings (all under `<private recordings>`): **E** = `<recording>/NET_boot3_up5s/can_all.log` (evening, 63 min:
drive 0-1500 s, parked, driver-only toggles 1908-2043 s, preconditioning test with the battery heater 3330-3620 s);
**N** = `<recording>/NET_<time>/can_capture.txt` (night, 90 s, parked, **AC charging**); also `<recording>/*`,
`<recording>/*`, `<recording>/NET_<time>`. Analysis scripts: `dev/tmp/battery_an/` (corr.py, fit.py, changes.py).

**Pack current and voltage (0x595).** Correlating every byte/16-bit field of every ID against the motor power (0x57D) over
the drive in **E** (2584 samples, 0.5 s): 0x524 B6B7 s16 r = 0.997, **0x595 B4B5 s16 r = 0.996**, 0x5D6 B2B3 s16 r = 0.994
(same value as 0x595). Voltage: 0x595 B6B7 = 3040-3207 (×0.1 = 304-321 V), the same number as 0x5D8 B6B7 and 0x524 B0B1
(1 V resolution, e.g. 318 V vs 318.4 V), anti-correlated with load (sags 318 → 306 V at 167 A). Fit over the drive:
`V × A / 1000 = 1.065 × KW(0x57D) + 1.99 kW` - the slope is the drive-train loss, the offset the aux load (climate ~1 kW
+ 12 V ~0.25 kW, matching 0x56A/0x5F5). Examples (t s, 0x57D kW, V, A, V×A): 828: 47, 306.4 V, 167.3 A, 51.3 kW;
979: −11 (regen), 315.3 V, −31.7 A, −10.0 kW; 100 (parked): 0, 318.4 V, 4.2 A, 1.3 kW. Over 5 recordings: max 305.8 A
(≈ 94 kW, the 85 kW motor + aux), min −179.5 A (regen). **Charging:** in **N** the car is parked, `CHG` (0x55E bit13) = 1,
and the pack takes −14 … −17 A at 301 V = **−4.3 … −4.9 kW** for the whole 90 s (A/C 0.5-1 kW + 12 V running at the same
time): it was AC charging. That also settles the old "ChgSts=1 seen unplugged" doubt: the car was plugged in.
No DC fast-charge recording exists yet.

**Cell voltage min/max (0x595 B2/B3).** B2 ≤ B3 on every one of ~47 000 frames in 3 recordings; 3.78 V parked at 55 %,
3.64 V at 167 A; ×0.02 V. Meaning by range and behaviour; no vendor name.

**Battery temperatures (0x5D6 B4/B5).** 12 °C / 12 °C throughout a cold drive (B4 ≤ B5 always); during the battery
heater run in **E** only B5 rises (12 → 13 at 3409 s → 14 °C), as the warmest module would. Signed byte assumed (Hyundai
convention; no sub-zero data yet).

**Coolant temperatures (0x598 B6, 0x595 B0).** Both sit at 13 °C before heating. Heater on at 3330.2 s (0x57E B6
0 → 0x1C, 0x598 B3 0 → 0x1C, 0x599 B0 bit2): **0x598 B6 rises first** (3337.9 s: 13 → 14 …, 22 °C max) and 0x595 B0
follows ~6 s later each step (3344.0 s …, 21 °C max); while the heater paused (3460-3520 s) 0x598 B6 dropped first. So
0x598 B6 = water entering the pack after the heater (inlet), 0x595 B0 = a later point in the loop (outlet?). The names
are our reading; 0x4DE B1/B2 mirror both. 0x598 is sent only on change (110 frames in 63 min).

**Heater power (0x598 B3).** Equals can0 0x57E B6 (`CR_BMS_HeatPwrMonCon_W`, ×100 W, already confirmed against the
car's Energy screen) on every change: 0x1B/0x1C (2.7-2.8 kW) while heating, 0 otherwise.

**Chiller (0x135 B1).** The vendor decode `CR_Datc_BatteryCompPwrCon_W` = B1 × 40 W (already `BATW`). It was 0 in every
recording (winter, no fast charge). `BT_CHILLER` = 1 while it is > 0. No separate chiller-valve flag was found; to
confirm, record a DC fast charge on a warm day or a hot battery.

**Motor power on can1 (0x524 B6B7).** Signed, ×1/64 kW, 10 Hz: 1280 = 20 kW, 3008 = 47 kW, −704 = −11 kW against the
0x57D values at the same moments; over all 2778 0x57D frames of the drive it is within 1 kW of the latest 0x524 in 60 %
(0x57D is 1 kW-quantised and sent on change, 0x524 at 10 Hz; the rest differ by timing). B0B1 = pack V (1 V). The old
explorer label "BCM->HU USM config" was wrong.

**Driver-only (0x132 B4 bits 2-3).** Vendor-exact. In AppHomeScreen 260128 `QCANControllerListener::onCAN_data_received2D`
(Ghidra `FUN_00a2fe60`, decompiled in `tmp/ghidra_work/out/can/fn_00a2fe60.c:4375`), 0x132 is decoded from a
{byte, bit, len} table at file 0xc72660; entry 13 = **{4, 2, 2}** goes to case 14 → `FUN_00a95830`, which logs
`"void AppClimateModel::setDriverOnlyDisp(quint8)"` (string at file 0xc75c80, referenced at 0x995956 inside it). opendbc's
`DATC_PE_03` has no signal on these bits. On-car in **E**: 12 toggles 1908-2043 s; every time 0x132 B4 00 ↔ 04 comes
first, then within 0.2-0.5 s 0x56A B2 06 ↔ 05 + B7 9D ↔ 9E, 0x158 B7 9D ↔ 9E and 0x1AB B7 28/24 ↔ 25. Those followers are
**not flags**: 0x56A B7 / 0x158 B7 are the range (`CR_Vcu_DistEmpty_km`, 157 ↔ 158 km: driver-only saves energy, range
+1 km), 0x56A B2 a range-related number (−1), 0x1AB B7 a VCU value that moves by different amounts. `DRV_ONLY` = 1 also in
**N** (B4 = 0x04 there). Value 1 = on; other values of the 2-bit field are not seen.

## Charging curve (`/tmp/.ndg_chg.json`, path override `NDG_CHGJSON`)
Recorded by ndg_canrx (C, not QML) so it survives leaving the page and costs the car's JS nothing. Charging = `BATT_KW`
< −0.5 kW for ≥ 20 s while not moving (speed ≤ 1 km/h or unknown; regen never counts). A session ends 60 s after the last
charging sample; a new one (curve cleared) starts if the previous ended > 5 min ago. Per 0.5 % display SoC (0x55D) the
mean battery-side kW is kept (201 bins, bounded). Written at most every 2 s, only on change:
`{"T":ms,"ON":0|1,"SECS":s,"SOC0":%,"SOC":%,"KWH":kWh into the pack,"PK":peak kW,"N":bins,"P":[[soc,kW],...]}`.
The Battery page draws it against EVKX × 0.95 (battery side; EVKX lists charger output, ~5 % loss) for DC, or the 10.5 kW
OBC × 0.9 line for AC. Tested on **N** (real AC charge: one bin at 23.5 %, 4.3 kW) and a synthetic DC charge.

## Power accounting (e, thermal-power): is the "≈ 2 kW of other draw" accounted for?

**Yes. Parked nothing is missing; the 2 kW is drivetrain loss, not a missing consumer.** Method: every recording of
(`<recording>..g`, 8 with the pack frames, ~4 h) binned per second; residual = pack V×A − (motor 0x524 + A/C + PTC + LDC + battery
heater). The chiller (0x135) is **not** added: it is the battery's share of the same compressor power that A/C already counts.
Scripts: `dev/tmp/thermal_an/` (bin1s.py, resid.py, pool.py).

| Situation | n (s) | residual (pack − known) | notes |
|---|---|---|---|
| parked, ignition on, all 8 recordings | 7391 | **−0.02 … +0.13 kW** (median −0.03) | the fit `pack = 0.04 + 1.01·A/C + 1.20·PTC + 0.88·LDC + 1.02·heater` → every consumer is on scale; PTC maybe ~20 % low (one recording with 2-3 kW PTC) |
| parked, battery heater 2.7-3.1 kW (two precond runs) | 296 | −0.04 / +0.22 kW | heater fully accounted |
| parked, AC charging (night) | 90 | **−5.5 kW** | = the charger's DC output into the HV bus (pack −4.3 kW + 1.2 kW loads) |
| moving, coasting (motor ±0.5 kW) | 159 | +0.5 kW | spinning-motor/inverter loss at ~35 km/h |
| moving, motor 0.5-3 / 3-6 / 6-10 / 10-15 kW | 657 | +1.1 / +1.3 / +1.8 / +2.0 kW | |
| moving, motor 15-30 / 30-45 / 45-90 kW | 160 | +2.3 / +3.7 / +2.8 kW | ~95 % efficient at high load |
| moving, regen −3…−40 kW | 240 | +0.25 … +0.8 kW | the pack receives less than the motor reports |
| at 3-10 kW motor, by speed 14 / 30 / 53 / 66 / 92 / 108 km/h | 331 | +1.2 / +1.3 / +1.6 / +1.7 / +1.8 / +2.3 kW | grows with speed at constant power |

So the residual is **neither constant nor purely proportional**: a speed-dependent base (≈ 0.015 kW per km/h) plus a part that grows
like √(motor kW): the classic motor + inverter loss curve (the motor figure 0x57D/0x524 is the shaft-side power). The old
"1.065 × motor + 1.99 kW" fit lumped it together with ~1 kW of climate + 12 V. 6-drive fit (4273 s, rms 0.37 kW on the smoothed
value): `DLOSS_KW`. Per drive the mean of `OTHER_KW − DLOSS_KW` is −0.12 kW (p10 −0.6, p90 +0.3).
**Watch for:** `OTHER_KW` > 0.3 kW parked, or > `DLOSS_KW` + 1 kW driving, sustained = a consumer we do not decode (the Battery page
turns the row amber). Timing: 0x595 lags 0x524 by ~0.1 s (best alignment −100 ms), hence the 3 s smoothing.

## Coolant pump / valve: can1 0x4DE (e, thermal-power)

Layout (frame sent on change, ~0.06/s idle, 10 Hz during a ramp): **B0** actuator, **B1/B2** coolant °C (== 0x598 B6 / 0x595 B0 on
every change), B3 0, **B4** a third slow temperature (10-22 °C: tracks the HVAC/cabin group can1 0x523 B2/B4 at −2 °C, rises
13 → 21 °C parked while the A/C ran in heat mode; not published), B5 0xD1 (0xC1 at wake, 0x61 while AC charging), **B6** a mode
byte == can1 0x4E2 B7 (0x06 ready, 0x19 precond armed, 0x0D AC charging, 0x18/0x1F power-up/-down), B7 0.

**B0 is a coolant pump speed, most likely the battery loop's pump (confidence Med-High):**
1. **It draws power in proportion to its value, continuously.** LDC (12 V) load, mean of 20 s before/after each step, 3 cycles in 2
   sessions: 0 → 145: **+80…+90 W**; 145 → 104: −50…−60 W; 104 → 0: −30…−70 W. (104/145)³ × 85 W = 31 W: the cube law of a
   centrifugal pump. A stepper/servo valve draws power only while it moves, not for minutes at a constant level.
2. **Soft-start ramp**: 0 → 145 in steps of 4 every 100 ms (3.6 s), 104 → 145 in 1.1 s; the drop to 104 / 0 is immediate. the maintainer
   heard the whir at the moment it ramps.
3. **It only ever runs for battery conditioning**: 0 in all 8 recordings while driving (up to 120 km/h, 50 kW), while AC charging at
   night, and with the cabin heat/A/C on; non-zero only from "armed" until 10 s after the battery heater stops. The frame also carries
   the battery coolant temperatures (B1/B2) and the BMS precond mode (B6), so it is a battery-thermal (BMS/VCU → thermal) frame.
4. 104 while the 2.7 kW heater runs, 145 otherwise: slower flow through the heater while heating (a bigger ΔT across it) is a normal
   heater-protection/efficiency strategy. Not a valve position: a 3/4-way valve would hold one position for the whole session.
Not in any vendor decode: the head unit's CAN decoders (AppHomeScreen 2D/3DL/3DH dispatch) do not handle 0x4DE, TmsRemoteApp has no
`_0x4DE` name, and opendbc has no Hyundai battery-thermal frames. Theories rejected: coolant valve (constant draw, see 1);
PE/motor-loop pump (never runs while driving); "rpm" (145 rpm is far too slow for a pump; a duty/percent-like scale is likely, e.g.
×0.4 % = 58 %, unproven). **To confirm:** a DC fast charge (chiller + pump) or a cold-morning drive with battery heating.

**Also found: the "cabin heater clicking on" in the precond test is the A/C compressor.** can1 0x5F6 B0B1 is the compressor speed
in rpm (r = 0.94 with 0x5F5 power; 800 rpm ≈ 0.2 kW, 2190 rpm ≈ 1.1 kW, 0 exactly when the compressor power is 0); the PTC field
(0x5F6 B7) stayed 0 all evening. Parked with the cabin warm-up running, the compressor cycles on/off at its 800 rpm minimum every
15-75 s. With the PTC at 0 in 11-12 °C weather and the cabin temperatures (0x523 group) rising 13 → 21 °C parked on ~0.2 kW, the
compressor is heating the cabin: the car has a **heat pump** (Med).

## Still unconfirmed
- DC fast charging: sign/scale are fixed by the drive and the AC charge, but no DC session has been recorded; nor the
  chiller (0x135) ever being on.
- Which physical points `BT_INLET` / `BT_OUTLET` are; sub-zero temperatures (signed byte assumed).
- `CV_MIN/CV_MAX` order (B2 ≤ B3 always, so min/max is the natural reading).
- `COOL_ACT` scale/units and which loop the pump serves (battery loop inferred); 0x4DE B4 meaning; `AC_RPM` scale (rpm inferred
  from 800-2190 against 0.2-1.1 kW).
- `DLOSS_KW` is a fit to six winter drives (≤ 120 km/h, ≤ 90 kW); hot weather (chiller), DC charging and motorway-only driving untested.
- The vendor's own charging curve: none in the head unit (no "curve" strings for charging in AppHomeScreen or any /app binary); the page and the EV model use the EVKX table.

## Source switch default
With no `/tmp/.ndg_src.conf` (or a key missing) ndg_canrx uses the can1 sources: `CLIM_SRC=can1` (A/C 0x5F5, PTC 0x5F6),
`SPD_SRC=can1` (0x4F1), and `DTE_SRC/ODO_SRC=can0` exactly as the old "new can1 sources" toggle set them (tested:
`test_canrx.sh` section 5).

## FAST feed power block (`/tmp/.ndg_fast.json`, 100 ms; path override `NDG_FAST`)
Appended to the existing fast feed as `"p":{...}` (~150 B; whole file ~380 B), for the Battery page's gauge:
`ok` 1 = pack values fresh (< 3 s) · `kw` pack kW (+ out / − in) · `v` V · `a` A · `mkw` motor kW (can1 0x524 at 10 Hz if
fresh, else 0x57D) · `rkw` regen kW (−motor when negative) · `ckw` charging kW into the pack (0 unless charging) · `ct`
0 none / 1 AC / 2 DC · `clw` climate W (A/C + PTC, selected source) · `hw` heater W · `ldw` 12 V system (LDC) W.
Charging = standing still, pack power < −0.5 kW and (a charge session is on, or CHG = 1); DC = `CHGQ` (0x56A
CF_Bms_FstCha) or > 12 kW. Tested in `test_canrx.sh` (load, regen, heater, the real AC charge = ct 1, a synthetic DC = ct 2).

## 3D-High extras (contributors; Ioniq 5 / EV6)

| Key | Meaning | Source frame | Scale | Conf. / credit |
|---|---|---|---|---|
| `SOC` | display SoC; 0 is rejected on both IDs (they read 0 for ~0.4 s at bus events) | 0x2FC / 0x0BC2FA02 B7, or can1 0x0C832001 B7 (~5 Hz all drive, `_SRC` `3DH:321`) | ×0.5 % | High (Oldcustard cdae7fe) |
| `BT_MIN` | battery min cell temperature, signed; a transient 0 is ignored | 0x2FC B2 | °C | High on Ioniq 5 (beckershoff cad1471, Fidel10) |
| `BT_MAX` | battery max cell temperature, signed; **EV6 only** (no max found on the Ioniq 5) | 0x2FC B3 | °C | Med (ultragain, EV6) |
| `CDOOR` | charge door: 1 open, 2 closed (null on 2D cars); M-CAN, may be absent on the I-CAN bus | 0x3AA B4>>1 & 3 | code | High (beckershoff cad1471, Fidel10) |
| `BT_HEATER` | battery heater power, as `HEATW` | 0x25D B2 ×100 | W | Med (ultragain) |
| `EHEAT` | battery heater energy sum | 0x25D B3 ×100 | Wh | Med (ultragain) |
| `PCST` | 0 idle, 1 conditioning **armed** (0x25D d5>>6 == 2), 2 **heating** (0x25D d2 > 0 or 0x2AD d1 b4-5 == 1) | 0x25D, 0x2AD | code | Med (ultragain; the previous build read d5>>6 == 2 as heating) |
| `COOL_ACT` / `BT_INLET` / `BT_OUTLET` | **EV6 only**: coolant pump (raw), heater inlet °C, return °C | can1 0x364 B3 / B4 / B5 | raw / °C | Med (ultragain) |
| `AMB` | outside temperature; 0x226 is sent on change and can take minutes after the start (a 0 before any value is ignored). **IONIQ 5 only:** 0x31C, finer and there within seconds; once seen, 0x226 no longer sets it | 0x226 / 0x08822501 B3 − 40, or 0x31C B0 × 0.5 − 41 (`_SRC` `3DH:31C`) | °C | Med (addioCable 77ee7c6; not seen on a car by us) |
| `SOH` | battery state of health, **IONIQ 5 only**; taken only when the same frame's cell voltages are real (B0B1 highest / B2B3 lowest, mV little-endian, 2.0-4.5 V) and the value is 50-100. `null` until seen | 0x057 / 0x01405502 B7 | % | Med (addioCable dedca57: 94 on a car reading 94.5 % over OBD; not seen on a car by us) |

The EV model (`modules/ev-model`, live values) takes its auxiliary draw from keys that were already here: `DATCW` (3D-High
0x092, the whole climate system) or `CLIMW` (A/C + PTC), `LDCW` (12 V) and `BT_HEATER`, on 2D and 3D-High cars alike.
**No state-of-health signal is known on the 2D bus (Inster):** none in the vendor decoders' names or our decodes.

The EV6 is car type `CV1` (`CV`) in the MICOM identity. Every 3D-High decode also needs the 3D-High family (frames or
optCanDB); frames that arrive before the family is known are held and decoded once it is.
