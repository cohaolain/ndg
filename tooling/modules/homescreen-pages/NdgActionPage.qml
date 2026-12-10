// ActionPage: base of the hub pages that run scripts (Tools, Tweaks, Payloads) and of their card files (which reach it
// as `pg`). Runner state, settings choices and small file reads. Every action goes through the runner tap channel
// (READ /tmp/.ndg_tap/<script>); settings: READ /tmp/.ndg_tap/aa/<KEY>_<value>, then the settings-apply tap saves it.
import QtQuick 2.3

Item {
    id: ap
    property var hub: null
    property real cw: width - 14                        // 14 px right margin for the scrollbar
    // is the script on this stick? (the runner's list, hidden module scripts included)
    function has(f) { var m = (hub && hub.d && hub.d.MENU) ? hub.d.MENU : []; for (var i = 0; i < m.length; i++) if (m[i].f === f) return true; return false }
    property bool menuKnown: !!(hub && hub.d && hub.d.MENU)
    // runner state: RUN = last event "running:<s>" | "done:<s>:rc=N"; RUNNING = "a.sh,b.sh" (taps run in the background)
    property string run: (hub && hub.d && hub.d.RUN) ? String(hub.d.RUN) : "idle"
    property string running: (hub && hub.d && hub.d.RUNNING) ? String(hub.d.RUNNING) : ""
    function isRunning(f) { return f !== "" && ("," + running + ",").indexOf("," + f + ",") >= 0 }
    function runOf(f) { if (f === "") return ""; if (isRunning(f)) return "running"; if (run.indexOf("done:" + f + ":") === 0) return run.substring(run.lastIndexOf(":") + 1); return "" }
    function stText(st) { return st === "running" ? "running…" : (st === "rc=0" ? "done" : (st !== "" ? "finished with an error" + (hub && hub.debug ? " (" + st + ")" : "") : "")) }
    function stColor(st) { return st === "running" ? "#D9A441" : (st === "rc=0" ? "#5BD17A" : (st !== "" ? "#F07A6A" : "#6B7077")) }
    function tap(f) { if (hub && has(f) && !isRunning(f)) hub.tap(f) }
    function readTo(path, cb) { var x = new XMLHttpRequest(); x.onreadystatechange = function() { if (x.readyState === XMLHttpRequest.DONE) cb((x.responseText || "").replace(/\s+$/, "")) }
                                try { x.open("GET", "file://" + path, true); x.send() } catch (e) { cb("") } }
    // stick settings (the hub's choice files, see payload.sh)
    property var set: ({})
    property string pending: ""
    Timer { id: pendT; interval: 4000; onTriggered: ap.pending = "" }
    Timer { interval: 2000; running: ap.visible; repeat: true; triggeredOnStart: true
        onTriggered: ap.readTo("/tmp/.ndg_settings.conf", function(t) { if (ap.pending !== "") return
                         var o = {}, l = t.split("\n"); for (var i = 0; i < l.length; i++) { var m = l[i].match(/^([A-Z][A-Z0-9_]+)=(\d+)/); if (m) o[m[1]] = Number(m[2]) } ap.set = o }) }
    function setting(k, d) { return ap.set[k] !== undefined ? ap.set[k] : d }
    function pick(key, val) {
        var s = {}; for (var k in ap.set) s[k] = ap.set[k]; s[key] = val; ap.set = s; ap.pending = key; pendT.restart()
        ap.readTo("/tmp/.ndg_tap/aa/" + key + "_" + val, function(t) {
            if (t === "") { if (ap.hub) ap.hub.tapMsg = "choice file missing - re-plug the stick"; return }
            if (ap.hub) ap.hub.tap("core.settings-apply") })
    }
}
