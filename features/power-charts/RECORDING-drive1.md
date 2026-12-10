# On-car recording — drive, preconditioning, nav cancel, AA, hub glitches

Source: stick returned hh:mm, archived at `<private recordings>` (112 MB). Two plug sessions:

| Session | Folder | Wall clock | Length | What happened (from logs + the maintainer) |
|---|---|---|---|---|
| S1 | `NET_<time>/` | hh:mm:ss – hh:mm | 1827 s | parked; taps 51/52 (cluster TX test, hh:mm), 85 (hh:mm), 77 (hh:mm, again hh:mm — never finished); **drive hh:mm–hh:mm** (2.9 km, max 66 km/h) |
| S2 | `NET_up5s/` (clock not set at boot; renamed scheme now prevents reuse) | hh:mm:ss – hh:mm | 884 s | short drive (1.3 km), parked; **nav to a fast charger → preconditioning armed → heating 3 kW → nav cancelled** |

Recording format and rate: `can_all.log` lines `<t_ms> canN <ID> <dlc> <bytes>`, epoch of t=0 in the header line.
S1 start epoch 1796733966, S2 1796735873. Measured 46–50 MB/h (`canrx.log`), as predicted. can2 carried 0 frames.

Confidence tags: **C** = confirmed on this recording, **H** = high (consistent, one event), **I** = inferred, **U** = unknown.

---

## 1. How to re-run this analysis (tooling added today)

`ndg_canrx --timeline <can_all.log> <step_ms>` (host only, same decoder as on the car, no sockets) prints one TSV row per
step with every decoded field; a value older than 3 s is printed with a trailing `~` (= "no new frame", see §3).

