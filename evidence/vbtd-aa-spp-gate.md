# vbtd & wireless Android Auto: does the SPP projection-accept path need a patch?

**Question:** Does wireless Android Auto (AA) need a patched `vbtd`? If so, what is the exact byte
patch for `vbtd-51` (and the `vbtd-63` equivalent)?

**Target:** Inster EU `260128` user image, S5W_L / Gen5W_L, x86-64.
Binaries: `firmwares/ioniq5_firmwares_output/extracted/rootfs/app/bin/{vbtd-51,vbtd-63}`
(≈14 MB each, statically-linked Broadcom BSA/BTA stack + HKMC C++ handlers).

**Method:** Ghidra headless (blacktop/ghidra Docker) for decompilation + `objdump`/`readelf` for triage.
REA was **not** used (per task constraint; it memory-starves on this exact binary).

**Addressing convention:** addresses below are **file addresses** (ELF virtual addr).
Ghidra address = file address + 0x100000. For `.text`, `Addr == Off == 0x325f40`, so a file address
is also its **on-disk file offset** — patch offsets below are literal.

The build string embedded in the binary identifies it as
`vbtd 3.1.4-1346-r51 … s5w.26ru1.251203 MASS_PRODUCT_26RU1_001_260121` — i.e. this is exactly the
build LocalPaperAI targets.

---

## VERDICT

**No. `vbtd-51` does NOT need a patch for user-initiated wireless Android Auto.** The phone-initiated
AA SPP connection is advertised unconditionally and accepted from a clean state. The only projection
"gates" inside `vbtd` are (a) a concurrency / duplicate-device mutual-exclusion guard on the incoming
accept path, which passes when nothing is already projecting, and (b) the **HU→phone auto-connect**
gate, which is irrelevant to a user launching AA. No "support wireless AA" feature flag is consulted
anywhere in `vbtd` (the relevant setters/getters are compiled to **empty stubs**). The AA blockers are
elsewhere (Wi-Fi/SoftAP link + the AppLauncher `-gui` projection-enable gate), consistent with
`carplay-aa-projection-feasibility.md` and `inster-energy-splitscreen-gui-gate.md`.

A **contingency patch is provided below** in case the BT handoff empirically stalls because the
mutual-exclusion guard misfires (e.g. a stale "projection already connected" state). It is a minimal,
safe, RAM-only gate-flip that forces the guard to always accept.

---

## 1. The wireless-AA SPP projection-accept path

### 1a. SPP service records are advertised unconditionally (built in `main` at init)
The AA SPP service-record names are constructed into the record table inside `main` with no
feature-flag branch around them (file `0x341e30`+):

| file addr | record string (rodata) | record id |
|---|---|---|
| `0x341e4f` | `Android_Auto_Media_Mixing` (`0xb0a26f`) | `0x139` |
| `0x341e70` | `Android_Auto_Navi` (`0xb0a289`) | `0x140` |
| `0x341e91` | `Android_Auto_VR` (`0xb0a29b`) | `0x183` |
| `0x341eb2` | `Android_Auto_Navi_Only` (`0xb0a2ab`) | `0x184` |
| `0x341ed1` | `Android_Auto_VR_Dummy` (`0xb0a2c2`) | `0x190` |

`SERVICE_SPP_ANDROID_AUTO` (`0xae3a76`) is referenced from `main` at `0x3353d8`. Runtime SPP listening
is driven by `VBTSppManager::Listen` (`0x493a40`) → `BrcmSpp::BrcmSppListenCmd` (`0x784680`), invoked
from the SPP request handler (`VBTSppHandler::VBTSppEnableReq`/`RequestHandler`) over the app D-Bus —
**not** gated by any local wireless-AA flag.

### 1b. No wireless-AA feature gate inside vbtd (empty stubs)
These are all compiled to a bare prologue + stack-canary + `ret`, **no body**:

