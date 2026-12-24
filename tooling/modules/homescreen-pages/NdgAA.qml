// Android Auto page: wireless Android Auto, Google Maps preconditioning (NdgSlot "aa-pre"), display size (DPI), applying
// changes while a phone is connected (left column), plus the cards of the build's other Android Auto features (NdgSlot "aa",
// right column: EV range, cluster turn-by-turn). Navigation priority and SSH on the hotspot live on the shared projection
// page (NdgProjection.qml); the Battery page's power source in NDG Settings. Settings live on the stick (ndg-settings.conf, read at
// every plug); their EFFECTS are RAM-only (reboot = factory).
// A change = READ /tmp/.ndg_tap/aa/<KEY>_<value> (newest atime per key wins) + tap 62 (saves + applies what it can now).
// Status: /tmp/.ndg_settings.conf (current settings), /tmp/.ndg_aa_status (the wireless start's last progress line),
// /tmp/.ndg_aa_session ("<wired|wireless|none> <since> <updated> <wl> <wl_since>", rewritten on change and every 30 s;
// wl = off|starting|waiting|connected|stopping|failed, from the LIVE wireless instance - android-auto/_aa_session_watch.sh).
// Every status line is human; the raw text sits behind the "i" chip; long explanations behind each card's "i" chip.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    // ---- settings (optimistic local copy; refreshed from /tmp/.ndg_settings.conf) ----
    property var set: ({ AA_WIRELESS_AUTO: 0, AA_DPI: 240 })
    property string aaStatus: ""
    property string ssid: "InsterAA"     // the shared hotspot's name this boot (android-auto/projection-config.sh: <car>AA)
    property string pending: ""
    function km(m) { return m < 0 ? "--" : (m > 900 ? (m / 1000).toFixed(1) + " km" : m + " m") }
    function strip(s) { return String(s).replace(/^\S+ /, "") }           // drop the leading HH:MM:SS
    // ---- phone session (wired / wireless), written by the session watcher; stale after 60 s -> old logic ----
    property var sess: ({ kind: "", since: 0, upd: 0, wl: "", wlSince: 0 })
    property bool sessFresh: sess.upd > 0 && Date.now() / 1000 - sess.upd < 60
    property string sessKind: sessFresh ? sess.kind : ""
    // wireless start state from the watcher (process-checked); "" = older watcher / stale -> the text heuristics below
    property string wl: sessFresh ? sess.wl : ""
    property real wlAge: sess.wlSince > 0 ? Date.now() / 1000 - sess.wlSince : 0
    // ---- wireless: human state ----
    property string aaRaw: strip(aaStatus)
    // "STOP: ..." = a step failed; "STOPPED ..." (Stop button / stop during bring-up) is NOT a failure (it read "Couldn't start")
    property bool aaFail: wl !== "" ? wl === "failed" : /^(STOP:|REFUSED)/.test(aaRaw)
    property bool apUp: wl !== "" ? wl === "waiting" : (aaRaw.indexOf("AP-ENABLED") >= 0 || /^S[6-9] /.test(aaRaw))
    // no Wi-Fi chip (pcb_version 11/12, payload.sh -> /tmp/.ndg_support.json "wifi":0): wireless is impossible; the cable works
    property bool noWifi: !!(hub && hub.sup && hub.sup.wifi === 0)
    property string wlTitle: sessKind === "wired" ? "Connected (USB)" : noWifi ? "USB cable only"
                           : (sessKind === "wireless" || wl === "connected" || (!sessFresh && phoneOn) ? "Connected (wireless)"
                           : (wl === "stopping" ? "Stopping…"
                           : (wlRunning ? (apUp ? "Waiting for the phone" : "Starting…") : (aaFail ? "Couldn't start" : "Off"))))
    property color wlColor: sessKind === "wired" || sessKind === "wireless" || wl === "connected" || (!sessFresh && phoneOn) ? "#5BD17A" : (wlRunning ? "#D9A441" : (aaFail ? "#F07A6A" : "#C9CDD2"))
    property string wlSub: sessKind === "wired" ? "Android Auto is running over the USB cable"
                         : noWifi ? "This head unit has no Wi-Fi chip (PCB " + (hub.sup.pcb || "?") + "): no wireless; the settings below work over the cable"
                         : (sessKind === "wireless" || wl === "connected" || (!sessFresh && phoneOn) ? "Android Auto is running over the car's hotspot"
                         : (wl === "stopping" ? "Closing the hotspot and the Android Auto receiver"
                         : (wlRunning ? (apUp ? "Hotspot " + pg.ssid + " is on: open Android Auto on the phone (stuck? tap Restart)" : "Setting up the hotspot and the Android Auto receiver")
                         : (aaFail ? "Tap i for the step that stopped it, then Start again"
                         : (pg.set.AA_WIRELESS_AUTO === 1 ? "Starts by itself at the next plug-in" : "Parked, phone paired over Bluetooth: tap Start now")))))
    function readFile(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb(x.responseText || "") }
        try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") }
    }
    function refresh() {
        readFile("/tmp/.ndg_settings.conf", function(t) {
            if (t === "") return
            var s = {}, l = t.split("\n")
            for (var i = 0; i < l.length; i++) { var m = l[i].match(/^(AA_[A-Z_]+|LOG_RAW)=(\d+)/); if (m) s[m[1]] = Number(m[2]) }
            if (s.AA_DPI !== undefined) pg.set = pg.unheld(s)
        })
        readFile("/tmp/.ndg_aa_status", function(t) { pg.aaStatus = t.replace(/\s+$/, "") })
        readFile("/tmp/.ndg_aa_ssid", function(t) { var v = t.replace(/[^A-Za-z0-9._-]/g, ""); if (v !== "") pg.ssid = v })
        readFile("/tmp/.ndg_aa_session", function(t) {
            var p = String(t).trim().split(/\s+/)
            pg.sess = (p.length >= 3 && /^(wired|wireless|none)$/.test(p[0]))
                ? { kind: p[0], since: Number(p[1]) || 0, upd: Number(p[2]) || 0,
                    wl: (p.length >= 5 && /^(off|starting|waiting|connected|stopping|failed)$/.test(p[3])) ? p[3] : "", wlSince: Number(p[4]) || 0 }
                : { kind: "", since: 0, upd: 0, wl: "", wlSince: 0 }
        })
    }
    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true; onTriggered: pg.refresh() }
    // picks shown at once and held until /tmp/.ndg_settings.conf agrees (settings-apply can take several seconds on the
    // head unit; the old 4 s window let a toggle flip back before the save landed), at most 20 s
    property var held: ({})
    function hold(k, v) { var h = {}; for (var x in pg.held) h[x] = pg.held[x]; h[k] = { v: v, t: Date.now() }; pg.held = h; pg.pending = k }
    function unheld(o) { var h = {}, n = Date.now(); for (var k in pg.held) { var e = pg.held[k]; if (o[k] !== e.v && n - e.t < 20000) { o[k] = e.v; h[k] = e } }
                         pg.held = h; if (h[pg.pending] === undefined) pg.pending = ""; return o }
    // pick: read the choice file, then tap 62 (the runner runs it in the background)
    function pick(key, val) {
        var s = {}; for (var k in pg.set) s[k] = pg.set[k]; s[key] = val; pg.set = s; pg.hold(key, val)
        readFile("/tmp/.ndg_tap/aa/" + key + "_" + val, function(t) {
            if (t === "") { if (pg.hub) pg.hub.tapMsg = "choice file missing - re-plug the stick"; return }
            if (pg.hub) pg.hub.tap("core.settings-apply")
        })
    }
    // AA is "running/starting" if the runner is tracking a tapped start OR -- the case autostart hits -- the wireless
    // bring-up is writing live progress to /tmp/.ndg_aa_status. Autostart launches wireless-start.sh detached (not via a
    // tap), so it never shows in hub.d.RUNNING; without this the page said "Off" during the whole 1-4 min bring-up, so it
    // looked like autostart had not worked. A bring-up status line is a stage marker (S0..S9, waiting/receiver/AP-ENABLED)
    // and not a terminal STOP/REFUSED/"session ended".
    // With a fresh watcher (wl set) the state comes from the live process; the text heuristic is only the fallback for an
    // older watcher still running from an earlier plug.
    property bool aaStarting: wl !== "" ? (wl === "starting" || wl === "waiting")
                              : (pg.aaRaw !== "" && !pg.aaFail && !/^(session ended|STOPPED)/.test(pg.aaRaw) && !pg.phoneOn
                                 && (/^S[0-9]/.test(pg.aaRaw) || /waiting|receiver librar|AppProjection|AP-ENABLED|listening|bridge|ListenSPP|HOLDING/.test(pg.aaRaw)))
    property bool wlRunning: (hub && hub.d && hub.d.RUNNING ? /,android-auto\.wireless-(start|restart),/.test("," + hub.d.RUNNING + ",") : false) || pg.aaStarting
    property bool phoneOn: wl !== "" ? wl === "connected" : (aaStatus.indexOf("PHONE CONNECTED") >= 0 || aaStatus.indexOf("PHONE_TCP_CONNECTED") >= 0)
    // Start doubles as Restart while an instance waits without a phone (or has been "starting" for > 2 min):
    // wireless-start.sh then stops the old instance and starts a fresh one (a connected session is never restarted).
    property bool canRestart: wl === "waiting" || (wl === "starting" && wlAge > 120)
    property bool startEnabled: !pg.noWifi && wl !== "connected" && wl !== "stopping" && (!wlRunning || canRestart)
    function chip(c) { return c ? "#2E7D3E" : "#2B2D33" }

    // ---- layout: left column = the phone link (wireless), Maps preconditioning (slot "aa-pre"), display size, applying
    // changes; right column = the features (slot "aa": EV range, cluster turn-by-turn) ----
    property real cw: (pg.width - 14 - 12) / 2          // 14 px right margin for the scrollbar
    property real cx2: cw + 12
    property int ch: 280
    property int r1h: 428                // first row: the wireless card has five toggles
    Flickable { id: fl; x: 0; y: 0; width: pg.width; height: pg.height - 26; contentWidth: pg.width; contentHeight: Math.max(cards.y + cards.height, slotAA.y + slotAA.height) + 12; clip: true
                flickableDirection: Flickable.VerticalFlick; boundsBehavior: Flickable.StopAtBounds
    Text { x: 0; y: 0; text: "Android Auto"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 230; y: 12; text: "settings saved on the stick · changes are RAM-only (a reboot without the stick = factory)"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }

    Column { id: cards; x: 0; y: 52; spacing: 12
    // ---------------- wireless ----------------
    NdgCard {
        width: pg.cw; height: pg.r1h; title: pg.noWifi ? "Android Auto" : "Wireless Android Auto"; note: pg.noWifi ? "no Wi-Fi on this head unit" : "hotspot " + pg.ssid + " · 5 GHz"
        accent: pg.phoneOn || pg.sessKind === "wired" || pg.sessKind === "wireless"
        help: "Uses the car's own Android Auto receiver over the shared 5 GHz projection hotspot (" + pg.ssid + "). Parked, phone paired over Bluetooth: tap Start now, then open Android Auto on the phone. While either wireless projection owns the hotspot, the car's own Wi-Fi client is off. Stop Android Auto leaves it up if CarPlay is active; otherwise Wi-Fi returns to normal. Pulling the stick does not stop it. A phone on the USB cable shows here as Connected (USB)."
        Row { x: 0; y: 0; spacing: 8; width: parent.width
            Text { id: wlT; color: pg.wlColor; font.family: "HKMC_FONT_B"; font.pixelSize: 28; text: pg.wlTitle; width: Math.min(implicitWidth, parent.width - 40); elide: Text.ElideRight }
            NdgProv { anchors.verticalCenter: wlT.verticalCenter; glyph: "i"; visible: pg.aaStatus !== ""; info: "Last step of the wireless start: " + pg.aaStatus } }
        Text { x: 0; y: 40; width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: pg.wlSub }
        Row { x: 0; y: 68; spacing: 12; visible: !pg.noWifi
            Rectangle { width: 170; height: 48; radius: 24; color: sMa.pressed ? "#2E5E3A" : "#1F3626"; border.color: "#4CAF62"; opacity: pg.startEnabled ? 1 : 0.4
                Text { anchors.centerIn: parent; text: pg.canRestart ? "Restart" : "Start now"; color: "#E6F4EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21 }
                MouseArea { id: sMa; anchors.fill: parent; onClicked: if (pg.hub && pg.startEnabled) pg.hub.tap(pg.canRestart ? "android-auto.wireless-restart" : "android-auto.wireless-start") } }
            Rectangle { width: 170; height: 48; radius: 24; color: xMa.pressed ? "#5A2A26" : "#3A1E1E"; border.color: "#B0503F"
                Text { anchors.centerIn: parent; text: "Stop"; color: "#F4D8D2"; font.family: "HKMC_FONT_R"; font.pixelSize: 21 }
                MouseArea { id: xMa; anchors.fill: parent; onClicked: if (pg.hub) pg.hub.tap("android-auto.wireless-stop") } } }
        Text { visible: !pg.noWifi; x: 0; y: 132; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Start automatically when the stick is plugged in" }
        NdgToggle { visible: !pg.noWifi; x: parent.width - 86; y: 124; on: pg.set.AA_WIRELESS_AUTO === 1; onToggled: pg.pick("AA_WIRELESS_AUTO", on ? 0 : 1) }
        // workarounds (the maintainer night): OFF by default, TBD whether needed at all
        Repeater {
            model: [ { k: "AA_NOTICE_SKIP", t: "Skip the first-use notice", n: "experimental; only if Android Auto doesn't open by itself" },
                     { k: "AA_AUTO_OPEN", t: "Bring Android Auto to the front on connect", n: "experimental; only if Android Auto doesn't open by itself" },
                     { k: "AA_FAST_START", t: "Fast wireless start", n: "on by default; off = the previous, slower step-by-step start", d: 1, w: 1 } ]
            Item { x: 0; y: (pg.noWifi ? 84 : 180) + index * 48; width: parent.width; height: 44; visible: !(modelData.w === 1 && pg.noWifi)
                Column { y: 0; width: parent.width - 100; spacing: 0
                    Text { width: parent.width; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: modelData.t }
                    Text { width: parent.width; elide: Text.ElideRight; color: "#B08A4A"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: modelData.n } }
                NdgToggle { x: parent.width - 86; y: 0; on: (pg.set[modelData.k] === undefined ? (modelData.d || 0) : pg.set[modelData.k]) === 1; onToggled: pg.pick(modelData.k, on ? 0 : 1) } } }
        // the shared hotspot settings (channel, hide-name) now live on their own page (common to AA + CarPlay)
        Rectangle { x: 0; y: pg.noWifi ? 184 : 326; width: aaProjT.implicitWidth + 44; height: 44; radius: 22; color: aaProjMa.pressed ? "#243042" : "#1B2430"; border.color: "#3C5574"
            Text { id: aaProjT; anchors.centerIn: parent; text: "Projection settings (hotspot, nav priority)  ›"; color: "#CFE0F2"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            MouseArea { id: aaProjMa; anchors.fill: parent; onClicked: if (pg.hub) pg.hub.page = "NdgProjection.qml" } }
    }

    // ---------------- Google Maps -> battery preconditioning (its module's card, before the display size) ----------------
    NdgSlot { slot: "aa-pre"; spacing: 12 }

    // ---------------- display size ----------------
    NdgCard {
        width: pg.cw; height: 240; title: "Display size (DPI)"; note: "applies at the next phone connection"
        help: "The head unit tells the phone a screen density when it connects (factory 240 dpi). Lower = smaller UI, more map; − / + steps 10 dpi (120-320). RAM-only patch of TargetStatusSetting::getTargetDensity in AppProjection; reconnect Android Auto to see it."
        Row { x: 0; y: 0; spacing: 10
            Repeater {
                model: [ { v: 160, t: "Small", d: "160 dpi" }, { v: 200, t: "Medium", d: "200 dpi" }, { v: 240, t: "Factory", d: "240 dpi" } ]
                Rectangle { width: 136; height: 92; radius: 14; color: pg.chip(pg.set.AA_DPI === modelData.v); border.color: pg.set.AA_DPI === modelData.v ? "#4CAF62" : "#43464D"
                    Text { x: 14; y: 12; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22; text: modelData.t }
                    Text { x: 14; y: 52; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.d }
                    MouseArea { anchors.fill: parent; onClicked: pg.pick("AA_DPI", modelData.v) } } }
            // free value: 120-320 in steps of 10 (each value has a choice file seeded by payload.sh)
            Rectangle { width: pg.cw - 36 - 3 * 146; height: 92; radius: 14; color: "#23252B"; border.color: "#43464D"
                property int cur: pg.set.AA_DPI ? pg.set.AA_DPI : 240
                Rectangle { x: 8; y: 8; width: 76; height: 76; radius: 12; color: dnMa.pressed ? "#3A3D44" : "#2B2D33"; opacity: parent.cur > 120 ? 1 : 0.35
                    Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 40; text: "−" }
                    MouseArea { id: dnMa; anchors.fill: parent; onClicked: { var c = Math.round(parent.parent.cur / 10) * 10 - 10; if (c >= 120) pg.pick("AA_DPI", c) } } }
                Column { anchors.centerIn: parent
                    Text { anchors.horizontalCenter: parent.horizontalCenter; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 30; text: parent.parent.cur }
                    Text { anchors.horizontalCenter: parent.horizontalCenter; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "dpi · " + Math.round(parent.parent.cur / 2.4) + " %" } }
                Rectangle { x: parent.width - 84; y: 8; width: 76; height: 76; radius: 12; color: upMa.pressed ? "#3A3D44" : "#2B2D33"; opacity: parent.cur < 320 ? 1 : 0.35
                    Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 40; text: "+" }
                    MouseArea { id: upMa; anchors.fill: parent; onClicked: { var c = Math.round(parent.parent.cur / 10) * 10 + 10; if (c <= 320) pg.pick("AA_DPI", c) } } } }
        }
        Text { x: 0; y: 110; width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 3; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
               text: "Lower = smaller Android Auto UI and more map. Reconnect Android Auto to see a change (or switch on Reconnect automatically)." }
    }
    // ---------------- applying changes while a phone is connected ----------------
    NdgCard {
        width: pg.cw; height: 200; title: "Applying changes"; note: "the phone reads these when it connects"
        help: "EV model, cluster guidance, preconditioning and display size are exchanged with the phone at connection. With this on, switching one on during a session restarts the projection app (screen blanks ~10 s) and re-applies everything that is on. Off: it applies at the next connection. Wireless only: with a phone on the USB cable (or a wireless adapter in the USB port) the app is not restarted, because the head unit may not take the USB phone back; replug the cable or adapter instead."
        Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Reconnect automatically" }
        NdgToggle { x: parent.width - 86; y: -8; on: (pg.set.AA_AUTO_RECONNECT === undefined ? 1 : pg.set.AA_AUTO_RECONNECT) === 1
                    onToggled: pg.pick("AA_AUTO_RECONNECT", on ? 0 : 1) }
        Text { x: 0; y: 50; width: parent.width - 10; wrapMode: Text.WordWrap; maximumLineCount: 4; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
               text: "On: switching a feature on while a phone is connected restarts Android Auto (screen blanks ~10 s) so it takes effect now. Off: it applies at the next connection. A phone on the USB cable is never restarted: replug the cable." }
    }
    }   // Grid
    // the cards of the build's other Android Auto features (one file each, listed per build)
    NdgSlot { id: slotAA; x: pg.cx2; y: 52; slot: "aa"; spacing: 12 }
    }   // Flickable
    NdgScrollHint { flick: fl }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
