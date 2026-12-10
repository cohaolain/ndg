# Preconditioning by hand (CAN TX page → Preconditioning → START), parked —

the maintainer: *"I heard something whirring quite quickly, before it popped up on-screen (3-way valve maybe?). It seems like it
might be doing something for that minute."* This is the second-by-second record of what the car did.

**Source:** `<private recordings>` — `CANTX_<time>.log` (every frame we sent,
car wall clock), `can_all.log` (all buses, receive-only, `t_ms` since hh:mm:ss UTC), `runner.log` (taps).
Parked (EPB applied, P), SoC 49.5 %, outside 12 °C, Battery conditioning mode ON (0x55E d1&3 = 2), cabin climate running.

**Clock alignment:** the recorder's epoch is whole seconds. Both STOPs give the same offset: our 0x227 cancel at
hh:mm:ss.s / hh:mm:ss.s and the car's 0x4E2 drop at t = 3446.74 / 3621.54 s → **wall = hh:mm:ss.s + t** (the cancel acts
within ~0.05 s). All times below use that.
Confidence: **C** confirmed (seen twice or matches the earlier recording), **H** one clean event, **I** inferred, **U** unknown.

## 1. What we sent (CANTX log)

| Wall clock | Tap | Frames |
|---|---|---|
| hh:mm:ss.s | START #1 (DC, 25 km / 18 min, 0x558 every 5 s, 5 min) | 0x227 `FF 00 00 02 40 00 00 00` once; 0x558 `FF 00 00 00 00 03 20 90` at +0.13 s, then every 5.0 s (37 frames) |
| hh:mm:ss.s | START #2 (same, **48 min**) | the running START #1 is stopped first → **0x227 cancel** `FF 00 00 00 …` + 0x558 invalid; **0.16 s later** 0x227 status 2 DC + 0x558 25 km / 48 min every 5 s |
| hh:mm:ss.s | START #3 (DC, **8 km / 8 min**) | START #2 stopped → cancel + invalid; 0x227 status 2 DC at hh:mm:ss.s; 0x558 `… 01 00 40` every 5 s (30 frames) |
| hh:mm:ss.s | STOP | the running START sends its cancel + invalid; tap 54 then sends cancel + invalid again (hh:mm:ss.s) — harmless duplicate |

Every call returned a D-Bus `method_return`; the interlock was PARKED for every frame.

## 2. Timeline — START #1 (the one the maintainer heard)