| symbol | file addr |
|---|---|
| `ProjectionDeviceStateManager::SetSppListen()` | `0x3b4860` |
| `ProjectionDeviceStateManager::SetSppListenStatus(string&,bool&)` | `0x3b4890` |
| `ProjectionDeviceStateManager::onSupportWirelessAAChanged(bool&)` | `0x3b4610` |
| `PersistenceInterface::GetSupportWirelessAA()` | `0x682490` |

`GetSupportWirelessAA`'s address is never taken (0 xrefs) and it is never called. The wireless-AA
enable decision does not live in `vbtd-51`.

### 1c. Incoming connection → authorize decision
Phone-initiated AA SPP connection → BSA security **authorize indication** →
`VBTGapManager::VBTSecAuthorizeInd` (`0x4f7200`). At `0x4f9047`–`0x4f9061`:

```
pdsm = ProjectionDeviceStateManager::GetInstance()
r14d = serviceType                      // from 0x2c(%rsp)
ret  = pdsm->RejectConnectionProjectionDevice(remoteAddr, serviceType)   // call @0x4f9057
if (ret == 0)  goto 0x4f9155            // NOT rejected -> AUTHORIZE path
else           <log line 0x534; DENY>
```

The authorize path (`0x4f9155`) then calls `ConnectionStateManager::HasMaxConnectionByProjection`
(`0x6c7490`) — a **count / wire-type guard** (checks `GetProjectionConnectedDeviceWireType`, counts
existing projection links) — and grants when the max is not reached. From a clean state this passes.

Neither guard is AA-specific; both are concurrency/count guards.

---

## 2. `RejectConnectionProjectionDevice` is a duplicate/concurrency guard, not an AA switch

`ProjectionDeviceStateManager::RejectConnectionProjectionDevice(const string& addr, VBTServiceType svc)`
@ `0x3b83c0` (size 3394). Decompiled logic:

```c
if (GetProjectionConnectedDeviceType() == 0)        // nothing currently projecting
    return false;                                   // (A) ACCEPT  <-- clean-state path

connAddr = GetProjectionConnectedDeviceAddress();
if (connAddr == addr) {                             // SAME device already connected
    t = GetProjectionConnectedDeviceType();
    if (t == 1)                     { log("Reject Carplay's connection request due to same Carplay device connected."); return true; }
    if (t == 2 && (svc-2) <= 1u)    { log("Reject Android Auto's A2DP/AVRCP connection request due same Android Auto device connceted."); return true; }
    return false;                                   // ACCEPT
} else {                                            // DIFFERENT device
    if (svc == 1)                   { log("Reject HFP connection request. PhoneProjection device is connected"); return true; }
    if (!IsProjectionConnectionInprogress()) return false;   // (B) ACCEPT
    if ((svc-2) < 2u)               return false;            // svc in {2,3} -> ACCEPT
    log("Reject connection request. PhoneProjection connection is Inprogress"); return true;
}
```

Key facts:
- **Path (A):** when no projection device is currently connected, the function returns **false
  (accept)** immediately. A user launching wireless AA from a clean state hits (A) → accepted.
- The only `return true` (reject) cases require a projection device **already connected** or a
  projection connection **in progress** — i.e. mutual exclusion against a *second* / duplicate
  projection. Service types `{2,3}` (the AA SPP service classes) are additionally **accepted even
  while another connection is in progress**.
- There is exactly **one** reject-true site in the whole function: `0x3b8594` `mov $0x1,%eax`
  (`B8 01 00 00 00`); every other exit returns 0 via `xor %eax,%eax` @ `0x3b83f4`.

### What is NOT the wireless-AA gate
- `"Auto Connect by PhoneProjectionTriggered is blocked"` (`0xb10648`) is referenced **only** in
  `ConnectionStateManager::StartAutoConnectByProjection` (`0x6d5ce0`) — the **HU→phone auto-connect**
  path (unsolicited). Irrelevant to a user-initiated AA launch.
- `ProjectionDeviceStateManager::SkipProjectionDevice` (`0x3b7200`) is called **only** from
  auto-connect candidate-list building (`pushPairedDevices`, `pushLastConnectedDevice`,
  `pushUserPreferredDevice`, `pushSpecifiedDevice`, `SetAutoConnectable`,
  `SetDisconnectedByRemoteDelayed`) — also HU-initiated auto-connect. Irrelevant.

