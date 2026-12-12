// Profile page: a user-configurable, persistent profile of VEHICLE settings that NDG re-applies at every plug (the car
// turns them on at startup; the profile only overrides what you explicitly set). Each setting is TRI-STATE:
//   Leave (default) = do not touch it · Off = force it off · On = force it on.
// Settings persist on the stick (ndg-settings.conf) and apply at plug + when changed here (tap profile.apply via 62).
//
// SAFETY GATE: turning Driver Attention Warning / Speed-limit warning off means sending a vendor USM frame to the car
// (a new, safety-relevant MICOM write outside the approved CAN-TX allowlist). That transmit is currently GATED OFF in
// modules/profile/apply.sh: the page saves your choice and the module logs what it WOULD send, but NOTHING is sent to
// the vehicle until the maintainer approves it and a capture confirms the exact frame. The page says so.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    property var set: ({ PROFILE_DAW: 0, PROFILE_SLW: 0 })
    property string pending: ""
    // current DAW setting as echoed on the bus (0x53E CF_Lkas_Daw_USM), for the "currently: on/off" hint
    property int dawBus: -1

    function readFile(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb(x.responseText || "") }
        try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") }
    }
    function refresh() {
        readFile("/tmp/.ndg_settings.conf", function(t) {
            if (t === "" || pg.pending !== "") return
            var s = {}, l = t.split("\n")
            for (var i = 0; i < l.length; i++) { var m = l[i].match(/^(PROFILE_[A-Z_]+)=(\d+)/); if (m) s[m[1]] = Number(m[2]) }
            if (s.PROFILE_DAW !== undefined || s.PROFILE_SLW !== undefined) pg.set = s
        })
        readFile("/tmp/.ndg_can.json", function(t) {
            var m = String(t).match(/"CF_Lkas_Daw_USM":(-?\d+)/); pg.dawBus = m ? Number(m[1]) : -1
        })
    }
    Timer { interval: 2000; running: pg.visible; repeat: true; triggeredOnStart: true; onTriggered: pg.refresh() }
    Timer { id: pendT; interval: 4000; onTriggered: pg.pending = "" }
    function setting(k, d) { return pg.set[k] !== undefined ? pg.set[k] : d }
    function pick(key, val) {
        var s = {}; for (var k in pg.set) s[k] = pg.set[k]; s[key] = val; pg.set = s; pg.pending = key; pendT.restart()
        readFile("/tmp/.ndg_tap/aa/" + key + "_" + val, function(t) {
            if (t === "") { if (pg.hub) pg.hub.tapMsg = "choice file missing - re-plug the stick"; return }
            if (pg.hub) pg.hub.tap("core.settings-apply")
        })
    }

    Flickable {
        anchors.fill: parent; contentHeight: col.height + 40; clip: true
        Column {
            id: col; x: 0; y: 0; width: parent.width - 14; spacing: 14

            NdgCard {
                width: parent.width; height: 118; title: "Auto-apply profile"
                help: "A set of vehicle settings NDG re-applies every time you plug the stick in. The car normally turns these on at startup; the profile lets you keep your own choice. Each one is tri-state: Leave (don't touch it), Off, or On. Your choices are saved on the stick and survive reboots of NDG; the effects are the car's own settings. Driver-assistance changes are gated off until approved - see below."
                Text { x: 0; y: 44; width: parent.width - 20; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
                       text: "Pick how each setting should be when you start the car. \"Leave\" keeps whatever the car does. Applied at every plug and when you change it here." }
            }

            // ---- reusable tri-state row ----
            Component {
                id: triRow
                Column {
                    width: col.width; spacing: 8
                    property string keyName: ""
                    property string label: ""
                    property string hint: ""
                    property bool gated: false
                    Row {
                        width: parent.width; spacing: 12
                        Text { width: parent.width - 470; wrapMode: Text.WordWrap; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: parent.parent.label }
                        NdgTabRow {
                            tabs: ["Leave", "Off", "On"]; pillW: 128
                            current: pg.setting(parent.parent.keyName, 0)
                            onPicked: pg.pick(parent.parent.keyName, i)
                        }
                    }
                    Text { width: parent.width; wrapMode: Text.WordWrap; color: parent.gated ? "#C8922E" : "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                           text: (parent.gated ? "\u26A0 Not applied yet (approval + capture pending). " : "") + parent.hint }
                }
            }

            NdgCard {
                width: parent.width; height: 320; title: "Driver assistance"
                help: "Driver Attention Warning (DAW) and the Speed-limit warning are the car's own safety settings. Turning them off requires NDG to send a vendor setting message to the car over CAN - a new, safety-relevant write that is NOT yet approved. Until it is (and a capture confirms the exact message), choosing Off here is saved but NOT sent to the car; the module logs what it would send. See features/profile/README.md."
                Column {
                    x: 0; y: 48; width: parent.width - 20; spacing: 18
                    Loader { width: parent.width; sourceComponent: triRow
                        onLoaded: { item.keyName = "PROFILE_DAW"; item.label = "Driver Attention Warning (DAW)"; item.gated = true
                                    item.hint = "Off = disable the coffee-cup attention nag at start." + (pg.dawBus >= 0 ? "  Currently on the bus: " + (pg.dawBus === 0 ? "on/normal" : "code " + pg.dawBus) + "." : "") } }
                    Loader { width: parent.width; sourceComponent: triRow
                        onLoaded: { item.keyName = "PROFILE_SLW"; item.label = "Speed-limit warning"; item.gated = true
                                    item.hint = "Off = disable the over-speed / speed-limit chime at start." } }
                    Text { width: parent.width; wrapMode: Text.WordWrap; color: "#C8922E"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                           text: "\u26A0 These two are saved to your profile but NOT sent to the car yet - sending vehicle safety settings needs maintainer approval and a confirming capture. Your choice is remembered for when it is enabled." }
                }
            }
        }
    }
}
