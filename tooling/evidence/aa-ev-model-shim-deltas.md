# AA EV VehicleEnergyModel shim — deltas from the reference, and test plan

What we built, what we took from `willemcvu/egmp-aa-ev-feat` vs what we changed,
the exact binary-verified offsets, the protobuf we emit, the capacity assumption,
how to load it, and an honest test plan.

Target: Hyundai Inster EV, Gen5W **S5W_L firmware 260128**, x86-64, glibc-2.25.
Artifacts:
- `ev_aa_model_shim.c` — the LD_PRELOAD shim source
- `bin/ev_aa_model.so` — built (debian:jessie / glibc-2.19, deps ≤ GLIBC_2.17)
- `build_ev_aa_model.sh` — reproducible build
- `payloads/85-aa-ev-model.sh` — RAM-only loader module

Prior RE this builds on (read first):
`extras/ioniq-5-Reverse-Engineering/evidence/aa-energy-model-feasibility.md`,
`aa-ev-sensor-data-wiring.md`, `aa-ev-range-encoding.md`; reference repo at
`/tmp/egmp_ref/egmp-aa-ev-feat`.

---

## 1. Headline delta: ARM on-disk patch → x86-64 RAM-only LD_PRELOAD

The reference is a 2022 **US Ioniq 5** (S5W_M, Telechips **ARMv7**, Android/Dalvik),
rooted with NEMESIS. It persistently patches `/system/lib/libautoreceiver_infobank.so`
on disk + edits the Java projection manager (GPM) smali. We are **Linux/x86-64** with
a confirmed `/tmp` `EnvironmentFile → LD_PRELOAD` landing into `AppProjection`, so we
replicate the *same mechanism* entirely in RAM, reverting on reboot. No `/system`,
`/app`, `/rw_data`, `/etc`, `/Data` or any disk write.

| Reference (ARM, on-disk) | Ours (x86-64, RAM-only) |
|---|---|
| `patch_library.py` rewrites 3 instructions in the receiver `.so` on disk | shim constructor `mprotect`+byte-patches 1 site in memory; the other two edits become **runtime interposition**, no byte patch needed |
| GPM smali: force fuel types, register sensor 23, `sendRawMessage([B)` via patched `reportDiagnosticsData` → `queueOutgoing` | we call the **exported** `MessageRouter::queueOutgoing` directly (no `reportDiagnosticsData` repurposing needed — the primitive is already exported) |
| `EvModelSender.java` 5 s loop, template + runtime varint patch | C sender thread, hand-marshals the model fresh each tick (no fixed-width-varint/offset-table trick needed) |
| Java `Base64` template `EvModelTemplate` | hand-marshalled protobuf in C (`build_frame`) |
| Data: binder `HEVManager.getHEVStatus` / nav packet | session D-Bus `/PhevInterface get_bat_state` via `dbus-send` |

The reference's own conclusion — *"`SensorBatch` has no field 23, protobuf-lite drops
unknown fields, so the energy model can't go through the typed path; patch the receiver
and send a raw frame"* — holds identically on our receiver, which is the **same
generation** (receiver-lib 1.5 / AAP_1.5, `SensorBatch` fields 1..22 only).

## 2. Verified offsets & object layout (firmware 260128)

All re-derived from the shipped binaries (not trusted from the feasibility doc).
`libreceiver-lib.so` first PT_LOAD maps file-offset == vaddr, so symbol value ==
file offset. The shim resolves every function by **exported symbol via dlsym** (ASLR-safe);
only the one in-function immediate is found by opcode scan + matched before patching.

`app/lib/libreceiver-lib.so` (x86-64, stripped, dynsyms present):

