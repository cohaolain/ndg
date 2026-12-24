// Battery preconditioning page (module precond; sidebar DRIVE › Preconditioning). Tells the car an
// ultra-fast charger is ahead, the way the factory navigation does for a charger on the route, and counts the distance and
// time down, so the battery warms up for fast charging. Inster only (the car's own frames); the car's "battery
// conditioning" EV setting must be on.
// Actions (runner tap channel): 45 start / update (tapped again while running = new time/distance, no restart), 46 stop.
// Plan picks = settings PRECOND_MIN / PRECOND_KM / PRECOND_CONN (READ /tmp/.ndg_tap/aa/<KEY>_<v> + tap 62; 45 also reads the
// newest pick itself). Live: /tmp/.ndg_ptimer.json (the sender, 1 Hz), /tmp/.ndg_ptimer_status (the scripts),
// battery data from the CAN decoder (hub.c). ES5 only (Qt 5.4).
// Also shows preconditioning that Google Maps started through Android Auto (module aa-cluster-tbt, the marked block below:
// the relay's last line in /tmp/.ndg_cantx.json + its "stop for this route" marker) and can stop / resume it, and shows a
// battery the car armed by itself (its own navigation) instead of "Off".
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    property var set: ({})
    property string pending: ""
    property var tj: ({})                // sender status
    property string stLine: ""
    property real nowS: 0
    function readTo(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb(x.responseText || "") }
        try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") }
    }
    function setting(k, d) { return pg.set[k] !== undefined ? pg.set[k] : d }
    function pick(key, val) {
        var o = {}; for (var k in pg.set) o[k] = pg.set[k]; o[key] = val; pg.set = o; pg.hold(key, val)
        readTo("/tmp/.ndg_tap/aa/" + key + "_" + val, function(t) {
            if (t === "") { if (pg.hub) pg.hub.tapMsg = "choice file missing - re-plug the stick"; return }
            if (pg.hub) pg.hub.tap("core.settings-apply")
        })
    }
    // picks shown at once and held until /tmp/.ndg_settings.conf agrees (settings-apply can take several seconds on the
    // head unit; the old 4 s window let a toggle flip back before the save landed), at most 20 s
    property var held: ({})
    function hold(k, v) { var h = {}; for (var x in pg.held) h[x] = pg.held[x]; h[k] = { v: v, t: Date.now() }; pg.held = h; pg.pending = k }
    function unheld(o) { var h = {}, n = Date.now(); for (var k in pg.held) { var e = pg.held[k]; if (o[k] !== e.v && n - e.t < 20000) { o[k] = e.v; h[k] = e } }
                         pg.held = h; if (h[pg.pending] === undefined) pg.pending = ""; return o }
    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true
        onTriggered: pg.readTo("/tmp/.ndg_settings.conf", function(t) { if (t === "") return
            var o = {}, l = t.split("\n"); for (var i = 0; i < l.length; i++) { var m = l[i].match(/^([A-Z][A-Z0-9_]+)=(\d+)/); if (m) o[m[1]] = Number(m[2]) } pg.set = pg.unheld(o) }) }
    Timer { interval: 1000; running: pg.visible; repeat: true; triggeredOnStart: true
        onTriggered: {
            pg.nowS = Date.now() / 1000
            pg.readTo("/tmp/.ndg_ptimer.json", function(t) { var j = null; try { j = JSON.parse(t) } catch (e) { j = null } pg.tj = j ? j : ({}) })
            pg.readTo("/tmp/.ndg_ptimer_status", function(t) { pg.stLine = t.replace(/\s+$/, "") })
        } }

    // ---- Google Maps (Android Auto) preconditioning: filled by the aa-cluster-tbt block below; empty without that module ----
    property string mapsLine: ""            // the relay's last line ("" = none / stale)
    property int mapsMode: 0                // the stick's choice (0 off, 1 chargers, 2 any destination)
    property bool mapsStopped: false        // stopped for this route (RAM-only)
    property var mapsKm: mapsLine.match(/0x558 (\d+) km (\d+) min/)
    property var mapsKwM: mapsLine.match(/charger (\d+) kW|\((\d+) kW/)     // the charger's rated power, from the phone
    property string mapsKw: mapsKwM ? (mapsKwM[1] || mapsKwM[2]) + " kW " : ""
    property bool mapsOn: mapsMode > 0 && !mapsStopped && mapsLine !== "" && mapsLine.indexOf("CANCEL") < 0 && mapsLine.indexOf("invalid") < 0
                          && (mapsLine.indexOf("status 2") >= 0 || mapsKm !== null)
    // >>> mod:aa-cluster-tbt
    Timer { interval: 1000; running: pg.visible; repeat: true; triggeredOnStart: true
        onTriggered: {
            pg.mapsMode = pg.setting("AA_PRECOND", 0)
            pg.readTo("/tmp/.ndg_cantx.json", function(t) { var j = null; try { j = JSON.parse(t) } catch (e) { j = null }
                var l = ""; if (j && j.T && Date.now() / 1000 - Number(j.T) < 8 && j.mode === "nav-follow") {
                    var a = j.last || []; for (var i = a.length - 1; i >= 0; i--) if (String(a[i]).indexOf("precond-relay") >= 0) { l = String(a[i]).replace(/^\S+ /, ""); break } }
                pg.mapsLine = l })
            pg.readTo("/tmp/.ndg_pc_maps_stop", function(t) { var m = String(t).match(/^PC=(\d+)/m); pg.mapsStopped = !!m; if (m) pg.mapsMode = Number(m[1]) })
        } }
    function mapsStopTap() { if (pg.hub) pg.hub.tap("aa-cluster-tbt.maps-precond-stop") }
    function mapsResumeTap() { if (pg.hub) pg.hub.tap("aa-cluster-tbt.maps-precond-resume") }
    // <<< mod:aa-cluster-tbt
    // ---- sender state: "ptimer <conn> <km> km <min> min left <s> s of <total> s" ----
    property var pm: (tj && tj.state) ? String(tj.state).match(/^ptimer (\S+) (\d+) km (\d+) min left (\d+) s of (\d+) s/) : null
    property bool running: pm !== null && tj.T && (nowS - Number(tj.T)) < 5
    property int leftS: running ? Number(pm[4]) : 0
    property int totS: running ? Number(pm[5]) : 0
    property string lastLine: (tj && tj.last && tj.last.length) ? String(tj.last[tj.last.length - 1]) : ""
    property string scr: stLine.replace(/^\S+ /, "")            // drop the time
    // ---- battery (CAN decoder) ----
    function cv(K) { return (hub && hub.cOk && hub.cOk(K)) ? Number(hub.c[K]) : NaN }
    property real pcst: cv("PCST")
    property string carState: isNaN(pcst) ? "--" : (pcst === 2 ? "Heating" : (pcst === 1 ? "Armed" : "Idle"))
    property color carColor: pcst === 2 ? "#F0A04A" : (pcst === 1 ? "#5BD17A" : "#C9CDD2")
    function f0(v, u) { return isNaN(v) ? "--" : Math.round(v) + u }
    function mmss(s) { var m = Math.floor(s / 60), r = s % 60; return m + ":" + (r < 10 ? "0" : "") + r }

    // who is preconditioning: this page's timer, Google Maps (Android Auto), or the car by itself (its own navigation)
    property bool carOwn: !running && !mapsOn && (pcst === 1 || pcst === 2)
    property bool active: running || mapsOn || carOwn
    property string title: active ? (pcst === 2 ? "Battery heating" : (pcst === 1 ? "Battery armed" : "Telling the car…"))
                         : (scr.indexOf("error") === 0 ? "Couldn't start" : (scr.indexOf("off: finished") === 0 ? "Finished" : (mapsStopped ? "Stopped" : "Off")))
    property color tColor: active ? (pcst === 2 ? "#F0A04A" : "#5BD17A") : (scr.indexOf("error") === 0 ? "#F07A6A" : (mapsStopped ? "#D9A441" : "#C9CDD2"))
    property string sub: running ? ("Charger " + pm[2] + " km · " + pm[3] + " min ahead, counting down")
                       : (mapsOn ? ("Started by Google Maps" + (mapsKm ? ": " + mapsKw + "charger " + mapsKm[1] + " km · " + mapsKm[2] + " min ahead" : " for a " + mapsKw + "charger on the route"))
                       : (carOwn ? "Started by the car itself (its own navigation), not by NDG"
                       : (mapsMode > 0 && !mapsStopped && mapsLine.indexOf("under 50 kW") >= 0 ? "Google Maps: the " + mapsKw + "charger on the route is under 50 kW · not warmed"
                       : (mapsStopped ? "Google Maps preconditioning stopped for this route · Resume lets it carry on"
                       : (scr.indexOf("error") === 0 ? scr.replace(/^error: /, "")
                       : "Start about 15-30 min before a fast charger; the car's battery conditioning must be on")))))
    property int pMin: setting("PRECOND_MIN", 15)
    property int pKm: setting("PRECOND_KM", 0)
    property int pConn: setting("PRECOND_CONN", 3)
    function chip(on) { return on ? "#2E7D3E" : "#2B2D33" }

    Text { id: ttl; x: 0; y: 0; text: "Battery preconditioning"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: ttl.width + 16; y: 12; width: pg.width - x; elide: Text.ElideRight; text: "warms the battery for a fast charge, as the car's own navigation does"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }

    // ---------------- status + countdown ----------------
    NdgCard {
        id: sc; x: 0; y: 52; width: 560; height: pg.height - 52 - 30; title: "Preconditioning"; note: pg.running ? ["", "AC", "DC", "ultra-fast"][["none","AC","DC","ultra"].indexOf(pg.pm[1])] + " charger" : (pg.mapsOn ? "from Google Maps" : (pg.carOwn ? "car's own navigation" : ""))
        accent: pg.active
        help: "The car only warms the battery when its navigation says a fast charger is coming up. This does the same: it sends the factory 'charger on route' message (0x227, ultra-fast) and then the distance and time to it (0x558) every 5 s, counting both down to zero over the time you pick. At zero, on Stop, or when the stick is pulled it sends the factory cancel. It runs while you drive. Inster only. When Google Maps (Android Auto page › Battery preconditioning from Google Maps) is warming the battery for a charger on your route, this page shows it and Stop ends it for this route (Maps comes back with the next route, or with Resume); Start here overrides Maps with your own plan. Needs the car's battery-conditioning setting on. Every message is logged to the stick (PRECOND_<time>.log)."
        Row { x: 0; y: 0; spacing: 8; width: parent.width
            Text { id: stT; color: pg.tColor; font.family: "HKMC_FONT_B"; font.pixelSize: 28; text: pg.title; width: Math.min(implicitWidth, parent.width - 40); elide: Text.ElideRight }
            NdgProv { anchors.verticalCenter: stT.verticalCenter; glyph: "i"; visible: pg.stLine !== "" || pg.lastLine !== ""; info: "Script: " + pg.stLine + (pg.lastLine !== "" ? "\nSender: " + pg.lastLine : "") } }
        Text { x: 0; y: 38; width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: pg.sub }
        Canvas {
            id: ring; x: (parent.width - 250) / 2; y: 72; width: 250; height: 250
            property real frac: pg.running && pg.totS > 0 ? pg.leftS / pg.totS : (pg.mapsOn || pg.carOwn ? 1 : 0)
            onFracChanged: requestPaint()
            onPaint: {
                var c = getContext("2d"); c.reset(); var cx = width / 2, cy = height / 2, r = 108
                c.lineWidth = 16; c.strokeStyle = "#2A2C31"; c.beginPath(); c.arc(cx, cy, r, 0, 2 * Math.PI, false); c.stroke()
                if (ring.frac > 0) { c.strokeStyle = pg.pcst === 2 ? "#F0A04A" : "#5BD17A"; c.lineCap = "round"
                    c.beginPath(); c.arc(cx, cy, r, -Math.PI / 2, -Math.PI / 2 + 2 * Math.PI * ring.frac, false); c.stroke() }
            }
            Column { anchors.centerIn: parent
                Text { anchors.horizontalCenter: parent.horizontalCenter; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 54
                       text: pg.running ? pg.mmss(pg.leftS) : (pg.mapsOn && pg.mapsKm ? pg.mapsKm[2] + " min" : (pg.carOwn ? "on" : "--:--")) }
                Text { anchors.horizontalCenter: parent.horizontalCenter; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 18
                       text: pg.running ? ("of " + Math.round(pg.totS / 60) + " min") : (pg.mapsOn ? "to the charger (Maps)" : (pg.carOwn ? "by the car" : pg.pMin + " min planned")) } } }
        Row { x: 0; y: 340; spacing: 12
            Rectangle { width: 230; height: 52; radius: 26; color: goMa.pressed ? "#2E5E3A" : "#1F3626"; border.color: "#4CAF62"
                Text { anchors.centerIn: parent; text: pg.running ? "Update plan" : "Start"; color: "#E6F4EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 22 }
                MouseArea { id: goMa; anchors.fill: parent; onClicked: if (pg.hub) pg.hub.tap("precond.start") } }
            // Stop: this page's timer; else Google Maps' preconditioning (for this route); Resume undoes that
            Rectangle { property bool resume: !pg.running && pg.mapsStopped
                        width: 230; height: 52; radius: 26; color: resume ? (stMa.pressed ? "#2E5E3A" : "#1F3626") : (stMa.pressed ? "#5A2A26" : "#3A1E1E")
                        border.color: resume ? "#4CAF62" : "#B0503F"; opacity: pg.running || pg.mapsOn || resume ? 1 : 0.5
                Text { anchors.centerIn: parent; text: parent.resume ? "Resume Maps" : "Stop"; color: parent.resume ? "#E6F4EA" : "#F4D8D2"; font.family: "HKMC_FONT_R"; font.pixelSize: 22 }
                MouseArea { id: stMa; anchors.fill: parent
                            onClicked: { if (!pg.hub) return
                                         if (pg.running) pg.hub.tap("precond.stop")
                                         else if (parent.resume) pg.mapsResumeTap()
                                         else if (pg.mapsOn) pg.mapsStopTap() } } } }
        Text { x: 0; y: 404; width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: pg.mapsOn ? "Stop ends Google Maps' preconditioning for this route; it comes back with the next route."
                   : (pg.carOwn ? "The car's own navigation started this: end its route guidance to stop it."
                   : "Runs while you drive. Stops by itself at zero, with Stop, or when the stick is pulled.") }
    }

    // ---------------- plan ----------------
    property real rx: 560 + 12
    property real rw: pg.width - rx - 4
    NdgCard {
        x: pg.rx; y: 52; width: pg.rw; height: 250; title: "Plan"; note: "used at the next Start, or tap Update plan"
        help: "Arrive in = how long the countdown runs (the car typically starts heating about a minute after it arms). Distance = the km reported to the car at the start, scaled down with the time; Auto = the same number as the minutes (e.g. 15 km in 15 min). Charger = the connector class the factory navigation would report; ultra-fast gives the most warming."
        Column { x: 0; y: 0; spacing: 8; width: parent.width
            Repeater {
                model: [ { k: "PRECOND_MIN", t: "Arrive in", d: 15, o: [ { v: 5, t: "5 min" }, { v: 10, t: "10 min" }, { v: 15, t: "15 min" }, { v: 20, t: "20 min" }, { v: 30, t: "30 min" } ] },
                         { k: "PRECOND_KM", t: "Distance", d: 0, o: [ { v: 0, t: "Auto" }, { v: 5, t: "5 km" }, { v: 10, t: "10 km" }, { v: 20, t: "20 km" }, { v: 30, t: "30 km" }, { v: 50, t: "50 km" } ] },
                         { k: "PRECOND_CONN", t: "Charger", d: 3, o: [ { v: 1, t: "AC" }, { v: 2, t: "DC" }, { v: 3, t: "Ultra-fast" } ] } ]
                Item { width: parent.width; height: 48
                    property var row: modelData
                    Text { y: 12; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: row.t }
                    Row { x: 140; spacing: 8
                        Repeater { model: row.o
                            Rectangle { property bool sel: pg.setting(row.k, row.d) === modelData.v
                                width: Math.min(120, (pg.rw - 36 - 140 - 5 * 8) / 6); height: 44; radius: 12; color: pg.chip(sel); border.color: sel ? "#4CAF62" : "#43464D"
                                Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: sel ? "HKMC_FONT_B" : "HKMC_FONT_R"; font.pixelSize: 19; text: modelData.t }
                                MouseArea { anchors.fill: parent; onClicked: pg.pick(row.k, modelData.v) } } } } } }
            Text { width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
                   text: "Sends: " + (pg.pConn === 1 ? "AC" : (pg.pConn === 2 ? "DC" : "ultra-fast")) + " charger " + (pg.pKm > 0 ? pg.pKm : pg.pMin) + " km and " + pg.pMin + " min ahead, both counting down to 0" } }
    }

    // ---------------- battery ----------------
    NdgCard {
        id: bc; x: pg.rx; y: 52 + 250 + 12; width: pg.rw; height: pg.height - 30 - y; title: "Battery"; note: "live from the car"
        accent: pg.pcst === 1 || pg.pcst === 2
        help: "Battery state: Idle, Armed (the car accepted a charger on the route and is getting ready), Heating (the battery heater is on). The coolant pump runs and the coolant warms first; the module temperatures follow over several minutes. The heater draws about 2.5-3 kW."
        property real cw2: (width - 36 - 24) / 2
        Column { x: 0; y: 0; width: bc.cw2; spacing: 0
            NdgRow { label: "Battery state"; vsize: 22; value: pg.carState; valueColor: pg.carColor }
            NdgRow { label: "Battery temp min / max"; vsize: 20; value: pg.f0(pg.cv("BT_MIN"), "") + " / " + pg.f0(pg.cv("BT_MAX"), " °C") }
            NdgRow { label: "Coolant in / out"; vsize: 20; value: pg.f0(pg.cv("COOL_T1"), "") + " / " + pg.f0(pg.cv("COOL_T2"), " °C") }
            NdgRow { label: "Charge"; vsize: 20; value: isNaN(pg.cv("SOC")) ? "--" : pg.cv("SOC").toFixed(0) + " %" } }
        Column { x: bc.cw2 + 24; y: 0; width: bc.cw2; spacing: 0
            NdgRow { label: "Battery heater"; vsize: 22; value: isNaN(pg.cv("BT_HEATER")) ? "--" : (pg.cv("BT_HEATER") > 0 ? (pg.cv("BT_HEATER") / 1000).toFixed(1) + " kW" : "off")
                     valueColor: pg.cv("BT_HEATER") > 0 ? "#F0A04A" : "#F0F1F2" }
            NdgRow { label: "Battery chiller"; vsize: 20; value: isNaN(pg.cv("BT_CHILLW")) ? (pg.cv("BT_CHILLER") === 1 ? "on" : "--") : (pg.cv("BT_CHILLW") > 0 ? (pg.cv("BT_CHILLW") / 1000).toFixed(1) + " kW" : "off") }
            NdgRow { label: "Coolant pump"; vsize: 20; value: isNaN(pg.cv("COOL_ACT")) ? "--" : (pg.cv("COOL_ACT") > 0 ? "running" : "off") }
            NdgRow { label: "Outside"; vsize: 20; value: pg.f0(pg.cv("AMB"), " °C") } }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
