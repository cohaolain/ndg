# can-rx — receive-only CAN decoding, CAN Explorer, always-on recording

| | | |
|---|---|---|
| ![CAN Explorer](img/canexplorer.jpg) | ![Speed](img/speed.jpg) | ![ADAS](img/adas.jpg) |

**What you see:** the hub's Battery, Speed, ADAS and Climate pages, the **CAN Explorer** (List / Detail / Recording /
Sources), and a recording of every bus on the stick from plug-in (`recordings/can/<ts>/can_all.log`, rotates at 50 MB).

**How:** `bin/ndg_canrx` (static C) opens **receive-only** raw sockets on every `canN` (audited: no send/ioctl/bind
for TX). It decodes known signals into `/tmp/.ndg_can.json` (250 ms) and `/tmp/.ndg_fast.json` (100 ms
speed/ADAS), fills the explorer (`/tmp/.ndg_canall.json`, built-in DB from opendbc + our decodes), writes `# ADAS`
event stamps, and records every frame. Car family detection (2D = Inster) → `/tmp/.ndg_car.conf`.
Taps: `40`/`41` resume/pause recording (this plug only), `42`/`43` can1 sources (the default) / revert to can0.
Also at plug: a listen-only D-Bus eavesdrop of the head unit's own `SetCANMicomRecv` (`hu_can_tx.log`).

**Battery keys (d):** `BATT_KW` (pack V × A, **+ out / − in**: total draw and charging speed), `BATT_V`, `BATT_A`,
`BT_MIN`/`BT_MAX` (battery °C), `BT_INLET`/`BT_OUTLET` (coolant °C), `BT_HEATER` (W), `BT_CHILLER` (0/1) + `BT_CHILLW` (W),
`CV_MIN`/`CV_MAX` (cell V), `KW1` (motor kW at 10 Hz) and the climate flag `DRV_ONLY` (vendor-exact). These are `null` until
seen. Sources, scales, confidence and evidence: **[FIELDS.md](FIELDS.md)**. While the pack takes power standing still,
ndg_canrx also records a **charging curve** (kW per 0.5 % SoC) to `/tmp/.ndg_chg.json`; the Battery page draws it against
the EVKX curve.

| ![Battery power](img/battery_power.jpg) | ![Charge curve](img/battery_curve.jpg) | ![Driver only](img/climate_drvonly.jpg) |
|---|---|---|

**Thermal + power keys (e):** `OTHER_KW` (**Other / unaccounted** = pack − motor − A/C − PTC − 12 V − battery heater,
3 s smoothed; ≈ 0 parked, = drivetrain loss driving, = −charger while charging) + `DLOSS_KW` (the expected drivetrain loss),
`AC_RPM`/`AC_ON` (compressor), `PTC_ON`, `COOL_ACT` (battery coolant pump, can1 0x4DE B0), `COOL_T1`/`COOL_T2` (coolant in/out),
and the 4-min cycling history `"TH"` (A/C, PTC, battery heater, pump). Fast feed `p`: `okw`/`ook`/`dlk`, plus `rgl`/`tq`.
**Drive keys:** `DRIVE_MODE` (0 Normal 1 Sport 2 Eco 8 Eco+), `REGEN_LVL` (1-3, 4 i-PEDAL, 15 Smart Cruise), `MOTOR_NM`
(from the drive-controls analysis). The power accounting answer (parked: nothing missing; the "2 kW" is motor/inverter loss) and the
0x4DE findings are in [FIELDS.md](FIELDS.md) ("Power accounting", "Coolant pump / valve"). The Climate page shows compressor/PTC
cycling, battery heater | chiller side by side, the pump and coolant temperatures; the Battery page's power split has the
"Other / unaccounted" row.

| ![Battery driving](img/thermal_bat_cruise.jpg) | ![Battery heating](img/thermal_bat_heat.jpg) | ![Climate precond](img/thermal_clim_heat3.jpg) |
|---|---|---|

**Round 3:** regen "Auto" is not visible on the buses (FIELDS.md); level 0 shows as "0 / Auto". The Battery page has a
Battery | Motor gauge switch and a charge-curve reference toggle. EV-model capacity now 49 kWh (FIELDS.md "Capacity").

**Buses + recording:** every CAN interface present is opened (sysfs type 280, or a `canN` name; up to 8; `canN` keeps index
N, other names take 2..7), with CAN FD receive on. Only can0/can1 are decoded; the others are recorded and shown in the explorer
(`BN` names, `FDN` FD frames, `ML` max payload per bus). Recording lines carry `F<len>` for FD frames. Frames wait
`NDG_RECHOLD_MS` (2 s) before they are written so the privacy scan can blank them: 0x515-0x517 and any ID that carries
VIN-shaped text are written as 00 (`NDG_LOG_RAW=1` keeps them). The recording notes bus idle / active and a per-bus summary
every 5 min, and is fsynced after open and every 10 s (Oldcustard). SIGTERM closes it cleanly.

**Sources:** with no `/tmp/.ndg_src.conf` the can1 sources are the default (climate can1 0x5F5/0x5F6, speed 0x4F1;
range/odometer can0). `42`/`43` still write the file by hand.

**3D-High additions (after addioCable):** `AMB` outside temperature (0x226; IONIQ 5 also 0x31C) and `SOH` battery state of
health (IONIQ 5 only, 0x057); see [FIELDS.md](FIELDS.md). The Maps EV model uses them when its live values are on.

**Persistence:** none (tmpfs + stick). Tests: `test_canrx.sh` (47 checks: + thermal/power accounting/pump/TH history/drive controls; incl. battery + fast-feed slices of the drive,
the night AC charge, a synthetic DC charge, driver-only toggles). Build + audit: `build_ndg_canrx.sh`.
Analysis: `../../analysis/adas_timeline.py`. Docs: `features/power-charts/RECORDING-*.md`.