---

## 3. Contingency patch (apply ONLY if the BT handoff empirically stalls)

Goal: force `RejectConnectionProjectionDevice` to always return `false` (always authorize the incoming
projection SPP), neutralising the mutual-exclusion guard if it misfires on a stale state.

### vbtd-51

**Primary — surgical 1-byte flip** (flips the sole reject-true into reject-false; preserves the
stack-canary epilogue):

| file offset | original | patched | effect |
|---|---|---|---|
| `0x3b8595` | `01` | `00` | `mov $0x1,%eax` (`B8 01 00 00 00` @ `0x3b8594`) → `mov $0x0,%eax` (`B8 00 00 00 00`) |

**Alternative — entry stub, 3 bytes** (bypasses the whole function; returns before any `push`, so the
stack stays balanced and the canary is never set up):

| file offset | original | patched | effect |
|---|---|---|---|
| `0x3b83c0` | `41 56 41` | `31 C0 C3` | prologue (`push r14; push r13`) → `xor %eax,%eax; ret` |

### vbtd-63 (differ-check — same source, recompiled; gate logic byte-identical, different base)
`RejectConnectionProjectionDevice` @ `0x3b9190`; identical prologue
(`41 56 41 55 …`), identical `type==0 → return false` entry guard, single reject-true site at
`0x3b9364` (`B8 01 00 00 00`).

| variant | file offset | original | patched |
|---|---|---|---|
| vbtd-63 primary (1 byte) | `0x3b9365` | `01` | `00` |
| vbtd-63 entry stub (3 bytes) | `0x3b9190` | `41 56 41` | `31 C0 C3` |

**No semantic difference in the gate between vbtd-51 and vbtd-63.** The `pcb_version`-driven variant
selection (`etc/setup_bt_patchram.sh`: 11/12 → vbtd-63 / BCM20703-20702, else → vbtd-51 / BCM4349B1)
only swaps the Broadcom chip stack; the projection-accept gate is the same code.

### Application (RAM-only, reboot-reversible)
`.text` offset == vaddr, so the offsets above patch directly. Apply to the `/tmp/vbtd` swap copy before
launch, or write the bytes into the running process image. No persistence; reverts on reboot. No CAN
and no network involved.

---

## Appendix — key symbols / addresses (file addresses)

| symbol | file addr | note |
|---|---|---|
| `VBTGapManager::VBTSecAuthorizeInd` | `0x4f7200` | incoming authorize; calls reject-guard @ `0x4f9057`, authorize path @ `0x4f9155` |
| `ProjectionDeviceStateManager::RejectConnectionProjectionDevice` | `0x3b83c0` (−51) / `0x3b9190` (−63) | duplicate/concurrency guard; reject-true @ `0x3b8594` / `0x3b9364` |
| `ProjectionDeviceStateManager::GetProjectionConnectedDeviceType` | `0x3b59b0` | 0 ⇒ nothing projecting ⇒ accept |
| `ProjectionDeviceStateManager::IsProjectionConnectionInprogress` | `0x3b5480` | |
| `ConnectionStateManager::HasMaxConnectionByProjection` | `0x6c7490` | count/wire-type guard on authorize path |
| `ConnectionStateManager::StartAutoConnectByProjection` | `0x6d5ce0` | HU→phone auto-connect; owns the "…is blocked" string |
| `ProjectionDeviceStateManager::SkipProjectionDevice` | `0x3b7200` | auto-connect list filter only |
| `ProjectionDeviceStateManager::SetSppListen` | `0x3b4860` | **empty stub** |
| `PersistenceInterface::GetSupportWirelessAA` | `0x682490` | **empty stub**, 0 xrefs |
| `VBTSppManager::Listen` / `BrcmSpp::BrcmSppListenCmd` | `0x493a40` / `0x784680` | SPP listen start |
