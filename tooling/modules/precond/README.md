# Battery preconditioning (module `precond`, full AND release builds)

Status: 🧪 **built + host-tested.**
- `test_cantx.sh` 174/174: 11 tests for the mode, 5 for the scripts, the rest unchanged.
- Both builds assemble clean.
- The page renders without QML errors (Qt 6 mock), and a VM run is in progress.
- **Not yet run on the car.** It is the same two frames as the CAN TX › Preconditioning hand test that armed the battery on-car on
   ([PRECOND-TEST](../../../features/power-charts/PRECOND-TEST.md)). What's new is the countdown and that it runs while driving.

## What it does
The car only warms its battery for fast charging when its navigation says a fast charger is coming up. Hub › PHONE ›
**Preconditioning** › **Start** does the same thing the factory navigation does for a charger on the route:
1. ONE `0x227` "EV station on route" (status 2 + connector class; default **ultra-fast**).
2. `0x558` distance + time to it every 5.1 s (the vendor cadence). The time counts down over the chosen minutes, and the km is
   scaled down with it (default **15 km in 15 min**; Distance "Auto" = the same number of km as minutes).
3. At zero, on **Stop**, when the stick is pulled (SIGTERM), or if the CAN data goes stale: the factory cancel (0x558 invalid + 0x227 0/0).

**Start** tapped again while it runs re-targets the timer: new time/distance at once, the countdown restarts, and there is **no
cancel in between**. That matters because on-car a START 0.16 s after a cancel did not arm.

Approval: the maintainer, recorded in `dev/AGENTS.md`. It is the only tap-started TX that may run while driving: 0x227/0x558 only,
Inster (CARFAM 2D) only, fresh data only, 60 min cap, every frame logged to `logs/<time>/PRECOND_<time>.log`.

![page](img/page_running_qt6mock.png)

## Running alongside Android Auto
The timer takes only the PC channel lock, so cluster turn-by-turn keeps working. If Maps preconditioning (`AA_PRECOND`)
is active, the manual timer **overrides** it, and the relay pauses with no cancel. When the timer ends or Stop is
tapped, Maps takes it back with no cancel, and the page shows "Maps preconditioning (Android Auto) carries on". With
Maps off, or at unplug, the timer sends the car's cancel as before. Details: `../aa-cluster-tbt/README.md`.

## Page (NdgPrecond.qml)
- **Left:** state (Off / Telling the car… / Battery armed / Battery heating / Finished / Couldn't start), a countdown ring, what
  is being sent, Start (Update plan while running), Stop.
- **Plan:** Arrive in 5/10/15/20/30 min, Distance Auto/5/10/20/30/50 km, Charger AC/DC/Ultra-fast (settings `PRECOND_MIN`,
  `PRECOND_KM`, `PRECOND_CONN`, saved on the stick).
- **Battery (live, ndg_canrx):**
  - Battery state from `PCST` (Idle / Armed / Heating, can1 0x4E2)
  - battery min/max °C, coolant in/out
  - heater kW, chiller, coolant pump
  - charge, outside temperature

## Files
| File | What |
|---|---|
| `bin/CANService` mode `precond-timer <reqfile>` (source `../can-tx/ndg_cantx.c`) | the sender; TIMER interlock = fresh data + 2D, moving allowed, 0x227/0x558 only |
| `precond/_precond.sh` | staging (own tmpfs dir `.ndg_canservice_bin`; the file must be named CANService), sha check (`EXP_CANSERVICE`, rewritten by `../can-tx/build_cantx.sh` together with `aa-cluster-tbt/_cantx.sh`), log, pick reader |
| `precond/start.sh` | start, or re-target if running. Request file `/tmp/.ndg_ptimer.req` = `conn min km token` |
| `precond/stop.sh` | SIGTERM → the vendor cancel |
| `../homescreen-pages/NdgPrecond.qml` | the page |

Status: `/tmp/.ndg_ptimer.json` (sender, 1 Hz: `state` = `ptimer <conn> <km> km <min> min left <s> s of <s> s`, `last` = recent frames),
`/tmp/.ndg_ptimer_status` (scripts).

## Registry changes made with it
- `bin/CANService` now belongs to `precond` (both builds). `can-tx` (full only) needs `precond` and ships only its test page and taps.
  Its forbid list is reduced to strings that are really test-only (`nav-follow`, `0x4E8`, `CAN TX`).
- `can-explorer` is in release too (the maintainer).

## Future
- Ioniq 5 / other cars: a per-car frame set behind the same page (the Ioniq 5's own precond IDs are **not approved**; CANService refuses 0x0C7/0x4ED).
- Auto-start from a destination is already the Maps relay (`AA_PRECOND`, full build).
