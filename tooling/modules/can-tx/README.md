# can-tx — approved CAN transmit (Inster nav → cluster, preconditioning)

![CAN TX page](img/cantx.jpg)

**What you see:** hub › CAN TX test: per-car tabs (Inster by default: Nav → cluster, Preconditioning; others hidden),
Prepare → Send, STOP ALL, sender log. Parked only.

**How:** `bin/CANService` (`ndg_cantx.c`; the name must match micommanager's allowlist) calls the MICOM D-Bus
`SetCANMicomRecv` / `SetCANTPMicomRecv` (0x49B text only). Hard allowlist {0x115, 0x123, 0x1E7, 0x227, 0x558, Ioniq 5
0x4E8/0x4CC} with per-ID payload rules. Modes: `nav`, `nav-demo`, `nav-params`, `nav-clear`, `precond`,
`precond-params`, `precond-stop`, `stop-all`, `nav-follow` (AA guidance + Maps preconditioning while driving, own
interlocks). Rate limits are shared across processes; one exclusive TX lock; every frame and refusal is logged to the stick.
**Parked interlock:** wheels 0 + Vanz 0 + (EPB applied, or standstill + brake), from fresh ndg_canrx data.
Taps: `50`-`54` Inster nav/precond, `57` stop all, `58` follower start/stop, `59` prepare (tap tmpfs + parameters).
The binary's sha256 is pinned in `../aa-cluster-tbt/_cantx.sh` and `../precond/_precond.sh`; a different binary is refused.
The follower `58` and `aa-cluster-tbt/_cantx.sh` moved to `../aa-cluster-tbt/` on, so release ships turn-by-turn without this page. Channel locks: see that README.

**Approvals:** AGENTS.md CAN rule (scope, IDs, driving exceptions). **Tests:** `test_cantx.sh` (182),
`test_dbus_mock.sh` (36), the audit in `build_cantx.sh`. Docs: `features/can-tx/INSTER-TX.md`.

**Preconditioning tab (night):** left card = car state (idle / armed · N s / HEATING · N s) + battery thermal
(ndg_canrx `BT_MIN/MAX`, `BT_INLET/OUTLET`, `BT_HEATER`, `BT_CHILLER`, `BATT_KW`; "--" until seen); one 0x227 per START
(re-send picker removed). Sender log = one short line per event, repeats folded, "Raw" shows
the ring. On-car result: `features/power-charts/PRECOND-TEST.md`. VM: `img/precond_tab.jpg`, `img/precond_tab_log.jpg`.

**Live preconditioning (late):** a running START re-reads the page's picks every 1 s: km/min → the next 0x558
(no 0x227, no cancel); connector/status → ONE new 0x227. START while running = **UPDATE** (tap 53 hands the run a token in
`/tmp/.ndg_cantx.pc_update`; it re-reads period/duration and restarts its timer; no cancel). STOP (54) = the vendor cancel as
before. Left card adds coolant in/out, coolant pump (`COOL_ACT` = can1 0x4DE d0) and heater · chiller. The "wait 30 s before restarting"
advice was withdrawn (`features/power-charts/PRECONDITIONING.md` §8d). VM: `img/precond_tab_live.jpg`. The HU's own SetCANMicomRecv calls are captured again
by payload.sh (`hu_can_tx.log`, dbus policy fix, §8d.2).
