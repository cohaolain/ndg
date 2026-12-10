# Inster CAN TX — nav → cluster and preconditioning (approved evening)

**Approval (the maintainer):** CANService may send, on the Inster only (ndg_canrx must report `CARFAM 2D`),
parked only, on an explicit tap, rate-limited, every frame logged to `NET_<ts>/CANTX_*.log`:

| Purpose | ID | Path | Exact payload rule (anything else → refused rc 8) | Source of the layout |
|---|---|---|---|---|
| Turn arrow + distance | 0x115 | SetCANMicomRecv | `[type 0 0 dir dist_hi dist_lo unit<<4 tenth]`, type/dir from the MurzzZ table; clear = `08 00 00 00 00 00 00 F0` | MurzzZ PLAN §8 (same firmware fingerprints) |
| Approach bar | 0x123 | SetCANMicomRecv | `00 00 00 00 FF FF 00 LL`, LL 0..100 (near: ceil(m×100/400), far: 0) | MurzzZ |
| Destination distance + ETA | 0x1E7 | SetCANMicomRecv | `[unit<<4\|tenth] HH MM 00 dist_hi dist_lo 09 00` | MurzzZ |
| Street / destination text | ISO-TP 0x49B | **SetCANTPMicomRecv** | `F0` + UTF-16LE + `00 00` (street) / `F4 00` + UTF-16LE + `00 00` (destination), ≤ 80 B, presets only | MurzzZ |
| "EV station on route" | 0x227 | SetCANMicomRecv | AppNavi 2D layout `FF 00 00 SS CC 00 00 00`: status 1 (no station) / 2 (station + connector 0-3); cancel = status 0/0. **The AppSetup setting frame (`FF FF FF F7…`) is refused** — the conditioning-mode setting is never touched | our RE of AppNavi (`PRECONDITIONING.md` §3.1) |
| km / min to the station | 0x558 | SetCANMicomRecv | AppNavi 2D layout, ≥ 1 s apart; invalid = `FF 00 00 00 00 FF FF F8` | `PRECONDITIONING.md` §3.2 |

Still refused: 0x0C7 / 0x4ED (Ioniq 5 preconditioning), everything else. 0x4E8 / 0x4CC remain allowed for the hidden
"other cars" test (no effect on the Inster, tested); their taps are no longer on the stick (`modules/can-tx/other-cars/`).

## Taps (hub › CAN TX, or Settings › General › NDG Payloads)
| Tap | What it sends |
|---|---|
| 59 prepare | nothing — stages CANService, creates the parameter files (defaults: right turn 300 m, street "NDG test"; precond station DC, 25 km / 18 min, 0x558 every 5 s, 10 min) |
| 50 nav send | 0x115 + 0x123 at 2 Hz (+ 0x49B street / 0x1E7 + 0x49B destination every 5 s if picked) for the picked seconds, then clear |
| 51 approach demo | as 50 but the distance falls at 10 m/s to 0 (bar fills), then clear |
| 52 nav clear | stops a running send; 0x115 clear ×2 + bar 0 |
| 53 precond START | ONE 0x227 (as AppNavi: once per event) + 0x558 every N s for the picked minutes, then the vendor cancel. Values are read ONCE at START (no live change); a START while one runs = cancel + new start |
| 54 precond STOP | stops a running START; 0x227 cancel 0/0 + 0x558 invalid |
| 57 STOP ALL | stops whatever runs (a START ends with its cancel), then nav clear. Never cancels a precond it did not start |

One CANService activity at a time (exclusive lock): a running START (up to 20 min) makes a nav send return BUSY — tap STOP first.
Leaving PARKED mid-run: ONE exempt clear (nav) / cancel (precond) frame, then stop.

## What the factory navigation does (for comparison; `PRECONDITIONING.md` §2.2, §5)
- One 0x227 per route event (route selected/changed, guidance stopped/cancelled, waypoint reached, IGN on, mode switched on), queued,
  10 ms + 120 ms between frames; **no retry, no acknowledgement**.
- 0x558 every ≥ 5001 ms while guiding (a second ADAS-horizon producer sends ≥ 1 s apart).
- Cancel → status 0/0; recompute with no station → status 1/0 + invalid 0x558. No SoC/temperature/distance gate in the HU.
- On the Inster: real nav and our START behave the same: armed **7.6 s** after the 0x227 (can1 0x4E2 d7 0x06→0x19; a
  coolant valve/pump, can1 0x4DE d0, ramps — the whir), heater (2.7–3.1 kW) **60.1 s** after arming, off ≤ 0.2 s after the cancel.
  A re-START right after a cancel did not arm (32 s). Details: `../power-charts/PRECOND-TEST.md`.

