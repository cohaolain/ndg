// Android Auto page card (slot "aa-pre": the left column, above the display size): Google Maps -> battery preconditioning
// (AA_PRECOND). Loaded by NdgSlot with pg (the Android Auto page: set, pick(), readFile(), km(), chip(), cw) and hub.
// Live data (all RAM, read-only here): the phone's guidance record, the relay's last line in the sender's status file
// (CANService nav-follow), and /tmp/.ndg_pc_maps_stop (a "stop for this route": RAM holds AA_PRECOND=0, the marker the
// real value; aa-cluster-tbt/_pcstop.sh). Buttons: "This destination is a charger" (adds the current destination to the
// charger list, RAM + the stick), "Stop for this route" / "Resume".
import QtQuick 2.3

Item {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 400
    height: 320

    property var nav: ({})
    property real navAge: -1
    property var tx: ({})
    property string pcLast: ""
    property int stopReal: -1            // the stick's AA_PRECOND while stopped for this route; -1 = not stopped
    function rd(path, cb) { if (cc.pg) cc.pg.readFile(path, cb) }
    function refresh() {
        rd("/tmp/.ndg_aa_nav.json", function(t) {
            var j = null; try { j = JSON.parse(t.trim()) } catch (e) { j = null }
            if (j && j.seq === j.end) { cc.nav = j; cc.navAge = (Date.now() - j.T) / 1000 } else { cc.nav = ({}); cc.navAge = -1 }
        })
        rd("/tmp/.ndg_cantx.json", function(t) {
            var j = null; try { j = JSON.parse(t) } catch (e) { j = null }
            if (!j) return
            cc.tx = j
            var a = j.last || []
            for (var i = a.length - 1; i >= 0; i--) { var l = String(a[i]); if (l.indexOf("precond-relay") >= 0) { cc.pcLast = l; break } }
        })
        rd("/tmp/.ndg_pc_maps_stop", function(t) { var m = String(t).match(/^PC=(\d+)/m); cc.stopReal = m ? Number(m[1]) : -1 })
    }
    Timer { interval: 1000; running: cc.visible; repeat: true; triggeredOnStart: true; onTriggered: cc.refresh() }

    function km(m) { return cc.pg ? cc.pg.km(m) : String(m) }
    function strip(s) { return String(s).replace(/^\S+ /, "") }
    property bool navLive: navAge >= 0 && navAge < 3.5
    property bool guiding: navLive && nav.active === 1
    property bool stopped: stopReal >= 0
    // the chips show the stick's choice (RAM says 0 while stopped for this route)
    property int pcMode: stopped ? stopReal : (cc.pg ? (cc.pg.set.AA_PRECOND || 0) : 0)
    property string pcRaw: strip(pcLast)
    property var pcKm: pcRaw.match(/0x558 (\d+) km (\d+) min/)
    property bool pcCancel: pcRaw.indexOf("CANCEL") >= 0 || pcRaw.indexOf("invalid") >= 0
    property bool pcActive: pcMode > 0 && !stopped && !pcCancel && (pcRaw.indexOf("status 2") >= 0 || pcKm !== null)
    property bool pcAc: pcRaw.indexOf("AC-only") >= 0
    // the charger's rated power: what the relay is using, else the phone's marking of the next charging stop (-1 = none)
    property var pcKwM: pcRaw.match(/charger (\d+) kW|\((\d+) kW/)
    property int navKw: { var i = Number(nav.next_charger); var a = String(nav.dchg || "").split("|")
                          if (!guiding || !(i >= 0) || i >= a.length) return -1
                          var k = parseInt(a[i]); return isNaN(k) ? -1 : k }
    property int pcKw: navKw >= 0 ? navKw : ((pcActive || pcAc) && pcKwM ? Number(pcKwM[1] || pcKwM[2]) : -1)
    property var pcRule: pcRaw.match(/charger by ([^)]*\))|charger by ([^;)]*)/)
    property string pcTitle: pcMode === 0 ? "Off"
                           : (stopped ? "Stopped for this route"
                           : (pcActive ? "Battery warming for the charger"
                           : (pcCancel ? "Cancelled (guidance ended)"
                           : (guiding ? (pcAc || (pcKw >= 0 && pcKw < 50) ? "Charger under 50 kW: not warmed"
                                      : (pcRaw.indexOf("hold") >= 0 && pcMode === 1 ? "No charger on this route" : "Waiting…")) : "Waiting for guidance"))))
    property color pcColor: pcMode === 0 ? "#C9CDD2" : (pcActive ? "#5BD17A" : "#D9A441")
    property bool marked: false
    Timer { id: markT; interval: 6000; onTriggered: cc.marked = false }

    NdgCard {
        width: cc.width; height: cc.height; title: "Battery preconditioning from Google Maps"; note: "while driving"
        accent: cc.pcActive
        help: "Does what the car's own navigation does for a charger on the route: one 'charger on route' message when guidance starts or the charger changes, then distance/time to it every 5 s. "
            + "On our car the battery armed < 1 s after it and the heater started ~60 s later. Cancelled like the car does when guidance ends (10 s grace for phone hiccups), Android Auto disconnects, or this is set Off. "
            + "Which stop is a charger: only the phone's own charging-station marking (Maps sets it for a charger destination and for every charging stop it plans, with the charger's power), or a destination you marked with the button below. No guessing from names. "
            + "The charger's power is shown below. A charger under 50 kW is never warmed for, in either mode. 'Any destination' warms the battery for every other route. Needs the car's battery-conditioning setting ON. "
            + "Stop for this route: the car gets the cancel at once and Maps leaves the battery alone until this route ends (guidance stops or the destination changes); your choice above stays saved. Resume undoes it. Also on the Preconditioning page."
        Row { x: 0; y: 0; spacing: 12
            Repeater {
                model: [ { v: 0, t: "Off", d: "car's own nav only" }, { v: 1, t: "Chargers", d: "stop is a charger" }, { v: 2, t: "Any destination", d: "every route" } ]
                Rectangle { width: (cc.width - 36 - 24) / 3; height: 70; radius: 14; color: cc.pg ? cc.pg.chip(cc.pcMode === modelData.v) : "#2B2D33"; border.color: cc.pcMode === modelData.v ? "#4CAF62" : "#43464D"
                    Text { x: 14; y: 8; width: parent.width - 24; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22; text: modelData.t }
                    Text { x: 14; y: 42; width: parent.width - 24; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.d }
                    MouseArea { anchors.fill: parent; onClicked: if (cc.pg) cc.pg.pick("AA_PRECOND", modelData.v) } } } }
        Row { x: 0; y: 82; spacing: 8; width: parent.width
            Text { id: pcT; color: cc.pcColor; font.family: "HKMC_FONT_B"; font.pixelSize: 24; text: cc.pcTitle; width: Math.min(implicitWidth, parent.width - 40); elide: Text.ElideRight }
            NdgProv { anchors.verticalCenter: pcT.verticalCenter; glyph: "i"; visible: cc.pcMode > 0
                      info: cc.stopped ? "Stopped for this route: Maps preconditioning comes back with the next route, or tap Resume."
                                       : "Last step: " + (cc.pcRaw !== "" ? cc.pcRaw : "nothing yet") } }
        Column { x: 0; y: 116; width: parent.width; spacing: 0
            NdgRow { label: "Charger"; vsize: 20
                     value: (cc.pcKw >= 0 ? cc.pcKw + " kW" : "") + (cc.pcActive && cc.pcKm ? ((cc.pcKw >= 0 ? " · " : "") + cc.pcKm[1] + " km · " + cc.pcKm[2] + " min away") : (cc.pcKw >= 0 ? "" : "--"))
                     detail: cc.pcRule ? "found by " + (cc.pcRule[1] || cc.pcRule[2]) : "" }
            NdgRow { label: "Maps stops"; vsize: 20
                     value: cc.guiding ? (cc.nav.dests ? cc.nav.dests : (cc.nav.dest_name || "(no name from the phone)")) : "--" } }
        Row { x: 0; y: 200; spacing: 10
            Rectangle { width: (cc.width - 36 - 10) * 0.56; height: 46; radius: 23
                        color: mkMa.pressed ? "#2E5E3A" : "#1F3626"; border.color: "#4CAF62"; opacity: cc.guiding && cc.nav.dest_name ? 1 : 0.4
                Text { anchors.centerIn: parent; width: parent.width - 24; horizontalAlignment: Text.AlignHCenter; elide: Text.ElideRight; color: "#E6F4EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19
                       text: cc.marked ? "Added: next time it is recognised" : "This destination is a charger" }
                MouseArea { id: mkMa; anchors.fill: parent
                            onClicked: if (cc.hub && cc.guiding && cc.nav.dest_name) { cc.hub.tap("aa-cluster-tbt.charger-mark"); cc.marked = true; markT.restart() } } }
            // stop the Maps preconditioning for this route (RAM only), or undo that
            Rectangle { width: (cc.width - 36 - 10) * 0.44; height: 46; radius: 23
                        color: cc.stopped ? (rsMa.pressed ? "#2E5E3A" : "#1F3626") : (rsMa.pressed ? "#5A2A26" : "#3A1E1E")
                        border.color: cc.stopped ? "#4CAF62" : "#B0503F"; opacity: cc.stopped || cc.pcActive ? 1 : 0.4
                Text { anchors.centerIn: parent; width: parent.width - 20; horizontalAlignment: Text.AlignHCenter; elide: Text.ElideRight
                       color: cc.stopped ? "#E6F4EA" : "#F4D8D2"; font.family: "HKMC_FONT_R"; font.pixelSize: 19
                       text: cc.stopped ? "Resume" : "Stop for this route" }
                MouseArea { id: rsMa; anchors.fill: parent
                            onClicked: if (cc.hub) { if (cc.stopped) cc.hub.tap("aa-cluster-tbt.maps-precond-resume")
                                                     else if (cc.pcActive) cc.hub.tap("aa-cluster-tbt.maps-precond-stop") } } } }
    }
}
