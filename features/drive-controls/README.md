# Drive controls: regen level, i-PEDAL, paddles, drive mode (Inster, 2D, fw 260128)

Status: 📐 **analysis only** (night, drive-controls agent). Nothing was sent; no module code was changed.
Question (the maintainer): can we see the regen level, drive mode, i-PEDAL and the paddle presses themselves, and could we send them?

**Short answer.**
- **Regen level and i-PEDAL: found.** can1 **0x202 byte 2, high nibble**. It shows levels 1–3, i-PEDAL (4) and 0xF while
  Smart Cruise is on. This comes from the drive data, not from a vendor table. Confidence medium-high.
- **Drive mode: found, vendor-exact.** can0 **0x15D byte 7, high nibble** (the current mode) and can0 **0x05B byte 0** (a change
  event). Both decodes come from AppSetup's own 2D decoder. The value meanings come from AppSetup's QML: 0 Normal, 1 Sport, 2 Eco, 8 Eco+.
  The cluster's copy is can1 0x50C CLU13 `CF_Clu_DrivingModeSwi`.
- **Regen torque and power: found.** can1 **0x201** carries motor torque (×0.1, signed). 0x524 already gives motor kW.
- **The paddle presses themselves: not visible** on any bus the head unit receives. We only see their result, the level
  stepping. Short and long presses can be told apart only by how the level changes.
- **Sending: not feasible, and not recommended.** These are drive-control inputs that the VCU and cluster own. Their frames
  carry checksums and counters, and the paddle frame is not even visible to us. See §4. **Any transmit would need a new,
  explicit approval from the maintainer. My recommendation is no.**

Data used (all receive-only, `<private recordings>`): `<recording>/NET_boot3_up5s` (evening drive, 63 min),
`<recording>/NET_<time>`, `<recording>/NET_boot1_up5s`, `<recording>/NET_up5s`, `<recording>/NET_<time>`.
Scripts: `dev/tmp/drive_an/` (`drive_controls.py` prints the timeline below for any `can_all.log`).

---

## 1. Candidates

