// N Sound page (module n-sound): a RAM-only virtual engine played through the media audio, following the car's own data
// (speed, motor torque, accelerator, brake, regen paddles) from ndg_canrx's fast feed. SOUND ONLY: driving is unchanged,
// nothing is sent on CAN, the exterior pedestrian sound (AVAS) is untouched.
// Actions (runner tap channel): 87 start (follow the car), 88 stop, 89 40 s parked demo, 84 5-min test tone.
// Settings (stick ndg-settings.conf; a change = READ /tmp/.ndg_tap/aa/<KEY>_<value> + tap 62; the synth re-reads the
// settings every 1 s, so they apply live): NSOUND_AUTO, NSOUND_PROFILE, NSOUND_VOL, NSOUND_POPS, NSOUND_SHIFTS, NSOUND_PADDLE,
// v3 (right column scrolls): NSOUND_START, NSOUND_IDLE_S, NSOUND_LIFT, NSOUND_PRND.
// v3.5: NSOUND_BRIGHT (same card). v3.3: NSOUND_PUNCH, NSOUND_CRUISE_S, NSOUND_CRUISE_PCT, NSOUND_CRUISE_TOL (card "Loudness and cruising").
// Live state: /tmp/.ndg_nsound.json (synth, 5 Hz: rpm, gear, load, overrun, event) + /tmp/.ndg_nsound_status (one line).
// ES5 only (Qt 5.4 interpreter): var, no arrow functions.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    property var set: ({})
    property string pending: ""
    property var s: ({})                 // synth state
    property bool sLive: false
    property string stLine: ""
    property var profiles: [ { t: "N 2.0T", d: "4-cyl turbo hot hatch" }, { t: "V8", d: "crossplane burble" }, { t: "Flat-6", d: "high-rev howl" },
                             { t: "I5 turbo", d: "off-beat warble" }, { t: "V12", d: "smooth scream" }, { t: "Rotary", d: "buzzy brap" },
                             { t: "V-twin", d: "lumpy pulses" }, { t: "Electric+", d: "synth, no gears" } ]
    function readTo(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb(x.responseText || "") }
        try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") }
    }
    function setting(k, d) { return pg.set[k] !== undefined ? pg.set[k] : d }
    function pick(key, val) {
        var o = {}; for (var k in pg.set) o[k] = pg.set[k]; o[key] = val; pg.set = o; pg.pending = key; pg.pendVal = val; pendT.restart()
        readTo("/tmp/.ndg_tap/aa/" + key + "_" + val, function(t) {
            if (t === "") { if (pg.hub) pg.hub.tapMsg = "choice file missing - re-plug the stick"; return }
            if (pg.hub) pg.hub.tap("core.settings-apply")
        })
    }
    // a pick stays shown until the settings file has that value (the save tap can take several s; the UI flicked back)
    property var pendVal: -1
    Timer { id: pendT; interval: 15000; onTriggered: pg.pending = "" }
    Timer { interval: 1000; running: true; repeat: true; triggeredOnStart: true
        onTriggered: {
            pg.readTo("/tmp/.ndg_settings.conf", function(t) { if (t === "") return
                var o = {}, l = t.split("\n"); for (var i = 0; i < l.length; i++) { var m = l[i].match(/^([A-Z][A-Z0-9_]+)=(\d+)/); if (m) o[m[1]] = Number(m[2]) }
                if (pg.pending !== "") { if (o[pg.pending] === pg.pendVal) pg.pending = ""; else o[pg.pending] = pg.pendVal }
                pg.set = o })
            pg.readTo("/tmp/.ndg_nsound_status", function(t) { pg.stLine = t.replace(/\s+$/, "") })
        } }
    Timer { interval: 200; running: pg.visible; repeat: true; triggeredOnStart: true
        onTriggered: pg.readTo("/tmp/.ndg_nsound.json", function(t) {
            var j = null; try { j = JSON.parse(t) } catch (e) { j = null }
            if (!j || !j.T) { pg.sLive = false; if (j) pg.s = j; return }
            pg.s = j; pg.sLive = (Date.now() - j.T) < 2500 }) }

    // ---- human state ----
    property bool playing: sLive && (s.st === "run" || s.st === "demo" || s.st === "tone" || s.st === "auto-stop" || s.st === "no-data")
    property string title: !sLive ? (stLine.indexOf("error") === 0 ? "Couldn't start" : (stLine.indexOf("starting") === 0 || stLine.indexOf("retrying") === 0 ? "Starting…" : "Off"))
                         : (s.st === "run" ? "Following the car" : (s.st === "demo" ? "Demo playing" : (s.st === "tone" ? "Test tone playing"
                         : (s.st === "auto-stop" ? "Engine off (standing still)" : (s.st === "no-data" ? "No CAN data: silent" : s.st)))))
    property color tColor: !sLive ? (stLine.indexOf("error") === 0 ? "#F07A6A" : "#C9CDD2") : (s.st === "run" || s.st === "demo" ? "#5BD17A" : "#D9A441")
    property int mix: setting("NSOUND_MIX", 0)
    property string sub: !sLive ? (stLine.indexOf("error") === 0 ? stLine.replace(/^error: /, "") : (mix > 0 ? "Experimental: the voice-prompt channel ducks or mutes other audio; changes apply at the next Start" : (pg.setting("NSOUND_SILENCE", 0) === 1 ? "Start, then pick Media › Sounds of Nature (silent while N Sound plays): radio mutes it" : "Start, then play Bluetooth / Android Auto / USB music: it mixes in (the radio mutes it)")))
                       : (s.st === "run" ? (mix > 0 ? "Voice channel (experimental): other audio is ducked while it plays" : (pg.setting("NSOUND_SILENCE", 0) === 1 ? "No sound? Pick Media › Sounds of Nature (it is silent now), or play Bluetooth / Android Auto music" : "No sound? Play Bluetooth / Android Auto / USB music (the head unit only opens its output for its own sources)")) : (s.st === "demo" ? "40 s scripted drive, parked" : (s.st === "tone" ? "Chime once a second; check radio, Bluetooth, Android Auto" : (s.st === "auto-stop" ? "Restarts when you press the accelerator or roll" : "Waiting for the CAN decoder"))))
    property bool ev: s.pf === "Electric+"
    property string gearTxt: !sLive ? "–" : (s.prnd === 1 ? "P" : (s.prnd === 2 ? "R" : (ev ? "EV" : (s.prnd === 3 ? "N" : (s.g > 0 ? String(s.g) : "N")))))
    property int curProf: setting("NSOUND_PROFILE", 3)
    property int vol: setting("NSOUND_VOL", 50)
    property int pops: setting("NSOUND_POPS", 0)
    property int popVol: setting("NSOUND_POPVOL", 40)

    Text { x: 0; y: 0; text: "N Sound"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    // fast CAN data never seen on this car (hub.fastNote(), ndg_canrx FAST_SEEN 0): the subtitle becomes a short amber note
    Text { x: 148; y: 12; width: pg.width - 148; elide: Text.ElideRight; property string fn: pg.hub ? pg.hub.fastNote() : ""
           text: fn !== "" ? fn : "virtual engine · sound only, through the media speakers · RAM-only, off by default"; color: fn !== "" ? "#D9A441" : "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: fn !== "" ? 18 : 20 }

    // ---------------- tachometer ----------------
    NdgCard {
        id: tachC; x: 0; y: 52; width: 560; height: pg.height - 52 - 30; title: "Virtual engine"; note: pg.sLive ? (pg.s.pf + (pg.ev ? "" : " · " + pg.s.ng + " gears")) : ""
        accent: pg.sLive && pg.s.st === "run"
        help: "A synthesised engine. Road speed and a virtual gearbox give the rpm; motor torque and the accelerator give the load; lifting off gives overrun crackle; braking gives rev-matched downshifts. The regen paddles act as gear paddles: left = downshift (more regen), right = upshift; after a paddle shift the gear is held for 6 s. It is sound only: the car drives exactly as before."
        Canvas {
            id: tach; x: (parent.width - 400) / 2; y: 0; width: 400; height: 300
            property real rpm: pg.sLive ? Number(pg.s.rpm) || 0 : 0
            property real red: pg.sLive && pg.s.red ? Number(pg.s.red) : 7000
            property real scaleTop: pg.ev ? 13000 : Math.ceil((red + 1200) / 1000) * 1000
            onRpmChanged: requestPaint(); onScaleTopChanged: requestPaint()
            onPaint: {
                var c = getContext("2d"); c.reset()
                var cx = width / 2, cy = height * 0.58, r = 160, a0 = Math.PI * 0.75, sw = Math.PI * 1.5
                function ang(v) { return a0 + Math.max(0, Math.min(1, v / tach.scaleTop)) * sw }
                c.lineWidth = 14; c.strokeStyle = "#2A2C31"; c.beginPath(); c.arc(cx, cy, r, a0, a0 + sw, false); c.stroke()
                if (!pg.ev) { c.strokeStyle = "#6E2A26"; c.beginPath(); c.arc(cx, cy, r, ang(tach.red), a0 + sw, false); c.stroke() }
                c.strokeStyle = tach.rpm >= tach.red && !pg.ev ? "#F07A6A" : "#5BD17A"; c.beginPath(); c.arc(cx, cy, r, a0, ang(tach.rpm), false); c.stroke()
                c.fillStyle = "#7C8087"; c.font = "16px 'New HD2.1', sans-serif"; c.textAlign = "center"
                for (var k = 0; k <= tach.scaleTop; k += 1000) {
                    var a = ang(k), major = pg.ev ? (k % 2000 === 0) : true
                    c.strokeStyle = k >= tach.red && !pg.ev ? "#D25A4E" : "#7C8087"; c.lineWidth = 3
                    c.beginPath(); c.moveTo(cx + Math.cos(a) * (r - 24), cy + Math.sin(a) * (r - 24)); c.lineTo(cx + Math.cos(a) * (r - 12), cy + Math.sin(a) * (r - 12)); c.stroke()
                    if (major) c.fillText(String(k / 1000), cx + Math.cos(a) * (r - 42), cy + Math.sin(a) * (r - 42) + 6)
                }
                var an = ang(tach.rpm); c.strokeStyle = "#F4F5F6"; c.lineWidth = 4
                c.beginPath(); c.moveTo(cx, cy); c.lineTo(cx + Math.cos(an) * (r - 30), cy + Math.sin(an) * (r - 30)); c.stroke()
                c.fillStyle = "#F4F5F6"; c.beginPath(); c.arc(cx, cy, 8, 0, 2 * Math.PI); c.fill()
            }
            Text { anchors.horizontalCenter: parent.horizontalCenter; y: parent.height * 0.58 + 22; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 40
                   text: pg.sLive ? Math.round(Number(pg.s.rpm) || 0) : "--" }
            Text { anchors.horizontalCenter: parent.horizontalCenter; y: parent.height * 0.58 + 70; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: pg.ev ? "motor rpm · dial ×1000" : "rpm · dial ×1000" }
        }
        // gear
        Rectangle { x: parent.width - 96; y: 0; width: 96; height: 110; radius: 14; color: "#111214"; border.color: "#3A3D43"
            Text { anchors.centerIn: parent; color: pg.sLive && pg.s.hold > 0 ? "#D9A441" : "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: pg.gearTxt.length > 1 ? 44 : 70; text: pg.gearTxt }
            Text { anchors.horizontalCenter: parent.horizontalCenter; y: parent.height - 22; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                   text: pg.sLive && pg.s.hold > 0 ? "paddle " + Number(pg.s.hold).toFixed(0) + " s" : "gear" } }
        Column { x: 0; y: 308; width: parent.width; spacing: 6
            Item { width: parent.width; height: 26
                Text { y: 2; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: "Load" }
                NdgBarMeter { x: 110; y: 8; width: parent.width - 110; value: pg.sLive ? (Number(pg.s.ld) || 0) * 100 : NaN; fill: "#5BD17A" } }
            Item { width: parent.width; height: 26
                Text { y: 2; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: "Overrun" }
                NdgBarMeter { x: 110; y: 8; width: parent.width - 110; value: pg.sLive ? (Number(pg.s.ov) || 0) * 100 : NaN; fill: "#D9A441" } }
            NdgRow { label: "Car"; vsize: 18
                     value: pg.sLive ? (Number(pg.s.spd).toFixed(0) + " km/h · " + Number(pg.s.tq).toFixed(0) + " Nm" + (pg.s.brk === 1 ? " · braking" : "") + (pg.s.rgl >= 0 && pg.s.rgl <= 4 ? " · regen " + (pg.s.rgl === 4 ? "i-PEDAL" : pg.s.rgl) : "")) : "--" }
            NdgRow { label: "Last"; vsize: 18; valueColor: "#D9A441"; value: pg.sLive && pg.s.ev ? pg.s.ev : (pg.sLive ? (pg.s.nshift + " shifts · " + pg.s.npop + " pops") : "--") }
        }
    }

    // ---------------- right column ----------------
    property real rx: 560 + 12
    property real rw: pg.width - rx - 4
    Flickable {
        id: rf; x: pg.rx; y: 52; width: pg.rw; height: pg.height - 52 - 30; clip: true
        contentWidth: width; contentHeight: louC.y + louC.height + 4; boundsBehavior: Flickable.StopAtBounds
    NdgCard {
        x: 0; y: 0; width: pg.rw; height: 156; title: "Play"; accent: pg.playing
        help: "AUDIO PATH: 'Media mix' (recommended) plays inside the car's media sound: over Android Auto, Bluetooth or USB music it simply mixes in. 'Voice channel' (experimental) opens the channel nav prompts use: heard over the radio too, but it ducks or mutes whatever is under it, and on the car it left Android Auto media silent after a Stop. Media mix needs no channel: the head unit only sends its own sound to the speakers while one of its own media sources plays. FM radio does not count. With nothing playing, the head unit keeps its output closed: play some music, or set NSOUND_SILENCE=1 on the stick so Sounds of Nature is silent while N Sound plays and pick Media › Sounds of Nature. Bluetooth or Android Auto music also works (the engine mixes over it). Start follows the car until you tap Stop (pulling the stick no longer stops it; a reboot does). Demo plays a 40 s scripted drive (no driving needed). Test tone: a soft chime once a second for up to 5 minutes, to check the sound mixes over radio, Bluetooth and Android Auto, and with media paused. Volume and engine changes apply live."
        // audio path (NSOUND_MIX): 0 media mix (silent Sounds of Nature only with NSOUND_SILENCE=1), 1 navigation overlay (over any source), 2 Android Auto media mixing
        Row { anchors.right: parent.right; y: -4; spacing: 6
            Text { anchors.verticalCenter: parent.verticalCenter; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: "Audio" }
            Repeater { model: [ { v: 0, t: "Media mix" }, { v: 1, t: "Voice channel (exp.)" } ]
                Rectangle { property bool sel: pg.setting("NSOUND_MIX", 0) === modelData.v
                    width: mxT.implicitWidth + 24; height: 34; radius: 10; color: sel ? "#2E7D3E" : "#2B2D33"; border.color: sel ? "#4CAF62" : "#43464D"
                    Text { id: mxT; anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.t }
                    MouseArea { anchors.fill: parent; onClicked: pg.pick("NSOUND_MIX", modelData.v) } } } }
        Row { x: 0; y: 0; spacing: 8; width: parent.width - 470
            Text { id: plT; color: pg.tColor; font.family: "HKMC_FONT_B"; font.pixelSize: 26; text: pg.title; width: Math.min(implicitWidth, parent.width - 40); elide: Text.ElideRight }
            NdgProv { anchors.verticalCenter: plT.verticalCenter; glyph: "i"; visible: pg.stLine !== ""; info: "Supervisor: " + pg.stLine } }
        Text { x: 0; y: 32; width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: pg.sub }
        Row { id: btnRow; x: 0; y: 56; spacing: 10
            Repeater {
                model: [ { t: "Start", f: "n-sound.start", c: "#1F3626", b: "#4CAF62" }, { t: "Stop", f: "n-sound.stop", c: "#3A1E1E", b: "#B0503F" },
                         { t: "Demo 40 s", f: "n-sound.demo", c: "#2B2D33", b: "#43464D" }, { t: "Test tone", f: "n-sound.tone", c: "#2B2D33", b: "#43464D" } ]
                Rectangle { width: 150; height: 48; radius: 24; color: bMa.pressed ? "#3A3D44" : modelData.c; border.color: modelData.b
                    Text { anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21 }
                    MouseArea { id: bMa; anchors.fill: parent; onClicked: if (pg.hub) pg.hub.tap(modelData.f) } } } }
        Column { x: btnRow.width + 20; y: 54; width: parent.width - btnRow.width - 20 - 96
            Text { width: parent.width; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19; text: "Start at plug-in" }
            Text { width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "when the stick goes in" } }
        NdgToggle { x: parent.width - 86; y: 58; on: pg.setting("NSOUND_AUTO", 0) === 1; onToggled: pg.pick("NSOUND_AUTO", on ? 0 : 1) }
    }
    NdgCard {
        x: 0; y: 156 + 12; width: pg.rw; height: 174; title: "Engine"; note: "applies live"
        help: "Each engine is synthesised from scratch: firing pulses in the right order and spacing for that layout, through exhaust resonances, plus intake, turbo whistle and blow-off, supercharger whine or crackle as fits. Electric+ is not an engine: a synth voice on the real motor speed, no gears."
        Grid { x: 0; y: 0; columns: 4; spacing: 8
            Repeater { model: pg.profiles
                Rectangle { width: (pg.rw - 36 - 24) / 4; height: 56; radius: 12; color: pg.curProf === index ? "#2E7D3E" : "#2B2D33"; border.color: pg.curProf === index ? "#4CAF62" : "#43464D"
                    Text { x: 12; y: 4; width: parent.width - 20; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 20; text: modelData.t }
                    Text { x: 12; y: 32; width: parent.width - 20; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 15; text: modelData.d }
                    MouseArea { anchors.fill: parent; onClicked: pg.pick("NSOUND_PROFILE", index) } } } }
    }
    NdgCard {
        x: 0; y: 156 + 12 + 174 + 12; width: pg.rw; height: 226; title: "Sound"; note: "75 % = the old 100 %; the car's volume knob scales it too"
        help: "Volume scales the engine. 75 % is what 100 % used to be. Above that the output is at its ceiling (a limiter keeps the peaks just under full scale), so it gets louder another way: the deep lows that road noise covers are trimmed, and their level goes to the range you do hear. 100 % is brighter and a little louder. Sub-bass that no car speaker plays is always removed. The car's own volume knob still applies on top. Crackle: the pops and bangs on lift-off, on the overrun and on downshifts (off by default). Crackle volume is the bangs' own level (10-100 %, 40 % default), set separately from the engine; the engine volume still scales both. Flywheel = how quickly the revs rise and fall when you rev it standing still (Light snaps back, Heavy lingers). Reverb = a little room sound around the engine (Cabin is subtle; the car adds its own). Switching off (auto stop / Stop) winds the engine down over about a second. Gearbox off = one long gear (rpm just follows speed). Paddles off = the regen paddles only change regen, as normal."
        // volume
        Text { x: 0; y: 6; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "Volume" }
        Row { x: 120; y: 0; spacing: 8
            Rectangle { width: 52; height: 40; radius: 10; color: vdMa.pressed ? "#3A3D44" : "#2B2D33"; opacity: pg.vol > 10 ? 1 : 0.35
                Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 28; text: "−" }
                MouseArea { id: vdMa; anchors.fill: parent; onClicked: { var v = Math.round(pg.vol / 10) * 10 - 10; if (v >= 10) pg.pick("NSOUND_VOL", v) } } }
            Text { width: 74; height: 40; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 24; text: pg.vol + " %" }
            Rectangle { width: 52; height: 40; radius: 10; color: vuMa.pressed ? "#3A3D44" : "#2B2D33"; opacity: pg.vol < 100 ? 1 : 0.35
                Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 28; text: "+" }
                MouseArea { id: vuMa; anchors.fill: parent; onClicked: { var v = Math.round(pg.vol / 10) * 10 + 10; if (v <= 100) pg.pick("NSOUND_VOL", v) } } } }
        // crackle
        Text { x: (pg.rw - 36) / 2; y: 6; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "Crackle" }
        Row { x: (pg.rw - 36) / 2 + 96; y: 0; spacing: 8
            Repeater { model: [ { v: 0, t: "Off" }, { v: 1, t: "Mild" }, { v: 2, t: "Wild" }, { v: 3, t: "Race" } ]
                Rectangle { width: 80; height: 40; radius: 10; color: pg.pops === modelData.v ? "#2E7D3E" : "#2B2D33"; border.color: pg.pops === modelData.v ? "#4CAF62" : "#43464D"
                    Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 19; text: modelData.t }
                    MouseArea { anchors.fill: parent; onClicked: pg.pick("NSOUND_POPS", modelData.v) } } } }
        // crackle volume (NSOUND_POPVOL): its own level, next to the crackle choice; dimmed while crackle is off
        Text { x: (pg.rw - 36) / 2; y: 49; width: 92; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "… volume"; opacity: pg.pops > 0 ? 1 : 0.5 }
        Row { x: (pg.rw - 36) / 2 + 96; y: 42; spacing: 8; opacity: pg.pops > 0 ? 1 : 0.5
            Rectangle { width: 52; height: 38; radius: 10; color: pdMa.pressed ? "#3A3D44" : "#2B2D33"; opacity: pg.popVol > 10 ? 1 : 0.35
                Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 28; text: "−" }
                MouseArea { id: pdMa; anchors.fill: parent; onClicked: { var v = Math.round(pg.popVol / 10) * 10 - 10; if (v >= 10) pg.pick("NSOUND_POPVOL", v) } } }
            Text { width: 74; height: 38; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22; text: pg.popVol + " %" }
            Rectangle { width: 52; height: 38; radius: 10; color: puMa.pressed ? "#3A3D44" : "#2B2D33"; opacity: pg.popVol < 100 ? 1 : 0.35
                Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 28; text: "+" }
                MouseArea { id: puMa; anchors.fill: parent; onClicked: { var v = Math.round(pg.popVol / 10) * 10 + 10; if (v <= 100) pg.pick("NSOUND_POPVOL", v) } } }
            Text { height: 38; verticalAlignment: Text.AlignVCenter; visible: pg.pops === 0; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "crackle off" } }
        // row 2: flywheel | crackle volume ; row 3: reverb ; row 4: gearbox + paddle toggles (rows 44 px apart)
        Text { x: 0; y: 49; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "Flywheel" }
        Row { x: 120; y: 42; spacing: 8
            Repeater { model: [ { v: 1, t: "Light" }, { v: 2, t: "Medium" }, { v: 3, t: "Heavy" } ]
                Rectangle { property bool sel: pg.setting("NSOUND_FLY", 2) === modelData.v
                    width: 96; height: 38; radius: 10; color: sel ? "#2E7D3E" : "#2B2D33"; border.color: sel ? "#4CAF62" : "#43464D"
                    Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.t }
                    MouseArea { anchors.fill: parent; onClicked: pg.pick("NSOUND_FLY", modelData.v) } } } }
        Text { x: 0; y: 93; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "Reverb" }
        Row { x: 120; y: 86; spacing: 6
            Repeater { model: [ { v: 0, t: "Off" }, { v: 1, t: "Cabin" }, { v: 2, t: "Room" }, { v: 3, t: "Hall" } ]
                Rectangle { property bool sel: pg.setting("NSOUND_REVERB", 1) === modelData.v
                    width: Math.min(86, ((pg.rw - 36) / 2 - 120 - 18) / 4); height: 38; radius: 10; color: sel ? "#2E7D3E" : "#2B2D33"; border.color: sel ? "#4CAF62" : "#43464D"
                    Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.t }
                    MouseArea { anchors.fill: parent; onClicked: pg.pick("NSOUND_REVERB", modelData.v) } } } }
        Repeater {
            model: [ { k: "NSOUND_SHIFTS", t: "Gearbox", x: 0 }, { k: "NSOUND_PADDLE", t: "Paddles", x: 1 } ]
            Item { x: modelData.x * ((pg.rw - 36) / 2); y: 130; width: (pg.rw - 36) / 2 - 24; height: 44
                Column { y: 0; width: parent.width - 96
                    Text { width: parent.width; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19; text: modelData.t }
                    Text { width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                           text: modelData.x === 0 ? "off = one long gear" : "regen paddles shift (left = down)" } }
                NdgToggle { x: parent.width - 86; y: 0; on: pg.setting(modelData.k, 1) === 1; onToggled: pg.pick(modelData.k, on ? 0 : 1) } } }
    }
    NdgCard {
        id: behC; x: 0; y: 156 + 12 + 174 + 12 + 226 + 12; width: pg.rw; height: 250; title: "Behaviour"; note: "applies live"
        help: "Engine start: how the engine comes back after an auto stop. Instant = it is simply running at the right revs; Quick catch = a short flare from the revs you're at (no starter motor); Starter = cranks first, like a real car. Auto off = how long the engine idles standing still before it goes quiet (it restarts when you press the accelerator, release the brake in D, roll, pull a paddle or move the gear selector). Crackle on = how hard you must lift off for the pops: Hard lifts only, Normal, or Any lift (gentle driving). Gear selector: P and N let the engine rev freely, moving into D or R gives a drivetrain clunk and a small rev dip, and R adds a gear whine. The selector decode is our reading of the car's data (not confirmed for N)."
        property var rowsM: [
            { k: "NSOUND_START", t: "Engine start", d: 1, o: [ { v: 0, t: "Instant" }, { v: 1, t: "Quick catch" }, { v: 2, t: "Starter" } ] },
            { k: "NSOUND_IDLE_S", t: "Auto off after", d: 20, o: [ { v: 0, t: "Never" }, { v: 5, t: "5 s" }, { v: 10, t: "10 s" }, { v: 20, t: "20 s" }, { v: 30, t: "30 s" }, { v: 60, t: "60 s" } ] },
            { k: "NSOUND_LIFT", t: "Crackle on", d: 1, o: [ { v: 0, t: "Hard lifts" }, { v: 1, t: "Normal" }, { v: 2, t: "Any lift" } ] } ]
        Column { x: 0; y: 0; width: parent.width; spacing: 8
            Repeater { model: behC.rowsM
                Item { width: parent.width; height: 40; property var row: modelData
                    Text { y: 8; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: row.t }
                    Row { x: 190; y: 0; spacing: 8
                        Repeater { model: row.o
                            Rectangle { property bool sel: pg.setting(row.k, row.d) === modelData.v
                                width: Math.max(80, chT.implicitWidth + 28); height: 40; radius: 10; color: sel ? "#2E7D3E" : "#2B2D33"; border.color: sel ? "#4CAF62" : "#43464D"
                                Text { id: chT; anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.t }
                                MouseArea { anchors.fill: parent; onClicked: pg.pick(row.k, modelData.v) } } } } } }
            Item { width: parent.width; height: 48
                Column { y: 2; width: parent.width - 110
                    Text { width: parent.width; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "React to the gear selector" }
                    Text { width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                           text: "P / N = free revs · a clunk into D / R · reverse whine (decode: our reading, N unconfirmed)" } }
                NdgToggle { x: parent.width - 86; y: 4; on: pg.setting("NSOUND_PRND", 1) === 1; onToggled: pg.pick("NSOUND_PRND", on ? 0 : 1) } }
        }
    }
    NdgCard {
        id: louC; x: 0; y: behC.y + behC.height + 12; width: pg.rw; height: 298; title: "Loudness and cruising"; note: "applies live"
        help: "Punch: car door speakers barely play the deep rumble that made up most of the engine's level, so 100 % sounded quiet next to music. Punch trims what the speakers cannot play, lifts the firing note and drives the output into a soft saturator from 30 % volume up: much louder at the same peak, with a rougher edge. Off = the old sound. Electric+ always plays without punch (it wrecked that voice). Brightness (new, not yet heard on a car; Off = the sound as it was): most of the engine's level sits in lows that door speakers and road noise hide, so it can be at full level and still quieter than music. Brightness trims those lows and opens the exhaust so the level goes to the range you hear, without more saturation: Low, Medium, High = more of it. Engines only. Quieter when steady: after you hold a steady speed for this long the engine sinks by the chosen amount over about 3 s, and comes back over about 1.5 s as soon as you speed up, slow down or move the pedal. Steady = the speed stayed within the chosen band (± % of the average over that time; at least 1 km/h) and the pedal barely moved. Never below 10 km/h."
        property var rowsM: [
            { k: "NSOUND_PUNCH", t: "Punch", d: 2, o: [ { v: 0, t: "Off" }, { v: 1, t: "Light" }, { v: 2, t: "Medium" }, { v: 3, t: "Strong" }, { v: 4, t: "Max" } ] },
            { k: "NSOUND_BRIGHT", t: "Brightness", d: 0, o: [ { v: 0, t: "Off" }, { v: 1, t: "Low" }, { v: 2, t: "Medium" }, { v: 3, t: "High" } ] },
            { k: "NSOUND_CRUISE_S", t: "Quieter after", d: 0, o: [ { v: 0, t: "Never" }, { v: 5, t: "5 s" }, { v: 10, t: "10 s" }, { v: 15, t: "15 s" }, { v: 30, t: "30 s" } ] },
            { k: "NSOUND_CRUISE_PCT", t: "… by", d: 40, o: [ { v: 20, t: "20 %" }, { v: 40, t: "40 %" }, { v: 60, t: "60 %" }, { v: 80, t: "80 %" } ] },
            { k: "NSOUND_CRUISE_TOL", t: "Steady within", d: 5, o: [ { v: 3, t: "± 3 %" }, { v: 5, t: "± 5 %" }, { v: 8, t: "± 8 %" }, { v: 12, t: "± 12 %" } ] } ]
        Column { x: 0; y: 0; width: parent.width; spacing: 8
            Repeater { model: louC.rowsM
                Item { width: parent.width; height: 40; property var row: modelData
                    opacity: (row.k === "NSOUND_CRUISE_PCT" || row.k === "NSOUND_CRUISE_TOL") && pg.setting("NSOUND_CRUISE_S", 0) === 0 ? 0.4 : 1
                    Text { y: 8; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: row.t }
                    Row { x: 170; y: 0; spacing: 6
                        Repeater { model: row.o
                            Rectangle { property bool sel: pg.setting(row.k, row.d) === modelData.v
                                width: Math.max(70, lchT.implicitWidth + 22); height: 40; radius: 10; color: sel ? "#2E7D3E" : "#2B2D33"; border.color: sel ? "#4CAF62" : "#43464D"
                                Text { id: lchT; anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: modelData.t }
                                MouseArea { anchors.fill: parent; onClicked: pg.pick(row.k, modelData.v) } } } } } }
        }
    }
    }
    NdgScrollHint { flick: rf; moreText: "More settings below" }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
