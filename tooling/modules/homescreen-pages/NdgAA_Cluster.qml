// Android Auto page card pair (slot "aa"): Android Auto guidance on the cluster + Google Maps -> battery preconditioning.
// Loaded by NdgSlot with pg (the Android Auto page: set, pick(), readFile(), km(), cw, ch, r1h) and hub.
// Live data (all RAM, read-only here): the phone's guidance record, the sender's status file (one human summary line +
// state: showing / noturn / busy / idle), the receiver's last step. The button "This destination is a charger" taps a
// small script that adds the current destination to the charger list (RAM + the stick).
import QtQuick 2.3

Item {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 400 // : the two cards stacked in the page's right column
    property int ch1: pg ? pg.r1h : 330
    height: 2 * ch1 + 12

    property var nav: ({})
    property real navAge: -1
    property string rxStep: ""
    property var tx: ({})
    property string tbtLast: ""
    property string pcLast: ""
    property real nowS: 0
    function rd(path, cb) { if (cc.pg) cc.pg.readFile(path, cb) }
    function refresh() {
        cc.nowS = Date.now() / 1000
        rd("/tmp/.ndg_aa_nav.json", function(t) {
            var j = null; try { j = JSON.parse(t.trim()) } catch (e) { j = null }
            if (j && j.seq === j.end) { cc.nav = j; cc.navAge = (Date.now() - j.T) / 1000 } else { cc.nav = ({}); cc.navAge = -1 }
        })
        rd("/tmp/.ndg_aa_tbt_status", function(t) { cc.rxStep = t.replace(/\s+$/, "") })
        rd("/tmp/.ndg_cantx.json", function(t) {
            var j = null; try { j = JSON.parse(t) } catch (e) { j = null }
            if (!j) return
            cc.tx = j
            var gt = false, gp = false, a = j.last || []
            for (var i = a.length - 1; i >= 0 && !(gt && gp); i--) { var l = String(a[i])
                if (!gt && l.indexOf("nav-follow") >= 0) { cc.tbtLast = l; gt = true }
                if (!gp && l.indexOf("precond-relay") >= 0) { cc.pcLast = l; gp = true } }
        })
    }
    Timer { interval: 1000; running: cc.visible; repeat: true; triggeredOnStart: true; onTriggered: cc.refresh() }

    function km(m) { return cc.pg ? cc.pg.km(m) : String(m) }
    function strip(s) { return String(s).replace(/^\S+ /, "") }
    function dl(s) { return cc.hub && typeof cc.hub.dl === "function" ? cc.hub.dl(s) : s }
    property bool navLive: navAge >= 0 && navAge < 3.5
    property bool guiding: navLive && nav.active === 1
    property bool txFresh: tx.T !== undefined && nowS - Number(tx.T) < 8
    property string fstate: txFresh && tx.mode === "nav-follow" ? String(tx.fstate || "") : ""

    // ---- cluster turn-by-turn ----
    property bool tbtOn: cc.pg && cc.pg.set.AA_CLUSTER_TBT === 1
    property bool tbtShowing: tbtOn && guiding && (fstate === "showing" || fstate === "noturn")
    property string tbtTitle: !tbtOn ? "Off"
                            : (fstate === "showing" && guiding ? "Showing on the cluster"
                            : (fstate === "noturn" && guiding ? "Route on the cluster, no turn yet"
                            : (fstate === "busy" ? "Paused: a CAN send test is running"
                            : (guiding ? "Guidance found, starting…"
                            : (navLive ? (nav.link === 1 ? "Waiting for guidance in Maps" : "Waiting for Android Auto")
                            : (/^(REFUSED|STOP)/.test(strip(rxStep)) ? "Not running"
                            : (rxStep !== "" ? "Waiting for Android Auto" : (cc.pg && cc.pg.pending === "AA_CLUSTER_TBT" ? "Starting…" : "Starts at the next plug-in"))))))))
    property color tbtColor: !tbtOn ? "#C9CDD2" : (fstate === "showing" && guiding ? "#5BD17A" : (/^Not running|^Paused/.test(tbtTitle) ? "#F07A6A" : "#D9A441"))
    property string tbtDetail: "Now: " + (tx.follow ? tx.follow : "(no follower status yet)")
                             + "\nReceiver: " + (rxStep !== "" ? strip(rxStep) : "(no status yet)")
                             + "\nLast sender line: " + (tbtLast !== "" ? strip(tbtLast) : "(nothing yet)")
                             + "\nPhone record: " + (navLive ? ("link " + nav.link + ", guidance " + (nav.active === 1 ? "active" : "inactive") + ", protocol " + (nav.aap || "?") + ", " + navAge.toFixed(1) + " s old") : "none / stale")

    // ---- Maps -> preconditioning ----
    property int pcMode: cc.pg ? (cc.pg.set.AA_PRECOND || 0) : 0
    property string pcRaw: strip(pcLast)
    property var pcKm: pcRaw.match(/0x558 (\d+) km (\d+) min/)
    property bool pcCancel: pcRaw.indexOf("CANCEL") >= 0 || pcRaw.indexOf("invalid") >= 0
    property bool pcActive: pcMode > 0 && !pcCancel && (pcRaw.indexOf("status 2") >= 0 || pcKm !== null)
    property bool pcAc: pcRaw.indexOf("AC-only") >= 0
    property var pcRule: pcRaw.match(/charger by ([^)]*\))|charger by ([^;)]*)/)
    property string pcTitle: pcMode === 0 ? "Off"
                           : (pcActive ? "Battery warming for the charger"
                           : (pcCancel ? "Cancelled (guidance ended)"
                           : (guiding ? (pcAc ? "AC charger: not warmed (the car ignores AC)"
                                      : (pcRaw.indexOf("hold") >= 0 && pcMode === 1 ? "No charger on this route" : "Waiting…")) : "Waiting for guidance")))
    property color pcColor: pcMode === 0 ? "#C9CDD2" : (pcActive ? "#5BD17A" : "#D9A441")
    property string destTxt: guiding && nav.dest_m >= 0 ? (km(nav.dest_m) + (nav.eta_hhmm ? " · arrive " + nav.eta_hhmm : "")
                             + (nav.dest_kind === "next stop" ? " (next stop)" : "")) : "--"
    property bool marked: false
    Timer { id: markT; interval: 6000; onTriggered: cc.marked = false }

    Column {
        spacing: 12
        // ---------------- cluster ----------------
        NdgCard {
            width: cc.pg ? cc.pg.cw : 400; height: cc.ch1; title: "Turn-by-turn on the cluster"; note: "Android Auto guidance → cluster"
            accent: cc.tbtShowing
            help: "While driving: arrow, distance, approach bar, street and destination from the phone's own guidance, at most 2 updates a second, only when something changes (like the car's own navigation). Cleared when guidance stops, Android Auto disconnects or this is switched off. When the phone has no turn yet (\"head towards…\") the cluster shows the route without an arrow. On the cluster, select its navigation page."
            Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Mirror Android Auto guidance" }
            NdgToggle { x: parent.width - 86; y: -8; on: cc.tbtOn; onToggled: if (cc.pg) cc.pg.pick("AA_CLUSTER_TBT", on ? 0 : 1) }
            Row { x: 0; y: 48; spacing: 8; width: parent.width
                Text { id: tbT; color: cc.tbtColor; font.family: "HKMC_FONT_B"; font.pixelSize: 26; text: cc.tbtTitle; width: Math.min(implicitWidth, parent.width - 40); elide: Text.ElideRight }
                NdgProv { anchors.verticalCenter: tbT.verticalCenter; glyph: "i"; visible: cc.tbtOn; info: cc.tbtDetail } }
            Column { x: 0; y: 92; width: parent.width; spacing: 0
                NdgRow { label: "Next turn"; vsize: 20; valueColor: cc.fstate === "showing" ? "#5BD17A" : "#F0F1F2"
                         value: cc.guiding ? ((cc.nav.mv >= 0 ? cc.nav.maneuver : "no arrow for this one") + " · " + cc.km(cc.nav.distance_m)) : "--" }
                NdgRow { label: "Street"; vsize: 20; value: cc.guiding && cc.nav.road ? cc.nav.road : "--" }
                NdgRow { label: "Destination"; vsize: 20; value: cc.destTxt
                         detail: cc.guiding && cc.nav.dest_name ? cc.nav.dest_name : "" }
                NdgRow { label: "Cluster now"; vsize: 18; value: cc.tbtOn && cc.tx.follow ? String(cc.tx.follow) : "--" } }
        }
        // ---------------- Maps -> battery preconditioning ----------------
        NdgCard {
            width: cc.pg ? cc.pg.cw : 400; height: cc.ch1; title: "Battery preconditioning from Google Maps"; note: "while driving"
            accent: cc.pcActive
            help: "Does what the car's own navigation does for a charger on the route: one 'charger on route' message when guidance starts or the charger changes, then distance/time to it every 5 s. "
                + "On our car the battery armed < 1 s after it and the heater started ~60 s later. Cancelled like the car does when guidance ends (10 s grace for phone hiccups), Android Auto disconnects, or this is set Off. "
                + "Which stop is a charger: only the phone's own charging-station marking (Maps sets it for a charger destination and for every charging stop it plans, with the charger's power), or a destination you marked with the button below. No guessing from names. "
                + "AC chargers (under 50 kW) are never sent: the car treats them as a cancel. 'Any destination' warms the battery for every route. Needs the car's battery-conditioning setting ON."
            Row { x: 0; y: 0; spacing: 12
                Repeater {
                    model: [ { v: 0, t: "Off", d: "car's own nav only" }, { v: 1, t: "Chargers", d: "stop is a charger" }, { v: 2, t: "Any destination", d: "every route" } ]
                    Rectangle { width: ((cc.pg ? cc.pg.cw : 400) - 36 - 24) / 3; height: 70; radius: 14; color: cc.pg ? cc.pg.chip(cc.pcMode === modelData.v) : "#2B2D33"; border.color: cc.pcMode === modelData.v ? "#4CAF62" : "#43464D"
                        Text { x: 14; y: 8; width: parent.width - 24; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22; text: modelData.t }
                        Text { x: 14; y: 42; width: parent.width - 24; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.d }
                        MouseArea { anchors.fill: parent; onClicked: if (cc.pg) cc.pg.pick("AA_PRECOND", modelData.v) } } } }
            Row { x: 0; y: 84; spacing: 8; width: parent.width
                Text { id: pcT; color: cc.pcColor; font.family: "HKMC_FONT_B"; font.pixelSize: 24; text: cc.pcTitle; width: Math.min(implicitWidth, parent.width - 40); elide: Text.ElideRight }
                NdgProv { anchors.verticalCenter: pcT.verticalCenter; glyph: "i"; visible: cc.pcMode > 0
                          info: "Last step: " + (cc.pcRaw !== "" ? cc.pcRaw : "nothing yet") } }
            Column { x: 0; y: 120; width: parent.width; spacing: 0
                NdgRow { label: "Charger"; vsize: 20
                         value: cc.pcActive && cc.pcKm ? (cc.pcKm[1] + " km · " + cc.pcKm[2] + " min away") : "--"
                         detail: cc.pcRule ? "found by " + (cc.pcRule[1] || cc.pcRule[2]) : "" }
                NdgRow { label: "Maps stops"; vsize: 20
                         value: cc.guiding ? (cc.nav.dests ? cc.nav.dests : (cc.nav.dest_name || "(no name from the phone)")) : "--" } }
            Rectangle { x: 0; y: cc.ch1 - 112; width: parent.width - 10; height: 46; radius: 23
                        color: mkMa.pressed ? "#2E5E3A" : "#1F3626"; border.color: "#4CAF62"; opacity: cc.guiding && cc.nav.dest_name ? 1 : 0.4
                Text { anchors.centerIn: parent; width: parent.width - 24; horizontalAlignment: Text.AlignHCenter; elide: Text.ElideRight; color: "#E6F4EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19
                       text: cc.marked ? "Added: next time it is recognised" : "This destination is a charger" }
                MouseArea { id: mkMa; anchors.fill: parent
                            onClicked: if (cc.hub && cc.guiding && cc.nav.dest_name) { cc.hub.tap("aa-cluster-tbt.charger-mark"); cc.marked = true; markT.restart() } } }
        }
    }
}