| Symbol / site | Addr | Role | Verified |
|---|---|---|---|
| `_Z18SensorType_IsValidi` | 0x1146b0 | type gate | body: `sub $1,%edi; cmp $0x15,%edi; setbe` — **patch `cmp` imm `0x15`→`0x16`** at the `83 ff 15` site (file off 0x1146c7, imm byte 0x1146c9). Accepts (type-1)≤0x16 ⇒ types 1..23. ✓ disassembled |
| `_ZN12SensorSource19handleSensorRequestERK13SensorRequest` | 0xde9f0 | request handler | requested type = `*(int*)(req+0x28)`; looks the type up in the `std::set` at `this+0x28`; `cmpl $0x16,…; ja` guard diverts type>22 to a −9 reply. **PLT-called from routeMessage (0xe00b0) → interposable.** ✓ |
| `_ZN12SensorSource18sendSensorResponseEi` | 0xde910 | response | builds a `SensorResponse` (msg type 0x8002), status = `esi`; SUCCESS=0, failure=0xfffffff7(−9). Self-contained (no request ref). ✓ |
| `_ZN13MessageRouter13queueOutgoingEhPvm` | 0xd33d0 | **raw send** | `(this, uchar channel, void* data, size_t len)` → `ChannelManager::queueOutgoing`. ✓ |
| `_ZN12SensorSource15sendSensorBatchERK11SensorBatch` | 0xdac00 | (the idiom we copy) | sets type **0x8003**, `marshallProto`, then reads `channel=*(u8*)(this+9)`, `router=*(void**)(this+0x10)` and calls `queueOutgoing(router, channel, data, len)`. We skip `marshallProto` and feed our own bytes to the same `queueOutgoing`. ✓ |
| `_ZN12SensorSource16addDiscoveryInfoEP24ServiceDiscoveryResponse` | 0xdad10 | SDR builder | iterates the **same `std::set<int>` at `this+0x28`** and advertises each type. **Virtual (vtable reloc at 0x40a920) → NOT interposable**, so we inject 23 into the set instead of hooking it. ✓ |
| `_Znwm`, `_ZSt29_Rb_tree_insert_and_rebalance…` | (imported) | used to insert 23 into the set with the set's own allocator (so its destructor frees our node correctly). ✓ |

SensorSource object layout (from the disassembly above): `+0x09` uint8 channel,
`+0x10` MessageRouter*, `+0x28` `std::set<int>` header (root@+0x30, leftmost@+0x38,
count@+0x48; node value@node+0x20, left@+0x10, right@+0x18).

