# N Mode, active sound, "e-shift": what is in the Inster's head-unit firmware (RE)

Status: 📐 **analysis** + 🧪 **POC built: [`tooling/modules/n-sound`](../../tooling/modules/n-sound/README.md)** (the §5b virtual engine, hub page DRIVE › N Sound; host-tested, not yet heard on the car). The analysis below is unchanged: Nothing was sent on CAN and nothing was run on the car. One VM experiment was cut short (§6).
Firmware: shared Gen5W 260128 rootfs `firmwares/ioniq5_firmwares_output/extracted/rootfs/` (all paths below are relative to it).
Ghidra: AppHomeScreen project copied to `dev/tmp/nmode/ghidra/proj/ahs` (from `tmp/ghidra_work/proj1`). Decompiles are in `dev/tmp/nmode/ghidra/out/*.c`.
Addresses are Ghidra addresses (file = −0x100000).

## TL;DR
- **"N Mode" in this firmware is the ICE N-car performance UI** (i20 N / i30 N / Kona N / Elantra N class), not the Ioniq 5 N.
  The code is all present and complete: 212 QML files plus an Assistant-Window widget plugin. It shows gauges (oil temp, coolant, turbo boost,
  torque, power, throttle, brake pressure), a G-force plot, a lap timer, a 0-100 timer, a shift light and the "N custom mode"
  settings (engine, ESC, steering, suspension, exhaust sound, rev matching, N Power Shift, N Track Sense Shift, launch control).
  It reads **engine and transmission CAN signals** (EMS/TCU: `N` = engine rpm, `TQI`, `CR_Ems_BstPre`, `CR_Ems_EngOilTemp`,
  `CF_Tcu_TarGr`, `Cf_Tcu_NAdptShft_FB`, `SHIFT_IND_*`). The Inster has none of these.
- **There is no "N e-shift", "N Active Sound+", "N Grin" or virtual-gear code anywhere** in the 260128 image. Those are Ioniq 5 N
  features, and that car runs a different head unit (ccNC). The 260128 image has none of their strings.
- **The head unit does not generate any engine sound.** There are no engine samples (the only audio files are ringtones,
  Sound of Nature, bells and ALSA test sounds). Every "sound" feature is a settings UI that sends USM values to an external ECU:
  - **ASD / ESE** (ICE N): the external **AMP**. Its support flag is `AMP_SupportASDMode`. Options are Sporty / High Performance / Rally / TCR / Personal, with Bass/Throat/Whine.
  - **E-ASD** (EV "Active Sound Design": E-Motor, S-Engine, Futuristic, Cyber, Dynamic, Stylish, Custom, plus accel response and master volume):
    an external **ADP** audio processor. Its support flag is `ADP_SupportActiveSound`, and `adp_fw_updater` flashes it over CAN-TP.
  - **VESS** (exterior pedestrian sound): its own ECU. `vess_fw_updater*`, `VESS_VolLevel_RValue`.
- **Gating on the Inster** is a single micom option bit: **"HighPerformanceCar" = bit 3 of byte 0x21 of the `MICOM_STATUS_MESSAGE`
  SysV shared memory** (boot info from AppLauncher). In the VM (Inster micom sim) it is 0. AppHomeScreen logs
  `HighPerformanceCar 0` → `setNModeVariantFlg false`.
- **Recommended POC: a head-unit "virtual engine" sound** made from data we already decode (speed / motor kW / torque / regen level).
  Synthesise in a small RAM-only daemon and play it through ALSA's `main_mixer` dmix (the media path). The regen-level changes from the paddles become "gear" blips.
  Sound only. It does not change driving feel. See §5.

## 1. Inventory (paths)

