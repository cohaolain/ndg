// roll_our_own_aw_panel.qml — Inster 260128, Assistant-Window (split-screen) widget slot, Qt 5.4.1.
// RAM-only POC: bind-mount this over a BENIGN AW plugin's gui=1 inner screen file, e.g.
//   mount --bind /run/aw_panel.qml \
//     /app/plugins/CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml
// then place the Compass widget in a home widget slot (Edit-Widgets). Reverts on umount/reboot.
//
// Root is a PLAIN Item sized 640x720 — the AW inner-screen contract (NOT Q_BoderMain; that was the
// AppSetup contract). We reference ZERO plugin/ECO3 context models, so there is no missing-context
// abort on gui=1 (that is exactly what crashes vendor ElectricityUse plugin-41). We never touch
// ssSet/item16/wt.itz, so nothing persists and there is no crash-loop.
//
// Data: this panel runs INSIDE AppHomeScreen's QML engine, where the vendor's own live model
// `AppPHEVModel` is a global. We bind its live power props directly — the same ones the vendor
// EnergyConsumption screen uses (qml_new2.0/PHEV/.../QHMI_EV_EnergyInfo_EnergyConsumption*.qml):
//   pwrInstantDrivingKw (kW, <0 = regen, -512 floor), pwrInstantBattery / pwrInstantHeat /
//   pwrInstantClimateAcn / pwrInstantClimatePTCP / consumptionPower (W).
// setPowerConsumptionTimer(true) is what the vendor screen calls on open: AppHomeScreen then re-emits its
// CACHED values each tick (RE'd: onPowerConsumptionTimerTimeout = QMetaObject::activate only — no MICOM
// request, no CAN TX). Fallback if AppPHEVModel is missing: /tmp/.ndg_ui.json from ndg_runner.sh.

import QtQuick 2.0

Item {
    id: root
    width: 640
    height: 720                 // AW full-size; use 630 for the half-size slot

    property bool live: typeof AppPHEVModel !== "undefined"
    property real soc: 0
    property real kw: 0
    property real hp: 0
    property real dte: 0
    property real climW: 0
    property real auxW: 0
    property var  hist: []
    property int  histLen: 120
    // diagnostic (on-car: AppPHEVModel is NOT visible in the split-screen widget context) - which
    // vendor globals CAN we see here? Shown small at the bottom so the next car run tells us what to bind.
    property string seen: ""
    function probe() {
        var n = ["AppPHEVModel","AppHomeModel","appClimateModel","CompassWidgetModelAW","ElectricityUseWidgetModel","AppEVModel","HomeModel","QML_Handler","ConstantModel"], o = []
        for (var i = 0; i < n.length; i++) { var ok = false; try { ok = (eval("typeof " + n[i]) !== "undefined") } catch(e) {} if (ok) o.push(n[i]) }
        seen = o.join(" ")
    }

    function pv(name) { try { var v = AppPHEVModel[name]; return (v === undefined || v === null) ? 0 : Number(v) } catch(e) { return 0 } }
    function sampleVendor() {
        var k = pv("pwrInstantDrivingKw"); kw = (k <= -512) ? 0 : k
        climW = Math.max(0, pv("pwrInstantClimateAcn")) + Math.max(0, pv("pwrInstantClimatePTCP"))
        auxW = Math.max(0, pv("pwrInstantEclectric"))
        hp = kw * 1.341
        var h = hist.slice(); h.push(kw); if (h.length > histLen) h.shift(); hist = h
        graph.requestPaint()
    }
    function refreshJson() {   // SoC/range always from the daemon; kW too when AppPHEVModel is absent
        var x = new XMLHttpRequest();
        x.onreadystatechange = function() {
            if (x.readyState === XMLHttpRequest.DONE) {
                try {
                    var d = JSON.parse(x.responseText); if (!d) return;
                    soc = d.SoC || 0; dte = d.DTE || 0
                    if (!root.live) { kw = d.kW || 0; hp = d.HP || 0; hist = d.HIST || []; graph.requestPaint() }
                } catch (e) {}
            }
        };
        try { x.open("GET", "file:///tmp/.ndg_ui.json", true); x.send(); } catch (e) {}
    }

    Timer { interval: 1000; running: true; repeat: true; onTriggered: { if (root.live) root.sampleVendor(); root.refreshJson() } }
    Component.onCompleted: { probe(); if (live) { try { AppPHEVModel.setPowerConsumptionTimer(true) } catch(e) {} } refreshJson() }
    Component.onDestruction: { if (live) { try { AppPHEVModel.setPowerConsumptionTimer(false) } catch(e) {} } }

    Rectangle { anchors.fill: parent; color: "#0B0B0D" }

    Text {
        x: 40; y: 60; color: "#8FA0A6"; font.pixelSize: 28
        text: root.live ? "POWER (live, vendor model)" : "POWER (daemon feed)"
    }
    Column {
        x: 40; y: 104; spacing: 8
        Text { color: "#FFFFFF"; font.pixelSize: 44
               text: root.kw.toFixed(1) + " kW  (" + root.hp.toFixed(0) + " hp)" }
        Text { color: "#9FE0A0"; font.pixelSize: 26
               text: "SoC " + root.soc.toFixed(0) + "%     Range " + root.dte.toFixed(0) + " km" }
        Text { color: "#8FA0A6"; font.pixelSize: 22; visible: root.live
               text: "Climate " + (root.climW/1000).toFixed(1) + " kW   Electrics " + (root.auxW/1000).toFixed(1) + " kW" }
    }

    Text { x: 40; y: root.height - 40; color: "#5A6266"; font.pixelSize: 16; text: "models here: " + (root.seen || "none") }
    Canvas {
        id: graph
        x: 40; y: 260; width: root.width - 80; height: root.height - 320
        property real pmax: 120     // kW regen/draw window
        property real pmin: -48
        onPaint: {
            var ctx = getContext("2d"); ctx.reset();
            var W = width, H = height, n = root.hist.length;
            function yv(v) { return H - (v - pmin) / (pmax - pmin) * H; }
            ctx.fillStyle = "#0B0B0D"; ctx.fillRect(0, 0, W, H);
            // zero line
            ctx.strokeStyle = "#333"; ctx.beginPath(); ctx.moveTo(0, yv(0)); ctx.lineTo(W, yv(0)); ctx.stroke();
            if (n < 2) return;
            var dx = W / (n - 1);
            // filled areas: draw (green, >=0) and regen (blue, <=0)
            for (var pass = 0; pass < 2; pass++) {
                ctx.beginPath(); ctx.moveTo(0, yv(0));
                for (var i = 0; i < n; i++) {
                    var v = root.hist[i];
                    v = (pass === 0) ? Math.max(0, v) : Math.min(0, v);
                    ctx.lineTo(i * dx, yv(v));
                }
                ctx.lineTo((n - 1) * dx, yv(0)); ctx.closePath();
                ctx.fillStyle = (pass === 0) ? "rgba(80,200,120,0.35)" : "rgba(80,150,230,0.35)";
                ctx.fill();
            }
            // line
            ctx.beginPath();
            for (var j = 0; j < n; j++) {
                var px = j * dx, py = yv(root.hist[j]);
                if (j === 0) ctx.moveTo(px, py); else ctx.lineTo(px, py);
            }
            ctx.strokeStyle = "#7CF08A"; ctx.lineWidth = 2; ctx.stroke();
        }
    }
}