| What | Bus / ID / bits | Decode | Evidence | Confidence |
|---|---|---|---|---|
| **Regen level / i-PEDAL** | can1 **0x202 B2 bits 4-7** (10 Hz, VCU family 0x200-0x202) | 1, 2, 3 = level 1-3 · **4 = i-PEDAL** · 0xF = Smart Cruise on (engaged or standby), or before READY · 0 = level 0 (assumed; never seen) | (a) Lift-off motor torque (pedal 0, no brake, by level): level 1 ≈ −20…−30 Nm, level 3 ≈ −60…−80 Nm, 4 ≈ −80…−120 Nm, all in the same speed band. (b) **Most stops at value 4 needed no brake**: 6 of 9 stops in g3 + g/174319 had 0 or 1 brake samples (of 60) in the 6 s before standstill. At levels 1 and 3, all 25 of 25 stops had ≥ 16 brake samples. That is one-pedal behaviour, i.e. i-PEDAL. (c) Three times the value stepped **1→2→3→4 at 200 ms steps** (g3 427.4-427.8 s, c/up5s 723.6-724.1 s) or **3→4** (g/174319 435.7 s). That matches **holding the left paddle**, and kW went −5 → −16 kW over the same 0.6 s. (d) 0xF on and off with Smart Cruise to within 0.3 s (g3: 718.6/1058.5/1110.2/1232.3 against the SCC engage/cancel at 718.6/1058.3/1110.1/1232.2). (e) The value survives READY cycles, but i-PEDAL falls back to 3 (g3 1449 s; the next drive starts at 3). (f) Engaging Snow mode set it 3→1 (boot1 164.2 s). | **Med-High** for "regen state". **Med** for the exact mapping (no level 0 seen; 4 = i-PEDAL is inferred from the one-pedal stops). The labelled test (§3) settles it. |
| Regen / standstill flags | can1 0x592 B7 bits 0-5 | 0x04 standstill, 0x08 driving, 0x18 light regen (≈ −3 kW), 0x1A strong regen (≈ −12 kW; bit 1 = brake-lamp request?), 0x06 / 0x05 at standstill | Means per state over two drives (kW, speed, torque) | Low |
| **Drive mode (current)** | can0 **0x15D B7 bits 4-7** (GW_HU_PE_00, sent on change) | **0 Normal, 1 Sport, 2 Eco, 8 Eco+**, 0xF invalid (before READY) | **Vendor-exact**: AppSetup 260128 `QCANControllerListener::onCAN_data_received2D` (Ghidra `FUN_00672f90`, file 0x572f90). The ID 0x15D branch uses table file 0x9f70e0; entry 12 = {byte 7, bit 4, len 4} → `signalDrivingModeState_New` (moc index 315, emitter file 0x88e8e0). Value names from `qml_eco3.0/usm/DrivingModeEV/Q_AppSettingImgMsgDriveModeEVLevel_2.qml:160-180` (`modelUsm.driveModeState`: 0 Normal / Comfort, 1 Sport, 2 Eco, 8 Eco+). On-car: every drive powers up at 0. In g3 and boot1 one press ≈ 5 s after READY → 1 (the maintainer picks Sport). In boot1, three quick presses gave 2 → 0 → 1. | **High** (position). **Med-High** (names: vendor enum, matching how it behaves) |
| Drive-mode change event | can0 **0x05B B0** (event: one frame per change, then 0x0F) | low nibble = new mode (same enum, `DriveModeState_New_Change`), high nibble = terrain/Snow (`TerrainModeStatusChange`) | Vendor-exact twice: AppSetup table file 0x9f88c0 entries 0 = {0,0,4} and 1 = {0,4,4}. AppHomeScreen `FUN_00a2fe60` decodes 0x5B the same way, `& 0xF` (`tmp/ghidra_work/out/can2/fn_00a2fe60.c:4938`). On-car: 0x01 at each Sport press, 0x02/0x00/0x01 at boot1 169.7-170.2 s, **0x17 at boot1 163.9 s = Snow** (terrain 1; mode nibble 7 = "terrain mode active"?) | **High** (position), Med (Snow) |
| Drive-mode switch (cluster → vehicle) | can1 **0x50C** CLU13 B2 bits 0-1 | `CF_Clu_DrivingModeSwi` (opendbc `hyundai_can.dbc`). On-car: Normal 0, Sport 1, Eco **3**. B2 = 0x45 while in Snow (bits 2 and 6 extra) | Tracks 0x15D on every change in boot1/g3. It is the input the VCU/ESC/MDPS act on (DBC receivers: DATC, ECS, EMS, ESC, IAP, MDPS, TCU) | High (field), Med (Snow bits) |
| Terrain / Snow (current) | can0 0x15D B1 bits 1-3 | `TerrainModeStatus` (AppSetup table entry 6 = {1,1,3}) | Vendor-exact position. No 0x15D frame arrived during the 6 s of Snow, so it has not been seen non-zero | Med |
| **Motor torque (incl. regen)** | can1 **0x201 B3B4** (signed LE ×0.1, "Nm") | negative = regen | kW / (torque × km/h) = 0.0086 ± 3 % over 2889 moving samples, so torque × motor speed = power. Reached −120 in i-PEDAL stops | **High** (it is torque; the unit scale is assumed) |
| Regen torque field | can1 0x201 B1B2 (signed ×0.1) | 0 when driving, = B3B4 when regenerating (request or limit) | Same ratio, 0.0082 | Med |
| Motor power | can1 0x524 B6B7 /64 kW (already in `candb_ours.tsv`) | − = regen | Known | High |
| Accelerator pedal | can1 0x200 B4 (= B7) | 0 with the foot off, ~0x70 at full load | Mean kW rises with the value. In i-PEDAL, regen also happens with the pedal partly pressed, as expected | Low-Med |
| Driver braking | can1 0x394 TCS13 B6 bit 7 (`DriverBraking`) | 1 = brake pedal | opendbc position; set at every non-i-PEDAL stop | Med |
| Per-mode regen setting (USM) | can0 0x1AB B4 bits 2-3 / 4-5 / 6-7 = Sport / Normal / Eco | `CF_Vcu_RegenLevel_*` (AppSetup table 0x9f7d80) | Vendor-exact, but always 3/3/3 on-car (0xFC). It is the "default regen per drive mode" setting, not the live level, and probably unsupported on the Inster | High (position), not useful |
| Paddle "manual shifting" setting | can0 0x12D B1 bits 4-5 | `CF_Vcu_ActivePddlRValue` → `setUsmPaddleShiftMode` (AppSetup table 0x9f7820 entry 13) | Vendor-exact. Always 2. A settings value, not presses | High (position), not useful |
| **Paddle presses (left/right, short/long)** | — | **not found** | No bit on can0 or can1 changes with the presses apart from the 0x202 level itself. A bit-edge search around all 5 level changes in 4 recordings found only 0x202 B2 and its checksum. Cruise buttons are not visible either: CLU11 0x4F1 `CruiseSwState` is a constant 7. The steering-wheel switch traffic is consumed by MICOM or the cluster and is **not mirrored** to the head unit | — |
| Smart / auto regen | — | not seen | No 2D vendor decoder has SmartRegen (only the 3D decoders do). No state other than 1-4 and F appeared | Unknown (the test asks about it) |

