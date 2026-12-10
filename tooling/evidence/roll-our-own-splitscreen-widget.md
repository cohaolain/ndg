# Roll-our-own split-screen (AW) widget — RAM-only QML injection, no vendor crash

**Target:** `firmwares/ioniq5_firmwares_output/extracted/rootfs/app/` (Inster EU `260128`, S5W_L / Gen5W_L, Qt 5.4.1).
**Question:** Can we render OUR OWN live EV-power QML in a split-screen (Assistant-Window / "AW") widget slot on gui=1,
RAM-only, WITHOUT the vendor ElectricityUse (plugin 41 / item16) crash?
**Method:** static QML + plugin-layout RE (`objdump`/`strings` not needed — the compose path is entirely on-disk QML).
Cross-ref: `energy-splitscreen-applyinfo-crash-fix.md`, memory `appsetup-qml-bridge`, `inster-energy-splitscreen-gui-gate`.

---

## TL;DR — FEASIBLE. Verdict: YES.

- Split-screen widgets ("Assistant Window" / AW) are **not** rendered by AppHomeScreen's own QML. Each is an
  **AW plugin** under `/app/plugins/<Name>/` that ships its **own on-disk QML tree** (`qml/`). AppHomeScreen
  loads the plugin's root QML as a `Component` (`AppHomeModel.listWidget[N].sourceInput`) and drops it into a
  home widget slot (`QWidgetItem` → inner `Loader`).
- Every plugin's AW root is a **plain `Item { width: 640; height: <model>.fullSize ? 720 : 630 }`** that contains
  a `Loader { source: "<RelativeScreenFile>.qml" }` — i.e. the actual visible screen is a **relative-path disk
  QML file**, read fresh (confirmed: **no `.qmlc`/`.jsc` caches anywhere under `/app/plugins`**). That is exactly
  the bind-mountable primitive we already validated in AppSetup.
- The ElectricityUse crash is **plugin-specific, not slot-specific**: `ElectricityUseWidget` has **only one**
  screen file and it binds ECO3-only context (`ElectricityUseWidgetScreenManagerModel.split_ic_ev_*`,
  `split_bg_line_*`) that the NEW-GUI (gui=1) theme never instantiates → QtQuick compose abort. **Benign AW
  plugins (Compass, Clock, PHEVVehicle, …) ship a dedicated NEW-GUI (`guiThemeType===1`) screen variant and
  render fine on gui=1.** Proof below.
- **Recipe:** bind-mount OUR QML (root `Item` 640×720, Canvas graph, async-XHR `/tmp` read) over a *benign*
  AW plugin's **gui=1 inner screen file**, then place that benign widget in a home widget slot via the normal
  Edit-Widgets UI. Our panel renders in the split slot. This uses the `listWidget[].sourceInput` path **only** —
  it never touches `ssSet` / item16 / plugin41 / `wt.itz`, so there is **no persisted state and no crash loop.**
- Async-XHR `file:///tmp/...` read is **already VALIDATED on this exact firmware** (AppSetup, same `libQt5Qml.so.5.4.1`):
  `evidence/VALIDATED-power-panel-async-xhr.png`. The AW plugins share that same shared library, so the read
  carries over (one honest caveat: not yet separately run inside an AW engine — see §5).

---

## 1. How a split-screen (AW) widget is actually composed

Home widget slots live in `app/share/AppHomeScreen/qml_new2.0/HomeScreen/Screen_HomeScreen_Widget.qml`
(`secondWidget`, `thirdWidget`) and the advanced/split layout. Each slot is a `QWidgetItem`:

```
// component/QWidgetItem.qml
Loader { id: load; sourceComponent: rootWidget.sourceComponent; asynchronous: true
         onLoaded: { load.item.sendMouseEventToHostApp.connect(onReceiveMouseEvent) } }
```
and the slot sets `sourceComponent: AppHomeModel.listWidget[N].sourceInput`.

`sourceInput` is a **`Component` the plugin framework builds from the plugin's root QML on disk**
(`<Plugin>.pluginspec → <mainqml>main.qml</mainqml>`). So the chain is:

