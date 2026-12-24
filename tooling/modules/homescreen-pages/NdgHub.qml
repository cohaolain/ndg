// NDG pages hub — runs INSIDE AppHomeScreen (Qt 5.4), loaded from /tmp/.ndg_hs by the tile injected into
// Settings' category grid. RAM-only. Reads only vendor QML models (AppPHEVModel, appClimateModel, AppHomeModel)
// and our daemons' JSON (/tmp/.ndg_ui.json from ndg_runner.sh, /tmp/.ndg_canall.json from ndg_canrx).
// Actions go ONLY through the runner tap channel (read of /tmp/.ndg_tap/<script>); the hub itself sends nothing and
// writes no files. Shared look: Ndg{Card,BigValue,Row,Gauge,BarMeter,TabRow,Toggle,...}.qml in this directory
// (implicit directory import). Pages are gui=1 RAM-only, styled after Fidel10's pages.
// WHICH pages/cards exist = /tmp/.ndg_hs/ndg_nav.json, generated per build from tooling/modules/MODULES.conf: the hub
// knows no page names of its own. hub.debug (build flag debug_labels) shows/hides CAN ids, sources and raw status.
import QtQuick 2.3
import "NdgText.js" as NT

Item {
    id: hub
    signal closeRequested()
    property bool isNdgHub: true
    property string page: ""
    property string navMsg: ""
    property var prefs: ({})              // per-page UI choices kept while the hub is open (e.g. Battery/Motor gauge)

    // shared daemon JSON (async XHR; sync XHR is unsupported on this Qt)
    property var d: ({})
    function readJson() {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() {
            if (x.readyState === XMLHttpRequest.DONE) { try { var j = JSON.parse(x.responseText); if (j) hub.d = j } catch (e) {} }
        }
        try { x.open("GET", "file:///tmp/.ndg_ui.json", true); x.send() } catch (e) {}
    }
    Timer { interval: 1000; running: true; repeat: true; triggeredOnStart: true; onTriggered: hub.readJson() }

    // LIVE CAN (b): read ndg_canrx's own state file directly every 500 ms, so CAN values never wait for the
    // shell runner (on-car the runner was blocked for the whole drive by a long tap, freezing every value).
    // c = {"KW":..,"KW_OK":1,"KW_SRC":"2D:57D","KW_AGE":ms,...,"T":ms}. cLive = T advanced within the last ~3 s.
    property var c: ({})
    property real cT: -1
    property int cSame: 0
    property bool cLive: false
    function readCan() {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() {
            if (x.readyState !== XMLHttpRequest.DONE) return
            var j = null; try { j = JSON.parse(x.responseText) } catch (e) { j = null }
            if (!j || j.T === undefined) { hub.cSame++; hub.cLive = hub.cSame < 6; return }
            if (j.T === hub.cT) hub.cSame++; else hub.cSame = 0
            hub.cT = j.T; hub.c = j; hub.cLive = hub.cSame < 6
        }
        try { x.open("GET", "file:///tmp/.ndg_can.json", true); x.send() } catch (e) {}
    }
    Timer { interval: 500; running: true; repeat: true; triggeredOnStart: true; onTriggered: hub.readCan() }
    // FAST feed (ndg_canrx /tmp/.ndg_fast.json, rewritten every 100 ms, ~300 B): steering, wheels, g, ADAS numbers.
    // Polled at 100 ms only while a page that animates them is open (the car's QML JS runs interpreter-only).
    property var f: ({})
    property bool fastOn: page === "NdgSpeed.qml" || page === "NdgAdas.qml" || page === "NdgBattery.qml"
    // the fast (high-rate can1) CAN data was never seen on this car (ndg_canrx FAST_SEEN 0, after 10 s of CAN data): the
    // pages fall back to the slow feed (can0 / vendor values, on change). "" = fine or no CAN data yet. One short line.
    function fastNote() {
        if (!hub.cLive || !hub.c || hub.c.FAST_SEEN !== 0 || (hub.c.T || 0) < 10000) return ""
        return hub.c.FAST_SRC === "slow" ? "fast CAN data not detected on this car: values update slowly or may be missing"
                                         : "fast CAN data not detected on this car: values may be missing"
    }
    function readFast() {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) { try { var o = JSON.parse(x.responseText); if (o && o.T !== undefined) hub.f = o } catch (e) {} } }
        try { x.open("GET", "file:///tmp/.ndg_fast.json", true); x.send() } catch (e) {}
    }
    Timer { interval: 100; running: hub.fastOn; repeat: true; triggeredOnStart: true; onTriggered: hub.readFast() }
    // runner key -> ndg_canrx key (the rest share names); runner SRCA keys (lower case) -> ndg_canrx key
    property var ckey: ({ "SoC": "SOC", "kW": "KW" })
    property var akey: ({ "soc": "SOC", "dte": "DTE", "kw": "KW", "clim": "CLIMW", "acw": "ACW", "ptcw": "PTCW", "spd": "SPD", "odo": "ODO" })
    // the user's source selection still wins: SOC/DTE/KW = "dbus" or CLIM = "dbus"/"off" -> use the runner's value
    function dbusSel(K) {
        var s = (hub.d && hub.d.SRCSEL) ? hub.d.SRCSEL : null; if (!s) return false
        if (K === "SOC" || K === "DTE" || K === "KW") return s[K] === "dbus"
        if (K === "CLIMW") return s.CLIM === "dbus" || s.CLIM === "off"
        return false
    }
    function cOk(K) { return hub.cLive && hub.c && hub.c[K + "_OK"] === 1 }
    function cKey(K) {                       // with the runner's fallbacks: DTE -> DTEC, CLIMW -> DATCW
        if (cOk(K)) return K
        if (K === "DTE" && cOk("DTEC")) return "DTEC"
        if (K === "CLIMW" && cOk("DATCW")) return "DATCW"
        return ""
    }

    // BUILD: /tmp/.ndg_build.json, written by payload.sh at plug (format: tooling/modules/MODULES.conf header):
    // {"build","name","ver","debug":0|1,"features":[modules],"car","inster"}. hub.feat("<module>"): is it in this build
    // AND allowed on this car. No/unreadable file = everything, debug labels on (dev VM, older sticks).
    property var bj: null
    property var feats: (bj && bj.features) ? bj.features : null
    // developer tools (MODULES.conf `debug = 1`, listed in build json "dbgmods"): hidden unless DEBUG_TOOLS=1 (re-read every 2 s)
    property bool dbgOn: false
    function isDbg(k) { return !!(hub.bj && hub.bj.dbgmods && hub.bj.dbgmods.indexOf(k) >= 0) }
    // untested features (MODULES.conf `untested = 1`, build json "untmods"): hidden unless TRY_UNTESTED=1 (NDG Settings › Untested features)
    property bool untOn: false
    function isUnt(k) { return !!(hub.bj && hub.bj.untmods && hub.bj.untmods.indexOf(k) >= 0) }
    function feat(k) { if (hub.isDbg(k) && !hub.dbgOn) return false
                       if (hub.isUnt(k) && !hub.untOn) return false
                       return !hub.feats || hub.feats.indexOf("all") >= 0 || hub.feats.indexOf(k) >= 0 }
    // labels: CAN ids / sources / raw status on the dashboards = setting UI_SHOW_CAN_IDS (Tweaks), default = the build's
    // debug_labels; technical pages (ndg_nav.json "x":1) always show them. Re-read every 2 s, so the toggle is live.
    property bool buildDebug: !bj || bj.debug !== 0 || dbgOn
    property int showIds: -1
    property int batPsrc: 0                // BAT_PSRC (NDG Settings): Battery page power 0 auto (pack, else motor) / 1 pack / 2 motor
    // a pick on a settings card (NdgActionPage.pick -> hub.hold) shows at once and is held until the file agrees (max 20 s),
    // so the sidebar follows the toggle instead of flipping back while settings-apply is still saving
    property var held: ({})
    function hold(k, v) { var h = {}; for (var x in hub.held) h[x] = hub.held[x]; h[k] = { v: v, t: Date.now() }; hub.held = h
                          if (k === "TRY_UNTESTED") hub.untOn = v === 1; if (k === "DEBUG_TOOLS") hub.dbgOn = v === 1; if (k === "UI_SHOW_CAN_IDS") hub.showIds = v }
    function heldNum(t, k) { var m = t.match(new RegExp("^" + k + "=(\\d+)", "m")), v = m ? Number(m[1]) : -1, e = hub.held[k]
                             if (e) { if (v === e.v || Date.now() - e.t >= 20000) { var h = {}; for (var x in hub.held) if (x !== k) h[x] = hub.held[x]; hub.held = h } else v = e.v }
                             return v }
    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true
        onTriggered: hub.readTo("/tmp/.ndg_settings.conf", function(t) { hub.showIds = hub.heldNum(t, "UI_SHOW_CAN_IDS")
                                                                           hub.dbgOn = hub.heldNum(t, "DEBUG_TOOLS") === 1
                                                                           hub.untOn = hub.heldNum(t, "TRY_UNTESTED") === 1
                                                                           var b = t.match(/^BAT_PSRC=(\d)/m); hub.batPsrc = b ? Number(b[1]) : 0 }) }
    property bool pageTech: { var ps = hub.nav.pages || []; for (var i = 0; i < ps.length; i++) if (ps[i].p === hub.page) return ps[i].x === 1; return false }
    property bool debug: pageTech || (showIds >= 0 ? showIds === 1 : buildDebug)
    function dl(s) { return hub.debug ? String(s) : NT.clean(s) }      // a label with technical detail -> user version
    property string buildName: bj ? (bj.name || "NDG") : ""
    // NAV: /tmp/.ndg_hs/ndg_nav.json {"pages":[{"g":group,"o":order,"t":title,"p":file,"m":module}],"cards":[{"s":slot,"o","p","m"}]}
    property var nav: ({ pages: [], cards: [] })
    property var groups: ["DRIVE", "PHONE", "TWEAKS", "DATA", "TOOLS", "NDG"]      // "NDG" (NDG Settings): no header, last
    function cards(slot) {
        var o = [], c = hub.nav.cards || []
        for (var i = 0; i < c.length; i++) {
            if (c[i].s !== slot || !hub.feat(c[i].m)) continue
            if (slot === "debug" && !hub.dbgOn) continue                    // the Tools > DEBUG group = developer tools only (CAN recording too)
            if (hub.sup && hub.sup.wifi === 0 && (c[i].m === "ssh" || c[i].m === "pcap")) continue   // no Wi-Fi chip on this head unit
            if (hub.sup && hub.sup.sinon === 0 && c[i].m === "sinon-entry") continue                 // SINON not installed: no row to edit
            o.push(c[i].p) }
        return o
    }
    function readTo(path, cb) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb(x.responseText || "") }
        try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") }
    }
    function firstPage() { if (!hub.inNav(hub.page)) { for (var i = 0; i < hub.navShown.length; i++) if (!hub.navShown[i].h) { hub.page = hub.navShown[i].p; return } } }
    Component.onCompleted: {
        hub.readTo("/tmp/.ndg_build.json", function(t) { try { var j = JSON.parse(t); if (j && j.features) hub.bj = j } catch (e) {} hub.firstPage() })
        hub.readTo("/tmp/.ndg_hs/ndg_nav.json", function(t) { try { var j = JSON.parse(t); if (j && j.pages) hub.nav = j } catch (e) {} hub.firstPage() })
    }

    // ---- SUPPORT on THIS car: /tmp/.ndg_support.json (payloads/_support.sh, from MODULES.conf `support =`) ----
    // tier per module: ok / exp = normal · try = untested here: the page sits behind a warning until "Try it anyway"
    // (saves TRY_UNTESTED=1 = every untested feature may run on this car) · no = CAN transmit on a 3D-CAN car: shown on
    // request for reference, sending stays refused by CANService. No file (older stick / VM) = everything "ok".
    property var sup: null
    property var ack: ({})                 // pages opened anyway in this session
    Timer { interval: 3000; running: true; repeat: true; triggeredOnStart: true
        onTriggered: hub.readTo("/tmp/.ndg_support.json", function(t) { try { var j = JSON.parse(t); if (j && j.t) hub.sup = j } catch (e) {} }) }
    function tier(m) { return (m && hub.sup && hub.sup.t && hub.sup.t[m]) ? hub.sup.t[m] : "ok" }
    function tierNote(m) { return (m && hub.sup && hub.sup.n && hub.sup.n[m]) ? hub.sup.n[m] : "" }
    function carName() { return (hub.sup && hub.sup.name) ? hub.sup.name : "car" }
    function pageMod(p) { var ps = hub.nav.pages || []; for (var i = 0; i < ps.length; i++) if (ps[i].p === p) return ps[i].m; return "" }
    property string curMod: hub.pageMod(hub.page)
    property string guard: { var t = hub.tier(hub.curMod), a = hub.ack[hub.curMod] === true
                             if (t === "no") return a ? "" : "no"
                             if (t === "theory") return (a || (hub.sup && hub.sup.try === 1 && hub.sup.try3d === 1)) ? "" : "theory"
                             return (t === "try" && !a && !(hub.sup && hub.sup.try === 1)) ? "try" : "" }
    function openAnyway(m, persist) {
        var a = {}; for (var k in hub.ack) a[k] = hub.ack[k]; a[m] = true; hub.ack = a
        if (persist === "theory") hub.readTo("/tmp/.ndg_tap/aa/TRY_UNTESTED_1", function(t) { hub.readTo("/tmp/.ndg_tap/aa/TRY_3D_CAN_1", function(u) { if (t !== "" && u !== "") hub.tap("core.settings-apply") }) })
        else if (persist) hub.readTo("/tmp/.ndg_tap/aa/TRY_UNTESTED_1", function(t) { if (t !== "") hub.tap("core.settings-apply") })
    }

    // ---- docs/screenshot hook: /tmp/.ndg_goto = "<seq> <Page.qml>" (written by tooling/docs/shoot-pages.sh over the VM's
    // root shell; nothing on the car writes it). A new seq opens that page. Read-only from here, like everything else.
    property string gotoSeq: ""
    Timer { interval: 700; running: true; repeat: true
        onTriggered: hub.readTo("/tmp/.ndg_goto", function(t) { var m = (t || "").match(/^(\S+)\s+(\S+\.qml)/)
            if (m && m[1] !== hub.gotoSeq) { hub.gotoSeq = m[1]; hub.page = m[2]; hub.navMsg = "" } }) }

    // tap channel: READ /tmp/.ndg_tap/<script>; ndg_runner.sh sees the atime move
    property string tapMsg: ""
    function tap(script) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() {
            if (x.readyState === XMLHttpRequest.DONE)
                hub.tapMsg = (x.responseText.indexOf("tap") === 0) ? (hub.debug ? "sent " + script + " - watch status" : "started") : (hub.debug ? "no tap file for " + script : "not available on this stick")
        }
        try { x.open("GET", "file:///tmp/.ndg_tap/" + script, true); x.send() } catch (e) { hub.tapMsg = "tap failed: " + e }
    }

    // ---- shared helpers for pages ----
    function has(k) { return hub.d && hub.d[k] !== undefined && hub.d[k] !== null && hub.d[k] !== "" }
    function num(k) {
        var K = hub.ckey[k] || k, ck = dbusSel(K) ? "" : cKey(K)
        if (ck !== "") return Number(hub.c[ck])
        return has(k) ? Number(hub.d[k]) : NaN
    }
    // ms since the frame behind <k> last arrived (-1 unknown). can0 is change-driven: a big age = "unchanged", not dead.
    function age(k) { var K = hub.akey[k] || hub.ckey[k] || k, ck = cKey(K); return ck !== "" ? Number(hub.c[ck + "_AGE"]) : -1 }
    function ago(k) {
        var a = age(k); if (a < 10000) return ""
        return a < 120000 ? (" · unchanged " + Math.round(a / 1000) + " s") : (" · unchanged " + Math.round(a / 60000) + " min")
    }
    // ndg_canrx source tag -> short provenance text: "2D:56A" -> "CAN0 0x56A", "can1:5F5" -> "CAN1 0x5F5"
    function srcTag(t) {
        if (!t || t === "dbus") return t === "dbus" ? "D-Bus /PhevInterface" : ""
        var parts = String(t).split("+"), out = []
        for (var i = 0; i < parts.length; i++) {
            var p = parts[i].split(":"); if (p.length < 2) { if (parts[i] !== "-") out.push(parts[i]); continue }
            out.push((p[0] === "can1" ? "CAN1 0x" : "CAN0 0x") + p[1])
        }
        return out.join(" + ")
    }
    function srca(k) {
        var K = hub.akey[k], ck = K ? (dbusSel(K) ? "" : cKey(K)) : ""
        if (ck !== "" && hub.c[ck + "_SRC"]) return hub.c[ck + "_SRC"]
        return (hub.d && hub.d.SRCA && hub.d.SRCA[k]) ? hub.d.SRCA[k] : ""
    }
    function status() {
        var r = (hub.d && hub.d.RUN !== undefined) ? ("runner " + hub.d.RUN) : "runner offline"
        var c = hub.cLive ? ("CAN live (" + (hub.c.CAR || hub.c.FAM || "?") + ")") : ((hub.d && hub.d.CAN === 1) ? ("CAN via runner (" + (hub.d.CANFAM || "?") + ")") : "CAN no data")
        var s = (hub.d && hub.d.SRCSEL) ? ("climate src " + hub.d.SRCSEL.CLIM) : ""
        var u = has("UPT") ? ("up " + Math.floor(num("UPT") / 60) + " min") : ""
        return [r, c, s, u].filter(function(x) { return x !== "" }).join("  ·  ")
    }

    // leave the top status bar (y < 90) to the vendor; swallow touches below it
    Rectangle { x: 0; y: 90; width: parent.width; height: parent.height - 90; color: "#0B0B0D" }
    MouseArea { x: 0; y: 90; width: parent.width; height: parent.height - 90 }

    // ---- sidebar: grouped + scrollable; Close pinned below. Entries = ndg_nav.json pages whose module is in this build and
    // allowed on this car (hub.feat), in the order DRIVE, PHONE, TWEAKS, DATA, TOOLS; a group with nothing in it is hidden.
    // a car MICOM reports as not electric (support "ev":0, e.g. an i30 N): the battery-only pages are left out
    property var evOnlyPages: ["NdgBattery.qml", "NdgPrecond.qml", "NdgNSound.qml"]
    property var navShown: {
        var o = [], ps = hub.nav.pages || [], noEv = !!(hub.sup && hub.sup.ev === 0)
        for (var g = 0; g < hub.groups.length; g++) {
            var hdr = false
            for (var i = 0; i < ps.length; i++) {
                if (ps[i].g !== hub.groups[g] || !hub.feat(ps[i].m)) continue
                if (noEv && hub.evOnlyPages.indexOf(ps[i].p) >= 0) continue
                if (!hdr) { if (hub.groups[g] !== "NDG") o.push({ h: hub.groups[g] }); else o.push({ h: " " }); hdr = true }
                o.push(ps[i])
            }
        }
        return o
    }
    function inNav(p) { for (var i = 0; i < hub.navShown.length; i++) if (hub.navShown[i].p === p) return true; return false }
    Flickable {
        id: navF; x: 24; y: 96; width: 300; height: parent.height - 96 - 62 - (hub.buildName !== "" ? 24 : 0); clip: true
        contentWidth: width; contentHeight: nav.height; boundsBehavior: Flickable.StopAtBounds
        Column {
            id: nav; width: 300; spacing: 4
            Repeater {
                model: hub.navShown
                Item {
                    width: 300; height: modelData.h ? 30 : 46
                    Text { visible: !!modelData.h; x: 6; y: 10; color: "#5BD17A"; opacity: 0.8; font.family: "HKMC_FONT_B"; font.pixelSize: 14; font.letterSpacing: 2; text: modelData.h || "" }
                    Rectangle {
                        visible: !modelData.h; anchors.fill: parent; radius: 10
                        color: hub.page === modelData.p ? "#1F3626" : (navMa.pressed ? "#26282D" : "#16171B")
                        border.color: hub.page === modelData.p ? "#5BD17A" : "#26282D"; border.width: hub.page === modelData.p ? 2 : 1
                        Rectangle { visible: hub.page === modelData.p; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: "#5BD17A" }
                        Text { anchors.verticalCenter: parent.verticalCenter; x: 20; color: hub.page === modelData.p ? "#FFFFFF" : "#D7DADD"
                               font.family: hub.page === modelData.p ? "HKMC_FONT_B" : "HKMC_FONT_R"; font.pixelSize: 22; text: modelData.t || "" }
                        Text { property string tr: modelData.h ? "ok" : (hub.isUnt(modelData.m) && hub.tier(modelData.m) !== "no" ? "try" : hub.tier(modelData.m))   // untested = 1 (untmods): tagged on every car
                               visible: tr === "try" || tr === "no" || tr === "theory"; anchors.verticalCenter: parent.verticalCenter; anchors.right: parent.right; anchors.rightMargin: 12
                               color: tr === "no" ? "#8A8F96" : (tr === "theory" ? "#E07A5F" : "#D9A441"); font.family: "HKMC_FONT_R"; font.pixelSize: 14
                               text: tr === "no" ? "locked" : (tr === "theory" ? "theory" : "untested") }
                        MouseArea { id: navMa; anchors.fill: parent; onClicked: { hub.page = modelData.p; hub.navMsg = "" } }
                    }
                }
            }
        }
    }
    // scroll hint when more entries are below/above
    Rectangle { x: 24; y: navF.y + navF.height - 18; width: 300; height: 18; visible: navF.contentY + navF.height < navF.contentHeight - 4
                gradient: Gradient { GradientStop { position: 0; color: "#000B0B0D" } GradientStop { position: 1; color: "#FF0B0B0D" } } }
    Text { visible: hub.buildName !== ""; x: 30; y: parent.height - 80; color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
           text: hub.buildName + (hub.bj && hub.bj.ver ? "  ·  " + hub.bj.ver : "") }
    Rectangle {
        x: 24; y: parent.height - 56; width: 300; height: 46; radius: 10; color: closeMa.pressed ? "#3A1E1E" : "#21161A"
        border.color: "#6E3A36"; border.width: 1
        Text { anchors.verticalCenter: parent.verticalCenter; x: 20; color: "#F0B0A8"; font.family: "HKMC_FONT_R"; font.pixelSize: 22; text: "◀  Close" }
        MouseArea { id: closeMa; anchors.fill: parent; onClicked: hub.closeRequested() }
    }

    Loader {
        id: pageLoader
        x: 350; y: 98; width: parent.width - 374; height: parent.height - 106
        source: hub.inNav(hub.page) && hub.guard === "" ? hub.page : ""
        onLoaded: { if (item && item.hasOwnProperty("hub")) item.hub = hub }
    }
    Rectangle {
        id: guardP
        visible: hub.inNav(hub.page) && hub.guard !== ""
        x: 350; y: 98; width: parent.width - 374; height: gcol.height + 56; radius: 14
        color: hub.guard === "no" ? "#15161A" : (hub.guard === "theory" ? "#1C1210" : "#1A1710"); border.width: 2; border.color: hub.guard === "no" ? "#43464D" : (hub.guard === "theory" ? "#E07A5F" : "#D9A441")
        Column {
            id: gcol; x: 28; y: 28; width: parent.width - 56; spacing: 16
            Text { width: parent.width; wrapMode: Text.WordWrap; color: hub.guard === "no" ? "#D7DADD" : "#F0D08A"; font.family: "HKMC_FONT_B"; font.pixelSize: 30
                   text: hub.guard === "no" ? "Locked on your " + hub.carName() : (hub.guard === "theory" ? "Theory only on your " + hub.carName() : "Untested on your " + hub.carName()) }
            Text { width: parent.width; wrapMode: Text.WordWrap; color: "#D7DADD"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; lineHeight: 1.15
                   text: hub.guard === "no"
                         ? "This feature sends the Inster's own CAN messages. Your car uses a different CAN layout (3D), where the same messages can mean something else, so sending is refused here whatever you choose. You can still open the page to look around."
                         : (hub.guard === "theory"
                            ? "Your car uses the 3D CAN layout. These messages were worked out from the head unit's own navigation code, and nobody has sent them from NDG on any car yet. They are what the car's navigation sends in the same situation, but expect surprises. Every frame is logged to the stick."
                            : "Nobody has tried this on a " + hub.carName() + " yet. It is RAM-only like everything here: restart the car without the stick and it is gone.") }
            Text { visible: hub.tierNote(hub.curMod) !== ""; width: parent.width; wrapMode: Text.WordWrap; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 19
                   text: "What to expect: " + hub.tierNote(hub.curMod) }
            Text { visible: hub.guard === "try" || hub.guard === "theory"; width: parent.width; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
                   text: hub.guard === "theory"
                         ? "\"Allow theory\" switches on untested features AND the theoretical 3D-CAN messages for this car, saved on the stick (NDG Settings › Untested features turns them off)."
                         : "\"Try it anyway\" allows every untested feature on this car and is saved on the stick (NDG Settings › Untested features turns it off). CAN transmit then also runs on cars with the Inster's 2D (or 3D-Low) CAN layout, untested, every frame logged to the stick." }
            Rectangle {
                width: gbT.width + 56; height: 54; radius: 27; color: gbMa.pressed ? "#3A3220" : "#2A2416"; border.color: hub.guard === "no" ? "#6B7077" : "#D9A441"; border.width: 2
                Text { id: gbT; anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22
                       text: hub.guard === "no" ? "Show the page (sending stays locked)" : (hub.guard === "theory" ? "Allow theory" : "Try it anyway") }
                MouseArea { id: gbMa; anchors.fill: parent; onClicked: hub.openAnyway(hub.curMod, hub.guard === "theory" ? "theory" : (hub.guard === "try")) }
            }
        }
    }
    Text {
        visible: pageLoader.status === Loader.Error
        x: 370; y: 140; color: "#FF6B6B"; font.family: "HKMC_FONT_R"; font.pixelSize: 26; text: "page failed to load: " + hub.page
    }

    // ---- "?" chip explanations (NdgProv calls hub.showTip via its parent chain). Tap the note or wait 8 s to close. ----
    property string tipText: ""
    function showTip(t) { hub.tipText = hub.dl(t); tipTimer.restart() }
    Timer { id: tipTimer; interval: 8000; onTriggered: hub.tipText = "" }
    Rectangle {
        visible: hub.tipText !== ""; z: 1000
        x: 370; width: parent.width - 410; y: parent.height - height - 40; height: tipT.height + 36
        radius: 12; color: "#1F1A10"; border.color: "#D9A441"; border.width: 2
        Text { id: tipT; x: 18; y: 18; width: parent.width - 36; wrapMode: Text.WordWrap; color: "#F0E2C4"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: hub.tipText }
        MouseArea { anchors.fill: parent; onClicked: hub.tipText = "" }
    }
}