**What the HU vendor code decodes.** Neither AppHomeScreen nor AppSetup reads the live regen level on 2D.
AppHomeScreen's `signal_VCU_RegenLvl_*` and `SmartRegen_*` are only in the 3DHigh decoder (`fn_00a42dc0.c`, CAN-FD cars).
AppSetup's `CF_Vcu_RegenLevel_*` is the per-mode setting above. So 0x202 B2 is **our own decode from the data**, not a vendor table.

**What can be shown (read-only, no new risk).** A Drive page or AW widget could show the drive mode (0x15D, plus 0x05B for
instant updates), the regen level / i-PEDAL / SCC-auto (0x202), live motor torque and kW (0x201/0x524), and a regen-power
graph. A paddle "press" can only be shown as "level changed ↑/↓". Proposed `candb_ours.tsv` lines (battery-data owns that
file): see the final report.

## 2. Timeline excerpts (from `drive_controls.py`)
```
boot1  27.5 DMODE 0 Normal (power-up)   32.8 DMEVT 01 → DMODE 1 Sport, CLU13 Swi 1
       28.4 REGEN 3                     163.9 DMEVT 17 (Snow) → CLU13 B2 0x45, REGEN 3→1 at 164.2
       169.7-170.2 DMEVT 02,00,01 → DMODE 2 (Eco) → 0 (Normal) → 1 (Sport); CLU13 Swi 3 → 0 → 1
g3      0.0 REGEN 1  15.8 DMODE 0  62.1 → Sport   427.4/427.6/427.8 REGEN 2/3/4 (left paddle held)
      718.6 REGEN F (SCC on) … 1058.5 REGEN 4 (SCC off) … 1449.1 REGEN 3 (stopped; i-PEDAL dropped)
```

## 3. Labelled test for the next recording (parked, about 6 minutes)

**Where/how:** a quiet, level car park, alone in the car, **parked with the EPB on** the whole time; the foot stays
**firmly on the brake** whenever the gear is D. Normal stick plug, so recording is running (`can_all.log`). Nothing is transmitted.
Keep a phone stopwatch, or just keep the gaps, and say aloud or note what the cluster shows after each step.
**Sync markers** = toggle the climate **Driver-only** button ON then OFF, about 2 s apart (0x132, already decoded). Do it at
the start and between sections, so each section can be found in the log without clocks.