```sh
gcc -O2 -o /tmp/ndg_canrx_host dev/tooling/modules/can-rx/ndg_canrx.c
/tmp/ndg_canrx_host --timeline <private recordings> 1000 > /tmp/tl2.tsv
```
Value-change listing for a few IDs (what §4 was built from):
```sh
grep -E " (can1 (4E2|599|4DD)|can0 (55E|57E|0BF)) " NET_up5s/can_all.log |
  awk '{k=$2" "$3; v=""; for(i=5;i<=NF;i++) v=v" "$i; if (last[k]!=v) {printf "%8.1f %s %s%s\n",$1/1000,$2,$3,v; last[k]=v}}'
```
Wall clock = header epoch + t. (Host awk is fine; it is only the car's busybox awk that crashes on `-v`/`printf`.)

---

## 2. Why the hub pages were glitchy/slow/frozen (root causes, all fixed)

| Symptom (the maintainer) | Root cause (evidence) | Fix |
|---|---|---|
| S1: values frozen for the whole drive, "on for a sec then gone" | The runner executed tapped scripts **in its own loop**. `77` tapped at hh:mm:ss ran until unplug (`runner.log` has no `done:` line); the drive was hh:mm–hh:mm → `/tmp/.ndg_ui.json` was never rewritten during the drive | Taps now run in the **background** (`/tmp/.ndg_runs/<s>.pid/.rc`), several at once; a repeat tap on a running script is logged + ignored. New JSON key `RUNNING` |
| S1: "Speed/chassis: wheel speeds there, displayed speed never" | Wheel speeds come straight from `/tmp/.ndg_canall.json` (fast path); displayed speed went through the runner (frozen, above). The car had not moved before the freeze, so `SPD` was never set | Pages now read `/tmp/.ndg_can.json` **directly** every 500 ms (`NdgHub.c`), runner only as fallback |
| S2: "more shown but not updating fast" | Runner loop cost: 3 D-Bus getters with 2 s timeouts **every** loop + ~45 `cj` calls each spawning `printf|sed|head` (~150 processes/loop) | D-Bus only when CAN lacks SoC (and every 5th loop); one `sed` pass per loop (`can_vars`) |
| "Climate powers / energy counters frozen", "missing fields" | **can0 is change-driven**: MICOM only forwards a 2D frame when its payload changes. Parked: 0x57D (kW) max gap **1224 s**, 0x55D (SoC) 393 s, 0x57E 1465 s, 0x56B 360 s. Not a fault: the value did not change. The UI made it look dead | Rows now say `· unchanged N s/min` (from the listener's `<K>_AGE`) instead of looking stuck; 10 Hz can1 sources preferred where one exists (speed now defaults to can1 0x4F1) |
| Battery heater 310 W vs car 3.00 kW | ×10 scale | ×100 (§5) |

Per-ID rates measured over S1 (1827 s):

| bus | ID | rate | max gap | note |
|---|---|---|---|---|
| can1 | 0x4F1, 0x386, 0x394, 0x490, 0x130, 0x50C | 10.0/s | 0.3 s | resampled I/C-CAN mirror |
| can1 | 0x5F5 | 9.6/s | 0.3 s | A/C power |
| can1 | 0x5F6 | 3.0/s | 38 s | PTC power |
| can0 | 0x56A | 2.9/s | 4.6 s | LDC/A/C/DTE (changes often) |
| can0 | 0x56B | 1.4/s | 360 s | PTC |
| can0 | 0x56E, 0x57D | 0.37/s | 4.8 s / 1224 s | speed+odo / kW — on change |
| can0 | 0x56F | 0.34/s | 47 s | energy counters |
| can0 | 0x55D / 0x55E / 0x57E / 0x135 | ≤ 0.02/s | 393–1746 s | SoC / charge+precond / heater / chiller |
| can1 | 0x594, 0x5B0 | 0.01–0.02/s | 16–393 s | BMS SoC, odometer |

**Speed cross-check (C):** can1 0x4F1 (`SPD1`) vs can0 0x56E (`SPD`), fresh samples only: mean |Δ| = 0.31 km/h (S1), 0.39 (S2);
max 66.0 vs 65.5 km/h. → can1 0x4F1 is the displayed speed at 10 Hz. Default `SPD_SRC` is now `can1` (falls back to can0 after 3 s).

---

## 3. Drive facts (C)

| | S1 drive (1560–1827 s) | S2 |
|---|---|---|
| distance (odo 0x56E) | 39522.5 → 39525.4 km | 39526.0 → 39527.3 km |
| max speed | 66 km/h | 43 km/h |
| kW range (0x57D) | **+33 / −43** | +24 / −17 |
| SoC display (0x55D) / BMS (can1 0x594) | 69.5 → 68.0 / 69.0 → 67.5 | 68.0 → 67.5 / 67.5 → 67.0 |

- **kW sign (C):** positive = drawing, negative = regen. Peak regen −43 kW at the end of S1.
- **Energy counters reset at ignition-on, not at HU boot (C):** S1 starts EMOT 0 / ECLIM 9 Wh; S2 (HU rebooted, car stayed on)
  continues at EMOT 524 / ECLIM 428. So they are exactly the car's "since ignition on" figures (Energy information screen).
- Gear (0x1AD) and can0 wheel speeds (0x130) never appeared on can0 in either session → `GEAR`/`W*` stay blank from the
  2D decoder; the Speed page's wheel speeds come from can1 0x386 via the explorer DB.

### 3.1 Chassis signals on can1 (drive-confirmed)
| Signal | ID / decode | Evidence |
|---|---|---|
| Steering-wheel angle | can1 **0x2B0** SAS11 `SAS_Angle` = int16 LE d0-d1 × 0.1 °, **+ = left** | corr **0.94** with yaw over the drive; range −460…+463° (lock to lock ≈ 2.6 turns) |
| Yaw rate | can1 **0x220** ESP12 `YAW_RATE` = (u>>40)&0x1FFF × 0.01 − 40.95 °/s, + = left | same sign as steering |
| Lateral accel | 0x220 `LAT_ACCEL` = u&0x7FF × 0.01 − 10.23 m/s² | +3.3 m/s² in the 174° left turn (sign: + = left, I) |
| Wheel speeds FL/FR/RL/RR | can1 **0x386** WHL_SPD11, 4 × 14 bit × 0.03125 km/h | all four = road speed; cluster (0x4F1) reads ~4 % higher (normal speedo over-read); outer (right) wheels +2 km/h in the left turn |
The old Speed-page yaw/accel rows pointed at can1 0x130/0x140 (YRS11/12); on the Inster can1 0x130 is unrelated → now 0x220.
The Speed page draws these live (top-down car, front wheels turned by steering ÷ 15 (ratio assumed), rotating steering wheel).

---

## 4. Preconditioning: one complete cycle (S2) — the car side, decoded

Timeline (S2, wall clock = 1796735873 + t):

| t (s) | clock | Event | Evidence |
|---|---|---|---|
| 568 | hh:mm:ss | (unrelated) 0x55E d2-d3 range-at-target estimate 0x592D → 0x58ED as SoC ticked (0x55D changed at the same ms) | `CR_Vcu_TgSocDte_QcChg` 356 → 355 km |
| **670.7** | **hh:mm:ss** | **ARMED** — route to a charger accepted | can1 **0x4E2 d7 0x06 → 0x19** |
| 671.4–673.6 | hh:mm:ss | one-off pulse | can0 **0x0BF** d0 FF → 80 → 00 (only change in 15 min) |
| **730.8** | **hh:mm:ss** | **HEATING starts** (60 s after arming) | can1 **0x4E2 d7 → 0x59**; can1 **0x599 d0 bit2 = 1**; can1 **0x4DD** d2 08→09, d6 00→10; can0 **0x55E d4 0x00 → 0x10**; can0 **0x57E d6 = 0x1F (3.1 kW)** |
| 739–788 | | heater 3.0 ↔ 3.1 kW | 0x57E d6 1E/1F toggling |
| **847.1** | hh:mm:ss | battery-care energy counter 0 → 1 (= 100 Wh) | 0x57E d7 |
| **866.3–866.5** | **hh:mm:ss** | **NAV CANCELLED → everything off within 0.2 s** | 0x4DD back; 0x4E2 d7 0x59 → **0x19** → **0x06**; 0x599 bit2 → 0; 0x55E d4 → 0x00; 0x57E d6 → 0 |

Mode stayed **ON** throughout (0x55E d1 & 3 = 2), i.e. the "Battery conditioning" setting was enabled the whole time.

### 4.1 Signal table (2D / Inster) — new or now confirmed

| Signal | Bus ID | Bits | Values | Conf |
|---|---|---|---|---|
| Preconditioning state byte | can1 **0x4E2** | d7 | 0x06 idle · **0x19 armed** · **0x59 heating** (bit 6 = heating, bits 3-4 = requested). 0x07 seen in S1 hh:mm:ss–hh:mm:ss (meaning U) | H (1 cycle) |
| Battery heating active | can1 **0x599** | d0 bit 2 | 1 exactly while heating | H |
| Conditioning indicator (`EVBattCondIndSta`) | can0 0x55E | d4 bits 4-5 | 1 while heating | C (was I) |
| Battery heater power | can0 0x57E | d6 | **×100 W** (31 → 3.1 kW; car screen 3.00 kW) | C |
| Battery-care energy (`CR_BMS_HeatPwrSum_Wh`) | can0 0x57E | d7 | **×100 Wh**, since ignition (0→1 after ~98 Wh) | C |
| heater-related flags | can1 0x4DD | d2 b0, d6 b4 | set while heating | I |
| arming pulse | can0 0x0BF | d0 | FF→80→00 over 2 s at arming | I |

The listener decodes these as `PCST` (0/1/2 from 0x4E2), `PCACT` (0x599) and `PCIND` (0x55E); the Battery page heater row and
the CAN TX › Preconditioning tab show "idle / armed / HEATING". The HU's own commands (0x227 status, 0x558 km/min) are
**not mirrored** onto can0/can1 (0 frames), so the HU side can only be seen via its effects; this matches §3 of
`PRECONDITIONING.md` (they leave through MICOM `SetCANMicomRecv`).

### 4.2 What this tells us about the trigger (vs PRECONDITIONING.md)
- The car **arms within 1 s** of the HU's route event (0x4E2 → 0x19) and **starts heating ~60 s later** (§2.2 inType 4 → 0x227
  status 2; the BMS then waits — our first data point for its delay; U whether it waits for a 0x558 distance/time sample or applies a
  temperature rule).
- **Cancel is immediate** (heater off 0.1 s after 0x4E2 drops) → consistent with §2.2 inType 5 = status 0/0.
- Outside air 13 °C (0x1DF), SoC 67 %: the BMS still chose to heat at 3 kW → no "only if cold below X" gate at 13 °C (I).

### 4.3 Open (needs another recording)
- What 0x4E2 d7 = **0x07** means (S1, hh:mm:ss–hh:mm:ss, ~10 min). the maintainer: did you set or change a route then? A route to a
  non-charger destination would fit "bit 0 = route active".
- The BMS start delay — repeat with a longer route and a colder battery.
- 0x0BF and 0x4DD meanings.

---

## 5. Energy counters = the car's "Energy information" screen (C)

| Car screen row | Our key | Source | Scale |
|---|---|---|---|
| Driving | `EMOT` | can0 0x56F d0-d1 (`CR_Mcu_Mot_Power_Wh`) | Wh |
| (regen recovered, not on the car screen) | `EGEN` | 0x56F d2-d3 | Wh |
| Climate | `ECLIM` | 0x56F d4-d5 (`CR_Datc_ClimatePowSum_Wh`) | Wh — check: 720→1500 s +155 Wh vs PTC+A/C ≈ 700 W × 780 s = 152 Wh |
| Electronics | `ELDC` | 0x56F d6 (`CR_LDC_LoadPwrSum`) | **×10 Wh** — check: +50 Wh vs ~250 W × 780 s = 54 Wh |
| Battery care | `EHEAT` | 0x57E d7 (`CR_BMS_HeatPwrSum_Wh`) | **×100 Wh** — check: 0→1 after 98 Wh |

All reset at ignition-on (§3). The Battery page's "Energy since ignition" card shows the four car categories with the same
% share as the car's screen.

---

## 6. Cluster "nav event"
- The HU → cluster turn-by-turn/text frames are **not mirrored** to can0/can1 (like 0x227/0x558), so the cluster nav event
  is not visible in `can_all.log`.
- Candidate seen instead: can0 **0x1D5 d7** counts down by 1 per ~km driven (09 → 04 over ~5 km, across both sessions, only
  while moving). **Hypothesis (I):** remaining km to the nav destination. Test: start a route of known length and watch it.
- The CAN TX test (51/52, hh:mm) behaved exactly as designed — every interlock passed, MICOM accepted every call (D-Bus
  method_return), no refusals — and the Inster cluster ignored 0x4E8/0x4CC, as expected (those are Ioniq 5 frames).

---

## 7. Wireless Android Auto — how far it got, and why it stopped (fixed)

Timeline (`RESULT_76-…130128`):

| time | event |
|---|---|
| hh:mm:ss | native helper injected into AppProjection, landmarks validated |
| hh:mm:ss | 5 GHz AP `InsterAA` ch149 up, DHCP server up, firewall :5288 from the AP subnet |
| hh:mm:ss.s | phone opens AA RFCOMM (SPP) → native exchange starts |
| hh:mm:ss.s | HU → phone VersionRequest **+ our supported channel 5745 MHz** |
| hh:mm:ss.s | phone → HU VersionResponse **status 0** (natively — the −8 fix works) |
| hh:mm:ss.s | factory `TcpServer` **listening on :5288** |
| **hh:mm:ss.s** | **phone closes RFCOMM** (normal AA: it switches to Wi-Fi) → **our bridge called `cmd_stop()` → :5288 closed** |
| hh:mm:ss–hh:mm:ss | phone retries RFCOMM every second → `spp.sock` gone ("native 'start' not armed?") |
| hh:mm:ss–hh:mm:ss | phone joins `InsterAA`, DHCP ACK 10.10.0.43, DNS/connectivity checks (`wlan_capture.pcap`) — never a SYN to :5288 (nothing listening, BT side dead) |
| hh:mm:ss | module timeout, teardown |

**Fix (built, `ndg_aa_native.so` sha 5837841…):** the bridge now **holds** the session (PTY + :5288) when Bluetooth closes,
for `AA_HOLD_S` (180 s); keeps accepting new SPP connections (fresh native exchange if the phone has no TCP session yet);
logs **every** WPP frame with its type name (WifiStartRequest / WifiInfoResponse / WifiStartResponse …) so the next run shows
the full handshake; `76` waits 300 s and reports the new markers (`HOLDING the session`, `AP-STA-CONNECTED`, `sending ACK`).

**85 (EV range in Maps):** loaded and hooked fine (5/5) but never exercised (no AA session). Two bugs fixed: its staging check
used `awk -v` (crashes on the car's busybox), and its SoC read used the wrong D-Bus interface (`…appphev` →
`…appphev.phevinterface`). The shim now reads SoC from `/tmp/.ndg_can.json` first (cluster SoC, 0.5 %), D-Bus second.
Note: a shim already loaded in AppProjection keeps its old code until an ignition cycle.

---

## 8. Other fixes from this log pass
- Session folders are never reused: clockless boots are `NET_boot<N>_up<s>s`, a clashing timestamp gets `_2`, `_3` …
- `awk -v` removed from 76/85 staging and from `payload.sh`'s Wi-Fi gateway lookup (same crash class as).
- Electronics/Battery-care counters are no longer marked provisional.