| Wall clock | Δ from 0x227 | What the car did | Evidence (bus ID byte) |
|---|---|---|---|
| hh:mm:ss.s | 0 | our 0x227 "charger on route, DC" + first 0x558 | CANTX log |
| hh:mm:ss.s | +0.9 s | cabin PTC switches on (it had been cycling on/off every 15–75 s for minutes before; **coincidence, not a response**) | can1 0x5F6 d0-d1 0 → ~800 |
| hh:mm:ss – hh:mm:ss.s | 0 – 7.5 s | **nothing precond-related changes** on any bus (bit-level diff of every ID against a 120 s baseline: only the A/C / PTC / 0x56A values that fluctuate all the time) | — |
| **hh:mm:ss.s** | **+7.6 s** | **ARMED** | can1 **0x4E2 d7 0x06 → 0x19**; can1 **0x4DE d6** mirrors it (06 → 19) |
| hh:mm:ss.s – hh:mm:ss.s | +7.6 – 11.2 s | **an actuator ramps 0 → 145 in 3.6 s** (steps of 4 every 100 ms, then 0x91) — **this is the whir** | can1 **0x4DE d0** 00 → 04 → 08 … → 0x90 → 0x91 |
| hh:mm:ss | +11 s | pack current up ~0.3 A (pump/valve load) | can1 0x595 d4-d5: 14 → 17–18 (×0.1 A, I) |
| hh:mm:ss – hh:mm:ss.s | the "minute" | armed, actuator held at 145, coolant temperatures flat 13/14 °C, heater 0 | 0x4DE d0 = 0x91; 0x4DE d1/d2 = 13/14 |
| **hh:mm:ss.s** | **+67.7 s (arm + 60.09 s)** | **HEATING** — battery heater on, conditioning indicator on | **0x4E2 d7 → 0x59**; can1 0x599 d0 b2 = 1; can1 0x4DD d2 08→09, d6 00→10; can0 **0x55E d4 → 0x10**; can0 **0x57E d6 = 0x1C → 0x1B = 2.8 → 2.7 kW**; can1 **0x598 d3 = 0x1C/0x1B** (same kW ×0.1) |
| hh:mm:ss.s | +67.7 s | actuator steps back 145 → 104 | 0x4DE d0 0x91 → 0x68 |
| hh:mm:ss.s | | pack current 1.8 → 10.4 A, pack voltage 313.4 → 312.2 V | 0x595 d4-d5 (×0.1 A, I), 0x595 d6-d7 0x0C3E → 0x0C2E (×0.1 V, I) |
| hh:mm:ss | +75 s | coolant starts warming: 13 → 14 °C … | 0x4DE d1 (= 0x598 d6), 0x4DE d2 (= 0x595 d0) |
| hh:mm:ss.s | +128 s (heater + 60 s) | actuator back to 145 (1.1 s ramp) | 0x4DE d0 0x68 → 0x91 |
| hh:mm:ss.s | heater + 79 s | hottest battery module 12 → 13 °C (coldest stays 12) | can1 0x5D6 d4 / d5 (I: min / max module temperature) |
| hh:mm:ss.s | +184 s | after 116 s of heating: coolant **13 → 21 °C** (d1) / **14 → 20 °C** (d2), ≈ 87 Wh used | 0x4DE d1/d2 |
| **hh:mm:ss.s** | (START #2 → cancel) | **everything off within 0.1 s**: 0x4E2 0x59 → 0x19 → 0x06, 0x599 b2 0, 0x55E d4 0, heater 0 W, current 10.4 → 1.1 A; actuator 145 → 104 | as above |
| hh:mm:ss.s | cancel + 9.9 s | actuator 104 → **0** (parked position / pump off) | 0x4DE d0 → 00 |

### START #2 (cancel + start 0.16 s apart, 25 km / 48 min) — **did NOT arm** in 32 s
> late: the "wait ~30 s" advice derived from this run was withdrawn (one run, confounded with 48 min). A START
> while a run is active is now a live UPDATE (no cancel). The settling test is in `PRECONDITIONING.md` §8d.4.

0x4E2 stayed 0x06 from hh:mm:ss.s until START #3 replaced it at hh:mm:ss.s. Two explanations fit (**U**, one test each):
(a) the car ignores a new "charger on route" that arrives right after a cancel (it needs the idle state for a while — #1 and #3
both came ≥ 32 s after the last change); (b) 48 min to the charger is too far ahead for the BMS to start (18 min and 8 min both
armed). Test: one START with 48 min after ≥ 60 s idle (tests b), and one START 1 s after a STOP with 8 min (tests a).

### START #3 (8 km / 8 min) — same as #1
| Wall clock | Δ | Event |
|---|---|---|
| hh:mm:ss.s | 0 | our 0x227 status 2 DC + 0x558 8 km / 8 min |
| **hh:mm:ss.s** | **+7.6 s** | ARMED (0x4E2 0x19), actuator ramp 0 → 145 (whir) |
| **hh:mm:ss.s** | **+67.7 s (arm + 60.09 s)** | HEATING 2.7 kW, indicator 1, actuator 145 → 104 |
| hh:mm:ss | | battery-care energy counter 0 → 1 (= 100 Wh since ignition; 0x57E d7) |
| hh:mm:ss.s | heater + 61 s | actuator back to 145 |
| hh:mm:ss.s | STOP | off within 0.1 s; coolant had reached **22 / 21 °C** (from 17 / 18 °C, 75 s); hottest module 14 °C |
| hh:mm:ss.s | STOP + 9.9 s | actuator → 0 |

The car stayed idle afterwards (0x4E2 0x06) until it was switched off at ~hh:mm:ss (0x4E2 → **0x1F**, 0x55E/0x57E go to
FF — the same 0x1F/0x18 pattern is seen at every power-up/down in the other sessions, so 0x1F is not precond-related).

## 3. Answer to "what was whirring, and what was it doing for that minute?"
- The whir comes at the moment the car **arms** (+7.6 s after START), not at the START itself. At that instant the only things
  that change are the precond state (0x4E2 d7 0x19) and **can1 0x4DE d0, which ramps 0 → 145 in 3.6 s**. A stepped
  0 → 145 ramp that later steps to 104 and back is how a **coolant valve position or coolant-pump speed** looks (**I**). The
  arming also adds ~0.3 A at the pack, which fits a pump better than a valve, so it may be both (pump + 3/4-way valve).
- **During the minute** the car only circulates: actuator held at 145, no heater, coolant flat at 13–14 °C. **Exactly 60.09 s
  after arming** (both runs, and 60.1 s in the earlier real-navigation run) the BMS switches on the 2.7 kW battery heater. That
  60 s is a fixed timer in the car, not something we send: neither the km/min we picked (25/18 vs 8/8) nor the 0x558 frames
  (every 5 s, the arm falls between two of them) changed it.
- "Popped up on-screen": there are two candidate moments. At **+7.6 s (armed)** only can1 changes (our page shows "armed");
  at **+67.7 s (heating)** the car raises the conditioning indicator (0x55E d4 b4), which is what a vendor "battery
  conditioning" indication would follow. Which one was the pop-up? (the maintainer: please say whether it was ours or the car's.)

## 4. Compared with the earlier recording (real navigation to a fast charger, hh:mm, `RECORDING-drive1.md` §4)

| | hh:mm real nav (S2, `<recording>/NET_up5s`) | hh:mm / hh:mm our START (DC) |
|---|---|---|
| route event → armed | "< 1 s" — **not measured**: the nav's 0x227 is not on any bus and `hu_can_tx.log` has been empty in every session (dbus policy; fixed, §8d.2 of PRECONDITIONING.md), so the route time was not known | **7.6 s** (both runs, measured against our own frame) |
| armed → heater | 60.1 s | **60.09 s** (both runs) |
| heater power | 3.0–3.1 kW (SoC 67 %, 330 V) | 2.7–2.8 kW (SoC 49.5 %, 313 V) — a resistive heater at lower voltage (I) |
| actuator 0x4DE d0 | same ramp 0 → 145 at arming (670.7 s) | same |
| cancel → off | 0.1–0.2 s | ≤ 0.1 s |
| 0x0BF pulse at arming | FF → 80 → 00 | **not seen** → 0x0BF is unrelated (it also pulses at 80 s, 150 s … in this session: a button/event frame) |

So our frames reproduce the factory behaviour exactly; the "< 1 s" in the earlier write-up should read "not measured".

## 5. New / refined signals (for the battery-data agent; candidate keys in brackets)

| Signal | Bus ID / bytes | Evidence | Conf |
|---|---|---|---|
| Precond actuator (valve position or coolant pump) | can1 **0x4DE d0**: 0 off, ramps to 145 when armed, 104 while the heater's first 60 s, 145 again, 104 → 0 (10 s) after cancel | 3 cycles, 2 sessions | H (meaning I) |
| Precond state mirror | can1 0x4DE d6 = 0x4E2 d7 (06/19) | every change | C |
| Coolant temperature 1 (heater side?) | can1 **0x4DE d1** = can1 **0x598 d6**, °C raw (no offset) [`BT_INLET` candidate] | 13 → 22 °C while heating, falls after | H |
| Coolant / battery-inlet temperature 2 | can1 **0x4DE d2** = can1 **0x595 d0**, °C raw | lags d1 by a few s; 14 → 21 °C | H |
| Battery module min / max | can1 **0x5D6 d4 / d5**, °C raw [`BT_MIN` / `BT_MAX`] | 12/12 → 13 at heater + 79 s → 14 at hh:mm:ss (52 s after the heater went off, coolant still warmer than the cells); +2 °C for ~87 Wh is what a ~50 kWh pack should do; S2 12/12 → 12/13 | I |
| Battery heater power | can1 **0x598 d3** ×100 W (= can0 0x57E d6, 10× faster source) [`BT_HEATER`] | 27–28 while heating, 0 otherwise | C |
| Pack current | can1 **0x595 d4-d5** int16 LE ×0.1 A, + = discharge | idle 0.9–1.8 A, heater +8.6 A | I |
| Pack voltage | can1 **0x595 d6-d7** u16 LE ×0.1 V | 313.4 V (SoC 49.5 %), 330.3 V in S2 (SoC 67 %); sags 1.2 V under the heater | I |
| Pack power | 0x595 V × I [`BATT_KW`] | 0.4 kW idle → 3.3 kW heating (= heater 2.7 kW + idle) — consistent | I |
| Energy-like counter | can0 0x55D d1 = can1 0x598 d4: −25 per step (141, 111, 86, 61, 36) | changes with SoC | U |

## 6. Open
- Why START #2 did not arm (§2) — the two tests above.
- Does connector **AC (1)** or **none (0)** arm the car at all? Only DC (2) has been tested by hand; the real nav's connector is unknown
  (§ answers in `PRECONDITIONING.md` §8c).
- Does the BMS use km/min at all (start delay, heater power)? 25/18 and 8/8 behaved identically. A live countdown (CANService change
  proposed in `PRECONDITIONING.md` §8c) would let us test a real approach.
- Which on-screen pop-up the maintainer saw (ours = "armed" at +7.6 s, or the car's at +67.7 s).