| # | Gear / state | Action (5 s between actions unless stated) | Note down |
|---|---|---|---|
| 0 | READY, **P**, EPB on | MARKER (driver-only on → off) | — |
| A1 | P | Press **DRIVE MODE** once, 4 times in all (a full cycle back to where you started) | the mode shown after each press |
| A2 | P | **Hold** DRIVE MODE ~2 s (Snow, if this car does that); wait 5 s; press once to leave | what the cluster shows; does the regen level shown change? |
| A3 | P | Set the mode you normally use. MARKER | — |
| B0 | **D**, foot hard on brake, EPB on | (check that paddles change the level on the cluster while stopped. If they don't, skip B and say so) | — |
| B1 | D + brake | **Right** paddle short ×4 (to the lowest level) | level after each press (does it reach 0?) |
| B2 | D + brake | **Left** paddle short ×3 (up to level 3) | level after each press |
| B3 | D + brake | **Hold left** paddle ~1 s, release | i-PEDAL shown? |
| B4 | D + brake | **Right** paddle short ×1 | what leaving i-PEDAL goes to |
| B5 | D + brake | **Hold right** paddle ~1-2 s, release | anything "Auto"/"Smart" shown? |
| B6 | D + brake | Right/left short presses back to your normal level. MARKER | — |
| C | **P**, EPB on | Switch the car off and on again (READY), wait 10 s, MARKER | level and mode after the restart |

Optional (only if the maintainer is happy; not needed for the state signals): an empty car park at ≤ 20 km/h, lift off once in level 0 and
once in level 3, to fix the torque-per-level calibration. Then read the stick and run
`python3 -I dev/tmp/drive_an/drive_controls.py <NET_…>/can_all.log`. Each of the notes above should show up as one
REGEN/DMODE/DMEVT line. A paddle press that does not change the level (e.g. right paddle at level 0) leaves nothing,
which confirms that the raw press is not on our buses.

## 4. "Can we send them?" — feasibility and safety (assessment only; nothing was sent or tried)

**Who owns each signal, and where it lives**
| Signal | Producer → consumer | Bus | Integrity |
|---|---|---|---|
| Paddle press | steering-wheel switches → clock spring → (cluster/IBU or straight to VCU; **not determined**) → VCU | Not visible to the HU at all. Probably C-/P-CAN or hard-wired, behind MICOM/CGW filtering | unknown |
| Regen level / i-PEDAL (0x202) | **VCU output** (the result of the paddle input) → cluster | C/P-CAN, mirrored to HU can1 by MICOM at 10 Hz | B0 rolling bits + B7 high nibble follow the data (counter/checksum) |
| Drive-mode switch (CLU13 0x50C) | cluster (reads the DRIVE MODE button) → VCU, ESC, MDPS, DATC… | C-CAN, mirrored to can1 | `CF_Clu_AliveCnt2` (B7 high nibble, 16 values seen) |
| Drive-mode state (0x15D, 0x05B) | CGW/VCU → HU (M-CAN status for the HU's own display) | M-CAN (can0) | none, but it is a **status for the HU**; nothing acts on it |

**Can the head unit reach those buses?** The only path is MICOM D-Bus (`features/can-tx/MICOM-WRITE-REFERENCE.md` §1):
`SetCANMicomRecv` (M-CAN), `SetBCANMicomRecv` (B-CAN), `SetCCANMicomRecv` (C-CAN, which the vendor uses only for TMU remote
climate). micommanager's `binary_list` only checks the *caller's name* (our `CANService` passes). It does **not** check the CAN ID.
Whether the **MICOM firmware** filters IDs per bus is **unknown** (§9 Q1; MICOM firmware not analysed). So C-CAN may be
reachable, but it is not proven.

**Why it is not worth doing, apart from rules:**
1. **Paddles:** we don't know the frame (it isn't on our buses), so there is nothing to imitate.
2. **Regen level / i-PEDAL:** 0x202 is the VCU *reporting* its state. Sending it would not change regen. The VCU decides and
   keeps sending its own 0x202 at 100 ms, so a spoof would collide with it. At best the cluster would flicker or show a wrong
   level (wrong information about how hard the car brakes when you lift off). At worst it would trigger counter/checksum
   faults and DTCs.
3. **Drive mode via CLU13 0x50C:** this is the one input frame we can see. But CLU13 also carries DTE, consumption, the
   LDWS/LKAS switch and SWL status to ESC/MDPS/SCC. A spoof would fight the real cluster frame every 100 ms, would need
   the right alive counter, and would push a torque-map / steering-weight / ESC mode change from outside the owning ECU.
   **That is a safety-relevant input to the powertrain and chassis.** A mismatch could make the VCU/ESC log faults or go
   into limp mode.
4. **While driving, any of these** could change deceleration on lift-off (regen) or the torque response without the
   driver asking. That conflicts with the real switch module and can surprise the driver or a following car.
5. The current TX approval (AGENTS.md) explicitly forbids anything outside the nav/precond/cluster-test IDs. These are
   none of them.

**Verdict:** **not feasible in a safe or meaningful way, and outside the approved TX scope.** Any attempt would need a
**new, explicit approval from the maintainer**. My recommendation is **not to pursue sending at all**. Build the read-only display
instead (drive mode, regen level / i-PEDAL / SCC-auto, regen torque and kW). If a "set" feature is ever wanted, the only
reasonable route is the vendor's own HU settings path: the per-drive-mode default regen setting (0x1AB family / AppSetup
USM). That would be parked-only and settings-level, like changing a menu option. It would still need its own RE, a
receive-only recording of the vendor doing it, and approval. On the Inster that setting reads 3/3/3 (probably unsupported).

## 5. Method notes / reproducibility
- AppSetup decoder: Ghidra headless on a **copy** of `tmp/ghidra_navi/proj/setup` → `tmp/ghidra_drive/out/n_572f90.c`
  (`DecompFile.java 572f90`). Signal names came from AppSetup's moc string table (`QCANControllerListener` at file 0xad9140)
  plus the emitter index (`mov $idx,%edx` before `QMetaObject::activate`). The mapping is in
  `dev/tmp/drive_an/appsetup_emitters.json` / `appsetup_moc_strings.json`. Table reads (12-byte {byte, bit, len} entries;
  case k uses entry k for 0x12D/0x5B, entry k−1 for 0x1AB/0x15D) were checked against the disassembly (`0x5782cc`, `0x578705`).
- Data: `inv.py` (per-ID inventory), `trans.py` (fields with few transitions), `corr.py` / `bitev.py` (bit edges near
  events), `series.py` + `lib.py` (10 Hz merged series; lift-off and stop analyses inline in this README's numbers).