### UI
| What | Where |
|---|---|
| N Mode full screen (gui=1 NEW GUI only) | `app/share/AppHomeScreen/qml_new2.0/NMode/` (212 QML; `Main_Screen.qml` picks `Main_Screen_N_Mode.qml` / `_Track.qml` / `Main_Screen_Performance_Drive.qml`). It has no eco3/genesis variant. |
| N Mode split-screen / AW widget | `app/plugins/NModeAwWidget/` (`libNModeAwWidget.so`, 43 QML: turbo/torque/power/G-force/lap timer/throttle/brake/oil/coolant). AppSetup lists it as `ENUM_DISPLAY_SS_NMODE` |
| N Mode OSD icon | AppOSDManager `isSupportNMode`, `co_ic_osd_nmode.png` |
| Settings: ASD / ESE (ICE) | `app/share/AppSetup/qml_new2.0/usm/Q_AppSettingUsmActiveSoundDesign.qml`, `usm/ASD/*`, `sound/ActiveSound/Q_AppSettingASDAdvancedSettings.qml` |
| Settings: E-ASD (EV) | `usm/Q_AppSettingUsmEASD.qml`, `usm/E_ASD/*`, `sound/Q_AppSettingSoundEASD.qml`, `sound/ActiveSound/Q_AppSettingEASD*.qml` (all three GUI trees) |
| Settings: VESS level | `usm/Q_AppSettingUsmEcoVessSound.qml`, `usm/EcoDriving/Q_AppSettingEcoVessSound.qml` |
| Settings: N "Driving safety off" | `usm/DrivingAssist/Q_AppSettingDrivingSafetyOffNMode.qml` (`Nmode_DrivingSafetyOff_status`, `Nmode_FCAOff_Status`) |
| Engineering mode | `app/share/AppEngineerMode/qml/SystemConfig/AppEngineerMode_SystemConfig_N_Mode.qml`: "Force Icon Activation", "Old N mode Activation", CONF_TCU (A/T, DCT, M/T…), DRIVE_MODE_TYPE |
| Persisted data | `/rw_data/app_data/NMode/NMode.json`, `/app/data/AppHomeScreen/Nmode/` (lap DB `NmodeLapDB`) |

### Code (AppHomeScreen)
- `AppNModeModel` (Qt class). It has slots for every signal: `slotN(int)` (engine rpm), `slotTQI`, `slotTQFR`, `slotTQ_STND`, `slotTQI_ACOR`,
  `slotMUL_CODE`, `slotTEMP_ENG`, `slotCR_Ems_EngOilTemp`, `slotCR_Ems_BstPre`, `slotPV_AV_CAN` (throttle), `slotCylPres` (brake),
  `slotLAT_ACCEL2`/`LONG_ACCEL2`, `slotCANSpeedValue`, `slotAMP_CAN`, `slotMODE_PT_IND`, `slotRev_CAN2D_GW_HU_PE_02_Completed`,
  `slotTorqueData_GW_HU_PE_02`, gear display `CF_Ems_DesCurGr`/`UpTarGr`/`DownTarGr`, `CF_Tcu_TarGr*`, shift light `SHIFT_IND_*_SET_FB`,
  DCT `Cf_Tcu_Pushfeel_FB`, `Cf_Tcu_NAdptShft_FB`, `Cf_Tcu_CreepStart_FB`. Writes go out through `AppHomeScreen_NModeHandle::mmusSetUSMCANMicomRecv`
  (a USM write through MICOM, the same family as `SetUSMCANMicomRecv`).
- `AppNModeModel::init` **0x9e39d0**: `if (!AppHomeModel::nModeFlag()) log("NMode isn't supported in this Car") else { set up model }`.
- Getter **0x816c30**: `return (this->[0x40c] - 2u < 2) ? 0 : this->nModeVariantFlg[0x2ab]`. It is forced off when field 0x40c is 2 or 3 (meaning
  not identified; it is not 2/3 in the VM). It has 30 callers (menus, climate, OSD, the N test keys).
- Setter `AppHomeModel::setNModeVariantFlg` **0x804ce0**. Its only caller is `AppHomeEngine::loadBootInfoFromAppLauncher` **0x89b7a0**, which
  attaches the QSharedMemory `MICOM_STATUS_MESSAGE`, copies 0x23 bytes and logs
  `Modem, Navigation, AMP, MicType, HighPerformanceCar, DAB, ECall, RearCareMode, ClimateCanType, supportPassengerView`.
  `setNModeVariantFlg((shm[0x21] >> 3) & 1)`. The same byte holds AMP (bit 1) and supportPassengerView (bit 2). shm[3] = car type (0x55 Inster), shm[8] bit0/1 = navi/modem.
- `APP_N_MODE_TEST_ENABLE` / `_CONFIG_1/2/5` (0x8d5bb0, 0x8fb1c0) are read **only after** the variant check passes. The engineering test keys
  cannot turn N Mode on by themselves.
- `slotAMPSupportInfoNMode` 0x9f9fa0: `AskAMPSupportInfo` reply byte 0x0b == 1 → "AMP supports N sound" (enables the exhaust-sound items).
  `slotSoundSetupInfoNMode` 0x9cc4f0 reads bytes 0x24/0x26 of `AskSoundSetupInfo`.

### Sound ECUs (evidence they are external)
- `adp_fw_updater` has parsers `CParserADP_HU_PE_02`, `CParserAMP_HU_PE_07`, `CParserAMP_HU_P_01` and "ADP/AMP F/W Update result". It
  flashes an external audio processor (ADP) and amplifier (AMP) over CAN-TP.
