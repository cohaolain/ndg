// Telemetry: do the logs the car can upload mention our tools? READ-ONLY view of /tmp/.ndg_telemetry.json, written by
// recon.telemetry-scan (runs at the end of every plug; "Scan now" re-runs it). Counts only; nothing is changed or deleted.
// Progress: /tmp/.ndg_telemetry_prog.json (state/T0/T/cat/scanned/cached/pending/mb/budget), rewritten after every batch.
// The scan is incremental (per-file cache) and time-boxed; files it had no time for are shown as "pending".
// Each source row carries how it leaves the car (m = pull | push | none, t trigger, x sent as, e evidence, c confidence),
// written by the scan from our RE (recon/README.md "Upload paths"). Tap a row for the details below the table.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    property var j: ({})
    property var p: ({})
    // columns = the scan's own marker list (j.keys: the built-in ones + any private TELEMETRY_MARKERS from ndg-private.conf)
    property var baseKeys: ["SINON", "NDG", "payload.sh", "usb-stick", "tcpdump", "dropbear", "AA-hotspot", "our-CANService", "NETDIAG"]
    property var nice: ({ "usb-stick": "USB stick", "AA-hotspot": "AA hotspot", "our-CANService": "our CANSvc" })
    property var keys: (pg.j && pg.j.keys && pg.j.keys.length) ? pg.j.keys : pg.baseKeys
    property var labels: pg.keys.map(function(k) { return pg.nice[k] || k })
    property int sel: 0
    property real colW: (pg.width - 36 - 380 - 130) / pg.keys.length
    function mLabel(m) { return m === "pull" ? "server pull" : (m === "push" ? "car pushes" : (m === "none" ? "not uploaded" : "?")) }
    function mColor(m) { return m === "pull" ? "#6E9BD8" : (m === "push" ? "#E08A4A" : (m === "none" ? "#5E9E6E" : "#6B7077")) }
    property var selCat: (pg.j.cats && pg.j.cats.length > pg.sel) ? pg.j.cats[pg.sel] : null
    function load() {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) { try { var o = JSON.parse(x.responseText); if (o && o.cats) pg.j = o } catch (e) {} } }
        try { x.open("GET", "file:///tmp/.ndg_telemetry.json", true); x.send() } catch (e) {}
        var y = new XMLHttpRequest()
        y.onreadystatechange = function() { if (y.readyState === XMLHttpRequest.DONE) { try { var o = JSON.parse(y.responseText); if (o && o.state) pg.p = o } catch (e) {} } }
        try { y.open("GET", "file:///tmp/.ndg_telemetry_prog.json", true); y.send() } catch (e) {}
        pg.now = Date.now() / 1000
    }
    property real now: 0
    Timer { interval: 3000; running: true; repeat: true; triggeredOnStart: true; onTriggered: pg.load() }
    function ago(t) { if (!t) return "--"; var s = Date.now() / 1000 - t; return s < 120 ? Math.round(s) + " s ago" : (s < 7200 ? Math.round(s / 60) + " min ago" : Math.round(s / 3600) + " h ago") }
    // running = the runner says so (tap) OR the progress file is fresh (the plug-time run is not started by the runner).
    // A stale "running" (> 2 min without a batch update, e.g. stick pulled mid-scan) is not trusted.
    property bool tapRunning: hub && hub.d && hub.d.RUNNING ? ("," + hub.d.RUNNING + ",").indexOf(",recon.telemetry-scan,") >= 0 : false
    property bool progRunning: pg.p.state === "running" && pg.now - pg.p.T < 120
    property bool scanning: tapRunning || progRunning
    function dur(s) { return s < 90 ? Math.round(s) + " s" : Math.round(s / 60) + " min" }
    function progText() {
        if (!pg.progRunning) return "starting…"
        return "scanning " + (pg.p.cat || "") + " · " + pg.p.scanned + " files (" + pg.p.mb + " MB) read, " + pg.p.cached + " unchanged · "
               + pg.dur(pg.now - pg.p.T0) + " of max " + pg.dur(pg.p.budget)
    }
    function lastText() {
        if (!pg.j.T) return "no scan yet (runs at the end of each plug)"
        var s = "last scan " + pg.ago(pg.j.T)
        if (pg.j.dur !== undefined) s += " · took " + pg.dur(pg.j.dur) + " · " + pg.j.scanned + " files read, " + pg.j.cached + " unchanged"
        if (pg.j.pending > 0) s += " · " + pg.j.pending + " not scanned yet (next scan continues)"
        return s + " · uplink: " + (pg.j.route || "?")
    }

    Text { x: 0; y: 0; text: "Telemetry"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 190; y: 12; text: "what the car could upload · does it mention our tools? · read-only"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    Rectangle { x: pg.width - 200; y: 0; width: 200; height: 46; radius: 23; color: scMa.pressed ? "#3A3D44" : "#2B2D33"; border.color: pg.scanning ? "#D9A441" : "#43464D"
        Text { anchors.centerIn: parent; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20
               text: pg.scanning ? ("scanning… " + (pg.progRunning ? pg.dur(pg.now - pg.p.T0) : "")) : "Scan now" }
        MouseArea { id: scMa; anchors.fill: parent; onClicked: if (pg.hub && !pg.scanning) pg.hub.tap("recon.telemetry-scan") } }

    NdgCard {
        x: 0; y: 52; width: pg.width; height: 438; title: "Mentions per upload source"
        note: pg.scanning ? pg.progText() : pg.lastText()
        Row { x: 0; y: 0; spacing: 0
            Text { width: 380; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "source · how it leaves the car (tap a row)" }
            Repeater { model: pg.labels
                Text { width: pg.colW; horizontalAlignment: Text.AlignHCenter; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 13; text: modelData } }
            Text { width: 130; horizontalAlignment: Text.AlignRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "files · size" } }
        Column { x: 0; y: 22; width: parent.width; spacing: 2
            Repeater { model: pg.j.cats ? pg.j.cats : []
                Item { id: rowI; width: parent.width; height: 39
                    property var cat: modelData
                    Rectangle { anchors.fill: parent; anchors.leftMargin: -8; anchors.rightMargin: -8; radius: 6
                                color: pg.sel === index ? "#24262C" : "transparent"; border.color: pg.sel === index ? "#3A3D44" : "transparent" }
                    MouseArea { anchors.fill: parent; onClicked: pg.sel = index }
                    Text { x: 0; y: 1; width: 250; elide: Text.ElideRight; color: modelData.total > 0 ? "#F0B37A" : "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.n }
                    Rectangle { x: 258; y: 3; width: 112; height: 20; radius: 10; color: "transparent"; border.color: pg.mColor(modelData.m); border.width: 1
                        Text { anchors.centerIn: parent; color: pg.mColor(modelData.m); font.family: "HKMC_FONT_R"; font.pixelSize: 13; text: pg.mLabel(modelData.m) } }
                    Text { x: 0; y: 23; width: 370; elide: Text.ElideRight; color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 12; text: modelData.t || modelData.u }
                    Row { x: 380; y: 4
                        Repeater { model: pg.keys
                            Text { width: pg.colW; horizontalAlignment: Text.AlignHCenter
                                   property int v: (rowI.cat && rowI.cat.hits && rowI.cat.hits[modelData] !== undefined) ? rowI.cat.hits[modelData] : 0
                                   color: v > 0 ? "#F0B37A" : "#3E4248"; font.family: "HKMC_FONT_B"; font.pixelSize: 18; text: rowI.cat.files ? String(v) : "–" } } }
                    Text { x: parent.width - 130; y: 2; width: 130; horizontalAlignment: Text.AlignRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                           text: modelData.files + " · " + (modelData.kb >= 1024 ? (modelData.kb / 1024).toFixed(1) + " MB" : modelData.kb + " KB") }
                    Text { x: parent.width - 130; y: 22; width: 130; horizontalAlignment: Text.AlignRight; color: "#D9A441"; font.family: "HKMC_FONT_R"; font.pixelSize: 12
                           visible: modelData.pending > 0; text: modelData.pending + " not scanned yet" } } } }
    }
    // details of the tapped source: how it is uploaded and how sure we are
    Column { x: 0; y: 498; width: pg.width; spacing: 3
        Text { width: parent.width; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 16; color: "#E6E8EA"
               text: pg.selCat ? (pg.selCat.n + "  ·  " + pg.mLabel(pg.selCat.m) + (pg.selCat.t && pg.selCat.t !== "-" ? "  ·  " + pg.selCat.t : "")) : "" }
        Text { width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 14; color: "#A3A8AE"
               text: pg.selCat && pg.selCat.x ? ("Sent as: " + pg.selCat.x + "   ·   Evidence: " + pg.selCat.e) : "" }
        Text { width: parent.width; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 14; color: "#8A8F96"
               text: pg.selCat && pg.selCat.c ? ("Confidence: " + pg.selCat.c) : "" }
        Text { width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 13; color: "#6B7077"
               text: "All uploads go TmsVcrmApp -> MOFManager (the only process with TLS) -> HTTPS to Hyundai's VCRM; server requests arrive over MQTT. A 'server pull' happens only when Hyundai asks for that car. "
                     + "Our tools show up in the DLT log via ApplicationManager's watchdog process list. 'SINON' is also the car's own USB-runner service, so it appears in normal logs." }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
