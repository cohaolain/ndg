# Energy split-screen "crash-loop" — SplitScreenWorker::applyInfo() RE + proper (non-persistent) fix

**Target:** `firmwares/ioniq5_firmwares_output/extracted/rootfs/app/bin/AppHomeScreen`
(Inster EU `260128`, S5W_L / Gen5W_L, x86-64, stripped, PIE base vaddr 0 → **file offset == vaddr**).
**Method:** Ghidra headless (`blacktop/ghidra` Docker) decompilation + `objdump`/`strings`.
Ghidra imported this ELF with a **+0x100000 rebase**, so *Ghidra addr = file addr + 0x100000*; all
addresses below are **file/objdump addresses** (subtract from Ghidra names like `FUN_0096ef00`).
REA/Hopper deliberately not used (single-session, memory-starved) per `rea-single-session-use-ghidra-for-fanout`.

Related: `inster-energy-splitscreen-gui-gate` (memory), `findings/hidden-widgets/VM-INSTER-ELECTRICITY-USE.md`.

---

## TL;DR

- `SplitScreenWorker::applyInfo()` is at **file 0x86ef00** (the cited `0x86ef0b` is the `push %rbp` inside
  its prologue). It **does not crash itself** — decompilation shows it is a shared-memory read + JSON parse +
  a per-key dispatch to `AppHomeModel` **setters**, each of which only writes `QSettings` and emits a
  **session-bus D-Bus signal**. The *only* abort reachable inside the function is `__stack_chk_fail`
  (stack-smash guard, file 0x86fce5 → 0x870922) — not our fault.