- `vess_fw_updater*` has `CParserVESS_PE_00` and CAN-TP. AppEngineerMode shows `VESS_TuningMajor_Ver_3G` etc., which is VESS's own firmware/tuning.
- AppSetup's USM signals are `AMP_SupportASDMode`, `AMP_EngASDMasterGainState`, `AMP_ASDModeState`, `ADP_SupportActiveSound`, `ADP_eASDModeState`,
  `ADP_eASDCstVolumeState`, `ADP_eASDAPSState`, `ADP_ASDMasterVolumeState`, `VESS_VolLevel_RValue`, `VESS_ChgGuideMdLvlSt`. Each settings
  page is shown only when its ECU reports support. On an Inster without those ECUs the pages stay hidden. That is correct, because nothing would play the sound.
- On the rootfs, audio files exist only for SoundOfNature (10), ringtones, TMS bells, the ALSA test set and a few UI wavs. There are no engine samples.
  The HU has no ASD/eASD DSP code (no granular/order-synthesis strings).

## 2. How it works, in theory
**ICE N (what this firmware supports):** the ECM/TCU put rpm, torque, boost, temperatures, gear and shift-light state on CAN. The head
unit only displays them and writes the driver's N custom settings (USM) back through MICOM. The ECU/TCU apply them: rev matching, N Power
Shift (DCT torque-fill upshifts), N Track Sense Shift and launch control all run in the TCU/ECM. The sound is the AMP's **ESE** (Electronic Sound Enhancement), driven by
the same CAN data, plus a mechanical exhaust valve. The HU sets the level and profile.

**Ioniq 5 N (public knowledge, NOT in this firmware):** *N Active Sound+* runs in a dedicated sound unit with interior and exterior speakers, fed by
motor speed and torque and by the e-shift state. *N e-shift* runs in the **VCU/MCU**: on a paddle "upshift" the motor controller simulates the torque
cut and the kick of a DCT shift, applies a virtual rev limiter and simulated engine braking, and drives a virtual-rpm needle and gear display on the cluster.
The sound unit follows the same virtual rpm. The driving feel is real torque shaping in the inverter. The head unit's part is only settings
and display. On the Inster the paddles are wired to the VCU's **regen level** (drive-controls README: the result is on can1 0x202 B2, and the presses are not
visible to the HU at all). No head-unit software can make the motor do shift-style torque interruptions. That would need VCU/MCU
calibration, and spoofing VCU frames is not possible from the HU (the frames have checksums and counters, the real VCU keeps sending, and it would be
unsafe). **So "e-shift driving feedback" is out. A sound-only imitation is possible (§5b).**

## 3. Gating on the Inster
| Feature | Gate | Inster value |
|---|---|---|
| N Mode screens + menu + OSD | micom boot-info `HighPerformanceCar` (shm `MICOM_STATUS_MESSAGE` byte 0x21 bit 3) | 0. Verified in the VM log; on-car presumed 0, not read yet (see §7) |
| N exhaust-sound options | `AskAMPSupportInfo` byte 0x0b == 1 | no ESE AMP |
| ASD (ICE) settings | `AMP_SupportASDMode` CAN | absent |
| E-ASD settings | `ADP_SupportActiveSound` CAN (ADP ECU) | absent |
| VESS volume item | `isVisibleVESS` / VESS CAN | the Inster has an AVAS; the menu item depends on its CAN report |

## 4. Data the Inster already gives us (for any sound POC)
From ndg_canrx and `features/drive-controls/README.md`: speed (`SPD`, can1 0x4F1), motor kW (can1 0x524 / can0 0x57D),
**motor torque (can1 0x201 B3B4, ×0.1 Nm, signed)**, accelerator (can1 0x200 B4, low confidence), regen level / i-PEDAL (can1 0x202 B2>>4),
drive mode (can0 0x15D B7>>4). The drive-controls data gives kW/(Nm·km/h) = 0.0086, so **motor rpm ≈ 0.0086 × 9549 ≈ 82 × km/h**
(single-speed reduction): 1,200 rpm at 15 km/h and ~12,300 rpm at 150 km/h. ESC frame 0x220 (ESP12 lat/long accel, yaw) is also present on can1
(37,733 frames in `<recording>/NET_boot3_up5s`), which a G-meter could use.

## 5. POC options (ranked)
**(a) VM: show the vendor N Mode screens.** Risk: none, VM only. Method: set shm byte 0x21 bit 3 (`tools/shmpeek_tiny.c`, a libc-free static binary
that attaches the SysV segment) and restart AppHomeScreen. The same RAM-only method would work on the car (it reverts at reboot, and no file is written).
But on an Inster the screens would show **zeros or invalid values** for every engine/TCU gauge. Only speed and perhaps the G-force (from LAT/LONG_ACCEL2)
and the lap timer would be live. The flag also changes other UI (climate `isPDeN_PE` paths, OSD icon, the N widget in the split-screen list).
Worth doing as a screenshot curiosity, **not** as a car feature. The VM attempt so far: §6.