```
AppHomeScreen slot (QWidgetItem.Loader)
  → plugin root QML  (/app/plugins/<Name>/qml/main.qml   — root: Item, exposes sendMouseEventToHostApp)
      → inner Loader { source: "<ScreenFile>.qml" }      — RELATIVE DISK PATH, theme-selected
          → the visible widget screen  ← ★ OUR HIJACK POINT ★
```

**Contract note (important):** the signal `sendMouseEventToHostApp` is expected on the **outer** `main.qml`
root (that is what `QWidgetItem.onLoaded` connects to). If we bind over the **inner** screen file, `main.qml`
is untouched and keeps that signal — so **our QML needs no special signals**. (Only if we bound over `main.qml`
itself would we have to declare `signal sendMouseEventToHostApp(...)`.) → **bind the inner file.**

## 2. Why ElectricityUse crashes but benign widgets don't (the gui=1 distinction)

`ElectricityUseWidget/qml/main_AW.qml` → `Loader.source = "QHMI_PHEVWidget_ScreenMain_AW.qml"` — a **single**
screen file with no theme branch. That file hard-references ECO3-pane context objects:
`ElectricityUseWidgetScreenManagerModel.split_ic_ev_menu_01 / split_bg_line_02 / …`. On gui=1 (NEW GUI) that
scene context is never created → the exact QtQuick/QtQml compose abort described in
`energy-splitscreen-applyinfo-crash-fix.md` (SIGABRT, segv=0). The crash is in **composing plugin-41's own
ECO3 QML in a NEW-GUI scene**, not in the slot machinery.

**Benign AW plugins branch on `guiThemeType` and ship a NEW-GUI screen** — proving the slot renders fine on gui=1:

```
// CompassWidget/qml/QHMI_CompassWidget_Main_AW.qml  (root: Item)
Loader { source:
    CompassWidgetModelAW.guiThemeType === 1 ? "QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml"   // ← gui=1 / NEW GUI
  : CompassWidgetModelAW.guiThemeType === 2 ? "QHMI_CompassWidget_ScreenMain_AW_GENESIS.qml"
  : CompassWidgetModelAW.guiThemeType === 3 ? "QHMI_CompassWidget_ScreenMain_AW_ECO3_0.qml"
  : "QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml" }
// QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml root:  Item { width:640; height: fullSize?720:630 }
```
```
// ClockWidget/qml/main.qml  (root: Item)
Loader { source: ClockWidgetModelAW.isStartLoading
   ? (clockType===2 ? "QHMI_ClockWidget_ScreenMain_AW_Analog.qml"
      : ((buyer===0 && guiThemeType===3) ? "QHMI_ClockWidget_ScreenMain_AW_DigitalClock.qml"
                                          : "QHMI_ClockWidget_ScreenMain_AW_Digital.qml"))   // ← gui=1 path
   : "" }
```
`PHEVVehicleWidget/qml/main_AW.qml` is the same shape (`Loader.source="QHMI_PHEVWidget_ScreenMain_AW.qml"`,
root `Item 640×(720|630)`).

So the slot + the AW-plugin loader are **theme-agnostic and safe**; only ElectricityUse's missing NEW-GUI
screen is the problem. Replacing a *benign* widget's gui=1 screen file with ours inherits the benign widget's
working NEW-GUI compose path.

## 3. The hijackable slot + root-type contract

