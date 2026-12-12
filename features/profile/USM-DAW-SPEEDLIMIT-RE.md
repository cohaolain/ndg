# DAW & Speed-Limit-Warning OFF — the vehicle-settings (USM) write path (RE, not yet sent)

**Purpose.** The auto-apply profile wants to turn **Driver Attention Warning (DAW)** and the **Speed-Limit Warning**
off at plug (and leave everything else as the car sets it). The car turns these on at every start; there is no NDG
setting on the bus for them. This document is the reverse-engineering of **how the head unit's own Settings app turns
them off**, so we know exactly what frame would have to be sent — **but nothing here is transmitted yet** (see the
status + the gate below).

> **STATUS: 📐 RE'd + documented, APPLY GATED OFF. No USM frame is sent.** Writing these signals is a **new,
> safety-relevant MICOM `SetCANMicomRecv` write with new CAN IDs**, outside the `dev/AGENTS.md` CAN-TX allowlist.
> It is turned OFF in code (`tooling/modules/profile/apply.sh`, `PROFILE_USM_SEND` hard-wired off) until the
> maintainer gives explicit written approval **and** a live vendor-toggle capture confirms the on-wire frame
> (two items below are not knowable from static analysis alone).

Source binary: `../firmwares/ioniq5_firmwares_output/extracted/rootfs/app/bin/AppSetup` (x86-64, stripped).
Method: `objdump -d` / `strings -tx` / RIP-relative `lea` tracing (no Ghidra on this box; objdump/strings is the
AGENTS.md-sanctioned triage path). The first LOAD segment is identity-mapped (file offset == virtual address), so all
addresses below are raw vaddr == file offset unless noted. Confidence tags: **C** confirmed · **H** high · **I**
inferred · **U** unknown.