## Verify on the car
- Nav: select the cluster's **navigation page**, no factory route active (MurzzZ). Tap 59, then 50 (right turn 300 m) — expect
  the arrow + 300 m + bar; 52 clears. Then try street text, destination, far (≥ 400 m) types.
- Precond: battery-conditioning mode ON, parked. Tap 53 — watch the Preconditioning tab: State → armed → HEATING (≈ 60 s),
  Battery care kW on the Battery page. 54 stops it.
- Ground truth: `NET_*/hu_can_tx.log` (always-on, listen-only) records what the factory AppNavi sends during a REAL
  nav-to-charger / guidance — compare it byte-for-byte with ours (`CANTX_*.log`). It was empty (only `NameAcquired`) in every
  session to because the car's dbus 1.8.20 policy forbids eavesdropping; fixed late (RAM-only root
  policy for SetCANMicomRecv/SetCANTPMicomRecv, `PRECONDITIONING.md` §8d.2). Check: `session.log` "hu_can_tx: eavesdrop
  policy loaded", and our own CAN TX page frames must show up in `hu_can_tx.log`.

## AA → cluster turn-by-turn while driving (the maintainer late) — `CANService nav-follow`
The only mode allowed to transmit while moving. Same four nav frames and payload rules as above (no new ID), but the PARKED
interlock is replaced by the FOLLOW interlock: `AA_CLUSTER_TBT=1` + a fresh (≤ 3 s), complete, `active=1` record from the AA
receiver `bin/aa_nav.so` (`/tmp/.ndg_aa_nav.json`) + `CARFAM 2D`. Values only from the phone, ≤ 2 Hz per ID, clear on
stop / disconnect / stale / SIGTERM, every frame logged. Hand tests above stay parked-only. Started by 86 / tap 58, stopped by
58 stop / 57 / 81 / the hub toggle / unplug. Design, maneuver table, test plan: [`../aa-cluster-tbt/README.md`](../aa-cluster-tbt/README.md).

## Maps → battery preconditioning while driving (the maintainer night) — also `CANService nav-follow`
- Setting `AA_PRECOND` (hub › Android Auto › "Battery preconditioning from Google Maps"): 0 off, 1 = the phone's destination
  name looks like a charger (`pc_is_charger`: charg, Ionity, Tesla/supercharg, Fastned, ESB/ecars, EasyGo, Applegreen,
  Circle K, Weev, Plugzen, InstaVolt, Gridserve, Osprey, Allego, Electra, Zunder, Ewiva, Ladest/Lades, recharge, …),
  2 = every AA route. `AA_PRECOND_CONN` (default 3 = ultra-fast) is the connector class sent.
- PRECOND interlock (per frame): setting 1/2 (+ charger match for 1), fresh complete active AA record WITH destination distance
  and ETA, CARFAM 2D. The parked interlock does not apply (approved scope); IDs 0x227/0x558 only, vendor payload rules.
- Mirrors AppNavi: ONE 0x227 status 2 + connector per route start / destination change (name changed, or remaining distance
  grew > 3 km = re-route), 0x558 km (rounded) / min (ETA rounded up) every 5.1 s.
- Stops with the vendor cancel (0x227 0/0 + 0x558 7FF/3FF): setting Off or destination no longer a charger → at once;
  guidance ended / record stale / AA gone → after 10 s grace; SIGTERM (unplug, 58 stop) → at once.
- Same process + lock as cluster TBT; 86/58 start it when `AA_CLUSTER_TBT=1` OR `AA_PRECOND=1/2`. Host tests: `test_cantx.sh`
  §7b (14 cases, incl. moving-car interlock, grace timing, toggle, SIGTERM, TBT+precond together).
- Open on the car: does AA's rich NavigationState carry `dest_name`/`dest_m`/`eta` for Google Maps (needs AAP 1.6 messages
  0x8006/0x8007, `AA_TBT_VER16`)? If not, mode 1 can't recognise chargers and 0x558 has no values → the relay stays idle (logged
  "destination UNKNOWN"), never sends invented numbers. Also open: whether the heater start (~60 s) needs 0x558 samples.