- **Root type contract (inner screen file):** `import QtQuick 2.0` + root `Item { width: 640; height: 720 }`
  (use 720 = full-size; 630 half). **No vendor base type is required** (unlike AppSetup's `Q_BoderMain`) — the AW
  inner Loader accepts a plain `Item`. Do **not** reference any `<Plugin>…ModelAW` / `…ScreenManagerModel`
  context property (those may be absent / plugin-specific) — read our own `/tmp` JSON instead, so there is no
  missing-context dependency and therefore nothing that can abort the compose.
- **Recommended hijack file (primary):** `CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml`
  (unambiguous `guiThemeType===1` branch; Compass is a standard, always-selectable widget).
- **Alternative:** `ClockWidget/qml/QHMI_ClockWidget_ScreenMain_AW_Digital.qml` (Clock is always available).
  Or `PHEVVehicleWidget/qml/QHMI_PHEVWidget_ScreenMain_AW.qml` (EV-native, but verify it is in the slot list).
- **Placement:** select the chosen widget into a home widget slot via the normal Edit-Widgets flow
  (`EVT_GOTO_SCREEN_SUBMENU_EDIT_WIDGETS` → `Screen_HomeScreen_Submenu_EditWidget(_Advanced).qml`), or drive it
  live by selecting that plugin into `listWidget[N]`. This is the **ordinary `sourceInput` path** — it does
  **not** write `ssSet`/item16 and never invokes `SplitScreenWorker::applyInfo` for plugin 41.

## 4. Concrete RAM-only POC recipe (fully reboot-reversible)

Prereq: root foothold (dropbear/serial per `inster-access-and-flash-map`); the NDG daemon writing
`/tmp/.ndg_ui.json` (`ndg_daemon.sh` / `ndg_runner.sh`, passive session-DBus `/PhevInterface` reads — no CAN TX).

1. Stage our QML in tmpfs (no `/app` write):
   `cp power-widget/roll_our_own_aw_panel.qml /run/aw_panel.qml`   (file provided alongside this doc in `../payloads/`)
2. Bind-mount it over the benign widget's **gui=1 inner screen file** (VFS overlay; underlying RO `/app` untouched):
   ```
   mount --bind /run/aw_panel.qml \
     /app/plugins/CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml
   ```
3. Make the plugin reload its screen: place/re-place the Compass widget in a home widget slot (Edit-Widgets),
   or toggle its `isStartLoading`. The inner `Loader` re-reads the (now-bound) file → our panel renders.
4. **Revert:** `umount <that path>` (and remove `/run/aw_panel.qml`). A reboot also fully reverts (tmpfs + bind
   gone). **No writes to `/app`, `/rw_data`, `/etc`, `/Data`.** No `wt.itz` item16, so **no crash-loop risk.**

### POC QML skeleton (root `Item`, Canvas, async-XHR /tmp read)
See `../payloads/roll_our_own_aw_panel.qml`. Core:
```qml
import QtQuick 2.0
Item {
    id: root
    width: 640
    height: 720                         // AW full-size; 630 for half
    property real soc: 0; property real kw: 0; property real hp: 0; property real dte: 0
    property var hist: []
    function refresh() {                // ASYNC only — Qt 5.4 QML has no sync XHR
        var x = new XMLHttpRequest();
        x.onreadystatechange = function(){
            if (x.readyState === XMLHttpRequest.DONE) {
                try { var d = JSON.parse(x.responseText); if(!d) return
                      soc=d.SoC||0; kw=d.kW||0; hp=d.HP||0; dte=d.DTE||0; hist=d.HIST||[]
                      graph.requestPaint() } catch(e) {}
            }
        };
        try { x.open("GET","file:///tmp/.ndg_ui.json",true); x.send() } catch(e) {}
    }
    Timer { interval: 1000; running: true; repeat: true; onTriggered: root.refresh() }
    Component.onCompleted: refresh()
    Rectangle { anchors.fill: parent; color: "#0B0B0D" }
    Column { x: 40; y: 70; spacing: 8
        Text { color:"#FFFFFF"; font.pixelSize:40; text: root.kw.toFixed(1)+" kW ("+root.hp.toFixed(0)+" hp)" }
        Text { color:"#9FE0A0"; font.pixelSize:26; text: "SoC "+root.soc.toFixed(0)+"%   "+root.dte.toFixed(0)+" km" }
    }
    Canvas { id: graph; x: 40; y: 180; width: root.width-80; height: root.height-230
        property real pmax: 120; property real pmin: -48
        onPaint: { var ctx=getContext("2d"); ctx.reset(); var W=width,H=height,n=root.hist.length
            function yv(v){ return H-(v-pmin)/(pmax-pmin)*H }
            ctx.fillStyle="#0B0B0D"; ctx.fillRect(0,0,W,H)
            ctx.strokeStyle="#333"; ctx.beginPath(); ctx.moveTo(0,yv(0)); ctx.lineTo(W,yv(0)); ctx.stroke()
            if(n<2) return; var dx=W/(n-1); ctx.beginPath()
            for(var i=0;i<n;i++){ var px=i*dx,py=yv(root.hist[i]); i?ctx.lineTo(px,py):ctx.moveTo(px,py) }
            ctx.strokeStyle="#7CF08A"; ctx.lineWidth=2; ctx.stroke() }
    }
}
```
This reuses the proven `ndg_power_panel.qml` logic; the only change vs the AppSetup payload is the **root type
(`Item` instead of `Q_BoderMain`)** and the **size (640×720)** to satisfy the AW inner-screen contract.

## 5. Does AppHomeScreen's QML engine allow our async-XHR /tmp read?

**Yes, with one caveat.** Qt 5.4 QML permits `file://` XHR **reads** by default (only writes are gated, via
`QML_XHR_ALLOW_FILE_WRITE`). We have already VALIDATED an identical async-XHR `file:///tmp/.ndg_ui.json` read
rendering live data on this exact firmware image in the AppSetup engine
(`evidence/VALIDATED-power-panel-async-xhr.png`; the sync-XHR failure mode is documented in
`xhr-root-cause-sync-not-supported.png`). AW plugins are loaded **into the same process family and link the same
`libQt5Qml.so.5.4.1`**, so the XHR semantics are identical. **Caveat:** this has not yet been separately executed
inside an AW plugin's QML engine (no live VM run of this specific bind). It is governed by the same shared
library and default policy, so it is expected to work; confirm on first live bind. Nothing about the read is
plugin-specific (no context model, no import beyond `QtQuick 2.0`).

## 6. Why this avoids the crash entirely (invariants)

- Uses `AppHomeModel.listWidget[].sourceInput` (ordinary widget placement) — **never** `ssSet`/`setSsSet`
  (file `0x7f2530`) / item16 / plugin41 / `SplitScreenWorker::applyInfo` (`0x86ef00`).
- Nothing is persisted: no `/Data/mnt-wt/shared/public/wt.itz` `APP_SETTING_ADVANCED_SPLIT_SCREEN` write, so no
  boot-time re-apply and **no crash-loop** even if our panel had a bug (worst case: a single failed Loader, logged,
  non-fatal — the benign host widget scene is intact).
- Our QML references only `QtQuick 2.0` primitives + `/tmp` JSON — no ECO3/`split_ic_ev_*` context, which is the
  one thing that aborts on gui=1.
- Bind-mount is a RAM-only VFS overlay over RO `/app`; `umount`/reboot reverts. No writes to `/app`, `/rw_data`,
  `/etc`, `/Data`.

## 7. File-path index
| What | path |
|---|---|
| Slot wrapper (connects `sendMouseEventToHostApp` on OUTER root) | `app/share/AppHomeScreen/qml_new2.0/component/QWidgetItem.qml` |
| Home widget slots | `app/share/AppHomeScreen/qml_new2.0/HomeScreen/Screen_HomeScreen_Widget.qml` |
| Crashing plugin (single ECO3-only screen) | `app/plugins/ElectricityUseWidget/qml/{main_AW,QHMI_PHEVWidget_ScreenMain_AW}.qml` |
| **Primary hijack target (gui=1 inner file)** | `app/plugins/CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml` |
| Alt hijack targets | `app/plugins/ClockWidget/qml/QHMI_ClockWidget_ScreenMain_AW_Digital.qml`, `app/plugins/PHEVVehicleWidget/qml/QHMI_PHEVWidget_ScreenMain_AW.qml` |
| Proven payload (AppSetup variant) | `dev/tooling/ndg_power_panel.qml` |
| POC payload (AW/Item variant) | `dev/tooling/modules/power-widget/roll_our_own_aw_panel.qml` |
