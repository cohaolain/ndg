// CAN TX test page (hub). The ONLY page that can make the car transmit, and only through the runner tap channel:
// every button READS /tmp/.ndg_tap/<script> (hub.tap) -> ndg_runner.sh runs payloads/<script> -> bin/CANService,
// which enforces the hard-coded ID allowlist, the parked interlock (re-checked per frame), the rate limit and the USB log
// (logs/<ts>/CANTX_*.log). This page writes nothing and never calls D-Bus itself.
// APPROVED evening (the maintainer; features/can-tx/INSTER-TX.md): Inster nav -> cluster 0x115/0x123/0x1E7/TP 0x49B
// (taps 50/51/52) and Inster preconditioning 0x227/0x558 (taps 53 START / 54 STOP). Ioniq 5 0x4E8/0x4CC stays a hidden
// "Other cars" view: its scripts are NOT on the stick (modules/can-tx/other-cars/), so its buttons are disabled.
// CAR-GATED: ndg_canrx reports CAR (frames family + MICOM optCanDB). 2D (Inster) shows the Inster tabs first; any other
// family shows the Ioniq 5 views first and hides the Inster tabs behind "Other cars".
// PARAMETERS reach CANService through files: each pick READS /tmp/.ndg_tap/cantx/<group>_<value> (async XHR = atime bump in
// the strictatime tap tmpfs); CANService takes the newest-atime file per group (ndg_cantx.c newest()). Send/START re-read
// every group, then tap. Files are created by tap 59 ("Prepare", sends nothing).
// The parked badge here is a PREVIEW (same rules as CANService interlock(), from /tmp/.ndg_canall.json); the sender decides.
// night: Preconditioning tab shows the car's state with a timer + the battery thermal keys (ndg_canrx BT_* /
// BATT_KW, "--" when null); ONE 0x227 per START (re-send picker removed); the sender log is summarised (Raw = the ring).
// late: LIVE precond: a running START re-reads the picks every 1 s (km/min -> next 0x558, connector/status -> ONE
// new 0x227, never a cancel); START while running = UPDATE (no cancel, timer restarted). Thermal rows: coolant, valve/pump
// pump (COOL_ACT = can1 0x4DE d0), heater + chiller side by side.
// "Charge settings" is DRY-RUN ONLY: it shows the frames AppHomeScreen (2D/3DLow) would send; nothing is sent.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    // tabs by key: nav (Inster nav), pre2d (Inster precond), chg (charge dry-run), ioc (Ioniq 5 cluster), pre3dh (Ioniq 5 precond dry-run)
    property string tabKey: ""
    property bool others: false
    onFamChanged: if (fam === "2D") others = false     // Ioniq 5 test tabs are never shown on the Inster
    property bool isInster: fam === "2D"
    property var tabKeys: isInster ? (others ? ["nav", "pre2d", "chg", "ioc", "pre3dh"] : ["nav", "pre2d", "chg"])
                                   : (others ? ["ioc", "pre3dh", "chg", "nav", "pre2d"] : ["ioc", "pre3dh", "chg"])
    property var tabNames: ({ nav: "Nav → cluster", pre2d: "Preconditioning", chg: "Charge settings · dry-run", ioc: "Ioniq 5 cluster (0x4E8)", pre3dh: "Ioniq 5 precond · dry-run" })
    property string curKey: tabKeys.indexOf(tabKey) >= 0 ? tabKey : tabKeys[0]
    function tabLabels() { var o = []; for (var i = 0; i < tabKeys.length; i++) o.push(tabNames[tabKeys[i]]); return o }
    // Inster nav pickers (ndg_cantx.c nav-params groups)
    property int nMan: 7               // nm_ 0 straight 1 slight L 2 left 3 sharp L 4 U-turn L 5 fork L 6 slight R 7 right 8 sharp R 9 fork R
    property int nDist: 300            // nd3..nd0 metres 0..9999
    property int nStreet: 1            // ns_ 0 none 1 "NDG test" 2 "Main Street" 3 "Hauptstrasse"
    property int nEta: 0               // ne_ 0 off / 1 +5 / 2 +15 / 3 +30 / 4 +60 min
    property int nDestKm: 8            // nk2..nk0 km 0..999
    property int nName: 0              // nn_ 0 none 1 "Fast charger" 2 "Home"
    property int nHold: 10             // nh_ 5|10|30|60 s
    // Inster precond pickers (ndg_cantx.c precond-params groups); pKm / pMin below are shared with the 3DH dry-run view
    property int pPer: 5               // pp_ 1|2|5|10 s (5 = vendor)
    property int pDur: 10              // pd_ 1|2|5|10|20 min
    property int pRes: 0 // pr_ fixed 0 = vendor: ONE 0x227 per START (re-send picker removed night; the CLI keeps it)
    // cluster pickers
    property int cVal: 42
    property int cTen: 0
    property int cUnit: 1
    property string cFlag: "1"
    property bool paramsReady: false
    property string busyMsg: ""
    // sender status (/tmp/.ndg_cantx.json, written by CANService)
    property var st: ({})
    // charge-settings dry-run pickers
    property int acT: 80
    property int dcT: 80
    property int curMode: 1
    property int winter: 0
    // preconditioning dry-run pickers (AppNavi FrameEthControl layout)
    property int pStat: 2          // 0 cancelled, 1 no station on route, 2 station on route, 7 invalid (live: 1|2 only)
    property int pConn: 2          // 0 none, 1 AC, 2 DC, 3 ultra-fast, 7 invalid (live: 0..3, only with status 2)
    property int pKm: 25           // 0..2046, 2047 = invalid
    property int pMin: 18          // 0..1022, 1023 = invalid
    // detected car (ndg_canrx): label "Inster/2D", fam "2D|3DL|3DH|?"
    // car identity: the explorer feed first, else ndg_canrx's live state via the hub (same source as the footer's "CAN live (Inster/2D)")
    property var car: (cd.ok && cd.all && cd.all.CAR && cd.all.CAR.label && cd.all.CAR.label !== "unknown") ? cd.all.CAR
                    : ((hub && hub.c && hub.c.CAR && hub.c.CAR !== "unknown") ? { label: hub.c.CAR, fam: hub.c.CARFAM || "?", code: hub.c.CARCODE || "", candb: hub.c.CANDB || "", q: (hub.c.CARQ || "") + " (live state)" }
                    : ((cd.ok && cd.all && cd.all.CAR) ? cd.all.CAR : ({ label: "unknown", fam: "?", q: "ndg_canrx not running" })))
    property string fam: (car.label === "unknown" || !car.fam) ? "?" : car.fam
    property string carName: fam === "?" ? "this car" : String(car.label).split("/")[0]
    property string famLong: fam === "2D" ? "2D" : fam === "3DL" ? "3DLow" : fam === "3DH" ? "3DHigh" : "unknown"

    NdgCanData { id: cd; active: true }

    // ---------------- helpers ----------------
    function hx2(n) { var s = (n & 255).toString(16).toUpperCase(); return s.length < 2 ? "0" + s : s }
    function bytesOf(hex) { var a = []; for (var i = 0; i + 1 < hex.length; i += 2) a.push(parseInt(hex.substr(i, 2), 16)); return a }
    function fr(key) { var r = cd.row(key); return r ? { age: r[5] + cd.age, d: bytesOf(r[6]) } : null }
    function frameText(id, d) { var s = hx2(id >> 8) + " " + hx2(id) + " 08"; for (var i = 0; i < 8; i++) s += " " + hx2(d[i]); return s }
    function hv(k) { return hub ? hub.num(k) : NaN }
    // 2D preconditioning state from ndg_canrx (PCST 0 idle / 1 armed / 2 heating; PCACT / PCIND = heater-on flags)
    // on-car (two START runs + one real nav): armed 7.6 s after the 0x227, heater on exactly 60 s after arming
    property int pcLast: -9
    property real pcSince: 0
    function pcTrack() { var v = hv("PCST"); v = isNaN(v) ? -1 : v; if (v !== pcLast) { pcLast = v; pcSince = Date.now() } }
    function pcTxt() { var st = hv("PCST"), a = hv("PCACT"), i = hv("PCIND")
        if (isNaN(st) && isNaN(a) && isNaN(i)) return "not seen"
        var sec = Math.round((Date.now() - pcSince) / 1000), dur = sec < 120 ? sec + " s" : Math.floor(sec / 60) + " min"
        return st === 2 ? "HEATING · " + dur : st === 1 ? "armed · " + dur + (sec < 60 ? " (heat at 60 s)" : "") : "idle" }
    // thermal keys from ndg_canrx (tooling/modules/can-rx/FIELDS.md: BT_MIN/MAX 0x5D6, BT_INLET 0x598 B6, BT_OUTLET 0x595 B0, BT_HEATER, BT_CHILLER, BATT_KW); "--" while null
    // a CANService precond run is active (status file refreshed every 1 s by pc_run; stale after 15 s)
    property bool pcRunning: !!(st.mode === "precond-params" && st.state && String(st.state).indexOf("precond ") === 0 && (Date.now() / 1000 - st.T) < 15)
    // coolant pump (thermal-power: COOL_ACT): can1 0x4DE d0 (0 off, ramps to 145 when armed, 104 while the heater starts; PRECOND-TEST s2)
    // ndg_canrx key if the thermal agent publishes one (FIELDS.md), else the raw byte
    property var actKeys: ["COOL_ACT", "BT_PUMP", "BT_VALVE"]
    function actKey() { for (var i = 0; i < actKeys.length; i++) if (!isNaN(hv(actKeys[i]))) return actKeys[i]; return "" }
    function actVal() { var k = actKey(); if (k !== "") return hv(k); var b = fb("1:4DE", 0); return b === null ? NaN : b }
    function heatW() { var h = hv("BT_HEATER"); if (isNaN(h)) h = fb("0:57E", 6) === null ? NaN : fb("0:57E", 6) * 100; return h }
    function thSrc(k) { return (hub && hub.c && hub.c[k + "_SRC"]) ? hub.srcTag(hub.c[k + "_SRC"]) : "ndg_canrx key " + k + " (not published yet)" }
    function frameBytes(id, d) { var s = ""; for (var i = 0; i < 8; i++) s += (i ? " " : "") + hx2(d[i]); return s }
    // ---- preconditioning frame builders (PRECONDITIONING.md s3; DISPLAY ONLY - CANService refuses these IDs) ----
    function f227(st, cn) { return [0xFF, 0, 0, st & 7, (cn & 7) << 5, 0, 0, 0] }                 // 2D/3DL status
    function f0C7(st, cn) { return [0xFF, 0, 0, (st & 7) << 5, cn & 7, 0, 0, 0] }                 // 3DH status
    function f558(D, T) { return [0xFF, 0, 0, 0, 0, (D >> 3) & 255, ((D & 7) << 5) | ((T >> 5) & 31), ((T & 31) << 3) & 255] }   // 2D Motorola
    function f4ED(D, T) { return [0xFF, 0, 0, 0, 0, D & 255, ((D >> 8) & 7) | ((T & 31) << 3), (T >> 5) & 31] }               // 3DH Intel
    property int dRaw: pKm >= 2047 ? 2047 : pKm
    property int tRaw: pMin >= 1023 ? 1023 : pMin
    // feedback helpers: frame d[i] or null
    function fb(key, i) { var f = fr(key); return (f && f.d.length > i) ? f.d[i] : null }
    function modeTxt(v) { return v === null ? "not seen" : (v === 2 ? "ON (2)" : v === 1 ? "OFF (1)" : "? (" + v + ")") }

    // ---- sender log summary (the ring holds CANService's last 14 log lines "HH:MM:SS <msg>"; full detail stays on the USB log) ----
    property bool logRaw: false
    property string logOpen: ""                  // the log line tapped open (shown in full)
    property var connNames: ["none", "AC", "DC", "ultra"]
    property int bcMode: 1                       // charge settings dry-run: battery conditioning on/off (display only)
    function logSum(m) {
        var i = m.indexOf(" -> "); if (i > 0) m = m.substr(0, i)
        i = m.indexOf(" | "); if (i > 0) m = m.substr(0, i)
        var r
        if (m.indexOf("SENT TP id=0x49B") === 0) return m.indexOf("[F4 00 00 00 ]") >= 0 ? "▲ 0x49B destination name cleared" : (m.indexOf("[F4") >= 0 ? "▲ 0x49B destination name" : "▲ 0x49B street text")
        if (m.indexOf("SENT id=0x") === 0) {
            var id = m.substr(8, 5), d = m.substr(m.indexOf("] ") + 2)
            if (d.indexOf("CANCEL") >= 0) return "▲ " + id + " cancel (status 0/0)"
            if ((r = /0x227 status (\d) conn (\d)/.exec(d))) return "▲ 0x227 " + (r[1] === "2" ? "charger on route · " + (connNames[+r[2]] || r[2]) : "status " + r[1])
            if (d.indexOf("invalid") >= 0) return "▲ " + id + " invalid (end of route)"
            if ((r = /(\d+) km (\d+) min/.exec(d))) return "▲ 0x558 " + r[1] + " km / " + r[2] + " min"
            return "▲ " + id + " " + d.replace(/ #\d+/, "").replace(/ \(.*$/, "")
        }
        if (m.indexOf("REFUSED") === 0) { i = m.indexOf(": "); return "✕ refused" + (i > 0 ? ": " + m.substr(i + 2) : "") }
        if (m.indexOf("BUSY") === 0) return "✕ busy: the Android Auto cluster follower holds the sender (stop guidance or switch it off first)"
        if (m.indexOf("nav-follow: BUSY") === 0) return "AA follower paused: a test here is sending"
        if (m.indexOf("nav-follow: GO") === 0) return "AA follower: guidance found, sending"
        if (m.indexOf("nav-follow: STOP") === 0) return "AA follower: guidance ended → cluster cleared"
        if (m.indexOf("nav-follow: destination page") === 0) return "AA follower: no destination from the phone (2nd cluster page blank)"
        if (m.indexOf("nav-follow: step without") === 0) return "AA follower: keeping the last arrow (step without one)"
        if (m.indexOf("nav-follow: idle") === 0) return m.indexOf("guidance inactive") >= 0 ? "AA follower waiting (no Maps guidance)" : "AA follower idle"
        if (m.indexOf("nav-follow: START") === 0) return "AA follower started"
        if (m.indexOf("nav-follow: END") === 0) return "AA follower stopped"
        if ((r = /^precond-params .*status (\d) conn (\d) (\d+) km (\d+) min period (\d+) s duration (\d+) min/.exec(m)))
            return "START precond · " + (connNames[+r[2]] || r[2]) + " · " + r[3] + " km / " + r[4] + " min · " + r[6] + " min"
        if ((r = /^precond live: 0x558 now (\d+) km \/ (\d+) min/.exec(m))) return "live · km/min → " + r[1] + " / " + r[2] + " (next 0x558)"
        if ((r = /^precond live: status \d conn \d -> (\d) conn (\d)/.exec(m))) return "live · " + (r[1] === "2" ? "connector → " + (connNames[+r[2]] || r[2]) : "no station") + " (one new 0x227)"
        if (m.indexOf("precond live: UPDATE") === 0) return m.indexOf("ignored") > 0 ? "✕ UPDATE ignored (bad picks)" : "UPDATE · timer restarted"
        if (m.indexOf("precond:") === 0 || m.indexOf("nav hold:") === 0) return ""          // repeats the line above
        if (m.indexOf("nav-params") === 0 || m.indexOf("nav-demo-params") === 0) { i = m.indexOf(": "); return "START nav · " + m.substr(i + 2) }
        return m
    }
    property var logGroups: {
        var a = pg.st.last ? pg.st.last : [], out = []
        for (var k = 0; k < a.length; k++) {
            var l = String(a[k]), s = logSum(l.substr(9)); if (s === "") continue
            var g = out.length ? out[out.length - 1] : null
            // a nav hold alternates 0x115 / 0x123 (+ 0x49B every 5 s): fold the bar + text into the 0x115 line
            if (g && g.s.indexOf("▲ 0x115") === 0 && (s.indexOf("▲ 0x123") === 0 || s.indexOf("▲ 0x49B") === 0)) { g.t2 = l.substr(0, 8); continue }
            if (g && g.s === s) { g.n++; g.t2 = l.substr(0, 8); g.full = l.substr(9) } else out.push({ t: l.substr(0, 8), t2: l.substr(0, 8), s: s, n: 1, full: l.substr(9) })
        }
        return out.slice(-14)
    }
    // parked preview: identical rules to CANService interlock()
    property var il: ({ ok: false, why: "no CAN data" })
    // a dead ndg_canrx leaves its last file behind (row ages frozen): treat an unchanged "T" (its own clock) as stale
    property real canT: -1
    property real canTSeen: 0
    function evalIl() {
        var now = Date.now(), T = (cd.ok && cd.all && cd.all.T !== undefined) ? Number(cd.all.T) : -1
        if (T !== canT) { canT = T; canTSeen = now }
        if (!cd.ok || cd.age > 2000 || now - canTSeen > 2500) { il = { ok: false, why: "no fresh ndg_canrx data" }; return }
        var why = [], ok = true
        var c = fr("1:4F1"), w = fr("1:386"), t = fr("1:394"), e = fr("1:490"), s = fr("0:56E")
        if (!c || c.age > 2000) { ok = false; why.push("CLU11 missing/stale") } else { var v = c.d[1] | ((c.d[2] & 1) << 8); if (v) { ok = false; why.push("speed " + (v / 2) + " km/h") } }
        if (!w || w.age > 2000) { ok = false; why.push("WHL_SPD missing/stale") } else { for (var i = 0; i < 4; i++) if (w.d[2 * i] | ((w.d[2 * i + 1] & 63) << 8)) { ok = false; why.push("wheel moving"); break } }
        if (!t || t.age > 2000) { ok = false; why.push("TCS13 missing/stale") } else { if (!((t.d[5] >> 7) & 1)) { ok = false; why.push("no standstill") } if (!((t.d[6] >> 5) & 1)) { ok = false; why.push("TCS13 pbrake 0") } }
        if (!e || e.age > 2000) { ok = false; why.push("EPB11 missing/stale") } else if (((e.d[2] >> 3) & 7) !== 2) { ok = false; why.push("EPB not applied") }
        if (s) { var sv = ((s.d[5] & 1) << 8) + s.d[6]; if (sv) { ok = false; why.push("0x56E speed " + sv) } }
        il = { ok: ok, why: ok ? "speed 0 · wheels 0 · standstill · EPB applied" : why.join(" · ") }
    }
    function readStatus() {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) { try { pg.st = JSON.parse(x.responseText) || {} } catch (e) { pg.st = {} } } }
        try { x.open("GET", "file:///tmp/.ndg_cantx.json", true); x.send() } catch (e) {}
        var y = new XMLHttpRequest()
        y.onreadystatechange = function() { if (y.readyState === XMLHttpRequest.DONE) pg.paramsReady = (y.responseText.indexOf("ready") === 0) }
        try { y.open("GET", "file:///tmp/.ndg_tap/cantx/ready", true); y.send() } catch (e) {}
    }
    Timer { interval: 1000; running: true; repeat: true; triggeredOnStart: true; onTriggered: { pg.evalIl(); pg.readStatus(); pg.pcTrack() } }

    // read the parameter files one after another (async), then tap the script
    function readSeq(files, i, done) {
        if (i >= files.length) { done(); return }
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) pg.readSeq(files, i + 1, done) }
        try { x.open("GET", "file:///tmp/.ndg_tap/cantx/" + files[i], true); x.send() } catch (e) { pg.readSeq(files, i + 1, done) }
    }
    // scripts present on this stick (runner MENU); unknown list = assume present
    function onStick(f) { var m = (hub && hub.d && hub.d.MENU) ? hub.d.MENU : null; if (!m) return true
        for (var i = 0; i < m.length; i++) if (m[i].f === f) return true; return false }
    function digits(v, n, pfx) { var o = []; for (var k = n - 1; k >= 0; k--) o.push(pfx[n - 1 - k] + "_" + (Math.floor(v / Math.pow(10, k)) % 10)); return o }
    function navFiles() { return ["nm_" + nMan].concat(digits(nDist, 4, ["nd3", "nd2", "nd1", "nd0"]))
                                .concat(["ns_" + nStreet, "ne_" + nEta]).concat(digits(nDestKm, 3, ["nk2", "nk1", "nk0"])).concat(["nn_" + nName, "nh_" + nHold]) }
    function pcFiles() { return ["ps_" + pStat, "pc_" + pConn].concat(digits(Math.min(pKm, 2046), 4, ["pk3", "pk2", "pk1", "pk0"])).concat(digits(Math.min(pMin, 1022), 4, ["pt3", "pt2", "pt1", "pt0"]))
                               .concat(["pp_" + pPer, "pd_" + pDur, "pr_" + pRes]) }
    // a pick reads its file(s) at once (no TX): the sender always sees the page's current values
    function pick(files) { if (paramsReady) readSeq(files, 0, function() {}) }
    // why an Inster TX button is disabled ("" = enabled)
    function why(script) {
        if (!hub) return "no hub"
        if (!isInster) return "not an Inster (2D) car"
        if (!onStick(script)) return script + " not on this stick"
        if (!paramsReady) return "tap Prepare first (creates the parameter files)"
        if (!il.ok) return "NOT PARKED: " + il.why
        return "" }
    function sendWith(files, script, label) {
        var w = why(script); if (w !== "") { busyMsg = w; return }
        busyMsg = "selecting " + label + " …"
        readSeq(files, 0, function() { pg.busyMsg = "sent " + script; pg.hub.tap(script) })
    }
    function act(a) {
        if (!hub) return
        busyMsg = ""
        if (a === "navsend") sendWith(navFiles(), "can-tx.nav-send", manNames[nMan] + " " + nDist + " m")
        else if (a === "navdemo") sendWith(navFiles(), "can-tx.nav-demo", "approach " + manNames[nMan] + " " + nDist + " m")
        else if (a === "navclear") { var w = why("can-tx.nav-clear"); if (w !== "") busyMsg = w; else hub.tap("can-tx.nav-clear") }
        else if (a === "pcstart" && (!(pStat === 1 || pStat === 2) || pConn > 3 || (pStat === 1 && pConn !== 0))) busyMsg = "pick status 1 or 2 (connector only with status 2)"
        else if (a === "pcstart") sendWith(pcFiles(), "can-tx.precond-start", "status " + pStat + " conn " + pConn + " " + pKm + " km / " + pMin + " min")
        else if (a === "pcstop") { var w2 = why("can-tx.precond-stop"); if (w2 !== "") busyMsg = w2; else hub.tap("can-tx.precond-stop") }
        else if (a === "prep") hub.tap("can-tx.prepare")
        else if (a === "stopall") hub.tap("can-tx.stop-all")
    }
    // ---- Inster nav frame preview: same encoder as ndg_cantx.c nav_frames()/dest_frame() ----
    property var manNames: ["straight", "slight L", "left", "sharp L", "U-turn L", "fork L", "slight R", "right", "sharp R", "fork R"]
    property var manNear: [0x0D, 0x0D, 0x0D, 0x0D, 0x1F, 0x19, 0x0D, 0x0D, 0x0D, 0x19]
    property var manFar:  [0x41, 0x47, 0x46, 0x45, 0x48, 0xAE, 0x42, 0x43, 0x44, 0xAD]
    property var manDir:  [0x00, 0x2A, 0x24, 0x1E, 0x24, 0x24, 0x06, 0x0C, 0x12, 0x0C]
    function f115(man, m) { var near = m < 400, unit = 0, whole = m, tenth = 0
        if (m >= 1000) { unit = 1; whole = Math.floor(m / 1000); tenth = Math.floor((m % 1000) / 100) }
        return [near ? manNear[man] : manFar[man], 0, 0, manDir[man], (whole >> 8) & 255, whole & 255, unit << 4, tenth] }
    function f123(m) { var bar = m < 400 ? Math.ceil(m * 100 / 400) : 0; if (m < 400 && bar < 1) bar = 1; if (bar > 100) bar = 100
        return [0, 0, 0, 0, 0xFF, 0xFF, 0, bar] }
    property int etaMin: [0, 5, 15, 30, 60][nEta]
    function f1E7(km, eta) { var dm = km * 1000, unit = dm >= 1000 ? 1 : 0, whole = unit ? Math.floor(dm / 1000) : dm, tenth = unit ? Math.floor((dm % 1000) / 100) : 0
        var t = new Date(Date.now() + eta * 60000)
        return [(unit << 4) | tenth, t.getHours(), t.getMinutes(), 0, (whole >> 8) & 255, whole & 255, 0x09, 0] }
    property var clusterBytes: [((cTen & 15) << 4) | cUnit, 0, 0, 0, cVal & 255, (cVal >> 8) & 255, parseInt(cFlag, 16), 0]

    // ---------------- header: title, parked badge, STOP ALL ----------------
    Text { x: 0; y: 0; text: "CAN TX test"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 0; y: 42; width: pg.width - 320; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
           text: (pg.isInster ? "TX approved for the Inster: nav 0x115 · 0x123 · 0x1E7 · TP 0x49B · precond 0x227 · 0x558"
                             : "TX: Ioniq 5 cluster 0x4E8 · 0x4CC only (scripts not on this stick)")
                 + " · parked only · logged (CANTX_*.log) · car: " + pg.car.label + (pg.car.code ? " (" + pg.car.code + ")" : "") + " · " + (pg.car.q || "") }
    Rectangle {
        x: 300; y: 2; width: 560; height: 36; radius: 18
        color: pg.il.ok ? "#1F3626" : "#3A1E1E"; border.color: pg.il.ok ? "#5BD17A" : "#B0503F"
        Text { anchors.verticalCenter: parent.verticalCenter; x: 16; width: parent.width - 30; elide: Text.ElideRight
               color: pg.il.ok ? "#A3D9B1" : "#F0B0A8"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
               text: (pg.il.ok ? "PARKED  ·  " : "NOT PARKED  ·  ") + pg.il.why }
    }
    Rectangle {
        x: pg.width - 300; y: 0; width: 300; height: 62; radius: 14
        color: stopMa.pressed ? "#7A1E16" : "#B3261E"; border.color: "#FF8A80"; border.width: 2
        Text { anchors.centerIn: parent; text: "■  STOP ALL"; color: "#FFFFFF"; font.family: "HKMC_FONT_B"; font.pixelSize: 28 }
        MouseArea { id: stopMa; anchors.fill: parent; onClicked: pg.act("stopall") }
    }
    NdgTabRow { x: 0; y: 70; tabs: pg.tabLabels(); current: pg.tabKeys.indexOf(pg.curKey); pillW: 120; onPicked: pg.tabKey = pg.tabKeys[i] }
    Rectangle {
        x: pg.width - width; y: 70; width: otT.width + 36; height: 44; radius: 22
        color: otMa.pressed ? "#26282D" : (pg.others ? "#2A2433" : "#16171B"); border.color: pg.others ? "#9B8AC9" : "#33363C"
        // on the Inster the Ioniq 5 test frames are refused by the sender (0x4E8 is the Inster's own radio-text ID): greyed out
        opacity: pg.fam === "2D" ? 0.4 : 1
        Text { id: otT; anchors.centerIn: parent; text: pg.fam === "2D" ? "Other cars (not on this car)" : (pg.others ? "‹ Other cars" : "Other cars ›"); color: "#B5BAC0"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
        MouseArea { id: otMa; anchors.fill: parent; enabled: pg.fam !== "2D"; onClicked: { pg.others = !pg.others; if (!pg.others && pg.tabKeys.indexOf(pg.tabKey) < 0) pg.tabKey = "" } }
    }

    // ---------------- right column: sender state + live log tail (all tabs) ----------------
    NdgCard {
        id: logC; x: pg.width - 520; y: 124; width: 520; height: pg.height - 124 - 30
        title: "Sender log"; note: pg.st.state ? pg.st.state : "no CANService run yet"
        action: pg.paramsReady ? (pg.logRaw ? "Summary" : "Raw") : "Prepare"
        onActionClicked: { if (pg.paramsReady) pg.logRaw = !pg.logRaw; else pg.act("prep") }
        // "Now" line: what the Android Auto follower is showing on the cluster (its own one-line summary, refreshed every 2 s)
        Text { id: nowT; y: 0; width: logC.width - 36; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight
               visible: pg.st.mode === "nav-follow" && !!pg.st.follow; color: "#5BD17A"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
               text: "Now: " + (pg.st.follow || "") }
        // the log: newest at the bottom, every line wrapped; tap a line to show it in full; drag to scroll
        Flickable {
            id: logF; y: nowT.visible ? nowT.height + 6 : 0; width: parent.width; height: parent.height - 76 - y; clip: true
            contentWidth: width; contentHeight: logCol.height; flickableDirection: Flickable.VerticalFlick; boundsBehavior: Flickable.StopAtBounds
            property bool atEnd: true
            onContentHeightChanged: if (atEnd) contentY = Math.max(0, contentHeight - height)
            onMovementEnded: atEnd = contentY >= contentHeight - height - 4
            Column {
                id: logCol; width: parent.width; spacing: pg.logRaw ? 4 : 6
                Repeater {
                    // summary: one short line per event, repeats folded ("×12"); Raw = the ring as written (last 14 lines)
                    model: pg.logRaw ? (pg.st.last ? pg.st.last : []) : pg.logGroups
                    Item {
                        id: li; width: logC.width - 36; height: lt.height + 2
                        property bool open: pg.logOpen === (pg.logRaw ? "r" : "s") + index + ":" + (pg.logRaw ? modelData : modelData.s)
                        property string s: pg.logRaw ? modelData : modelData.s
                        Text { id: lt; width: parent.width; wrapMode: Text.WrapAnywhere; maximumLineCount: li.open ? 40 : 2; elide: Text.ElideRight
                               font.family: "HKMC_FONT_R"; font.pixelSize: pg.logRaw ? 14 : 17
                               color: li.s.indexOf("REFUSED") >= 0 || li.s.indexOf("ERROR") >= 0 || li.s.indexOf("✕") === 0 || li.s.indexOf("BUSY") >= 0 ? "#F07A6A"
                                    : li.s.indexOf("SENT") >= 0 || li.s.indexOf("▲") === 0 ? "#A3D9B1"
                                    : li.s.indexOf("START") === 0 || li.s.indexOf("STOP") === 0 ? "#F4F5F6" : "#8A8F96"
                               text: pg.logRaw ? modelData : (modelData.t + "  " + (li.open && modelData.full ? modelData.full : modelData.s) + (modelData.n > 1 ? "  ×" + modelData.n : "")) }
                        Rectangle { anchors.fill: parent; color: "#FFFFFF"; opacity: li.open ? 0.04 : 0 }
                        MouseArea { anchors.fill: parent; onClicked: pg.logOpen = li.open ? "" : (pg.logRaw ? "r" : "s") + index + ":" + li.s }
                    }
                }
            }
        }
        Text { y: parent.height - 70; width: logC.width - 36; wrapMode: Text.WordWrap; color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13
               text: "▲ = frame sent (MICOM took the D-Bus call; acceptance only in the car's DLT, app MMUS). Every frame with its bytes + the interlock state: " + (pg.st.log ? pg.st.log : "<stick>/logs/<time>/CANTX_<time>.log") }
    }

    // ---------------- Inster nav -> cluster (APPROVED: 0x115 / 0x123 / 0x1E7 / TP 0x49B; taps 50 / 51 / 52) ----------------
    Item {
        id: navTab
        visible: pg.curKey === "nav"; x: 0; y: 124; width: pg.width - 536; height: pg.height - 154
        property var fA: pg.f115(pg.nMan, pg.nDist)
        property var fB: pg.f123(pg.nDist)
        NdgCard {
            x: 0; y: 0; width: parent.width; height: parent.height
            title: "Inster nav → cluster"; note: "MurzzZ layouts (same firmware) · re-sent at 2 Hz · ends with a CLEAR"
            // maneuver
            Row { x: 0; y: -4; spacing: 5
                Repeater { model: 10
                    Rectangle { width: 93; height: 36; radius: 18; color: pg.nMan === index ? "#2F3238" : "#1B1C20"; border.color: pg.nMan === index ? "#C9CDD2" : "#33363C"; border.width: pg.nMan === index ? 2 : 1
                        Text { anchors.centerIn: parent; text: pg.manNames[index]; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
                        MouseArea { anchors.fill: parent; onClicked: { pg.nMan = index; pg.pick(["nm_" + index]) } } } } }
            // distance
            Text { x: 0; y: 44; width: 190; text: pg.nDist >= 1000 ? (Math.floor(pg.nDist / 100) / 10).toFixed(1) + " km" : pg.nDist + " m"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 36 }
            Row { x: 190; y: 46; spacing: 6
                Repeater { model: [-1000, -100, -10, 10, 100, 1000]
                    Rectangle { width: 70; height: 38; radius: 19; color: dsa.pressed ? "#3A3D44" : "#2B2D33"; border.color: "#43464D"
                        Text { anchors.centerIn: parent; text: (modelData > 0 ? "+" : "−") + Math.abs(modelData); color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 17 }
                        MouseArea { id: dsa; anchors.fill: parent
                            onClicked: { pg.nDist = Math.max(0, Math.min(9999, pg.nDist + modelData)); pg.pick(pg.digits(pg.nDist, 4, ["nd3", "nd2", "nd1", "nd0"])) } } } }
                Text { anchors.verticalCenter: parent.verticalCenter; text: pg.nDist < 400 ? "  near (< 400 m): bar fills" : "  far: arrow only, bar 0"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 } }
            // street / destination / name / duration presets
            Text { x: 0; y: 102; text: "street"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
            Row { x: 110; y: 94; spacing: 6
                Repeater { model: ["none", "NDG test", "Main Street", "Hauptstrasse"]
                    Rectangle { width: 130; height: 34; radius: 17; color: pg.nStreet === index ? "#2F3238" : "#1B1C20"; border.color: pg.nStreet === index ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
                        MouseArea { anchors.fill: parent; onClicked: { pg.nStreet = index; pg.pick(["ns_" + index]) } } } } }
            Text { x: 0; y: 142; text: "destination"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
            Row { x: 110; y: 134; spacing: 6
                Repeater { model: ["off", "ETA +5", "+15", "+30", "+60 min"]
                    Rectangle { width: 82; height: 34; radius: 17; color: pg.nEta === index ? "#2F3238" : "#1B1C20"; border.color: pg.nEta === index ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; onClicked: { pg.nEta = index; pg.pick(["ne_" + index]) } } } }
                Item { width: 8; height: 1 }
                Text { anchors.verticalCenter: parent.verticalCenter; width: 70; text: pg.nDestKm + " km"; color: pg.nEta ? "#F4F5F6" : "#5C6168"; font.family: "HKMC_FONT_B"; font.pixelSize: 19 }
                Repeater { model: [-10, -1, 1, 10]
                    Rectangle { width: 46; height: 34; radius: 17; color: "#2B2D33"; border.color: "#43464D"; opacity: pg.nEta ? 1 : 0.45
                        Text { anchors.centerIn: parent; text: (modelData > 0 ? "+" : "") + modelData; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; enabled: pg.nEta > 0
                            onClicked: { pg.nDestKm = Math.max(0, Math.min(999, pg.nDestKm + modelData)); pg.pick(pg.digits(pg.nDestKm, 3, ["nk2", "nk1", "nk0"])) } } } } }
            Text { x: 0; y: 182; text: "name · send"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
            Row { x: 110; y: 174; spacing: 6
                Repeater { model: ["no name", "Fast charger", "Home"]
                    Rectangle { width: 120; height: 34; radius: 17; color: pg.nName === index ? "#2F3238" : "#1B1C20"; border.color: pg.nName === index ? "#C9CDD2" : "#33363C"; opacity: pg.nEta ? 1 : 0.45
                        Text { anchors.centerIn: parent; text: modelData; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; enabled: pg.nEta > 0; onClicked: { pg.nName = index; pg.pick(["nn_" + index]) } } } }
                Item { width: 16; height: 1 }
                Repeater { model: [5, 10, 30, 60]
                    Rectangle { width: 66; height: 34; radius: 17; color: pg.nHold === modelData ? "#2F3238" : "#1B1C20"; border.color: pg.nHold === modelData ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData + " s"; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; onClicked: { pg.nHold = modelData; pg.pick(["nh_" + modelData]) } } } } }
            // frame preview (same encoder as ndg_cantx.c)
            Text { x: 0; y: 222; width: parent.width; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 18
                   text: pg.frameText(0x115, navTab.fA) + "  (0x115 " + pg.manNames[pg.nMan] + ")   " + pg.frameBytes(0, navTab.fB) + "  (0x123 bar " + navTab.fB[7] + ")" }
            Text { x: 0; y: 248; width: parent.width; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                   text: (pg.nEta ? pg.frameText(0x1E7, pg.f1E7(pg.nDestKm, pg.etaMin)) + " (0x1E7 dest " + pg.nDestKm + " km, ETA +" + pg.etaMin + " min)" : "no destination frame")
                         + "   ·   TP 0x49B: " + (pg.nStreet ? "street '" + ["", "NDG test", "Main Street", "Hauptstrasse"][pg.nStreet] + "'" : "no street")
                         + (pg.nEta && pg.nName ? ", dest '" + ["", "Fast charger", "Home"][pg.nName] + "'" : "") + " (every 5 s)" }
            // buttons
            Row { x: 0; y: 278; spacing: 12
                Repeater { model: [ { t: "Send " + pg.nHold + " s", a: "navsend", f: "can-tx.nav-send" }, { t: "Approach demo", a: "navdemo", f: "can-tx.nav-demo" },
                                    { t: "Clear", a: "navclear", f: "can-tx.nav-clear" } ]
                    Rectangle { width: 200; height: 46; radius: 23; property bool en: pg.why(modelData.f) === ""
                        color: nba.pressed && en ? "#3A3D44" : "#2B2D33"; border.color: en ? "#B0503F" : "#33363C"; opacity: en ? 1 : 0.45
                        Text { anchors.centerIn: parent; text: modelData.t; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 20 }
                        MouseArea { id: nba; anchors.fill: parent; onClicked: pg.act(modelData.a) } } }
                Text { anchors.verticalCenter: parent.verticalCenter; width: 340; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                       property string w: pg.why("can-tx.nav-send")
                       color: w === "" ? "#A3D9B1" : "#D9A441"; text: pg.busyMsg !== "" ? pg.busyMsg : (w === "" ? "ready: parked, parameters staged" : "disabled: " + w) } }
            Text { x: 0; y: 336; width: parent.width; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                   text: "Cluster: select its NAVIGATION page; no factory route active (MurzzZ). Parked only; ends with a clear. "
                         + "Approach demo: the distance falls at 10 m/s to 0 (bar fills). One CANService activity at a time: a running precond START makes a nav send BUSY." }
        }
    }

    // ---------------- Ioniq 5 cluster (0x4E8 + 0x4CC): view only, scripts are in modules/can-tx/other-cars/ (not on the stick) ----------------
    Item {
        visible: pg.curKey === "ioc"; x: 0; y: 124; width: pg.width - 536; height: pg.height - 154
        NdgCard {
            id: cc; x: 0; y: 0; width: parent.width; height: 344; title: "Ioniq 5 cluster distance / flag (0x4E8 + icon 0x4CC)"
            note: "Inster: accepted, nothing shown"
            // value stepper
            NdgBigValue { x: 0; y: 0; size: 60; value: pg.cVal + "." + pg.cTen; unit: ["m", "km", "mi", "ft", "yd"][pg.cUnit] }
            Row {
                x: 300; y: 14; spacing: 8
                Repeater {
                    model: [ { t: "−100", d: -100 }, { t: "−10", d: -10 }, { t: "−1", d: -1 }, { t: "+1", d: 1 }, { t: "+10", d: 10 }, { t: "+100", d: 100 }, { t: "−0.1", d: 0, td: -1 }, { t: "+0.1", d: 0, td: 1 } ]
                    Rectangle { width: 66; height: 48; radius: 24; color: sma.pressed ? "#3A3D44" : "#2B2D33"; border.color: "#43464D"
                        Text { anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19 }
                        MouseArea { id: sma; anchors.fill: parent
                            onClicked: { if (modelData.td) pg.cTen = (pg.cTen + modelData.td + 10) % 10; else pg.cVal = Math.max(0, Math.min(9999, pg.cVal + modelData.d)) } } }
                }
            }
            // unit pills
            Text { x: 0; y: 104; text: "unit"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 17 }
            Row {
                x: 80; y: 96; spacing: 8
                Repeater {
                    model: ["m", "km", "mi", "ft", "yd"]
                    Rectangle { width: 74; height: 40; radius: 20; color: pg.cUnit === index ? "#2F3238" : "#1B1C20"; border.color: pg.cUnit === index ? "#C9CDD2" : "#33363C"; border.width: pg.cUnit === index ? 2 : 1
                        Text { anchors.centerIn: parent; text: modelData; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19 }
                        MouseArea { anchors.fill: parent; onClicked: pg.cUnit = index } }
                }
            }
            // flag pills
            Text { x: 0; y: 150; text: "flag"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 17 }
            Row {
                x: 80; y: 142; spacing: 8
                Repeater {
                    model: [ { t: "dest", f: "0" }, { t: "1", f: "1" }, { t: "2", f: "2" }, { t: "3", f: "3" }, { t: "4", f: "4" }, { t: "none", f: "F" } ]
                    Rectangle { width: 74; height: 40; radius: 20; color: pg.cFlag === modelData.f ? "#2F3238" : "#1B1C20"; border.color: pg.cFlag === modelData.f ? "#C9CDD2" : "#33363C"; border.width: pg.cFlag === modelData.f ? 2 : 1
                        Text { anchors.centerIn: parent; text: modelData.t; color: modelData.f === "0" || modelData.f === "F" ? "#E6E8EA" : "#8AB8FF"; font.family: "HKMC_FONT_R"; font.pixelSize: 19 }
                        MouseArea { anchors.fill: parent; onClicked: pg.cFlag = modelData.f } }
                }
            }
            Text { x: 0; y: 192; width: parent.width; elide: Text.ElideRight; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
                   text: "frames: " + pg.frameText(0x4E8, pg.clusterBytes) + "   +   04 CC 08 02 00 00 00 00 00 00 00   (re-sent at 4 Hz)" }
            Text { x: 0; y: 216; width: parent.width; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                   text: "every display ends with CLEAR = 04 E8 08 00 00 00 00 00 00 0F 00 ×2 (flag none, value 0) · 0x4CC is not cleared" }
            Row {
                x: 0; y: 244; spacing: 12
                Repeater {
                    model: ["Send 5 s", "Hold 20 s", "Clear"]
                    Rectangle { width: 170; height: 44; radius: 22; color: "#1B1C20"; border.color: "#33363C"; opacity: 0.45
                        Text { anchors.centerIn: parent; text: modelData; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 21 } }
                }
            }
            Text { x: 560; y: 256; width: parent.width - 560; wrapMode: Text.WordWrap; color: "#D9A441"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                   text: "scripts not on this stick (other-cars/); no effect on the Inster (tested)" }
        }
        NdgCard {
            x: 0; y: 356; width: parent.width; height: parent.height - 356; title: "Presets"
            note: pg.busyMsg !== "" ? pg.busyMsg : (pg.hub ? pg.hub.tapMsg : "")
            Row {
                spacing: 12
                Repeater {
                    model: [ { t: "SoC on cluster 20 s", a: "" }, { t: "Countdown 10→0", a: "" }, { t: pg.paramsReady ? "Re-check parked" : "Prepare", a: "prep" } ]
                    Rectangle { width: 240; height: 44; radius: 22; color: pma.pressed && modelData.a !== "" ? "#3A3D44" : "#2B2D33"; border.color: "#43464D"; opacity: modelData.a === "" ? 0.45 : 1
                        Text { anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
                        MouseArea { id: pma; anchors.fill: parent; enabled: modelData.a !== ""; onClicked: pg.act(modelData.a) } }
                }
            }
        }
    }

    // ---------------- tab 1: preconditioning (car-gated; monitor = receive-only, builder = DRY-RUN text only) ----------------
    Item {
        id: preTab
        visible: pg.curKey === "pre2d" || pg.curKey === "pre3dh"; x: 0; y: 124; width: pg.width - 536; height: pg.height - 154
        // the tab decides the layout shown (Inster 2D frames vs Ioniq 5 3DHigh frames), whatever car is detected
        property bool is2D: pg.curKey === "pre2d"
        property bool is3DH: pg.curKey === "pre3dh"
        property var stF: is3DH ? pg.f0C7(pg.pStat, pg.pConn) : pg.f227(pg.pStat, pg.pConn)
        property var dtF: is3DH ? pg.f4ED(pg.dRaw, pg.tRaw) : pg.f558(pg.dRaw, pg.tRaw)
        property int stId: is3DH ? 0x0C7 : 0x227
        property int dtId: is3DH ? 0x4ED : 0x558
        // ---- unknown car: explain, nothing actionable ----
        NdgCard {
            visible: !preTab.is2D && !preTab.is3DH
            x: 0; y: 0; width: parent.width; height: parent.height; title: "Car not recognised"
            note: "CAR = " + pg.car.label
            Text { width: parent.width; wrapMode: Text.WordWrap; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 19; lineHeight: 1.15
                   text: "Preconditioning messages differ per CAN generation: 2D (Inster) uses 0x227 + 0x558, 3DHigh (Ioniq 5) uses 0x0C7 + 0x4ED, and the feedback frames differ too. "
                         + "The car family could not be decided, so nothing is shown here.\n\n"
                         + "Detection: " + (pg.car.q || "?") + "\n"
                         + "  frame markers 2D/3DLow/3DHigh: " + (pg.car.famn ? pg.car.famn.join(" / ") : "--") + "   ·   MICOM optCanDB: " + (pg.car.candb || "not read") + "   ·   car type: " + (pg.car.code || "not read") + "\n\n"
                         + "It is decided from the CAN frames ndg_canrx receives (plus the MICOM boot line); give it a few seconds after the car is switched on." }
        }
        // ---- monitor (receive-only) ----
        NdgCard {
            visible: preTab.is2D || preTab.is3DH
            x: 0; y: 0; width: 392; height: parent.height
            title: (preTab.is3DH ? "Ioniq 5 · 3DHigh" : "Inster · 2D") + " feedback"; note: "receive-only"
            Column {
                width: parent.width; spacing: 2
                NdgRow { vsize: 21; label: "Conditioning mode"; src: preTab.is3DH ? "CAN0 0x25D d5 bits 6-7" : ("CAN0 0x55E d1 bits 0-1")
                         value: preTab.is3DH ? (pg.fb("0:25D", 5) === null ? "not seen" : pg.modeTxt(pg.fb("0:25D", 5) >> 6)) : (pg.fb("0:55E", 1) === null ? "not seen" : pg.modeTxt(pg.fb("0:55E", 1) & 3))
                         valueColor: value.indexOf("ON") === 0 ? "#A3D9B1" : "#F0F1F2" }
                // 2D state confirmed on-car (one full nav-to-charger cycle): can1 0x4E2 d7 0x06 idle -> 0x19 armed
                // (~60 s before heating) -> 0x59 heating; can1 0x599 d0 bit2 and can0 0x55E d4 bit4 = 1 exactly while heating.
                NdgRow { vsize: 21; label: preTab.is3DH ? "Active?" : "State"; prov: preTab.is3DH
                         src: preTab.is3DH ? "CAN0 0x2AD d1 b4-5 (Fidel10: 0x15 = active)" : ("CAN1 0x4E2 d7 (0x06 / 0x19 armed / 0x59 heating)")
                         value: preTab.is3DH ? (pg.fb("0:2AD", 1) === null ? "not seen" : String((pg.fb("0:2AD", 1) >> 4) & 3) + "  (d1=" + pg.hx2(pg.fb("0:2AD", 1)) + ")")
                                             : pg.pcTxt()
                         detail: preTab.is3DH ? "" : "heater flags 0x599 d0 b2 / 0x55E d4 b4: " + (isNaN(pg.hv("PCACT")) ? "-" : pg.hv("PCACT")) + " / " + (isNaN(pg.hv("PCIND")) ? "-" : pg.hv("PCIND"))
                                + ". On-car: armed 7.6 s after START, heater on 60 s after arming, off ≤ 0.1 s after STOP."
                         valueColor: value.indexOf("HEATING") === 0 ? "#F0B37A" : (value.indexOf("armed") === 0 ? "#A3D9B1" : "#F0F1F2") }
                // thermal block (agreed ndg_canrx keys; null -> "--")
                NdgRow { vsize: 20; label: "Battery min / max"; detail: pg.thSrc("BT_MIN") + " / " + pg.thSrc("BT_MAX")
                         value: { var a = pg.hv("BT_MIN"), b = pg.hv("BT_MAX"); return (isNaN(a) ? "--" : Math.round(a)) + " / " + (isNaN(b) ? "--" : Math.round(b)) + " °C" } }
                NdgRow { vsize: 20; label: "Coolant in / out"; detail: pg.thSrc("BT_INLET") + " / " + pg.thSrc("BT_OUTLET") + ". While heating the inlet rises first (13 → 22 °C in ~2 min on-car), the outlet follows."
                         value: { var a = pg.hv("BT_INLET"), b = pg.hv("BT_OUTLET"); return (isNaN(a) ? "--" : Math.round(a)) + " / " + (isNaN(b) ? "--" : Math.round(b)) + " °C" } }
                NdgRow { vsize: 20; label: "Coolant pump"; visible: !preTab.is3DH
                         detail: (pg.actKey() !== "" ? pg.thSrc(pg.actKey()) : "CAN1 0x4DE d0 (raw; ndg_canrx COOL_ACT not seen yet)") + ". On-car : 0 = off, ramps 0 → 145 in 3.6 s when armed (the whir), 104 during the heater's first minute, back to 0 ~10 s after STOP. Read as the battery coolant pump speed command (FIELDS.md: constant draw rules out a valve)."
                         value: { var v = pg.actVal(); return isNaN(v) ? "--" : (v === 0 ? "off (0)" : Math.round(v) + (v >= 140 ? "  armed" : "")) }
                         valueColor: value.indexOf("off") === 0 || value === "--" ? "#F0F1F2" : "#A3D9B1" }
                NdgRow { vsize: 20; label: "Heater · chiller"
                         detail: preTab.is3DH ? "heater CAN0 0x25D d2 ×100 W; chiller not decoded for 3DH"
                                 : ("heater: " + pg.thSrc("BT_HEATER") + "; fallback CAN0 0x57E d6 ×100 W (= the car's Energy screen 'Battery care'), 2.7-3.1 kW seen on-car.  chiller: " + pg.thSrc("BT_CHILLER") + (isNaN(pg.hv("BT_CHILLW")) ? "" : ", " + Math.round(pg.hv("BT_CHILLW")) + " W") + " (A/C cooling of the battery; never seen on so far)")
                         value: { var h = preTab.is3DH ? (pg.fb("0:25D", 2) === null ? NaN : pg.fb("0:25D", 2) * 100) : pg.heatW(), c = pg.hv("BT_CHILLER")
                                  var hs = isNaN(h) ? "--" : (h >= 1000 ? (h / 1000).toFixed(1) + " kW" : Math.round(h) + " W")
                                  return hs + "  ·  " + (preTab.is3DH ? "--" : (isNaN(c) ? "--" : (c ? "on" : "off"))) }
                         valueColor: value.indexOf("0 W") === 0 || value.indexOf("--") === 0 ? "#F0F1F2" : "#F0B37A" }
                NdgRow { vsize: 20; label: "Battery power"; detail: pg.thSrc("BATT_KW") + "  (+ = drawn from the pack, − = charging)"
                         value: { var k = pg.hv("BATT_KW"); return isNaN(k) ? "--" : (k > 0 ? "+" : "") + k.toFixed(1) + " kW" } }
                NdgRow { vsize: 18; visible: preTab.is3DH; label: "HU status"; src: "navi's own 0x0C7 if mirrored to can0"
                         value: { var f = pg.fr("0:0C7"); return f ? pg.frameBytes(0, f.d) : "not seen" } }
                NdgRow { vsize: 20; visible: !preTab.is3DH; label: "Winter mode (BMS)"; detail: "CAN0 0x57D d6 bits 1-2 (separate setting)"
                         value: { var v = pg.fb("0:57D", 6); return v === null ? "not seen" : String((v >> 1) & 3) } }
            }
        }
        // ---- Inster LIVE builder (APPROVED: 0x227 + 0x558; taps 53 START / 54 STOP) ----
        NdgCard {
            id: pcLive
            visible: preTab.is2D
            x: 404; y: 0; width: parent.width - 404; height: parent.height
            title: "Precondition now · Inster"; note: "vendor AppNavi frames · parked only"
            property var sF: pg.f227(pg.pStat, pg.pConn)
            property var dF: pg.f558(pg.pKm, pg.pMin)
            Text { x: 0; y: 0; text: "status"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
            Row { x: 76; y: -6; spacing: 6
                Repeater { model: [ { t: "no station 1", v: 1 }, { t: "station 2", v: 2 } ]
                    Rectangle { width: 124; height: 30; radius: 15; color: pg.pStat === modelData.v ? "#2F3238" : "#1B1C20"; border.color: pg.pStat === modelData.v ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; onClicked: { pg.pStat = modelData.v; if (modelData.v === 1) pg.pConn = 0; pg.pick(["ps_" + pg.pStat, "pc_" + pg.pConn]) } } } } }
            Text { x: 0; y: 34; text: "connector"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
            Row { x: 76; y: 28; spacing: 6
                // AC (connector 1) is not offered: on-car the car treats it exactly like a cancel (the sender refuses it too)
                Repeater { model: ["none", "AC: stops it", "DC", "ultra"]
                    Rectangle { width: index === 1 ? 110 : 66; height: 30; radius: 15; color: pg.pConn === index ? "#2F3238" : "#1B1C20"; border.color: pg.pConn === index ? "#C9CDD2" : "#33363C"
                                opacity: index === 1 ? 0.35 : (pg.pStat === 2 || index === 0 ? 1 : 0.45)
                        Text { anchors.centerIn: parent; text: modelData; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; enabled: index !== 1 && (pg.pStat === 2 || index === 0); onClicked: { pg.pConn = index; pg.pick(["pc_" + index]) } } } } }
            Row { x: 0; y: 66; spacing: 4
                Text { text: "km"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15; anchors.verticalCenter: parent.verticalCenter }
                Text { width: 56; horizontalAlignment: Text.AlignRight; text: String(pg.pKm); color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 20 }
                Item { width: 4; height: 1 }
                Repeater { model: [-10, -1, 1, 10]
                    Rectangle { width: 42; height: 30; radius: 15; color: "#2B2D33"; border.color: "#43464D"
                        Text { anchors.centerIn: parent; text: (modelData > 0 ? "+" : "") + modelData; color: "#E6E8EA"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
                        MouseArea { anchors.fill: parent; onClicked: { pg.pKm = Math.max(0, Math.min(2046, (pg.pKm >= 2047 ? 0 : pg.pKm) + modelData)); pg.pick(pg.digits(pg.pKm, 4, ["pk3", "pk2", "pk1", "pk0"])) } } } }
                Item { width: 14; height: 1 }
                Text { text: "min"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15; anchors.verticalCenter: parent.verticalCenter }
                Text { width: 50; horizontalAlignment: Text.AlignRight; text: String(pg.pMin); color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 20 }
                Item { width: 4; height: 1 }
                Repeater { model: [-5, -1, 1, 5]
                    Rectangle { width: 40; height: 30; radius: 15; color: "#2B2D33"; border.color: "#43464D"
                        Text { anchors.centerIn: parent; text: (modelData > 0 ? "+" : "") + modelData; color: "#E6E8EA"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
                        MouseArea { anchors.fill: parent; onClicked: { pg.pMin = Math.max(0, Math.min(1022, (pg.pMin >= 1023 ? 0 : pg.pMin) + modelData)); pg.pick(pg.digits(pg.pMin, 4, ["pt3", "pt2", "pt1", "pt0"])) } } } } }
            Text { x: 0; y: 106; text: "0x558 every"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
            Row { x: 86; y: 100; spacing: 5
                Repeater { model: [1, 2, 5, 10]
                    Rectangle { width: 44; height: 30; radius: 15; color: pg.pPer === modelData ? "#2F3238" : "#1B1C20"; border.color: pg.pPer === modelData ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData + " s"; color: modelData === 5 ? "#A3D9B1" : "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
                        MouseArea { anchors.fill: parent; onClicked: { pg.pPer = modelData; pg.pick(["pp_" + modelData]) } } } }
                Text { anchors.verticalCenter: parent.verticalCenter; text: "   0x227: once (+ on a connector change)"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 } }
            Text { x: 0; y: 142; text: "run for"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
            Row { x: 86; y: 136; spacing: 5
                Repeater { model: [1, 2, 5, 10, 20]
                    Rectangle { width: 60; height: 30; radius: 15; color: pg.pDur === modelData ? "#2F3238" : "#1B1C20"; border.color: pg.pDur === modelData ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData + " min"; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
                        MouseArea { anchors.fill: parent; onClicked: { pg.pDur = modelData; pg.pick(["pd_" + modelData]) } } } }
                Text { anchors.verticalCenter: parent.verticalCenter; text: " then the vendor cancel"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 } }
            Text { x: 0; y: 172; width: parent.width; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 16
                   text: pg.frameText(0x227, pcLive.sF) + (pg.pcRunning ? "  (0x227 · running " + String(pg.st.state).replace(/^precond /, "") + ")" : "  (0x227 status, once)") }
            Text { x: 0; y: 194; width: parent.width; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 16
                   text: pg.frameText(0x558, pcLive.dF) + "  (0x558 " + pg.pKm + " km / " + pg.pMin + " min, every " + pg.pPer + " s)" }
            Row { x: 0; y: 222; spacing: 10
                Repeater { model: [ { t: "START (as nav does)", a: "pcstart", f: "can-tx.precond-start" }, { t: "STOP (vendor cancel)", a: "pcstop", f: "can-tx.precond-stop" } ]
                    Rectangle { width: 200; height: 42; radius: 21; property bool en: pg.why(modelData.f) === ""
                        color: pba.pressed && en ? "#3A3D44" : "#2B2D33"; border.color: en ? "#B0503F" : "#33363C"; opacity: en ? 1 : 0.45
                        Text { anchors.centerIn: parent; text: modelData.a === "pcstart" && pg.pcRunning ? "UPDATE (live)" : modelData.t; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 17 }
                        MouseArea { id: pba; anchors.fill: parent; onClicked: pg.act(modelData.a) } } }
                Text { anchors.verticalCenter: parent.verticalCenter; width: pcLive.width - 36 - 420; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 13
                       property string w: pg.why("can-tx.precond-start")
                       color: w === "" ? "#A3D9B1" : "#D9A441"; text: pg.busyMsg !== "" ? pg.busyMsg : (w === "" ? "ready: parked, parameters staged" : "disabled: " + w) } }
            Text { x: 0; y: 270; width: parent.width; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 13; lineHeight: 0.95
                   text: "<b>Live</b>: while a START runs, km / min apply to the next 0x558 within ~1 s (no 0x227, no cancel, as the navigation does along a route); "
                         + "a connector / station change sends ONE new 0x227; START again = UPDATE (re-reads everything, restarts the timer). Nothing is sent before START. · "
                         + "<b>On-car </b>: armed 7.6 s after START (can1 0x4E2 d7 0x19, coolant valve/pump moves), heater on 60 s later (2.7 kW), STOP → off in ≤ 0.1 s. "
                         + "One cancel + restart 0.16 s later with 48 min did not arm in 32 s: post-cancel lock-out or 48 min too far ahead is not settled (a 2-tap test is in PRECONDITIONING.md s8d), so no waiting rule."
                   textFormat: Text.StyledText }
        }
        // ---- Ioniq 5 dry-run builder (0x0C7 TX was removed) ----
        NdgCard {
            visible: preTab.is3DH
            x: 404; y: 0; width: parent.width - 404; height: parent.height; accent: false
            title: "Precondition now · 3DHigh"; note: "DRY-RUN — not approved for TX"
            Text { x: 0; y: -2; text: "status"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
            Row { x: 70; y: -8; spacing: 6
                Repeater { model: [ { t: "cancel", v: 0 }, { t: "no stn", v: 1 }, { t: "station", v: 2 }, { t: "invalid", v: 7 } ]
                    Rectangle { width: 96; height: 32; radius: 16; color: pg.pStat === modelData.v ? "#2F3238" : "#1B1C20"; border.color: pg.pStat === modelData.v ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData.t + " " + modelData.v; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; onClicked: pg.pStat = modelData.v } } } }
            Text { x: 0; y: 34; text: "level"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
            Row { x: 70; y: 28; spacing: 6
                Repeater { model: [ { t: "none", v: 0 }, { t: "AC", v: 1 }, { t: "DC", v: 2 }, { t: "ultra", v: 3 }, { t: "inv", v: 7 } ]
                    Rectangle { width: 76; height: 32; radius: 16; color: pg.pConn === modelData.v ? "#2F3238" : "#1B1C20"; border.color: pg.pConn === modelData.v ? "#C9CDD2" : "#33363C"
                        Text { anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                        MouseArea { anchors.fill: parent; onClicked: pg.pConn = modelData.v } } } }
            Text { x: 0; y: 70; width: parent.width; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 19
                   text: pg.frameText(preTab.stId, preTab.stF) + "   (0x" + (preTab.is3DH ? "0C7" : "227") + " status)" }
            Text { x: 0; y: 98; text: "km"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
            Row { x: 40; y: 92; spacing: 4
                Text { width: 56; text: pg.pKm >= 2047 ? "inv" : String(pg.pKm); color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 21 }
                Repeater { model: [-10, -1, 1, 10]
                    Rectangle { width: 40; height: 30; radius: 15; color: "#2B2D33"; border.color: "#43464D"
                        Text { anchors.centerIn: parent; text: (modelData > 0 ? "+" : "") + modelData; color: "#E6E8EA"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
                        MouseArea { anchors.fill: parent; onClicked: pg.pKm = Math.max(0, Math.min(2046, (pg.pKm >= 2047 ? 0 : pg.pKm) + modelData)) } } }
                Item { width: 14; height: 1 }
                Text { text: "min"; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; anchors.verticalCenter: parent.verticalCenter }
                Text { width: 62; text: pg.pMin >= 1023 ? "inv" : String(pg.pMin); color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 21 }
                Repeater { model: [-5, -1, 1, 5]
                    Rectangle { width: 38; height: 30; radius: 15; color: "#2B2D33"; border.color: "#43464D"
                        Text { anchors.centerIn: parent; text: (modelData > 0 ? "+" : "") + modelData; color: "#E6E8EA"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
                        MouseArea { anchors.fill: parent; onClicked: pg.pMin = Math.max(0, Math.min(1022, (pg.pMin >= 1023 ? 0 : pg.pMin) + modelData)) } } }
            }
            Text { x: 0; y: 130; width: parent.width; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 19
                   text: pg.frameText(preTab.dtId, preTab.dtF) + "   (0x" + (preTab.is3DH ? "4ED" : "558") + " km/min)" }
            Row { x: 0; y: 162; spacing: 8
                Repeater { model: [ { t: "Start: station, ultra-fast", s: 2, c: 3 }, { t: "Cancel", s: 0, c: 0 }, { t: "Invalid", s: 7, c: 7 } ]
                    Rectangle { width: pt.width + 30; height: 34; radius: 17; color: ppa.pressed ? "#3A3D44" : "#26282D"; border.color: "#43464D"
                        Text { id: pt; anchors.centerIn: parent; text: modelData.t; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
                        MouseArea { id: ppa; anchors.fill: parent; onClicked: { pg.pStat = modelData.s; pg.pConn = modelData.c; if (modelData.s === 7) { pg.pKm = 2047; pg.pMin = 1023 } else if (modelData.s === 2 && (pg.pKm >= 2047 || pg.pMin >= 1023)) { pg.pKm = 25; pg.pMin = 18 } } } } } }
            Column { x: 0; y: 200; width: parent.width; spacing: 6
            Text { width: parent.width; wrapMode: Text.WordWrap; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                   text: "Pattern (vendor, not WiCAN 3+3): ONE status frame · +120 ms default " + (preTab.is3DH ? "00 C7 08 00 FF 03 E0 07 00 00 00" : "02 27 08 FF FF FF FF FF 03 FF FF")
                         + " (AppSetup pulse; AppNavi sends once per route event) · km/min frame about every 5 s while guiding." }
            Text { width: parent.width; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                   text: "Battery-conditioning mode SETTING (AppSetup, same ID): ON " + (preTab.is3DH ? "00 C7 08 00 FF 03 F0 07 00 00 00" : "02 27 08 FF FF FF F7 FF 03 FF FF")
                         + " · OFF " + (preTab.is3DH ? "00 C7 08 00 FF 03 E8 07 00 00 00" : "02 27 08 FF FF FF EF FF 03 FF FF") + " · then the default 120 ms later."
                         + (preTab.is3DH ? "  Fidel10's START 00 00 00 40 03 … is this status frame with d0 = 00 instead of FF." : "  The car acts only if its mode reads ON (left).") }
            }
            Rectangle { x: 0; y: parent.height - 40; width: parent.width; height: 36; radius: 8; color: "#2A1D12"; border.color: "#8A5A2A"
                Text { anchors.centerIn: parent; width: parent.width - 20; elide: Text.ElideRight; color: "#E0B070"; font.family: "HKMC_FONT_B"; font.pixelSize: 16
                       text: "dry-run — not approved for TX · CANService refuses 0x0C7/0x4ED (Ioniq 5)" } }
        }
    }

    // ---------------- tab 2: charge settings (DRY-RUN ONLY, car-gated) ----------------
    Item {
        id: chgTab
        visible: pg.curKey === "chg"; x: 0; y: 124; width: pg.width - 536; height: pg.height - 154
        property bool mapped: pg.fam === "2D" || pg.fam === "3DL"        // AppHomeScreen General builder = 0x0E8
        function e8(idx, b) { var d = [255, 255, 255, 255, 255, 255, 255, 255]; d[idx] = b & 255; return pg.frameText(0x0E8, d) }
        NdgCard {
            visible: !chgTab.mapped
            x: 0; y: 0; width: parent.width; height: parent.height
            title: pg.fam === "3DH" ? "Charge settings · not mapped for this car" : "Charge settings · car not recognised"; note: "CAR = " + pg.car.label
            Text { width: parent.width; wrapMode: Text.WordWrap; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 19; lineHeight: 1.15
                   text: pg.fam === "3DH"
                         ? "Not mapped for " + pg.carName + " (3DHigh). AppHomeScreen's 3DHigh builder uses ID 0x4C5 signals 0-3 for these settings (MICOM-WRITE-REFERENCE §11.3), but the byte layout has not been reverse-engineered, so no frames are shown."
                         : "The car's CAN family is not known (" + (pg.car.q || "?") + "), so the frames the vendor would send cannot be shown. 2D/3DLow cars use 0x0E8; 3DHigh cars use 0x4C5." }
        }
        NdgCard {
            visible: chgTab.mapped
            x: 0; y: 0; width: parent.width; height: parent.height; accent: false
            title: "What the car's settings apps (" + pg.famLong + ") would send · DRY-RUN, nothing is sent"; note: "none of these IDs is in the sender's allowlist"
            Column {
                spacing: 6; width: parent.width
                Repeater {
                    model: [
                        { k: "ac", t: "AC charge limit", opts: [50, 60, 70, 80, 90, 100], fn: "HU_TgSoc_ScChg_Set" },
                        { k: "dc", t: "DC charge limit", opts: [50, 60, 70, 80, 90, 100], fn: "HU_TgSoc_QcChg_Set" },
                        { k: "cur", t: "AC charging current", opts: [1, 2, 3], fn: "HU_ChgInCurrModSet" },
                        { k: "win", t: "Winter mode", opts: [0, 1], fn: "HU_EV_WinterMode" },
                        { k: "bc", t: "Battery conditioning mode", opts: [1, 0], fn: "AppSetup 0x227 signal" } ]
                    Item {
                        id: setRow
                        width: parent.width; height: 92
                        property string k: modelData.k
                        property int sel: modelData.k === "ac" ? pg.acT : modelData.k === "dc" ? pg.dcT : modelData.k === "cur" ? pg.curMode : modelData.k === "bc" ? pg.bcMode : pg.winter
                        Text { y: 0; text: modelData.t; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 20 }
                        Text { x: 260; y: 3; color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                               text: pg.hub ? pg.hub.dl(setRow.k === "bc" ? modelData.fn : "PHEVHandle::" + modelData.fn + "(int)") : "" }
                        Row {
                            x: 560; y: -4; spacing: 6
                            Repeater {
                                model: modelData.opts
                                Rectangle { width: 64; height: 34; radius: 17; color: setRow.sel === modelData ? "#2F3238" : "#1B1C20"
                                    border.color: setRow.sel === modelData ? "#C9CDD2" : "#33363C"
                                    Text { anchors.centerIn: parent; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
                                           text: setRow.k === "cur" ? ["", "max?", "red?", "min?"][modelData] : (setRow.k === "win" || setRow.k === "bc") ? (modelData ? "on" : "off") : modelData + "%" }
                                    MouseArea { anchors.fill: parent; onClicked: {
                                        var k = setRow.k
                                        if (k === "ac") pg.acT = modelData; else if (k === "dc") pg.dcT = modelData; else if (k === "cur") pg.curMode = modelData; else if (k === "bc") pg.bcMode = modelData; else pg.winter = modelData } } }
                            }
                        }
                        Text { y: 34; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
                               text: "would send  " + (modelData.k === "bc" ? (pg.bcMode ? "02 27 08 FF FF FF F7 FF 03 FF FF" : "02 27 08 FF FF FF EF FF 03 FF FF")
                                                    : modelData.k === "ac" ? chgTab.e8(4, pg.acT * 2)
                                                    : modelData.k === "dc" ? chgTab.e8(5, pg.dcT * 2)
                                                    : modelData.k === "cur" ? chgTab.e8(1, (pg.curMode << 2) | 0xE3)
                                                    : chgTab.e8(2, pg.winter | 0xFC)) }
                        Text { y: 58; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                               text: modelData.k === "bc" ? "then after 120 ms the default  02 27 08 FF FF FF FF FF 03 FF FF  ·  verified sender: AppSetup (preconditioning analysis)"
                                                         : "then after 120 ms the default  00 E8 08 FF FF FF FF FF FF FF FF  ·  Inster sender unverified (0x0E8)" }
                    }
                }
            }
        }
    }

    NdgStatusFooter { x: 0; y: pg.height - 22; msg: (pg.hub ? pg.hub.status() : "") + "  ·  sender " + (pg.st.mode ? pg.st.mode + " · " + pg.st.state : "idle") }
}
