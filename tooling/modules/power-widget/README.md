# power-charts — live power: Battery page + split-screen kW widget

![Battery page](img/battery.jpg)

- **Battery page** (hub): SoC (cluster value, CAN0 0x55D) + range, BMS SoC, power gauge + 2.5 min sparkline (0x57D),
  power split as on the car's Energy screen (climate / electronics / battery care / driving), energy since ignition,
  charging targets and times. Values come from `bin/ndg_canrx` (see `../can-rx`).
- **Split-screen widget** (`power-widget/widget.sh`, auto at plug, **full build only** = registry feature
  `power-widget`; the release does not ship it): our own QML panel `power-widget/roll_our_own_aw_panel.qml`
  bind-mounted over the benign **Compass** widget's screen. Choose Settings › Theme/Layout › Split screen › Compass.
  It references no ECO3/plugin context, which is what crash-loops the vendor ElectricityUse widget on gui=1.
- `ndg_power_panel.qml`: an earlier panel over the AppSetup e-manual slot. **Retired ** with the AppSetup
  menu; not shipped by either build.

**Race:** the widget's screen is compiled when first shown. If Compass was already on screen before the bind, re-bind
(Tweaks › Live kW graph › Re-bind) or start with the stick in. **Persistence:** bind mount only.
Docs: `features/power-charts/` (PRECONDITIONING.md, RECORDING-*.md).

## Battery page: pack power, charging curve, thermal (battery-data, d)
Owned by the battery-data agent (`homescreen-pages/NdgBattery.qml`); the rest of this module is owned by builds.
- **Battery power** gauge + 2.5 min history = `BATT_KW` = pack V × A from can1 0x595 (**+ out of the pack / − into it**), so
  it shows the total draw (motor + climate + 12 V + heater) while driving and the charging speed while plugged in. Under the
  gauge: pack V, A and the motor kW (0x57D). Falls back to motor power if the pack values are missing. The history is a
  fixed 300-slot ring buffer with an auto-scaled y axis.
- **Charge curve** view (tap, or automatic while a charge session is on): kW into the pack per 0.5 % SoC for the current
  or last session, recorded by `ndg_canrx` (`/tmp/.ndg_chg.json`, survives leaving the page), drawn against the EVKX Inster
  Long Range DC curve × 0.95 (battery side, 80 kW peak at 56-60 %) or, for AC, the 10.5 kW OBC × 0.9 line. The head unit has
  no charging curve of its own.
- **Charging** card: AC/DC + kW while charging, targets, times left, session kWh/min.
- **Battery thermal** card: battery min/max °C (0x5D6), coolant in/out °C (0x598/0x595, "?"), heater kW, chiller on/off
  ("?": never seen on yet), cell V min/max.
- Power split and energy counters as before. Field evidence: `../can-rx/FIELDS.md`.
- **Fast feed:** when the hub polls `/tmp/.ndg_fast.json` for this page (`hub.fastOn`), the gauge, motor kW and AC/DC
  charge type come from its `"p"` block every 200 ms; otherwise from the 500 ms state JSON.