`app/lib/liblinux-head-unit.so`: `CAndroidAutoInterface::setSpeedData` 0x6b040 (the
feasibility doc's suggested capture hook). **We don't use it** — capturing `SensorSource*`
directly via the cross-DSO `report*` imports (below) is simpler and avoids walking the
`CAndroidAutoMain` object graph.

### The three reference edits, mapped to ours
1. **`SensorType_IsValid` accept 23** — reference: `cmp r0,#20→#22` (ARM). Ours: `cmp
   $0x15→$0x16` (x86), byte patch at 0x1146c9, applied under `mprotect`, only if the byte
   is `0x15` (defensive); reboot reverts.
2. **Reply SUCCESS to a type-23 request** — reference: patch `handleSensorRequest`
   default `mvn r7,#8 → mov r7,#0`. Ours: **interpose** `handleSensorRequest`; for type 23
   call `sendSensorResponse(this,0)` and return 0; else forward to the real one. (No byte
   patch of the jump table / guard — cleaner and reversible by unload.)
3. **Register sensor 23 + raw send** — reference: smali registers 23 in `nativeInit`'s
   sensor array and sends via patched `reportDiagnosticsData`. Ours: **insert int 23 into
   the live `std::set` at `SensorSource+0x28`** (served by both `addDiscoveryInfo` and
   `handleSensorRequest`), and send via the already-exported `queueOutgoing`.

### Capture of `SensorSource*`
`addDiscoveryInfo`/`handleSensorRequest` are the natural capture points, but discovery
runs before data flows. We capture `this` from **cross-DSO** imports that
`liblinux-head-unit` calls on the live SensorSource (always PLT-routed, reliably
interposable): `reportFuelData` (`…14reportFuelDataEbibibb`), `reportSpeedData`
(`…15reportSpeedDataEibbbi`), `reportGearData` (`…14reportGearDataEi`), plus
`handleSensorRequest`. Each captures `this`, injects 23 once, refreshes a liveness
timestamp, starts the sender, and forwards.

## 3. The protobuf we emit (hand-marshalled, verified)

Schema = reference `reference/vehicle_energy_model.proto` (recovered from Google Maps
26.43). We emit the **minimal working set** that activates EV routing + charge planning:

```
SensorBatch.field 23 (VehicleEnergyModel):
  battery (1):
    reserve_energy_wh (2) = Quantity{1: capacity/33 (~3%)}
    current_energy_wh (3) = Quantity{1: SoC% * capacity / 100}   # MUST be >0
    capacity_wh       (4) = Quantity{1: capacity}
    air_density       (6) = 1.225   (float)
    outside_temp_c    (7) = 15.0    (float, EV_AA_OUTSIDE_TEMP)
  road_load (2):   a_n(1)=196 N, b_n_per_mps(2)=0, c_n_per_mps2(3)=0.493   (FloatQuantity floats)
  charge_limits (4): max_charge_power[] of {energy_wh(1), power_w(2)}, the E-GMP 800 V
                     DC curve (0..235 kW, taper from 80%), energy axis * capacity/77400
```
Wrapped as the GAL frame: `[80 03]` (msg type 0x8003) `[BA 01 <len>]` (field 23, wire 2)
`[model]`. **Verified** with a build-time self-test (`-DEV_AA_SELFTEST`) + manual wire
decode: `ba 01` = (23<<3)|2, `Quantity.value` varints, `FloatQuantity`/`air_density`/
`temp` as little-endian `fixed32` floats, charge rows as nested `{varint,varint}`. 166 B
at SoC 57 %, capacity 49000.

Omitted vs the reference's full model (all calibration refinement — Maps turns routing on
and predicts server-side from battery + road_load + charge-power limits): drivetrain-loss
map (block 3), battery I²R loss (block 5), aux/HVAC table (block 7), charge-**time** tables
(block 8). Block 4 (charge power vs energy) alone is a valid charge-planning input (the
reference itself notes it's unconfirmed whether Maps' server uses 4.1, 8.1 or both). The
reference's full tables can be dropped in later by porting `build_ioniq5_model.py`'s
integration into `build_frame`.

## 4. Capacity assumption (tunable)