**(b) Head-unit virtual engine sound (RECOMMENDED).** Risk: low. It is audio only. It needs an on-car audio-path test first.
- Input: `/tmp/.ndg_fast.json` (100 ms; speed and kW, already published by ndg_canrx). Add torque (0x201) and regen level (0x202) to the fast feed.
  The battery-data agent owns ndg_canrx; this is a request, not done.
- Synth: a small static C daemon. Virtual rpm = speed × k (pick k for a fake "gear" so the rpm sweeps 1,500 → 6,500 → "shift" → drop, i.e. a virtual
  gearbox in software). Load = torque or kW. Generate firing-order harmonics (sum of sines at rpm/60 × {0.5, 1, 1.5, 2, 3}) plus filtered noise, with
  the amplitude and brightness following load, and crackle on overrun/regen. **Paddle "shifts":** a regen-level step up/down (0x202) triggers a
  downshift blip (rpm flare and pop) or an upshift. That is the closest honest imitation of e-shift, in sound only.
- Output: `aplay -D main_mixer -f S16_LE -r 48000 -c 2` reading a pipe (or link libasound). `etc/asound.conf`: `default`→`main_mixer`→rate→`main_48k`
  = **dmix on hw:0,2**, shared with media. It should therefore mix over radio/BT/AA media at the media volume. Unknown: whether MICOM's amp
  unmutes the SoC main channel when no media source is active. The guidance channel `noti_mixer` (dmix hw:0,7) is mixed by MICOM only while
  navigation prompts are active (`SetAudioMixingCHChange`), so it is not usable without the micom channel calls (those are outside our TX/MICOM allowlist).
- Safety: opt-in stick setting, default OFF. Cap the volume in software (e.g. −18 dBFS). Mute above a speed limit if the maintainer wants. Stop on a STOP tap or when the stick is unplugged.
  It never touches the exterior speaker (VESS/AVAS is a separate ECU and legally required; we do not and cannot drive it). No CAN TX.
- First step (5 minutes, parked): push a 2 s test tone through `aplay -D main_mixer` with the radio on, then with media paused, to learn whether it is audible.
  No code is needed for that.

**(c) Things that would need approval, or that the HU cannot do:**
- Real e-shift torque feel: VCU/MCU only. **Not possible from the HU.**
- Turning on the AMP's ESE/ASD or an ADP E-ASD: the Inster has no such ECU. Faking `ADP_SupportActiveSound` would only show settings pages that send USM
  writes to an ECU that does not exist. Not useful, and any USM write would be a new MICOM `Set*`, which is forbidden.
- Engine sound through the exterior AVAS: no. It is legally regulated, and it is a separate ECU.
- Cluster virtual rpm / gear display: would need new cluster CAN IDs. Outside the approved TX list.

## 6. VM attempt, cut short
`shmpeek 0` in the inster-ax VM (Inster micom sim) dumped `MICOM_STATUS_MESSAGE` = `00 00 08 55 05 00 00 05 12 02 …`. Byte 0x21 = 0x00, and the DLT
log has `HighPerformanceCar 0` / `setNModeVariantFlg false`. I set bit 3 (0x00→0x08) and restarted AppHomeScreen. The first screenshot was swrast
garbage (the known VM render flakiness), and AppHomeScreen was not in `ps` afterwards. Then the ttyS1 control shell got stuck in a continuation prompt.
My recovery sends of raw quotes and brackets may have made it worse. The coordinator took over the VM recovery and was told how to restore the bit:
`/tmp/nm_shmpeek 0 21 00 f7`, then an AppHomeScreen restart. **So no N Mode screenshot yet**, and it is not known whether AppHomeScreen crashed
because of the flag or for the usual swrast reason. Next try: restore the VM; then, holding the lock, set the bit, restart AppHomeScreen, check `pidof` and the DLT lines,
and open All menus → N Mode. Put the bit back afterwards.

## 7. Open / next
1. On-car, read-only: dump shm id of `MICOM_STATUS_MESSAGE` (35-byte segment, normally shmid 0) to confirm byte 0x21 = 0 on the real Inster.
   It can be added to the telemetry/recon module (owner: telemetry) as a single read.
2. Parked audio-path test for §5b (an `aplay` tone into `main_mixer`).
3. Ask battery-data to add `TQ` (0x201) and `REGEN` (0x202) to the fast feed.
4. ~~Build the synth daemon~~ **done **: `tooling/modules/n-sound/` (8 engines, virtual DCT, paddles = regen steps, crackle; `ap`/`brk` added to the fast feed, so item 3 is done too). Next = item 2 (its Test tone button) on the car.
5. Re-do the VM screenshot (§6).
