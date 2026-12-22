// Wireless CarPlay through the factory AppProjection receiver. Settings are saved to the stick;
// the worker, SPP bridge and shared AP exist only in RAM and revert at reboot.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    property var set: ({ CP_WIRELESS_AUTO: 0 })
    property string statusText: ""
    property string pidText: ""
    property string pending: ""
    property bool noWifi: !!(hub && hub.sup && hub.sup.wifi === 0)
    property bool running: pidText.replace(/\s/g, "") !== ""
    property var phones: []      // [{r: row, n: name, c: connected}] from the bridge's /run/iap2bt/phones.ui (no addresses)

    function readFile(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb(x.responseText || "") }
        try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") }
    }
    function refresh() {
        readFile("/tmp/.ndg_settings.conf", function(t) {
            if (t === "") return
            var s = {}, l = t.split("\n")
            for (var i = 0; i < l.length; i++) {
                var m = l[i].match(/^(CP_[A-Z_]+|TRY_UNTESTED)=(\d+)/)
                if (m) s[m[1]] = Number(m[2])
            }
            if (s.CP_WIRELESS_AUTO === undefined) s.CP_WIRELESS_AUTO = 0
            if (s.CP_AUDIO_SHIM === undefined) s.CP_AUDIO_SHIM = 1
            pg.set = pg.unheld(s)
        })
        readFile("/tmp/.ndg_carplay_status", function(t) { pg.statusText = t.replace(/\s+$/, "") })
        readFile("/tmp/.ndg_carplay.pid", function(t) { pg.pidText = t.replace(/\s+$/, "") })
        readFile("/run/iap2bt/phones.ui", function(t) {
            var a = [], l = t.split("\n")
            for (var i = 0; i < l.length && a.length < 4; i++) { var f = l[i].split("\t"); if (f.length >= 3 && /^[1-8]$/.test(f[0])) a.push({ r: f[0], n: f[1] || ("Phone " + f[0]), c: f[2] === "1" }) }
            pg.phones = a
        })
    }
    // phone switcher: READ the row's choice file (its atime = the pick), then tap the switch script
    function switchTo(r) {
        readFile("/tmp/.ndg_tap/cpsw/" + r, function(t) {
            if (t === "") { if (pg.hub) pg.hub.tapMsg = "switcher not ready - restart CarPlay"; return }
            if (pg.hub) pg.hub.tap("carplay.switch")
        })
    }
    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true; onTriggered: pg.refresh() }
    // picks shown at once and held until /tmp/.ndg_settings.conf agrees (settings-apply can take several seconds on the
    // head unit; the old 4 s window let a toggle flip back before the save landed), at most 20 s
    property var held: ({})
    function hold(k, v) { var h = {}; for (var x in pg.held) h[x] = pg.held[x]; h[k] = { v: v, t: Date.now() }; pg.held = h; pg.pending = k }
    function unheld(o) { var h = {}, n = Date.now(); for (var k in pg.held) { var e = pg.held[k]; if (o[k] !== e.v && n - e.t < 20000) { o[k] = e.v; h[k] = e } }
                         pg.held = h; if (h[pg.pending] === undefined) pg.pending = ""; return o }
    function pick(key, value) {
        var s = {}; for (var k in pg.set) s[k] = pg.set[k]
        s[key] = value; pg.set = s; pg.hold(key, value)
        readFile("/tmp/.ndg_tap/aa/" + key + "_" + value, function(t) {
            if (t === "") { if (pg.hub) pg.hub.tapMsg = "choice file missing — re-plug the stick"; return }
            if (pg.hub) pg.hub.tap("core.settings-apply")
        })
    }

    Text { x: 0; y: 0; text: "CarPlay"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 150; y: 12; text: "wireless · factory receiver · runtime changes revert on reboot"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 19 }

    NdgCard {
        x: 0; y: 52; width: (pg.width - 18) / 2; height: 362   // 362: the two-line untested note under the cluster toggle fits inside
        title: "Wireless CarPlay"; note: pg.noWifi ? "no Wi-Fi radio on this head unit" : "experimental · on-car validation pending"
        accent: pg.running
        help: "Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI), via the ioniq5-mods iap2-bridge and addioCable-HyundaiCarplay; GPL-3.0-or-later, licences in LICENSES/ on the stick. The iAP2 worker advertises CarPlay over the factory Bluetooth adapter, then sends the iPhone the credentials for the shared Android Auto / CarPlay hotspot. The factory AppProjection handles AirPlay. The AP and worker run from RAM; a reboot returns to factory. The CarPlay worker and AP do not stop when the stick is removed. Turn-by-turn on the cluster (untested, needs \"Allow untested features\"): the phone's Apple Maps directions (arrow, distance, the next three turns, lanes, street, destination) go to the cluster through CANService, the same checked sender, limits and logging as Android Auto's cluster guidance; cleared when guidance stops or CarPlay disconnects. Music, Siri and calls (untested on the Inster): the libcpaac.so shim from the same projects is bind-mounted in RAM over the factory CarPlay framework so the receiver accepts the phone's AAC music and Opus Siri / call audio; the projection app restarts once when CarPlay starts (never while Android Auto or a USB iPhone is using it, and only on the framework build the shim was written for). Off = video and touch only."
        Text { x: 0; y: 0; width: parent.width; color: pg.running ? "#D9A441" : (pg.noWifi ? "#F07A6A" : "#A3A8AE"); font.family: "HKMC_FONT_B"; font.pixelSize: 27
               text: pg.running ? (pg.statusText.replace(/^\S+\s+/, "") || "Starting CarPlay…") : (pg.noWifi ? "Wireless CarPlay unavailable" : "CarPlay worker stopped") }
        Text { x: 0; y: 42; width: parent.width; height: 50; wrapMode: Text.WordWrap; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
               text: pg.running ? "Pair the phone with the car over Bluetooth, then open CarPlay on the phone." : "Start now for this boot. Enable auto-start to run it on the next plug-in." }
        Row { x: 0; y: 105; spacing: 12
            Rectangle { width: 170; height: 48; radius: 24; color: startMa.pressed ? "#2E5E3A" : "#1F3626"; border.color: "#4CAF62"; opacity: pg.running || pg.noWifi ? 0.4 : 1
                Text { anchors.centerIn: parent; text: "Start now"; color: "#E6F4EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21 }
                MouseArea { id: startMa; anchors.fill: parent; enabled: !pg.running && !pg.noWifi; onClicked: if (pg.hub) pg.hub.tap("carplay.start") } }
            Rectangle { width: 170; height: 48; radius: 24; color: stopMa.pressed ? "#5A2A26" : "#3A1E1E"; border.color: "#B0503F"
                Text { anchors.centerIn: parent; text: "Stop"; color: "#F4D8D2"; font.family: "HKMC_FONT_R"; font.pixelSize: 21 }
                MouseArea { id: stopMa; anchors.fill: parent; enabled: pg.running; onClicked: if (pg.hub) pg.hub.tap("carplay.stop") } } }
        Text { x: 0; y: 174; width: parent.width - 100; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "Start automatically when the stick is plugged in" }
        NdgToggle { x: parent.width - 78; y: 166; on: pg.set.CP_WIRELESS_AUTO === 1; onToggled: pg.pick("CP_WIRELESS_AUTO", on ? 0 : 1) }
        // CarPlay -> cluster (UNTESTED feature): CANService shows the phone's directions on the cluster, like Android Auto's
        Text { x: 0; y: 220; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "Turn-by-turn on the cluster" }
        Rectangle { x: 0; y: 256; width: 92; height: 22; radius: 11; color: "#3A2E14"; border.color: "#D9A441"
            Text { anchors.centerIn: parent; text: "untested"; color: "#F2D49B"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 } }
        NdgToggle { x: parent.width - 78; y: 212; on: pg.set.CP_CLUSTER_TBT === 1; onToggled: pg.pick("CP_CLUSTER_TBT", on ? 0 : 1) }
        Text { x: 100; y: 256; width: parent.width - 100; height: 44; wrapMode: Text.WordWrap; color: pg.set.CP_CLUSTER_TBT === 1 && pg.set.TRY_UNTESTED !== 1 ? "#F07A6A" : "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: pg.set.CP_CLUSTER_TBT === 1 && pg.set.TRY_UNTESTED !== 1 ? "Also needs \"Allow untested features\" (Settings) - nothing is sent until then."
                     : "Never tried on a car. Apple Maps directions via the checked cluster sender only; EV routing stays off." }
    }

    NdgCard {
        x: pg.width / 2 + 6; y: 52; width: pg.width / 2 - 6; height: 362
        title: "Shared hotspot"; note: "same SSID, key and channel as Android Auto"
        help: "Wireless CarPlay and wireless Android Auto share ONE 5 GHz hotspot (InsterAA): one per-stick WPA2 key, one channel, one name. The hotspot runs only while a projection is using it. The settings for it (channel, hide-name) are on the Projection settings page, because they are common to both."
        Text { x: 0; y: 6; width: parent.width - 20; wrapMode: Text.WordWrap; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18
               text: "Android Auto and CarPlay use the same hotspot. The shared settings (5 GHz channel, hide-name) live on their own page so neither menu hides them." }
        Rectangle { x: 0; y: 92; width: 280; height: 50; radius: 25; color: openMa.pressed ? "#243042" : "#1B2430"; border.color: "#3C5574"
            Text { anchors.centerIn: parent; text: "Projection settings  ›"; color: "#CFE0F2"; font.family: "HKMC_FONT_R"; font.pixelSize: 19 }
            MouseArea { id: openMa; anchors.fill: parent; onClicked: if (pg.hub) pg.hub.page = "NdgProjection.qml" } }
        Text { x: 0; y: 156; width: parent.width - 10; height: 60; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: "While either wireless projection owns the hotspot, the head unit's normal Wi-Fi connection is off. The phone gets the hotspot key over Bluetooth." }
        // media audio / Siri / calls shim (CP_AUDIO_SHIM, default on; untested on the Inster)
        Text { x: 0; y: 220; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "CarPlay music, Siri and calls" }
        Rectangle { x: 0; y: 256; width: 92; height: 22; radius: 11; color: "#3A2E14"; border.color: "#D9A441"
            Text { anchors.centerIn: parent; text: "untested"; color: "#F2D49B"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 } }
        NdgToggle { x: parent.width - 78; y: 212; on: pg.set.CP_AUDIO_SHIM !== 0; onToggled: pg.pick("CP_AUDIO_SHIM", on ? 0 : 1) }
        Text { x: 100; y: 256; width: parent.width - 100; height: 44; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
               text: "Restarts the projection app once at CarPlay start. Takes effect on the next CarPlay start." }
    }
    NdgCard {
        x: 0; y: 424; width: pg.width; height: 150; visible: pg.running && pg.set.CP_SWITCHER === 1 && pg.set.TRY_UNTESTED === 1
        title: "Phones"; note: pg.phones.length ? "tap one to move CarPlay to it" : "paired phones appear here once CarPlay runs"
        help: "Moves wireless CarPlay to another iPhone that is paired with the car: the current CarPlay session ends, then the car opens CarPlay on the phone you tapped (it must be nearby with Bluetooth on). The list is the car's paired Bluetooth phones, read in RAM by the CarPlay bridge; Android phones are listed too but have no CarPlay. Based on addioCable's phone switcher. Untested on a car."
        Repeater {
            model: pg.phones
            Rectangle {
                x: index * ((parent.width - 30) / 4 + 10); y: 6; width: (parent.width - 30) / 4; height: 56; radius: 28
                color: swMa.pressed ? "#243042" : (modelData.c ? "#1F3626" : "#1B2430"); border.color: modelData.c ? "#4CAF62" : "#3C5574"
                Text { x: 22; width: parent.width - 44; anchors.verticalCenter: parent.verticalCenter; elide: Text.ElideRight; horizontalAlignment: Text.AlignHCenter
                       text: modelData.n + (modelData.c ? "  ·  connected" : ""); color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19 }
                MouseArea { id: swMa; anchors.fill: parent; onClicked: pg.switchTo(modelData.r) }
            }
        }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