`current_energy_wh = SoC% × capacity`, `capacity_wh = EV_AA_CAPACITY_WH` (default
**49000 Wh**, the Inster EV's usable pack ≈ 49 kWh for the long-range 49 kWh cell; set it
to your car's figure). The reference *learns* capacity from BMS available-energy ÷ SoC; we
don't have a confirmed Inster available-energy D-Bus signal yet, so we use SoC × a
constant. If/when an Inster `available_energy` getter is found, switch `current` to it and
learn capacity as the reference does. Road-load A/B/C and the charge curve are **Ioniq 5**
values (no Inster rolldown data exists yet) — a sane EV default that makes Maps plan; they
are documented placeholders to refine with Inster coast-down + EA charge data, exactly as
the reference calibrated the Ioniq 5.

Env tunables (read by the shim; the loader writes them into the env file):
`EV_AA_CAPACITY_WH`, `EV_AA_SOC` (0..100 bench override, skips D-Bus), `EV_AA_OUTSIDE_TEMP`,
`EV_AA_ROAD_A`, `EV_AA_LOG`.

## 5. How to load it (RAM-only)

`payloads/85-aa-ev-model.sh` (source `_common.sh`, gated by `/tmp/NDG_OK`):
1. stage `bin/ev_aa_model.so` → `/tmp/ev_aa_model.so`;
2. add `LD_PRELOAD=/tmp/ev_aa_model.so` (+ `EV_AA_*`) to AppProjection's session env
   file `/tmp/session_appmgr.env` (**refuses** if that path isn't on tmpfs — no persist;
   backs up the original for revert);
3. restart AppProjection (systemctl unit if present, else kill → app-manager respawn);
4. verify the `.so` is mapped in `/proc/$(pidof AppProjection)/maps` and tail
   `/tmp/ev_aa_model.log`.
Revert: `NDG_REVERT=1 …/85-aa-ev-model.sh` (strips LD_PRELOAD, deletes /tmp files,
restarts) — or just reboot.

Alternative landing (no restart), if the env file isn't honoured by the launcher in your
context: **ptrace-dlopen** `/tmp/ev_aa_model.so` into the running AppProjection. Not
scripted here (no injector staged); the EnvironmentFile path is the one MEMORY records as
mechanically confirmed.

The shim lands in AppProjection, which serves **both wired USB and wireless** AA, so this
is independent of the wireless bring-up (`75-aa-wireless`): wired USB is the simplest test.

## 6. Build

`./build_ev_aa_model.sh` builds inside **debian:jessie (glibc 2.19 < car 2.25)** so the
`.so` can't need a GLIBC version the car lacks. Pure C, links only `-ldl -lpthread`; the
libstdc++/protobuf/GAL symbols (`_Znwm`, the Rb_tree rebalancer, `queueOutgoing`,
`sendSensorResponse`) are resolved at runtime with dlsym from the already-loaded libraries,
never linked. Verified: deps are `GLIBC_2.2.5 / 2.14 / 2.17` only (all ≤ 2.25); the four
interposer symbols are exported `T`.

## 7. Honest test plan (cannot be witnessed on the current VM)

**Why not on the VM:** the live VM runs `init-realui.sh`, not systemd/ApplicationManager,
so AppProjection lacks its parent context and the EnvironmentFile→LD_PRELOAD restart path
isn't reproduced; and QEMU is `-nic none`, so no phone/AA session exists. This is a
static-RE + build deliverable; it must be exercised on the car.

On the car (parked, authorised owner), easiest path is **wired USB AA**:
1. `./build_ev_aa_model.sh`; copy the tree to the USB; get a root shell (dropbear/vmctl).
2. (optional) `payloads/20-dbus-introspect.sh` — confirm the real `/PhevInterface`
   method/interface/signature for SoC; if it differs from
   `com.lge.hkmc.avn.appfunc.appphev.get_bat_state`, fix `read_soc_percent()` (or just set
   `EV_AA_SOC=57` to bench it without D-Bus).
3. `touch /tmp/NDG_OK; EV_AA_CAPACITY_WH=49000 payloads/85-aa-ev-model.sh`.
4. Confirm load: `/tmp/ev_aa_model.log` shows "SensorType_IsValid patched…", "sensor 23
   inserted…", "sender thread started", and the `.so` in AppProjection's maps.
5. Plug in a phone, open Google Maps, set a destination beyond range. Expect: Maps shows a
   **battery %** and plans **charging stops** (EV routing active). The log shows
   `energy model sent: <wh> Wh of <cap> Wh (soc=…)` every 5 s.
6. If routing doesn't activate on first connect: the set injection advertises sensor 23 on
   the discovery **following** first sensor activity, so **replug** (re-triggers discovery
   with 23 advertised). Confirm the log shows a `handleSensorRequest(type=23) → SUCCESS`.

Validation checkpoints / what's unproven until on-car:
- SoC D-Bus method name/signature (defensive fallback to `capacity/2` if unresolved).
- Whether Maps accepts the model on the first connect vs needs a replug (set-injection
  ordering — the supported-set persists across reconnects, so it converges).
- Whether the launcher honours `LD_PRELOAD` from the env file (else use ptrace-dlopen).
- SensorSource lifecycle: we can't hook teardown, so the sender self-limits to a 30 s
  freshness window after the last captured activity (avoids use-after-free on disconnect).
- Inster-specific capacity, road load and charge curve are placeholders to calibrate.

## 8. Safety / constraints honoured
RAM-only, reboot-reversible; no writes outside tmpfs; passive data source (no CAN TX);
defensive patch (opcode-matched before writing); gated behind `/tmp/NDG_OK`; authorised
owner's-car research.
