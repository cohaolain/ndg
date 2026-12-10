# Power charts — live kW/SoC graph (AppSetup panel + split-screen widget)

**Status: 🧪 panel RENDERS IN VM; ⚠ live kW data source is the open problem.**

## What
A Tesla-style power-vs-time graph + SoC/range, two surfaces: (a) an AppSetup panel (reached like the menu),
(b) a split-screen **AW widget** ("roll our own", avoiding the vendor ElectricityUse crash).

## How it works
- `ndg_power_panel.qml` / `roll_our_own_aw_panel.qml` poll `/tmp/.ndg_ui.json` via **async XHR** (Timer) and
  draw a Canvas graph. `ndg_runner.sh` (root daemon) writes that JSON from `/PhevInterface`.
- **AW widget**: bind the plain-`Item` panel over `CompassWidget/.../QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml`
  (✓ exists) — a benign gui=1 plugin — then place Compass in a split-screen slot. Avoids vendor plugin-41 (which
  SIGABRTs on gui=1). See `../ev-model-publishing` is unrelated; see evidence `energy-splitscreen-applyinfo-crash-fix`.

## ⚠ Accuracy (validated against firmware)
- SoC = `get_bat_state` ✓ (exists; **unit SoC% vs state enum unverified — check live**).
- Range = `get_distance_to_empty` ✓ (exists).
- **kW = `get_motor_power_kw` DOES NOT EXIST** (was assumed → read 0). Real `/PhevInterface` has no simple kW
  getter (instantaneous power is CAN/widget-fed — see memory `micom-hmi-data-map`: batteryPwrInstant/
  drivingPwrInstant). Daemon now best-efforts `ask_power_status` and otherwise reports kW=0; a `/tmp/.ndg_feed`
  override exists for bench testing. **Wiring a real kW source is the open item for the graph.**
- ** on-car finding**: a 22 s `dbus-monitor` of `com.lge.car.micom.ihu`/`.can` caught **only**
  `NotifySpeedValueEvent` + `NotifyETCPeriodicAVNStatusEvent` — **no SoC/power/energy on the system bus**. So
  the EV live data only comes via the **session-bus `/PhevInterface`** — which that run **couldn't connect to**
  (stale `/tmp/session_appmgr` address). Fixed in `payload.sh`/`_common.sh` (verify each session-bus candidate
  with `ListNames`, fall through to a live app's environ). Session-bus connectivity is the real gate for live data.

## Reference projects (external)
- **MurzzZ/gen5w_l-s5w_l** — https://github.com/MurzzZ/gen5w_l-s5w_l : our platform; EV/power signal sourcing to cross-check.
- **LocalPaperAI/ioniq6-carplay** — https://github.com/LocalPaperAI/ioniq6-carplay ·
  **nickles-lee/hkg_SCOURGE** — https://github.com/nickles-lee/hkg_SCOURGE (also `extras/hkg_SCOURGE/`).

## Code / refs
`dev/tooling/`: `ndg_power_panel.qml`, `payloads/roll_our_own_aw_panel.qml`,
`payloads/65-aw-power-widget.sh`, `ndg_runner.sh` · evidence `roll-our-own-splitscreen-widget`,
`../evidence/energy-splitscreen-applyinfo-crash-fix.md` · memory `micom-hmi-data-map`, `inster-energy-splitscreen-gui-gate`.
· `RECORDING-drive1.md`: **on-car drive + one full preconditioning cycle decoded** (armed/heating/cancel signals, ×100 heater, energy counters = car Energy screen), the hub-glitch root causes, the AA stop point. How to re-run (`ndg_canrx --timeline`).
· `PRECONDITIONING.md`: battery preconditioning for navigation to a charger. AppNavi sends 0x227 + 0x558 on the 2D Inster and 0x0C7 + 0x4ED on the 3DH Ioniq 5; the feedback comes back on 0x55E / 0x57E.

## — live kW source FOUND: `AppPHEVModel` inside AppHomeScreen
- AppHomeScreen's QML global `AppPHEVModel` exposes `pwrInstantDrivingKw` (kW, signed, −512 = invalid), `pwrInstantBattery`,
  `pwrInstantHeat`, `pwrInstantClimateAcn/PTCP`, `pwrInstantEclectric`, `consumptionPower` (W). The vendor
  EnergyConsumption screens (incl. our gui=1 `qml_new2.0/PHEV/components_UX30UI20/...`) call
  `AppPHEVModel.setPowerConsumptionTimer(true)` on open; RE: the timer handler only re-emits cached values
  (QMetaObject::activate ×11, no MICOM call → no CAN TX). Fidel10's car-validated battery page uses the same props.
- Not reachable from AppSetup (different process) or D-Bus (`/PhevInterface` exports only SoC/DTE/charge-location;
  the vendor plugin gets values in-process via `getObject`). → Our **Compass AW panel** (runs in AppHomeScreen) now
  binds them directly (falls back to the daemon JSON if `AppPHEVModel` is undefined). The AppSetup panel can't.
- Speed: MICOM broadcasts `com.lge.car.micom.ihu.NotifySpeedValueEvent` (3 bytes) ~2/s on the system bus (seen on-car).
