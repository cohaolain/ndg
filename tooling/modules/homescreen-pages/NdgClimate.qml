// Climate + thermal (read-only). Binds the vendor appClimateModel like Fidel10's ClimateTile, plus our receive-only CAN
// decode (ndg_canrx /tmp/.ndg_can.json via the hub). NEVER calls appClimateModel.setCANValueControl or any setter.
// e (thermal-power): cabin A/C compressor (on/off, kW, rpm) and PTC heater (on/off, kW) with a 4-min cycling
// strip, battery heater and chiller SIDE BY SIDE, the battery coolant pump (can1 0x4DE B0) and coolant temperatures.
// The strips come from ndg_canrx's "TH" history (2 s slots, strings of '0'..'9', computed in C), so the page only paints
// run-length rectangles when the strings change (car JS is interpreter-only). Keys and evidence: can-rx/FIELDS.md.
// NOTE (precond test): the thing "clicking on" every 15-75 s parked was the A/C COMPRESSOR at its minimum
// 800 rpm (~0.2 kW; can1 0x5F6 B0B1 = rpm), not the PTC (0x5F6 B7 stayed 0).
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    function lbl(s) { return hub ? hub.dl(s) : s }
    function dbgOnly(s) { return (hub && hub.debug === false) ? "" : s }   // source/provenance text: debug builds only           // debug_labels: technical detail only in debug builds
    property bool cm: typeof appClimateModel !== "undefined"
    property string unit: "°C"
    property int tick: 0
    function g(o, n) { try { var v = o[n]; return (v === undefined || v === null) ? "" : String(v) } catch (e) { return "" } }
    // appClimateModel.levelDriver/levelPassenger are STEP numbers, not degrees. Vendor conversion
    // (qml_new2.0/Climate/Component/QHMI_TextTempSliderBar.qml): degC = level*0.5 + 14 (1 decimal), degF = level + 56,
    // 255 = invalid, 0 = off. On-car: 22.5 C -> 17, 24.0 C -> 20 (confirms).
    function temp(n) { if (!cm) return "--"; var v = Number(g(appClimateModel, n)); if (isNaN(v) || v <= 0 || v >= 254) return "--";
        return unit === "°F" ? String(v + 56) : (Math.round((v * 0.5 + 14) * 100) / 100).toFixed(1) }
    function hv(k) { return hub ? hub.num(k) : NaN }
    function kw(w) { return isNaN(w) ? "--" : (w / 1000).toFixed(2) }
    function t0(v) { return isNaN(v) ? "--" : v.toFixed(0) }
    function src(k) { return (hub && hub.cOk(k)) ? hub.srcTag(hub.c[k + "_SRC"]) : "" }
    Timer { interval: 1000; running: true; repeat: true; triggeredOnStart: true; onTriggered: { if (pg.cm) pg.unit = (Number(pg.g(appClimateModel, "tempUnit")) === 2) ? "°F" : "°C"; pg.tick++ } }

    // ---- cycling history (ndg_canrx "TH") ----
    property var th: (hub && hub.c && hub.c.TH) ? hub.c.TH : null
    property string thKey: ""
    property int acStarts: 0
    property int ptcStarts: 0
    function starts(s) { var n = 0; if (!s) return 0; for (var i = 1; i < s.length; i++) if (s.charCodeAt(i) > 48 && s.charCodeAt(i - 1) === 48) n++; return n }
    onThChanged: {
        if (!th) return
        var k = th.ac + th.ptc + th.bh + th.pump; if (k === thKey) return
        thKey = k; acStarts = starts(th.ac); ptcStarts = starts(th.ptc); cabCv.requestPaint(); batCv.requestPaint()
    }
    // lanes: [[string, colour], ...] -> one row per lane, run-length rectangles, newest at the right (120 slots = 4 min)
    function paintLanes(c, W, H, L) {
        c.fillStyle = "#141518"; c.fillRect(0, 0, W, H)
        var n = L.length, lh = H / n, N = 120, bw = W / N
        for (var j = 0; j < n; j++) {
            var s = L[j][0] || "", y0 = j * lh, off = N - s.length, i = 0
            c.fillStyle = "#2A2C31"; c.fillRect(0, y0 + lh - 1, W, 1)
            c.fillStyle = L[j][1]
            while (i < s.length) {
                var lv = s.charCodeAt(i) - 48, k = i
                while (k < s.length && s.charCodeAt(k) - 48 === lv) k++
                if (lv > 0) { var h = (lh - 8) * (0.35 + 0.65 * Math.min(lv, 9) / 9); c.fillRect((off + i) * bw, y0 + lh - 3 - h, (k - i) * bw, h) }
                i = k
            }
        }
    }

    Text { x: 0; y: 0; text: "Climate"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 140; y: 12; text: pg.hub && pg.hub.debug === false ? "read-only · heating, A/C, battery thermal" : ("read-only · appClimateModel " + (pg.cm ? "ok" : "missing") + " · thermal + power from CAN"); color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }

    // d: the passenger value is hidden while it reads "--" (the Inster reports no separate passenger set point).
    // Driver-only = CAN0 0x132 byte4 bits2-3 == 1 (DRV_ONLY from ndg_canrx; vendor-exact: the 2D decoder feeds exactly these
    // bits to AppClimateModel::setDriverOnlyDisp). The vendor model's own driverOnly property is shown next to it.
    property string pasT: tick >= 0 ? temp("levelPassenger") : "--"
    property real drv: hv("DRV_ONLY")
    property string vdrv: (cm && tick >= 0) ? g(appClimateModel, "driverOnly") : ""
    NdgCard {
        x: 0; y: 52; width: 440; height: 262; title: "Set temperature"; note: pg.dbgOnly("vendor appClimateModel")
        Row { x: 0; y: 6; spacing: 28
            NdgBigValue { size: 76; value: pg.tick >= 0 ? pg.temp("levelDriver") : ""; unit: pg.unit; sub: "driver" }
            NdgBigValue { size: 76; visible: pg.pasT !== "--"; value: pg.pasT; unit: pg.unit; sub: "passenger" }
        }
        Rectangle {
            x: 0; y: 140; height: 40; width: dT.width + 36; radius: 20
            color: pg.drv === 1 ? "#2F4A37" : "#24262B"; border.color: pg.drv === 1 ? "#3E8E55" : "#3A3D44"; border.width: 1
            Text { id: dT; anchors.centerIn: parent; font.family: "HKMC_FONT_B"; font.pixelSize: 20
                   color: pg.drv === 1 ? "#6FD98A" : "#A3A8AE"
                   text: isNaN(pg.drv) ? "Driver only  --" : (pg.drv === 1 ? "Driver only  ON" : "Driver only  off") }
        }
        Text { x: 0; y: 188; color: "#565B62"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
               text: pg.lbl("CAN0 0x132 (vendor decode)" + (pg.vdrv !== "" ? " · vendor model driverOnly " + pg.vdrv : "")) }
    }

    // ---- cabin: A/C compressor + PTC heater, with the cycling strip ----
    property real acw: hv("ACW")
    property real ptcw: hv("PTCW")
    property real rpm: hv("AC_RPM")
    NdgCard {
        id: cCab; x: 452; y: 52; width: pg.width - 452; height: 262; title: "Cabin heating & A/C"
        note: "climate " + pg.kw(pg.hv("CLIMW")) + " kW" + (pg.hub ? " · " + pg.hub.srcTag(pg.hub.srca("clim")) : "")
        help: "A/C compressor: power can1 0x5F5 B2 ×40 W (or can0 0x56A), speed can1 0x5F6 B0B1 = rpm (800 rpm ≈ 0.2 kW is its minimum; it switches on/off at that speed when little heating/cooling is needed). In winter with the PTC at 0 the compressor is what heats the cabin (heat pump). PTC heater: can1 0x5F6 B7 ×40 W (or can0 0x56B). Strip = last 4 min in 2 s steps, bar height = power."
        Rectangle {
            id: tAc; x: 0; y: 0; width: 420; height: 96; radius: 10
            property bool on: pg.hv("AC_ON") === 1 || pg.acw > 0
            color: on ? "#1D3348" : "#24262B"; border.color: on ? "#3C76B0" : "#34373D"; border.width: 1
            Text { x: 14; y: 6; text: "A/C compressor"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            Text { x: 14; y: 30; text: tAc.on ? "ON" : "off"; color: tAc.on ? "#7FC0FF" : "#8A8F96"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { anchors.right: parent.right; anchors.rightMargin: 14; y: 30; text: pg.kw(pg.acw) + " kW"; color: "#F0F1F2"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { x: 14; y: 74; width: parent.width - 28; elide: Text.ElideRight; text: pg.lbl((isNaN(pg.rpm) ? "-- rpm" : pg.rpm.toFixed(0) + " rpm") + " · " + pg.src("ACW") + (pg.src("AC_RPM") !== "" ? " · speed " + pg.src("AC_RPM") : "")); color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
        }
        Rectangle {
            id: tPtc; x: 0; y: 106; width: 420; height: 96; radius: 10
            property bool on: pg.ptcw > 0
            color: on ? "#3E3020" : "#24262B"; border.color: on ? "#B07A35" : "#34373D"; border.width: 1
            Text { x: 14; y: 6; text: "Cabin PTC heater"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            Text { x: 14; y: 30; text: tPtc.on ? "ON" : "off"; color: tPtc.on ? "#F0B37A" : "#8A8F96"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { anchors.right: parent.right; anchors.rightMargin: 14; y: 30; text: pg.kw(pg.ptcw) + " kW"; color: "#F0F1F2"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { x: 14; y: 74; width: parent.width - 28; elide: Text.ElideRight; text: pg.lbl(pg.src("PTCW") !== "" ? pg.src("PTCW") : "no PTC data"); color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
        }

        Canvas {
            id: cabCv; x: 440; y: 0; width: parent.width - 440; height: 150
            onPaint: { var c = getContext("2d"); c.reset(); pg.paintLanes(c, width, height, [[pg.th ? pg.th.ac : "", "#4FA3F7"], [pg.th ? pg.th.ptc : "", "#E8A23A"]]) }
        }
        Text { x: 448; y: 4; text: "A/C"; color: "#7FB8F0"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
        Text { x: 448; y: 79; text: "PTC"; color: "#E8B25A"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
        Text { x: 440; y: 158; width: parent.width - 440; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: pg.th ? ("last " + Math.round(pg.th.n * pg.th.dt / 60) + " min · A/C " + pg.acStarts + " starts · PTC " + pg.ptcStarts + " starts · now →") : "history: waiting for ndg_canrx" }
        Text { visible: !pg.hub || pg.hub.debug; x: 440; y: 180; width: parent.width - 440; elide: Text.ElideRight; color: "#565B62"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
               text: "old can0: A/C " + pg.kw(pg.hv("ACW0")) + " · PTC " + pg.kw(pg.hv("PTCW0")) + "    new can1: A/C " + pg.kw(pg.hv("ACW1")) + " · PTC " + pg.kw(pg.hv("PTCW1")) }
    }

    // ---- battery heater | chiller (side by side) ----
    property real bh: hv("BT_HEATER")
    property real chw: hv("BT_CHILLW")
    property real pcst: hv("PCST")
    NdgCard {
        x: 0; y: 326; width: 440; height: 256; title: "Battery heater · chiller"; note: "battery care"
        Rectangle {
            id: tBh; x: 0; y: 0; width: 206; height: 100; radius: 10
            property bool on: pg.bh > 0
            color: on ? "#3E3020" : "#24262B"; border.color: on ? "#B07A35" : "#34373D"; border.width: 1
            Text { x: 14; y: 6; text: "Heater"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            Text { x: 14; y: 30; text: tBh.on ? "ON" : "off"; color: tBh.on ? "#F0B37A" : "#8A8F96"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { anchors.right: parent.right; anchors.rightMargin: 14; y: 30; text: isNaN(pg.bh) ? "--" : (pg.bh / 1000).toFixed(1) + " kW"; color: "#F0F1F2"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { x: 14; y: 78; width: parent.width - 28; elide: Text.ElideRight; text: pg.lbl(pg.src("BT_HEATER")); color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
        }
        Rectangle {
            id: tCh; x: 214; y: 0; width: 206; height: 100; radius: 10
            property bool on: pg.hv("BT_CHILLER") === 1
            color: on ? "#1D3540" : "#24262B"; border.color: on ? "#3F8FA8" : "#34373D"; border.width: 1
            Text { x: 14; y: 6; text: "Chiller"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            NdgProv { anchors.right: parent.right; anchors.rightMargin: 10; y: 8; info: "Chiller = the A/C compressor share for the battery (can0 0x135 B1 x40 W, vendor decode CR_Datc_BatteryCompPwrCon_W). Never seen above 0 yet (winter, no DC fast charge recorded)." }
            Text { x: 14; y: 30; text: tCh.on ? "ON" : "off"; color: tCh.on ? "#8FD6F0" : "#8A8F96"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { anchors.right: parent.right; anchors.rightMargin: 14; y: 30; text: isNaN(pg.chw) ? "--" : (pg.chw / 1000).toFixed(1) + " kW"; color: "#F0F1F2"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { x: 14; y: 78; width: parent.width - 28; elide: Text.ElideRight; text: "A/C share for the battery"; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
        }

        Text { x: 0; y: 112; width: parent.width; elide: Text.ElideRight; color: pg.pcst === 2 ? "#F0B37A" : "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 19
               text: "Preconditioning: " + (isNaN(pg.pcst) ? "--" : (pg.pcst === 2 ? "heating" : (pg.pcst === 1 ? "armed (heater in ~60 s)" : "idle"))) }
        Text { x: 0; y: 140; width: parent.width; elide: Text.ElideRight; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 19
               text: "Battery min / max  " + pg.t0(pg.hv("BT_MIN")) + " / " + pg.t0(pg.hv("BT_MAX")) + " °C" }
        Text { x: 0; y: 172; width: parent.width; elide: Text.ElideRight; color: "#565B62"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
               text: pg.lbl("heater CAN1 0x598 B3 / CAN0 0x57E · chiller CAN0 0x135 · state CAN1 0x4E2") }
    }

    // ---- battery coolant loop: pump + temperatures + strip ----
    property real pump: hv("COOL_ACT")
    property real ct1: { var v = hv("COOL_T1"); return isNaN(v) ? hv("BT_INLET") : v }
    property real ct2: { var v = hv("COOL_T2"); return isNaN(v) ? hv("BT_OUTLET") : v }
    NdgCard {
        x: 452; y: 326; width: 640; height: 256; title: "Battery coolant loop"; note: "CAN1 0x4DE"
        help: "Coolant pump = can1 0x4DE B0, raw 0-255. It runs only for battery conditioning: ramps 0 → 145 in 3.6 s when preconditioning arms (the whir), 104 while the battery heater runs, back to 145, then 0 ten seconds after it ends. The 12 V load rises ~85 W at 145 and ~33 W at 104 (a cube law), so it is a pump speed, not a valve. Coolant in / out = 0x4DE B1 / B2 (the same values as 0x598 B6 / 0x595 B0): 'in' warms first when the heater runs. Names are our reading, not a vendor decode."
        Rectangle {
            id: tPump; x: 0; y: 0; width: 280; height: 96; radius: 10
            property bool on: pg.pump > 0
            color: on ? "#1D3540" : "#24262B"; border.color: on ? "#3F8FA8" : "#34373D"; border.width: 1
            Text { x: 14; y: 6; text: "Coolant pump"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            NdgProv { anchors.right: parent.right; anchors.rightMargin: 10; y: 8; info: "Coolant pump speed command (can1 0x4DE B0, raw 0-255). The 12 V watts are an estimate from the LDC step (+85 W at 145, cube law). Pump identity inferred, not a vendor decode." }
            Text { x: 14; y: 30; text: tPump.on ? "ON" : "off"; color: tPump.on ? "#8FD6F0" : "#8A8F96"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { anchors.right: parent.right; anchors.rightMargin: 14; y: 30; text: isNaN(pg.pump) ? "--" : pg.pump.toFixed(0); color: "#F0F1F2"; font.family: "HKMC_FONT_B"; font.pixelSize: 30 }
            Text { x: 14; y: 74; width: parent.width - 28; elide: Text.ElideRight; text: pg.pump > 0 ? ("of 255 · ≈ " + Math.round(85 * Math.pow(pg.pump / 145, 3)) + " W (12 V)") : "of 255 · runs for battery conditioning"; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
        }

        NdgBigValue { x: 0; y: 104; size: 44; value: pg.t0(pg.ct1) + " / " + pg.t0(pg.ct2); unit: "°C"; sub: ""; src: "coolant in / out" }
        Canvas {
            id: batCv; x: 300; y: 0; width: parent.width - 300; height: 150
            onPaint: { var c = getContext("2d"); c.reset(); pg.paintLanes(c, width, height, [[pg.th ? pg.th.bh : "", "#F0B37A"], [pg.th ? pg.th.pump : "", "#7CC4F5"]]) }
        }
        Text { x: 308; y: 4; text: "heater"; color: "#F0B37A"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
        Text { x: 308; y: 79; text: "pump"; color: "#7CC4F5"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
        Text { x: 300; y: 158; width: parent.width - 300; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: pg.th ? ("last " + Math.round(pg.th.n * pg.th.dt / 60) + " min · now →") : "" }
    }

    NdgCard {
        x: 1104; y: 326; width: pg.width - 1104; height: 256; title: "Outside · fan"; note: "CAN0 0x1DF (raw − 40)"
        NdgBigValue { x: 0; y: 0; size: 56; value: isNaN(pg.hv("AMB")) ? "--" : String(pg.hv("AMB")); unit: "°C" }
        Column { x: 0; y: 92; width: parent.width; spacing: 0
            NdgRow { label: "Vendor ambient"; value: pg.cm && pg.tick >= 0 ? (pg.g(appClimateModel, "ambienTemp").replace(/\s+$/, "") || "--") : "--" }
            NdgRow { label: "Blower level"; value: pg.cm && pg.tick >= 0 ? (pg.g(appClimateModel, "mainBlower") || "--") : "--" }
            NdgRow { label: "Auto"; value: pg.cm && pg.tick >= 0 ? (pg.g(appClimateModel, "modeAutoDisp") || "--") : "--" }
        }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
