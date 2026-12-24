// Battery / Power page (cards). Sources, in order: our receive-only CAN decode (ndg_canrx /tmp/.ndg_can.json via the hub;
// each value's active source is shown, e.g. "CAN1 0x595"), then the vendor's own AppPHEVModel (same props as the factory
// EnergyConsumption screen). setPowerConsumptionTimer(true) is what the vendor screen calls on open; its handler only
// re-emits cached values (RE'd: no MICOM request, no transmit). "?" chip = provisional decode.
// d (battery-data): pack power BATT_KW = pack V x A (+ out / - in, so it shows total draw AND charging speed),
// battery temperatures, heater/chiller, and a charging-curve view (ndg_canrx records kW per 0.5 % SoC in /tmp/.ndg_chg.json,
// so the curve survives leaving the page) against the EVKX Inster Long Range curve. Field evidence: can-rx/FIELDS.md.
// Car JS is interpreter-only: the history is a fixed ring buffer (no array copies per tick), the curve file is read every 5 s.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    function lbl(s) { return hub ? hub.dl(s) : s }
    function dbgOnly(s) { return (hub && hub.debug === false) ? "" : s }   // source/provenance text: debug builds only           // debug_labels: technical detail only in debug builds
    property bool model: typeof AppPHEVModel !== "undefined"
    property int histLen: 300               // 2.5 min at the 500 ms sample rate
    property var ring: []                   // fixed-size ring (allocated once), rHead = next write slot
    property int rHead: 0
    property int rCount: 0
    property real kw: 0                     // shown power: pack power if known, else motor power
    property bool packKw: false             // kw is the pack (V x A) value
    property real motorKw: NaN
    property real peak: 0
    property real regen: 0
    property string kwSrc: ""
    property var e0: ({})          // energy counters when the page opened (for "since opened")
    property int tick: 0
    property string view: "time"            // "time" | "curve" (right half of the power card)
    // y axes: a "nice" grid step (1/2/2.5/5 x 10^n) giving ~4 lines over range r
    function niceStep(r) { var raw = Math.max(r, 0.001) / 4, p = Math.pow(10, Math.floor(Math.log(raw) / Math.LN10)), m = raw / p
                           return (m <= 1 ? 1 : (m <= 2 ? 2 : (m <= 2.5 ? 2.5 : (m <= 5 ? 5 : 10)))) * p }
    // charging / regen colour for the part of the power graph below 0 kW (Battery and Motor views)
    // plain strings, never a QML color: the car's Qt 5.4 Canvas took a color OBJECT for strokeStyle without updating the
    // style it compares string assignments against, so the next "#5BD17A" was skipped as "unchanged" and the line stayed
    // violet after regen ended. Every canvas style here is a string.
    property string negColor: "#B48CFF"
    property string negFill: "rgba(180,140,255,0.18)"
    function axisLabel(v) { return Math.abs(v - Math.round(v)) < 1e-6 ? Math.round(v).toFixed(0) : v.toFixed(1) }
    property bool viewPicked: false         // the user tapped a view: stop auto-switching
    property var chg: ({})                  // /tmp/.ndg_chg.json
    // (round 3): gauge + sparkline source, Battery (pack V x A, default) | Motor (motor / regen). The choice is kept in
    // hub.prefs when the hub offers it (survives page switches), else only while this page is open.
    // Default = the stick setting BAT_PSRC (NDG Settings › Battery page power): 0 auto = pack, else the motor with a clear
    // "motor only" label; 1 = pack only (no fallback: "--" when the car gives no pack values); 2 = motor.
    property string psrc: (hub && hub.prefs && hub.prefs.batPsrc) ? hub.prefs.batPsrc : ((hub && hub.batPsrc === 2) ? "motor" : "battery")
    property bool packOnly: !!(hub && hub.batPsrc === 1)
    // the Battery view shows the MOTOR value because this car gives no pack V/A (3D-High, 3D-Low, or not decoded yet)
    property bool motorOnly: psrc === "battery" && !packKw && !packOnly
    property bool noPack: psrc === "battery" && !packKw && packOnly
    function setPsrc(v) { psrc = v; try { if (hub && hub.prefs) hub.prefs.batPsrc = v } catch (e) {} ; graph.requestPaint() }
    property var ringM: []                  // motor kW ring, same slots as ring
    property real peakM: 0
    property real peakIn: 0                 // most negative pack power (charging or regen into the pack)
    // charge-curve reference (EVKX DC curve x0.95 = the same table the Maps EV model uses): on by default, tap to hide
    // another car: there is no charge curve for it, so the (Inster) reference starts hidden and is labelled as the Inster's
    property bool otherCar: !!(hub && hub.sup && hub.sup.class && hub.sup.class !== "inster")
    property bool showRef: (hub && hub.prefs && hub.prefs.batRefOff !== undefined) ? hub.prefs.batRefOff !== true : !otherCar
    function setRef(v) { showRef = v; try { if (hub && hub.prefs) hub.prefs.batRefOff = !v } catch (e) {} ; curve.requestPaint() }
    property real gv: psrc === "motor" ? (isNaN(motorKw) ? 0 : motorKw) : kw
    // EVKX "Hyundai INSTER Long Range" DC curve, charger output kW per display-SoC % (same table as ev-model/ev_aa_model_shim.c)
    property var evkx: [15,68,69,70,71,71,71,72,72,72,72,73,73,73,73,73,73,74,74,74,74,74,74,74,74,75,75,75,75,75,75,75,75,76,76,76,76,76,76,76,76,77,77,77,77,77,78,78,78,78,79,79,79,79,79,79,80,80,80,80,80,76,76,76,76,77,68,68,68,68,68,43,42,42,41,40,33,32,32,31,30,25,25,24,24,24,23,23,23,23,22,22,22,21,21,19,17,16,13,11,8]

    function pv(n) {
        try { if (!pg.model) return NaN; var v = AppPHEVModel[n]; return (v === undefined || v === null || v === "") ? NaN : Number(v) }
        catch (e) { return NaN }
    }
    function hv(k) { return hub ? hub.num(k) : NaN }
    // first key with a value: a car without the Inster's 0x595 / 0x598 still has the coolant temperatures in 0x4DE (Kona, #12)
    function hvOr(k, k2) { var v = hv(k); return isNaN(v) ? hv(k2) : v }
    // FAST feed power block (ndg_canrx /tmp/.ndg_fast.json "p", 100 ms; hub.f is only refreshed while hub.fastOn):
    // {ok,kw,v,a,mkw,rkw,ckw,ct 0/1 AC/2 DC,clw,hw,ldw}. null = not available -> the 500 ms state JSON is used.
    function fp() { return (hub && hub.fastOn && hub.f && hub.f.p && hub.f.p.ok === 1) ? hub.f.p : null }
    property int chgType: 0                 // 0 none / 1 AC / 2 DC (fast feed), else derived below
    function sv(k) { return hub ? hub.srcTag(hub.srca(k)) + hub.ago(k) : "" }
    function ct(k) { return (hub && hub.cOk(k)) ? hub.srcTag(hub.c[k + "_SRC"]) : "" }   // CAN source tag of a battery key
    // pick: CAN value (runner) if present, else vendor model prop; returns [value, source text]
    function pick(key, srcKey, vendorProp, fixedSrc) {
        var v = hv(key)
        if (!isNaN(v)) return [v, fixedSrc ? fixedSrc : sv(srcKey)]
        var m = vendorProp ? pv(vendorProp) : NaN
        if (!isNaN(m)) return [m, "vendor AppPHEVModel"]
        return [NaN, ""]
    }
    function fmtKW(w) { return isNaN(w) ? "--" : (w / 1000).toFixed(2) }
    function fmtN(v, d) { return (isNaN(v) || v < 0) ? "--" : v.toFixed(d || 0) }
    function fmtT(v) { return isNaN(v) ? "--" : v.toFixed(0) }
    function fmtMin(m) { return (isNaN(m) || m >= 65535 || m < 0) ? "--" : Math.floor(m / 60) + " h " + (Math.round(m) % 60) + " min" }

    property var soc: [NaN, ""]
    property var dte: [NaN, ""]
    // charging now: the decoder's session flag, or pack power going in with the charge flag set
    property bool charging: chgType > 0 || chg.ON === 1 || (packKw && kw < -0.5 && hv("CHG") === 1)
    function sample() {
        if (!hub) return
        // SoC: runner SoC is CAN when SRCA.soc is set, else its D-Bus value; vendor model if the runner has none
        var s = hv("SoC"), ss = hub.srca("soc")
        if (!isNaN(s) && ss !== "") soc = [s, hub.srcTag(ss)]
        else { var m = pv("display_Batlevel"); if (isNaN(m)) m = pv("batLevel"); soc = !isNaN(m) && m >= 0 ? [m, "vendor AppPHEVModel"] : [s, isNaN(s) ? "" : "D-Bus /PhevInterface"] }
        var r = hv("DTE"), rs = hub.srca("dte")
        if (!isNaN(r) && rs !== "" && rs !== "dbus") dte = [r, hub.srcTag(rs)]
        else { var md = pv("DTE"); dte = !isNaN(md) ? [md, "vendor AppPHEVModel"] : [r, isNaN(r) ? "" : "D-Bus /PhevInterface"] }
        // motor power (0x57D / vendor) - kept for the "motor" readout and as fallback when the pack values are missing
        var k = hv("kW"), ks = hub.srca("kw"), mk = NaN, msrc = ""
        if (ks !== "" && ks !== "dbus") { mk = k; msrc = hub.srcTag(ks) + hub.ago("kw") }
        else { var vk = pv("pwrInstantDrivingKw"); if (!isNaN(vk) && vk > -512) { mk = vk; msrc = "vendor AppPHEVModel" } else { mk = k; msrc = "D-Bus (no kW getter)" } }
        var p = fp()
        motorKw = p ? p.mkw : mk
        chgType = p ? p.ct : 0
        var b = hv("BATT_KW")
        if (p) { kw = p.kw; packKw = true; kwSrc = "CAN1 0x595 · fast feed" }
        else if (!isNaN(b)) { kw = b; packKw = true; kwSrc = ct("BATT_KW") }
        else if (packOnly) { kw = 0; packKw = false; kwSrc = "no battery V/A from this car (setting: battery only)" }
        else { kw = isNaN(mk) ? 0 : mk; packKw = false; kwSrc = "motor only · " + msrc }
        if (kw > peak) peak = kw
        if (packKw && kw < peakIn) peakIn = kw
        if (!isNaN(motorKw) && motorKw < regen) regen = motorKw     // regen = motor only (charging is not regen)
        if (ring.length !== histLen) { var a = [], am = []; for (var i = 0; i < histLen; i++) { a.push(0); am.push(0) } ring = a; ringM = am; rHead = 0; rCount = 0 }
        if (!isNaN(motorKw) && motorKw > peakM) peakM = motorKw
        ring[rHead] = kw; ringM[rHead] = isNaN(motorKw) ? 0 : motorKw; rHead = (rHead + 1) % histLen; if (rCount < histLen) rCount++
        if (view === "time") graph.requestPaint()
        if (e0.m === undefined && !isNaN(hv("EMOT"))) e0 = { m: hv("EMOT"), g: hv("EGEN"), c: hv("ECLIM"), t: Date.now() }
        tick++
    }
    function readChg() {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() {
            if (x.readyState !== XMLHttpRequest.DONE) return
            var j = null; try { j = JSON.parse(x.responseText) } catch (e) { j = null }
            if (!j || j.T === undefined || j.T === pg.chg.T) return
            pg.chg = j
            if (!pg.viewPicked && j.ON === 1) pg.view = "curve"
            if (pg.view === "curve") curve.requestPaint()
        }
        try { x.open("GET", "file:///tmp/.ndg_chg.json", true); x.send() } catch (e) {}
    }
    Timer { interval: 500; running: true; repeat: true; triggeredOnStart: true; onTriggered: pg.sample() }
    // gauge only, between samples, when the fast feed is live (cheap: no parsing here, hub.f is already an object)
    Timer { interval: 200; running: pg.hub !== null && pg.hub.fastOn; repeat: true
            onTriggered: { var p = pg.fp(); if (p) { pg.kw = p.kw; pg.motorKw = p.mkw; if (p.kw > pg.peak) pg.peak = p.kw; if (p.kw < pg.peakIn) pg.peakIn = p.kw; if (p.mkw > pg.peakM) pg.peakM = p.mkw; if (p.mkw < pg.regen) pg.regen = p.mkw } } }
    Timer { interval: 5000; running: true; repeat: true; triggeredOnStart: true; onTriggered: pg.readChg() }
    Component.onCompleted: { if (model) { try { AppPHEVModel.setPowerConsumptionTimer(true) } catch (e) { console.log("NDG: timer on failed " + e) } } }
    Component.onDestruction: { if (model) { try { AppPHEVModel.setPowerConsumptionTimer(false) } catch (e) {} } }

    // ---- header ----
    Text { x: 0; y: 0; text: "Battery"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    // fast CAN data never seen on this car (hub.fastNote(), ndg_canrx FAST_SEEN 0): the subtitle becomes a short amber note
    Text { x: 140; y: 12; width: pg.width - 140 - 500; elide: Text.ElideRight; property string fn: pg.hub ? pg.hub.fastNote() : ""
           text: fn !== "" ? fn : "traction battery · power · live"; color: fn !== "" ? "#D9A441" : "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: fn !== "" ? 18 : 20 }
    // e: drive controls (drive-controls analysis): mode can0 0x15D/0x05B (vendor-exact), regen level can1 0x202 B2>>4
    // (ours: 4 = i-PEDAL, 15 = Smart Cruise), motor torque can1 0x201 (x0.1, scale assumed). Fast feed rgl/tq while open.
    function modeName(m) { return m === 0 ? "Normal" : m === 1 ? "Sport" : m === 2 ? "Eco" : m === 8 ? "Eco+" : (isNaN(m) ? "--" : "mode " + m) }
    // : level 0 and "Auto" (smart regen) both read 0 in 0x202; no other frame on can0/can1 changes with Auto (FIELDS.md)
    function regenName(r) { return isNaN(r) || r < 0 ? "--" : r === 4 ? "i-PEDAL" : r === 15 ? "Smart Cruise" : r === 0 ? "0 / Auto" : "level " + r }
    property real rgl: { var p = fp(); return (p && p.rgl >= 0) ? p.rgl : hv("REGEN_LVL") }
    property real tq: { var m = hv("MOTOR_NM"), p = fp(); return isNaN(m) ? NaN : (p ? p.tq : m) }
    Text { anchors.right: parent.right; y: 10; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 22
           text: "Drive  " + pg.modeName(pg.hv("DRIVE_MODE")) + "  ·  regen " + pg.regenName(pg.rgl) + "  ·  " + (isNaN(pg.tq) ? "--" : pg.tq.toFixed(0)) + " Nm" }

    // ---- row 1: SoC | power ----
    NdgCard {
        id: cSoc; x: 0; y: 52; width: 470; height: 262; title: "State of charge"; note: pg.dbgOnly(pg.soc[1])
        NdgBigValue { x: 0; y: 0; size: 76; value: pg.fmtN(pg.soc[0], 1).replace(/\.0$/, ""); unit: "%" }
        NdgBigValue { x: 250; y: 22; size: 44; value: pg.fmtN(pg.dte[0]); unit: "km"; sub: ""; src: pg.hub && pg.hub.debug === false ? "range" : "range · " + pg.dte[1] }
        NdgBarMeter { x: 0; y: 134; width: parent.width; value: pg.soc[0]; target: pg.hv("TSOC") }
        Text { x: 0; y: 150; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 19
               text: "capacity " + (isNaN(pg.hv("CAPWH")) ? "--" : (pg.hv("CAPWH") / 1000).toFixed(1)) + " kWh   ·   BMS SoC " + pg.fmtN(pg.hv("BMSSOC"), 1) + " %" }
        Row { x: 0; y: 178; spacing: 6
            Text { color: "#565B62"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: pg.lbl("bar mark = AC target · CAN0 0x56D · CAN1 0x594 ×0.5") }
            NdgProv { width: 16; height: 16; radius: 8
                info: "Capacity (0x56D) and BMS SoC (can1 0x594, x0.5) are inferred from the byte layout; they match the car on two days (49.0 kWh, BMS SoC ~0.5-1 % below the display SoC) but no vendor code confirms them." } }
    }
    NdgCard {
        id: cPow; x: 482; y: 52; width: pg.width - 482; height: 262
        title: pg.psrc === "motor" ? "Motor · drive / regen" : (pg.noPack ? "Battery power · not available on this car" : (pg.motorOnly ? "MOTOR power only · no battery data" : (pg.charging ? "Battery power · charging" : "Battery power · out + / in −")))
        NdgGauge { x: 0; y: -14; width: 400; height: 230; value: pg.gv; peak: pg.psrc === "motor" ? pg.peakM : pg.peak; regen: pg.regen
                   src: ""; valueText: pg.noPack ? "--" : ""
                   footColor: pg.motorOnly || pg.noPack ? "#D9A441" : "#A3A8AE"
                   foot: pg.noPack ? "no battery V/A from this car · setting: battery only"
                       : pg.motorOnly ? "motor only: climate, 12 V, heater not included"
                       : pg.psrc === "motor" ? ("peak drive " + pg.peakM.toFixed(0) + " kW  ·  peak regen " + (-pg.regen).toFixed(0) + " kW")
                                             : ("peak out " + pg.peak.toFixed(0) + " kW  ·  peak in " + (-pg.peakIn).toFixed(0) + " kW") }
        // gauge footer per view (the maintainer): Battery = peak out / peak in; Motor = peak drive / peak regen (NdgGauge.foot)
        // Battery | Motor source switch (gauge + "last 2.5 min" graph)
        Row {
            x: 380; y: -40; spacing: 8
            Repeater {
                model: [ { v: "battery", t: "Battery" }, { v: "motor", t: "Motor" } ]
                Rectangle {
                    width: st.width + 28; height: 30; radius: 15
                    color: pg.psrc === modelData.v ? "#2F4A37" : (sma.pressed ? "#3A3D44" : "#2B2D33")
                    border.color: pg.psrc === modelData.v ? "#3E8E55" : "#43464D"; border.width: 1
                    Text { id: st; anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
                    MouseArea { id: sma; anchors.fill: parent; anchors.margins: -6; onClicked: pg.setPsrc(modelData.v) }
                }
            }
        }
        // view switch: last 2.5 min | charging curve
        Row {
            anchors.right: parent.right; y: -40; spacing: 8
            Repeater {
                model: [ { v: "time", t: "Last 2.5 min" }, { v: "curve", t: pg.charging ? "Charge curve ●" : "Charge curve" } ]
                Rectangle {
                    width: vt.width + 28; height: 30; radius: 15
                    color: pg.view === modelData.v ? "#2F4A37" : (vma.pressed ? "#3A3D44" : "#2B2D33")
                    border.color: pg.view === modelData.v ? "#3E8E55" : "#43464D"; border.width: 1
                    Text { id: vt; anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
                    MouseArea { id: vma; anchors.fill: parent
                        onClicked: { pg.view = modelData.v; pg.viewPicked = true; if (pg.view === "curve") { pg.readChg(); curve.requestPaint() } else graph.requestPaint() } }
                }
            }
        }
        Canvas {
            id: graph
            visible: pg.view === "time"
            x: 420; y: 6; width: parent.width - 420; height: 186
            property real ytop: 20
            onPaint: {
                var c = getContext("2d"); c.reset()
                var W = width, H = height, n = pg.rCount, L = pg.histLen, i, v, G = 60, PW = W - G, T0 = 24, PH = H - T0 - 10
                // y range: fitted to what is in view (always including 0), nice steps, labelled on the left
                var hi = 0, lo = 0
                var R = pg.psrc === "motor" ? pg.ringM : pg.ring
                for (i = 0; i < n; i++) { v = R[(pg.rHead - n + i + L) % L]; if (v > hi) hi = v; if (v < lo) lo = v }
                if (hi - lo < 2) hi = lo + 2
                var st = pg.niceStep((hi - lo) * 1.1)
                hi = Math.ceil(hi / st) * st; lo = Math.floor(lo / st) * st; if (hi === lo) hi = lo + st; ytop = hi
                function yv(v) { return T0 + PH - (v - lo) / (hi - lo) * PH }
                // Canvas fonts need a real family: HKMC_FONT_R is only a font substitution, which Context2D rejects ("font
                // families specified are invalid") and then ignores the WHOLE font string (size too: 10 px labels). New HD2.1 = its regular face. 18 px labels;
                // no "kW" over the axis any more (the caption line above the graph names the unit; at a real size the two collided).
                c.fillStyle = "#141518"; c.fillRect(0, 0, W, H)
                c.strokeStyle = "#2E3036"; c.lineWidth = 1; c.fillStyle = "#B4B9BF"; c.font = "18px 'New HD2.1', sans-serif"; c.textAlign = "right"
                for (var g = lo; g <= hi + st / 2; g += st) { c.beginPath(); c.moveTo(G, yv(g)); c.lineTo(W, yv(g)); c.stroke(); c.fillText(pg.axisLabel(g), G - 8, yv(g) + 6) }
                c.strokeStyle = "#555A61"; c.beginPath(); c.moveTo(G, yv(0)); c.lineTo(W, yv(0)); c.stroke()
                if (n < 2) return
                var dx = PW / (L - 1), x0 = G + (L - n) * dx
                // below 0 kW = energy going INTO the battery (charging / regen): drawn in its own colour, with a light fill
                // down to the 0 line; the segment that crosses 0 is split exactly at the crossing
                var cPos = pg.psrc === "motor" ? "#4FA3F7" : "#5BD17A", cNeg = pg.negColor, y0 = yv(0)
                c.lineWidth = 2.5
                for (i = 1; i < n; i++) {
                    var a = R[(pg.rHead - n + i - 1 + L) % L], b = R[(pg.rHead - n + i + L) % L], xa = x0 + (i - 1) * dx, xb = x0 + i * dx
                    var parts = (a < 0) === (b < 0) ? [[xa, a, xb, b]] : (function () { var xc = xa + a / (a - b) * dx; return [[xa, a, xc, 0], [xc, 0, xb, b]] })()
                    for (var k = 0; k < parts.length; k++) {
                        var q = parts[k], neg = q[1] < 0 || q[3] < 0
                        if (neg) {
                            c.fillStyle = pg.negFill; c.beginPath(); c.moveTo(q[0], y0); c.lineTo(q[0], yv(q[1])); c.lineTo(q[2], yv(q[3])); c.lineTo(q[2], y0); c.closePath(); c.fill()
                        }
                        c.strokeStyle = neg ? cNeg : cPos; c.beginPath(); c.moveTo(q[0], yv(q[1])); c.lineTo(q[2], yv(q[3])); c.stroke()
                    }
                }
            }
        }
        Text { visible: pg.view === "time"; x: 476; y: 4; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
               text: (pg.psrc === "motor" ? "motor kW · last 2.5 min · drive ↑ · regen ↓ (violet)" : "battery kW · last 2.5 min · out ↑ (use) · in ↓ (violet: charge / regen)") }
        Text { visible: pg.view === "time"; x: 426; y: 196; width: parent.width - 426; elide: Text.ElideRight; color: pg.motorOnly || pg.noPack ? "#D9A441" : "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: pg.hub && pg.hub.debug === false ? (pg.packKw ? (pg.fmtN(pg.hv("BATT_V"), 1) + " V × " + (isNaN(pg.hv("BATT_A")) ? "--" : pg.hv("BATT_A").toFixed(1)) + " A")
                                                                   : (pg.motorOnly ? "shown: motor power only (this car's battery voltage/current is not read); setting on the Android Auto page" : "battery voltage/current not available on this car")) : pg.packKw ? (pg.fmtN(pg.hv("BATT_V"), 1) + " V × " + (isNaN(pg.hv("BATT_A")) ? "--" : pg.hv("BATT_A").toFixed(1)) + " A · motor " + (isNaN(pg.motorKw) ? "--" : pg.motorKw.toFixed(0)) + " kW · " + pg.kwSrc)
                                 : pg.kwSrc + " (pack V/A not decoded yet)" }
        // charging curve: measured kW (battery side) per 0.5 % SoC vs EVKX x0.95 (DC) or the 10.5 kW OBC x0.9 (AC)
        Canvas {
            id: curve
            visible: pg.view === "curve"
            x: 420; y: 6; width: parent.width - 420; height: 186
            onPaint: {
                var c = getContext("2d"); c.reset()
                var W = width, H = height, P = pg.chg.P || [], pk = pg.chg.PK || 0, i, G = 60, T0 = 24, B = 24, PW = W - G, PH = H - T0 - B
                var dc = pk > 15 || pg.chgType === 2 || (P.length === 0 && pg.chgType !== 1)
                // y range: fitted to the measured curve and, when shown, the reference; nice steps, labelled
                var top = 0; for (i = 0; i < P.length; i++) if (P[i][1] > top) top = P[i][1]
                if (pg.showRef) for (i = 0; i < 100; i++) { var rv = dc ? pg.evkx[i] * 0.95 : 9.45; if (rv > top) top = rv }
                if (top < 3) top = dc ? 20 : 3
                var gs = pg.niceStep(top * 1.08), ymax = Math.ceil(top * 1.08 / gs) * gs
                function xs(s) { return G + s / 100 * PW }
                function yv(v) { return T0 + PH - Math.min(v, ymax) / ymax * PH }
                c.fillStyle = "#141518"; c.fillRect(0, 0, W, H)
                c.strokeStyle = "#2E3036"; c.lineWidth = 1; c.fillStyle = "#B4B9BF"; c.font = "18px 'New HD2.1', sans-serif"
                c.textAlign = "right"
                for (var g = 0; g <= ymax + gs / 2; g += gs) { c.beginPath(); c.moveTo(G, yv(g)); c.lineTo(W, yv(g)); c.stroke(); c.fillText(pg.axisLabel(g), G - 8, yv(g) + 6) }
                c.textAlign = "center"
                for (var s = 0; s <= 100; s += 20) { c.beginPath(); c.moveTo(xs(s), T0); c.lineTo(xs(s), T0 + PH); c.stroke(); c.fillText(s + "%", Math.min(Math.max(xs(s), G + 18), W - 24), H - 3) }
                // reference: dotted (even SoC % only = cheap dashes; Qt 5.4 has no setLineDash)
                c.strokeStyle = "#E8A23A"; c.lineWidth = 2
                if (pg.showRef) for (i = 0; i < 100; i += 2) {
                    var a = dc ? pg.evkx[i] * 0.95 : 9.45, b = dc ? pg.evkx[i + 1] * 0.95 : 9.45
                    c.beginPath(); c.moveTo(xs(i), yv(a)); c.lineTo(xs(i + 1), yv(b)); c.stroke()
                }
                if (P.length < 1) return
                c.strokeStyle = "#5BD17A"; c.fillStyle = "#5BD17A"; c.lineWidth = 3
                c.beginPath()
                for (i = 0; i < P.length; i++) { var px = xs(P[i][0]), py = yv(P[i][1]); if (i === 0 || P[i][0] - P[i - 1][0] > 1.5) c.moveTo(px, py); else c.lineTo(px, py) }
                c.stroke()
                if (P.length < 3) for (i = 0; i < P.length; i++) { c.beginPath(); c.arc(xs(P[i][0]), yv(P[i][1]), 4, 0, 2 * Math.PI); c.fill() }
            }
        }
        Text { visible: pg.view === "curve"; x: 476; y: 4; width: parent.width - 476 - 150; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
               text: "kW into the pack vs SoC 0-100 %" + (!pg.showRef ? "" : (((pg.chg.PK || 0) > 15 || pg.chgType === 2 || ((pg.chg.P || []).length === 0 && pg.chgType !== 1)) ? " · orange = reference (EVKX ×0.95, Maps model)" : " · orange = 10.5 kW OBC ×0.9")) + (pg.otherCar ? " · reference = the Inster's: no curve for this car" : "") }
        Rectangle {
            visible: pg.view === "curve"; anchors.right: parent.right; anchors.rightMargin: 6; y: 30; height: 30; width: rt.width + 24; radius: 15
            color: pg.showRef ? "#3E3020" : (rma.pressed ? "#3A3D44" : "#2B2D33"); border.color: pg.showRef ? "#B07A35" : "#43464D"; border.width: 1
            Text { id: rt; anchors.centerIn: parent; text: pg.showRef ? "Reference on" : "Reference off"; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
            MouseArea { id: rma; anchors.fill: parent; anchors.margins: -6; onClicked: pg.setRef(!pg.showRef) }
        }
        Text { visible: pg.view === "curve"; x: 426; y: 196; width: parent.width - 426; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: pg.chg.T === undefined ? "no charge seen since plug-in (recorded by ndg_canrx while the pack takes > 0.5 kW standing)"
                     : ((pg.chg.ON === 1 ? "charging · " : "last session · ") + pg.chg.SOC0 + " → " + pg.chg.SOC + " % · " + pg.chg.KWH + " kWh in · peak " + pg.chg.PK + " kW · " + Math.round(pg.chg.SECS / 60) + " min") }
    }

    // ---- row 2: charging | battery thermal | power split | energy counters ----
    property real cw: (pg.width - 36) / 4          // card width, 4 cards + 3 gaps of 12
    NdgCard {
        id: cChg; x: 0; y: 326; width: pg.cw; height: 256; title: "Charging"; note: "CAN0 0x55E · 0x56A"
        property real chgf: pg.hv("CHG")
        Text { x: 0; y: 0; width: parent.width; elide: Text.ElideRight; color: pg.charging ? "#6FD98A" : "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 28
               text: pg.charging && pg.kw > -0.5 ? "Charge session · paused" : pg.charging ? ((pg.chgType === 2 || (pg.chgType === 0 && (pg.hv("CHGQ") === 1 || -pg.kw > 12)) ? "DC " : "AC ") + (-pg.kw).toFixed(1) + " kW in")
                     : (isNaN(cChg.chgf) ? "--" : (cChg.chgf === 1 ? "Charge flag set, no power in" : "Not charging")) }
        Column {
            x: 0; y: 44; width: parent.width; spacing: 2
            NdgRow { label: "Target AC / DC"; value: pg.fmtN(pg.pick("TSOC", "", "batChgLvlNormal", "CAN0 0x55E")[0]) + " / " + pg.fmtN(pg.pick("TSOCQ", "", "batChgLvlFast", "CAN0 0x55E")[0]) + " %" }
            NdgRow { label: "Time left AC"; value: pg.fmtMin(pg.pick("RTIME", "", "portChgRemTime", "CAN0 0x55E")[0]) }
            NdgRow { label: "Time left DC"; value: pg.fmtMin(pg.pick("RTIMEQ", "", "fastChgRemTime", "CAN0 0x56A")[0]) }
            NdgRow { label: "Session"; vsize: 20
                     value: pg.chg.T === undefined ? "--" : (pg.chg.KWH + " kWh · " + Math.round(pg.chg.SECS / 60) + " min") }
        }
    }
    NdgCard {
        id: cTh; x: pg.cw + 12; y: 326; width: pg.cw; height: 256; title: "Battery thermal"; note: "CAN1 0x5D6 · 0x598"
        property real hw: pg.hv("BT_HEATER")
        property real cf: pg.hv("BT_CHILLER")
        // e: fixed 40 px rows (label, value, optional source line inside the row), alternating background +
        // separator, everything elided (the maintainer: rows ran into each other). Heater and chiller side by side.
        Column {
            x: 0; y: 0; width: parent.width; spacing: 0
            Rectangle {
                width: parent.width; height: 40; color: "#1F2125"; radius: 4
                Text { id: lb1; x: 8; y: 2; text: "Battery min / max"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl1.implicitWidth, parent.width * 0.6))) }
                Text { id: vl1; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: pg.fmtT(pg.hv("BT_MIN")) + " / " + pg.fmtT(pg.hv("BT_MAX")) + " °C"; color: "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb1.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: pg.lbl("modules · CAN1 0x5D6"); color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
                Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
            }
            Rectangle {
                width: parent.width; height: 40; color: "transparent"; radius: 4
                Text { id: lb2; x: 8; y: 2; text: "Coolant in / out"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 26 - Math.min(vl2.implicitWidth, parent.width * 0.6))) }
                NdgProv { x: Math.min(lb2.implicitWidth, lb2.width) + 14; y: 3; width: 18; height: 18; radius: 9; info: "Coolant inlet = can1 0x598 B6 (first to warm when the battery heater runs), out = can1 0x595 B0 (follows ~6 s later); the same values are in 0x4DE B1/B2, shown instead on a car that lacks one of those frames. The names are our reading, not a vendor decode." }
                Text { id: vl2; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: pg.fmtT(pg.hvOr("BT_INLET", "COOL_T1")) + " / " + pg.fmtT(pg.hvOr("BT_OUTLET", "COOL_T2")) + " °C"; color: "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 26 - Math.min(lb2.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: pg.lbl("CAN1 0x598 B6 / 0x595 B0"); color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
                Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
            }
            Item {
                width: parent.width; height: 40
            Rectangle {
                    width: (parent.width - 8) / 2; height: 40; color: "#1F2125"; radius: 4
                    Text { id: lb3; x: 8; y: 9; text: "Heater"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                           width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl3.implicitWidth, parent.width * 0.6))) }
                    Text { id: vl3; anchors.right: parent.right; anchors.rightMargin: 8; y: 7; text: isNaN(cTh.hw) ? "--" : (cTh.hw > 0 ? (cTh.hw / 1000).toFixed(1) + " kW" : "off"); color: cTh.hw > 0 ? "#F0B37A" : "#F0F1F2"
                           font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                           width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb3.implicitWidth, parent.width * 0.4)) }
                    Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
                }
            Rectangle {
                    x: (parent.width + 8) / 2; width: (parent.width - 8) / 2; height: 40; color: "transparent"; radius: 4
                    Text { id: lb4; x: 8; y: 9; text: "Chiller"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                           width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 26 - Math.min(vl4.implicitWidth, parent.width * 0.6))) }
                    NdgProv { x: Math.min(lb4.implicitWidth, lb4.width) + 14; y: 3; width: 18; height: 18; radius: 9; info: "Chiller = the A/C compressor share for the battery (can0 0x135 B1 x40 W, vendor decode CR_Datc_BatteryCompPwrCon_W). Never seen above 0 yet (winter, no DC fast charge recorded)." }
                    Text { id: vl4; anchors.right: parent.right; anchors.rightMargin: 8; y: 7; text: isNaN(cTh.cf) ? "--" : (cTh.cf === 1 ? pg.fmtKW(pg.hv("BT_CHILLW")) + " kW" : "off"); color: cTh.cf === 1 ? "#7CC4F5" : "#F0F1F2"
                           font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                           width: Math.min(implicitWidth, parent.width - 24 - 26 - Math.min(lb4.implicitWidth, parent.width * 0.4)) }
                    Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
                }
            }
            Rectangle {
                width: parent.width; height: 40; color: "#1F2125"; radius: 4
                Text { id: lb5; x: 8; y: 2; text: "Coolant pump"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 26 - Math.min(vl5.implicitWidth, parent.width * 0.6))) }
                NdgProv { x: Math.min(lb5.implicitWidth, lb5.width) + 14; y: 3; width: 18; height: 18; radius: 9; info: "can1 0x4DE B0, raw 0-255. Runs only for battery conditioning: 0 -> 145 when preconditioning arms, 104 while the heater runs. The 12 V load rises ~85 W at 145 and ~33 W at 104 (cube law), so it is a coolant pump speed, most likely the battery loop's. Name inferred, not a vendor decode." }
                Text { id: vl5; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: isNaN(pg.hv("COOL_ACT")) ? "--" : (pg.hv("COOL_ACT") > 0 ? "on · " + pg.hv("COOL_ACT").toFixed(0) + " / 255" : "off"); color: pg.hv("COOL_ACT") > 0 ? "#7CC4F5" : "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 26 - Math.min(lb5.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: pg.lbl("CAN1 0x4DE B0 · runs for battery conditioning"); color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
                Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
            }
            Rectangle {
                width: parent.width; height: 40; color: "transparent"; radius: 4
                Text { id: lb6; x: 8; y: 9; text: "Cell V min / max"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl6.implicitWidth, parent.width * 0.6))) }
                Text { id: vl6; anchors.right: parent.right; anchors.rightMargin: 8; y: 7; text: (isNaN(pg.hv("CV_MIN")) ? "--" : pg.hv("CV_MIN").toFixed(2)) + " / " + (isNaN(pg.hv("CV_MAX")) ? "--" : pg.hv("CV_MAX").toFixed(2)) + " V"; color: "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb6.implicitWidth, parent.width * 0.4)) }
            }
        }
    }
    // Power split exactly like the car's Energy information screen (vendor QHMI_EV_EnergyInfo_EnergyConsumption.qml):
    //   Climate      = A/C compressor + PTC heater - battery chiller (the chiller runs on the same compressor; the car
    //                  books that share to Battery care)
    //   Electronics  = LDC output (pwrInstantEclectric) = everything on the 12 V system
    //   Battery care = battery heater + battery chiller
    // Missing parts count as 0 (vendor drops negative/invalid parts the same way); all missing -> "--".
    function sumW(a) { var t = 0, n = 0; for (var k = 0; k < a.length; k++) if (!isNaN(a[k])) { t += a[k]; n++ } return n ? t : NaN }
    property real wAC: hv("ACW")
    property real wPTC: hv("PTCW")
    property real wChill: hv("BATW")
    property real wHeat: { var h = hv("HEATW"); return isNaN(h) ? hv("BT_HEATER") : h }
    property real wClim: { var c = sumW([wAC, wPTC]); if (isNaN(c)) return NaN; return Math.max(0, c - (isNaN(wChill) ? 0 : wChill)) }
    property real wCare: sumW([wHeat, wChill])
    // e (thermal-power): "Other / unaccounted" = pack power − (motor + A/C + PTC + LDC + battery heater), computed and
    // smoothed (3 s) by ndg_canrx (OTHER_KW, fast feed "okw"). Parked it is ~0 (everything accounted); driving it is the
    // drivetrain/inverter loss (DLOSS_KW = the fitted model); charging it is minus the charger's power. FIELDS.md "Power accounting".
    property real oKw: { var p = fp(); if (p && p.ook === 1) return p.okw; return hv("OTHER_KW") }
    property real dKw: { var p = fp(); if (p && p.ook === 1) return p.dlk; return hv("DLOSS_KW") }
    property bool oFlag: !isNaN(oKw) && !charging && ((dKw <= 0 && oKw > 0.3) || (dKw > 0 && oKw - dKw > 1.0))
    NdgCard {
        x: 2 * (pg.cw + 12); y: 326; width: pg.cw; height: 256; title: "Power split"; note: "as on the Energy screen"
        help: "Other / unaccounted = battery power minus everything listed above (motor + A/C + PTC + 12 V + battery heater), smoothed over ~3 s. Parked it should be ~0 (it measured -0.02 kW over 8 recordings). Driving it is the motor + inverter loss that the motor figure leaves out: about 0.5 kW coasting, 1-2 kW cruising, ~2 kW at 15-30 kW; 'expected' is that loss from a fit over 6 drives. Amber = more than expected (parked > 0.3 kW, or driving > 1 kW above the loss). While charging it is the charger's power."
        Column {
            x: 0; y: 0; width: parent.width; spacing: 0
            Rectangle {
                width: parent.width; height: 40; color: "#1F2125"; radius: 4
                Text { id: lb11; x: 8; y: 2; text: "Climate"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl11.implicitWidth, parent.width * 0.6))) }
                Text { id: vl11; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: pg.fmtKW(pg.wClim) + " kW"; color: "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb11.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: "A/C " + pg.fmtKW(pg.wAC) + " + PTC " + pg.fmtKW(pg.wPTC) + (isNaN(pg.wChill) ? "" : " − chiller " + pg.fmtKW(pg.wChill)); color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
                Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
            }
            Rectangle {
                width: parent.width; height: 40; color: "transparent"; radius: 4
                Text { id: lb12; x: 8; y: 2; text: "Electronics"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl12.implicitWidth, parent.width * 0.6))) }
                Text { id: vl12; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: pg.fmtKW(pg.hv("LDCW")) + " kW"; color: "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb12.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: "12 V (LDC) · 12 V battery " + pg.fmtN(pg.hv("V12SOC")) + " %"; color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
                Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
            }
            Rectangle {
                width: parent.width; height: 40; color: "#1F2125"; radius: 4
                Text { id: lb13; x: 8; y: 2; text: "Battery care"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl13.implicitWidth, parent.width * 0.6))) }
                Text { id: vl13; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: pg.fmtKW(pg.wCare) + " kW"; color: pg.hv("PCST") === 2 ? "#F0B37A" : "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb13.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: (pg.hv("PCST") === 2 ? "PRECONDITIONING · " : (pg.hv("PCST") === 1 ? "precond armed · " : "")) + "heater + chiller"; color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
                Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
            }
            Rectangle {
                width: parent.width; height: 40; color: "transparent"; radius: 4
                Text { id: lb14; x: 8; y: 2; text: "Driving (motor)"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl14.implicitWidth, parent.width * 0.6))) }
                Text { id: vl14; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: (isNaN(pg.motorKw) ? "--" : pg.motorKw.toFixed(0)) + " kW"; color: "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb14.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: pg.lbl("CAN1 0x524"); color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
                Rectangle { x: 0; y: 39; width: parent.width; height: 1; color: "#2A2C31" }
            }
            Rectangle {
                width: parent.width; height: 40; color: "#1F2125"; radius: 4
                Text { id: lb15; x: 8; y: 2; text: pg.charging ? "Other (charger in)" : "Other / unaccounted"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; elide: Text.ElideRight
                       width: Math.max(0, Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(vl15.implicitWidth, parent.width * 0.6))) }
                Text { id: vl15; anchors.right: parent.right; anchors.rightMargin: 8; y: 1; text: isNaN(pg.oKw) ? "--" : (pg.oKw > 0.005 ? "+" : "") + pg.oKw.toFixed(2) + " kW"; color: pg.oFlag ? "#F0B37A" : "#F0F1F2"
                       font.family: "HKMC_FONT_B"; font.pixelSize: 20; elide: Text.ElideRight; horizontalAlignment: Text.AlignRight
                       width: Math.min(implicitWidth, parent.width - 24 - 0 - Math.min(lb15.implicitWidth, parent.width * 0.4)) }
                Text { x: 8; y: 23; width: parent.width - 16; elide: Text.ElideRight; text: isNaN(pg.oKw) ? "pack − the rows above" : pg.charging ? "pack − loads = − charger" : (pg.dKw > 0 ? "expected loss " + pg.dKw.toFixed(1) + " kW" : "pack − rows above (parked ≈ 0)"); color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13 }
            }
        }
    }
    NdgCard {
        id: cEn; x: 3 * (pg.cw + 12); y: 326; width: pg.width - x; height: 256; title: "Energy since ignition"; note: "CAN0 0x56F"
        function wh(k) { var v = pg.hv(k); return isNaN(v) ? "--" : pg.fmtN(v) + " Wh" }
        function pct(k) { var t = 0, ks = ["EMOT", "ECLIM", "ELDC", "EHEAT"], v = pg.hv(k) + pg.tick * 0
            for (var n = 0; n < ks.length; n++) { var x = pg.hv(ks[n]); if (!isNaN(x)) t += x }
            return (isNaN(v) || t <= 0) ? "" : " · " + Math.round(v * 100 / t) + " %" }
        Column {
            x: 0; y: 0; width: parent.width; spacing: 0
            NdgRow { label: "Driving"; value: cEn.wh("EMOT") + cEn.pct("EMOT") }
            NdgRow { label: "Climate"; value: cEn.wh("ECLIM") + cEn.pct("ECLIM") }
            NdgRow { label: "Electronics"; value: cEn.wh("ELDC") + cEn.pct("ELDC") }
            NdgRow { label: "Battery care"; value: cEn.wh("EHEAT") + cEn.pct("EHEAT") }
            NdgRow { label: "Regen"; value: cEn.wh("EGEN") }
        }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