## The write path (how a Settings toggle reaches the bus)
```
QML (AppSetup only): modelUsm.usmDrivingAssistDriverAttention = id - E_DA_DAW_HIGH          (int 0/1/2)
                     modelUsm.usmSpeedLimit                   = id - E_DA_SPEED_LIMIT_ASSIST (int 0/1/2/3)
      │  Qt moc WRITE (qt_static_metacall)
      ▼
AppSetting_ModelUsm::<property setter>     DAW setter @ 0x4a6610   ·   setUsmSpeedLimit @ 0x4d0560
      │  calls the generic USM writer with (signalEnum, subId, busCode)
      ▼
AppSetting_USMHandle::mmusSetUSMCANMicomRecvGeneral @ 0x538f90    (switch on signalEnum; builds the 11-byte buffer)
      │
      ▼
MICOM  SetCANMicomRecv(ay)   payload = [IDhi, IDlo, DLC=0x08, d0..d7]      (M-CAN, wire cmd 0x400)
```
The writer's default buffer prologue (0x539117–0x53925c) lays down 11 bytes: `idx0=0x00, idx1=0xFF, idx2=0x08,
idx3..idx10=0x00`. Buffer index → frame: **idx0 = IDhi, idx1 = IDlo, idx2 = DLC, idx3..idx10 = data d0..d7.** Each
switch case overwrites specific indices. `mmusSetUSMCANMicomRecvGeneral(this, int signalEnum, int subId, int busCode)`
(arg order confirmed from the prologue 0x538f90–0x538fc2). **[C]**

## Signal enums (the integer passed as `signalEnum`)
The `E_USM_SIG_CF_*` name strings (~0xa664c0–0xa678f8) are **RTTI/debug data only** — not pointed to by any pointer
table, not relocated, not loaded by any `lea` (all searched, 0 hits). So the string order does **not** give the enum
value; the integers were derived operationally (the number the setter passes). **[method: I]**
- **CF_ISLW_Opt_USM (speed-limit) = `0x6B` (107)** — `setUsmSpeedLimit` passes `mov $0x6b,%esi` on every write
  (0x4d0802/0x4d082a/0x4d0852). **[C]**
- **CF_DAW (driver attention) = `0x65` (101)** — the DAW property setter passes `mov $0x65,%esi` on every write
  (0x4a66b2/0x4a66da/0x4a6702). **[H]** (identified as DAW by: the 3-state int setter in the DA group, its 3-bit
  output field matching the RX `CF_Lkas_Daw_USM` 3-bit field, and adjacency to the ISLW setter. Not independently tied
  to the exact name "CF_DAW_OptUSM" vs the "_NEW" variant, since those names are unreferenced.)

## The frames (what the writer emits)
### DAW (signal 0x65, case @ 0x53bb8a)
- Case bytes: `idx1=0x65` (→ **CAN ID 0x065**), `idx8=0x0C` (→ data **d5 = 0x0C**, a fixed marker). **[C]**
- Sub-dispatch on `subId`: DAW uses `subId=0x16`; jump table @ 0x9f1db0, entry 22 → 0x53bc88, which switches on
  `busCode` and writes **data d6 (idx9)**: busCode 1→`0x10`, 2→`0x20`, 3→`0x30` (i.e. **d6 = busCode<<4, a 3-bit field
  in bits 4-6**). **[C]**
- QML enum → busCode (DAW setter 0x4a6610): HIGH(0)→busCode 1, NORMAL(1)→busCode 2, **OFF(2)→busCode 3**
  (0x4a6633/0x4a6637/0x4a6640). QML `usmDrivingAssistDriverAttention = id - E_DA_DAW_HIGH` ⇒ OFF = value 2. **[C]**
- **DAW OFF frame:** `SetCANMicomRecv [00 65 08  00 00 00 00 00 0C 30 00]` i.e. **ID 0x065, d5=0x0C, d6=0x30**, rest 0x00.
  (`d6 = 3<<4 = 0x30` = OFF.) **[field pos: C · OFF value 0x30: C · ID: H/U — see caveats]**

### Speed-Limit Warning (signal 0x6B, case @ 0x53e350)
- Case bytes: `idx1=0x6B` (→ **CAN ID 0x06B**), `idx3=0x80, idx4=0x20, idx5=0x08` (→ data **d0=0x80, d1=0x20, d2=0x08**,
  fixed). **[C]**
- Sub-dispatch: speed-limit uses `subId=0x0C`; jump table @ 0x9f1eec, entry 12 → 0x53e6fe, which writes **data d7
  (idx10)** as `busCode<<5` (**2-bit field in bits 5-6**). **[C]**
- QML enum → busCode (`setUsmSpeedLimit`): ASSIST(0)→3, WARNING(1)→2, **OFF(3)→1** (0x4d06aa/0x4d06b3/0x4d06bc).
  QML `usmSpeedLimit = id - E_DA_SPEED_LIMIT_ASSIST` ⇒ OFF = value 3. (INFO(2) takes a different ISLA2/model path, no
  0x6B general write.) **[C]**
- **Speed-Limit OFF frame:** `SetCANMicomRecv [00 6B 08  80 20 08 00 00 00 00 20]` i.e. **ID 0x06B, d0=0x80, d1=0x20,
  d2=0x08, d7=0x20**, rest 0x00. (`d7 = 1<<5 = 0x20` = OFF.) **[field pos: C · OFF value 0x20: C · ID: H/U]**

## Cross-check against the RX side we already decode
`can-rx/candb_gen.h` decodes `CF_Lkas_Daw_USM = (u>>37)&0x7` on **0x53E LKAS12** (`u` = little-endian u64 of the 8
data bytes). In a real recording (`recordings/can/*`, this stick) that field read **0 consistently** (DAW on/normal),
and `CF_Lkas_TsrSpeed_Display` on 0x157/0x53E showed real limits (30/50/60/80 km/h) — so the read side is sound.
- The DAW **setting** field found above **is a 3-bit field** → matches the 3-bit RX space. **[C]**
- BUT 0x53E is the **GW→cluster echo**; our write is the **HU→GW** frame `0x065`. They are a different ID and a
  different byte/bit position, and the GW clearly **re-encodes** (HU busCode 3=OFF vs the echo's 0 for on). So the OFF
  code on 0x53E is **not** guaranteed to equal 3; do not infer the echo value from the HU value. **[H/U]**

## Two things static analysis cannot settle (why APPLY stays gated)
1. **The true on-wire 11-bit M-CAN IDs.** `0x065`/`0x06B` are the selector bytes the HU hands to MICOM; micommanager
   may remap them to different on-wire IDs before transmit (that logic is in micommanager, not AppSetup). **Needs a
   live vendor-toggle capture (hu_can_tx eavesdrop while toggling DAW/speed-limit in Settings) or micommanager RE.** **[U]**
2. **The GW re-encoding** between the HU frame and the 0x53E echo. **Needs the same live capture.** **[U]**

Until both are pinned by a capture **and** the maintainer approves a new safety-relevant MICOM write, the profile's
apply step logs the intended frame and the fact that it is **not** being sent.

## Capture request (to confirm the frame, minimal)
Full build, stick in (the `hu_can_tx` eavesdrop records `SetCANMicomRecv` from plug). In the car's **Settings →
Driver assistance → Driver attention warning**, toggle it **Off then back On**; then **Settings → … → Speed limit**,
toggle **Off then back On**. Pull the stick. In `NET_<ts>/hu_can_tx.log`, the two `SetCANMicomRecv` calls whose first
two bytes are `00 65` and `00 6B` (or whatever the remap produces) with a changing d6/d7 are the frames. Pair them
with the on/off you did → the exact OFF value and the real on-wire ID. Then `profile/apply.sh` can be un-gated for
exactly those two frames, parked-only, logged, under a new AGENTS.md allowlist entry.

## Key evidence addresses (objdump-verifiable)
- Writer `mmusSetUSMCANMicomRecvGeneral` @ **0x538f90** (`__PRETTY_FUNCTION__` lea @ 0x53906d → 0x9f25c0); default
  buffer 0x539117–0x53925c (idx0=0, idx1=0xFF, idx2=0x08).
- DAW case 0x65 @ **0x53bb8a** (idx1=0x65, d5=0x0C); subId jt **0x9f1db0**; placement idx22 **0x53bc88**; OFF(busCode 3)
  `mov $0x30` @ **0x5411a7** → d6.
- ISLW case 0x6B @ **0x53e350** (idx1=0x6B, d0=0x80, d1=0x20, d2=0x08); subId jt **0x9f1eec**; placement idx12
  **0x53e6fe** (`shl $5` → d7).
- DAW setter @ **0x4a6610** (model int offset 0x178), OFF path @ 0x4a66f0 (busCode 3); signal 0x65.
- `setUsmSpeedLimit` @ **0x4d0560**, OFF path @ 0x4d0818 (busCode 1); signal 0x6B.