- The SIGABRT (segv=0) is **downstream of the dispatch**, in the QtQuick/QtQml scene that composes AW
  **plugin 41** ("Electricity use") into the split screen after `setSsSet` notifies the model. applyInfo is the
  **trigger and the loop-driver**, not the faulting frame. The "missing required object" is therefore a
  **runtime QML scene context** (the ECO3 split-screen pane's visual-parent / context for plugin 41), *not* a
  static C++ field in AppHomeScreen — there is no null-deref or qFatal statically present in applyInfo or any
  of its handlers.
- **Real-car verdict: YES — this would very likely crash/boot-loop the real gui=1 Inster too.** Same binary,
  same NEW-GUI compose deficiency, same unconditional re-apply on every AppHomeScreen restart. **Never persist
  the bypass.**
- **Proper fix:** no pure RAM gate-bypass can *both* show the pane on gui=1 *and* guarantee no crash, because
  the NEW-GUI theme has no safe plugin-41 split-screen view. Recommended non-persistent design = (A) keep the
  demo RAM-only + guarantee `wt.itz` item16 is OFF so a crash can't loop, and/or (B) a consumer-side
  `ld.so.preload` shim in AppHomeScreen that re-imposes the `guiType==3` precondition at the SETSSSET dispatch.
  Actually *shipping* the widget safely on gui=1 needs the ECO3 pane/assets ported into the NEW-GUI theme
  (option C) — inherently persistent, out of non-persistent scope.

---

## 1. What applyInfo() actually does (decompiled)

`void SplitScreenWorker::applyInfo()` — `FUN_0096ef00` (file **0x86ef00**). Stack frame 0x318, stack canary.

Control flow (file offsets):

1. **0x86ef47** `FUN_00960850(&qstr, this->m_x@0x10, …)` — reads the persisted split-screen config string via
   **`QSharedMemory::attach`/`data`** (confirmed: `FUN_00960850` calls `QSharedMemory::attach/data/size/
   isAttached/errorString`). This shared segment is populated by **AppSetup** from
   `/Data/mnt-wt/shared/public/wt.itz` (`APP_SETTING_ADVANCED_SPLIT_SCREEN`).
2. If the string is **empty** (`*(int*)(qstr+4)==0`, i.e. QArrayData size==0) → logs
   `"…S… Have not data in share memory"` (string @0xc63c1b) and emits signal idx4 via
   `FUN_00ca6bd0(this,4,1)` (= `QMetaObject::activate` wrapper, file 0xba6bd0). No apply. Benign.
3. Else: **0x86f62c** `FUN_00962510(&doc, qstr)` parses the JSON.
4. Registry-count guard: `if (*(int*)(DAT_0137be68+4) < 1)` → "Have not data…" path. Benign.
5. **Per-key dispatch loop** (`uVar6 = 0 … *(int*)(DAT_0137be68+4)`): for each registered key it does two
   `QMap` finds in the global registry `DAT_0137be68` (node: left@8, right@0x10, int key@0x18, value@0x20),
   pulls the handler function pointer out of the node value, reads the persisted int with
   `QJsonValue::toInt`, builds a `QJsonValue(int)`, and invokes:

   ```
   0x86f837:  call *%rbp          // (*pcVar3)(QJsonValue&)   <-- THE DISPATCH / TRIGGER CALL SITE
   ```

6. On completion emits signal idx4 via `FUN_00ca6bd0(this,4,0)` (0x86f88b).
7. **Only in-function abort:** canary check at **0x86fce5** → `__stack_chk_fail` landing at **0x870922**
   (stack-smash only; not reachable by normal data).

### The registry and handlers (static ctor @ file ~0x21b600)

The global registries `DAT_0137be68` / `0x127be70` / `0x127be60` are default-constructed to
`QMapDataBase::shared_null` and populated by a static ctor (file ~0x21b600, `__cxa_atexit`-registered) via
`QMap::insert` (`FUN_008842f0` → `QMapDataBase::createNode`). Each value = `{keyname, QObject*, handlerFn}`.
The registered JSON keys and their handlers (all confirmed by `__PRETTY_FUNCTION__`/method strings):

| JSON key          | handler (file)        | resolves to (method)                         |
|-------------------|-----------------------|----------------------------------------------|
| `ssSet`           | **0x87dd60** SETSSSET | `AppHomeModel::setSsSet(int)` (0x7f2530)      |
| `widgetAdvanced`  | 0x87e380 SetHomeWidgetAdvanced | `AppHomeModel::setIsFullMode(bool)` (0x8406e0) |
| `ssOnOff`         | 0x87d750 / 0x87d410   | split-screen on/off setter                   |
| `iconAdvanced`    | 0x87fa40              | icon index/type/visible writer               |
| `homeScreen`      | 0x882d40 / 0x87e9d0 / 0x881970 | widgetIndex/widgetType/itemID writers |

**Every handler is a model setter.** E.g. `AppHomeModel::setSsSet(int)` (`FUN_007f2530`, file 0x7f2530):
reads the current value from config (`QVariant`), and if changed, writes it back and does
`QDBusMessage::createSignal(...)` + `QDBusConnection::sessionBus().send(...)`. There is **no visual
composition, no QML instantiation, and no qFatal/terminate/pure-virtual/throw** in any handler or in any of
their first-level callees (grep over all decompiled functions: *none* contain `terminate`/`__cxa_pure_virtual`/
`__cxa_throw`). The model singleton getter `FUN_008582b0` is a lazy `operator new(0x4a0)` that always returns a
valid object.

**Conclusion:** applyInfo re-applies `ssSet` (which carries `item16 → plugin41`) into the model and fires a
D-Bus notify. The compose of plugin 41's pane happens later, in the HMI QtQuick scene reacting to that notify.

---

## 2. Where the SIGABRT really is (and the "missing object")

- The abort is **not** statically present in AppHomeScreen. applyInfo + all handlers are benign setters; the
  only in-function abort path is the stack canary.
- The crash occurs in the **QtQuick/QtQml scene compose** when the persisted `ssSet` value (item16/plugin41) is
  realized as the ECO3 "Electricity use" split-screen pane inside a **gui=1 (NEW GUI)** scene that was never
  wired for it — a qFatal/`Q_ASSERT` inside the Qt QML/Quick libraries (hence **segv=0**, SIGABRT, matching the
  prior health-monitor observation), with no AppHomeScreen C++ null-deref.
- The "**missing required object**" is therefore a **runtime QML object**: the ECO3 split-screen pane's
  visual-parent / QML context (the `split_ic_ev_*` ECO3 layout item and the context property the pane binds to)
  which only exists when the ECO3 (guiType==3) split-screen scene is built. It is **not** a named C++ field, so
  it cannot be given a single AppHomeScreen file offset. The concrete, static anchors are:
  - **Trigger call site:** `(*handler)(QJsonValue)` at file **0x86f837** inside `applyInfo` (the frame prior RE
    attributed as "applyInfo@0x86ef0b").
  - **Dispatched handler:** `SETSSSET` file **0x87dd60** → `AppHomeModel::setSsSet` file **0x7f2530** →
    session-bus D-Bus signal → QML compose of plugin 41.
- This refines (does not contradict) the prior note: the loop-driver claim is **confirmed exactly** — applyInfo
  re-reads the persisted split-screen config from shared memory and re-applies `ssSet` on **every**
  AppHomeScreen start (AppHomeScreen is in an auto-relaunched launch group), so crash → relaunch → re-apply →
  crash. The only correction is that the abort instruction is in Qt QML during compose, not inside applyInfo.

### The real gate that the current shim bypasses (AppSetup side, for reference)

AppSetup's split-screen-support case-16 handler (file **0x513a70**) is:
`getGuiType()==3` (ECO3) **&&** modemSupport (`0x3679c0`) **&&** naviSupport (`0x370cd0`) **&&**
`region != 7` (Russia, `0x3665e0`). The shared "return true" the `/ss-energy-unlock.so` shim repoints entry 16
to is file **0x513a48** (`mov $1,%eax; ret`). This gate only governs whether AppSetup *offers/keeps* the item
in the Settings list; it does **not** protect the AppHomeScreen compose path, which is why bypassing it exposes
the unguarded gui=1 compose.

---

## 3. Real-car verdict

**It would very likely crash / boot-loop the real gui=1 Inster. Do NOT enable the bypass persistently.**

Reasoning:
1. The compose deficiency is a function of **guiType**: the NEW-GUI (gui=1) theme has no safe split-screen view
   for AW plugin 41. The real Inster is **always gui=1** (AppLauncher AX row → `-gui:1`), so the exact same
   missing-context condition exists on the car.
2. AppHomeScreen is the **same signed binary** on car and VM; the unconditional re-apply of the persisted
   `ssSet` on every restart (file 0x86ef00 path) is build-generic.
3. The VM (which is *more* permissive — rw `/`, no SMACK, no UNECE) already exhibits the crash when Radio + the
   energy split-screen are composed; the real car has fewer safety margins, not more.
4. Because the driver is the **persisted** `APP_SETTING_ADVANCED_SPLIT_SCREEN` (survives reboot in `wt.itz`),
   a crash there is a **permanent boot loop** until `wt.itz` is cleared out-of-band — i.e. brick-the-HMI-until-
   recovery. Only the live RAM state is non-persistent; the `wt.itz` item is not.

(The VM screenshot showing the pane render once does not change this: the pane composing at all is
timing/transition-dependent; the unsafe compose is latent and the repro shows it aborting.)

---

## 4. Proper fix — concrete, non-persistent, reboot-reversible

**Key constraint discovered:** since the abort is the NEW-GUI theme lacking a safe plugin-41 split-screen view,
**no pure gate-bypass can both show the pane on gui=1 and guarantee no crash.** So the deliverable splits into
a *safe* path (does not brick, pane stays hidden on gui=1) and the *only* real "show it" path (port ECO3 assets,
which is necessarily persistent and out of non-persistent scope).

### (A) SAFETY mechanism — mandatory before ANY car test (non-persistent)
The brick risk is entirely the **persisted** item16. Neutralize the loop at its source:
- Keep the energy item **RAM-only** — the current `/ss-energy-unlock.so` must only unhide the item in the live
  Settings list; it must **not** let the ON value be written into `wt.itz`. On NEW-GUI, AppSetup's
  `correctListModelSS` already forces item16 OFF in the persisted model — do **not** let the shim override that
  persistence pass (only override the in-memory display).
- Before any real-car run, verify/clear `APP_SETTING_ADVANCED_SPLIT_SCREEN` (and `…_BACK_UP`) in
  `/Data/mnt-wt/shared/public/wt.itz` so item16 onoff=OFF (position=item, low6=order, 0x40=OFF). Then a crash
  cannot recur on the next boot.
- Have a recovery foothold ready (dropbear/serial root per `inster-access-and-flash-map`) to clear `wt.itz`
  if a loop starts. This makes the whole experiment reboot-reversible.

### (B) PROPER consumer-side gate shim — re-impose the real precondition (non-persistent, option a)
Instead of (or in addition to) the AppSetup shim, add an `ld.so.preload` shim loaded into **AppHomeScreen**
that re-imposes `guiType==3` at the dispatch so the energy item is never composed on gui=1:
- Hook `AppHomeModel::setSsSet(int)` (file **0x7f2530**, exported via vtable/metaobject) or the SETSSSET
  dispatch, and **filter out plugin 41 / item 16** from the applied `ssSet` list unless the live `guiType==3`.
  (Read guiType the same way AppSetup does — from the launch args / shared config — or simply hard-skip
  plugin 41 since the Inster is always gui=1.)
- Effect: applyInfo still runs; everything except plugin 41 is applied; plugin 41 is dropped → **no unsafe
  compose, no crash, no loop.** Fully reboot-reversible (`/etc/ld.so.preload` + the `.so` live only in the live
  overlay / a RAM tmpfs; no writes to `/app`, `/rw_data`, `/etc`, `/Data` that persist).
- Trade-off: this is the *safe* outcome, so on gui=1 the pane stays hidden — i.e. it does not actually surface
  the widget. This is the honest answer to "re-impose the gate's real preconditions": on gui=1 those
  preconditions are never met, so the pane correctly does not show.

Static anchors for implementing (B): dispatch `0x86f837`; handler `SETSSSET 0x87dd60`; setter
`setSsSet 0x7f2530`; the persisted-value source is `QSharedMemory` read at `0x86ef47` (`FUN_00960850`).

### (C) To actually SHOW the widget on gui=1 safely (option c) — NOT non-persistent
The pane needs the ECO3 split-screen scene context. The NEW-GUI (`_UX30UI20`) theme would have to gain a
plugin-41 split-screen view + the `split_ic_ev_*` ECO3 assets and the context property the pane binds to. That
is a **theme/QML content change on disk** (`/app` or the theme partition) → inherently persistent and
signature-sensitive → **out of scope for a non-persistent fix**, and risky (CheckSign on signed apps). Noted
only for completeness; do not attempt as a RAM-only change.

### (b) "stub the missing object"
Not recommended: the missing object is a QtQuick scene/visual-parent created by the theme, not a stubbable C++
singleton. A fake would leave the pane parent-less and would itself likely trip QtQuick asserts. (B) is the
clean form of re-imposing the gate; (C) is the only correct way to actually render it.

---

## 5. File-offset index (all addresses are file offsets; Ghidra = +0x100000)

| What | file offset |
|---|---|
| `SplitScreenWorker::applyInfo()` entry (`0x86ef0b` = prologue `push %rbp`) | 0x86ef00 |
| shared-memory config read (`QSharedMemory::attach/data`, `FUN_00960850`) | call @ 0x86ef47 |
| "Have not data in share memory" string | 0xc63c1b |
| `"virtual void SplitScreenWorker::applyInfo()"` __PRETTY_FUNCTION__ | 0xc63d60 |
| JSON parse (`FUN_00962510`) | call @ 0x86f62c |
| registry count guard `*(int*)(DAT_0137be68+4) < 1` | 0x86f659 |
| **per-item handler dispatch `(*handler)(QJsonValue)` — trigger** | **0x86f837** |
| completion signal emit (`QMetaObject::activate` wrapper `FUN_00ca6bd0`, sig idx4) | 0xba6bd0 |
| applyInfo stack-canary fail (only in-fn abort) | 0x86fce5 → 0x870922 |
| handler `SETSSSET(QJsonValue)` | 0x87dd60 |
| `AppHomeModel::setSsSet(int)` (QSettings + D-Bus session-bus signal) | 0x7f2530 |
| handler `SetHomeWidgetAdvanced` → `setIsFullMode(bool)` | 0x87e380 / 0x8406e0 |
| registry static ctor (QMap::insert of key→{name,obj,fn}) | ~0x21b600 |
| model singleton getter (`operator new(0x4a0)`) | 0x7582b0 |
| **AppSetup** case-16 real gate (`guiType==3 && modem && navi && region!=RU`) | 0x513a70 |
| AppSetup shared "return true" (shim target) | 0x513a48 |
| AppSetup modem / navi / region getters | 0x3679c0 / 0x370cd0 / 0x3665e0 |

Decompiled sources saved under `tmp/ghidra_work/out/` (session-local): `fn_0096ef00.c` (applyInfo),
`fn_0097dd60.c` (SETSSSET), `fn_007f2530.c` (setSsSet), `fn_008582b0.c` (singleton), plus the other handlers.
