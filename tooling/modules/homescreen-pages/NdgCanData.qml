// CanData: polls ndg_canrx's explorer files (async XHR, file://). rows = the live table (/tmp/.ndg_canall.json "R"),
// db = candidates per "bus:ID" (/tmp/.ndg_candb.json, re-read only when its version DBV changes).
// Row layout: [bus,"ID",dlc,count,rate,age_ms,"HEX",chgmask,lastchg_ms,"label","conf",conflict,[values]]
import QtQuick 2.3

Item {
    id: cd
    property int interval: 500
    property bool active: true
    property var all: ({})
    property var rows: []
    property var db: ({})
    property int dbv: -1
    property bool ok: false
    property int age: 0                 // ms since the last good read
    signal updated()
    function load() {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() {
            if (x.readyState !== XMLHttpRequest.DONE) return
            var j = null; try { j = JSON.parse(x.responseText) } catch (e) { j = null }
            if (!j || !j.R) { cd.ok = false; cd.age += cd.interval; return }
            cd.all = j; cd.rows = j.R; cd.ok = true; cd.age = 0
            if (j.DBV !== cd.dbv) loadDb(j.DBV)
            cd.updated()
        }
        try { x.open("GET", "file:///tmp/.ndg_canall.json", true); x.send() } catch (e) {}
    }
    function loadDb(v) {
        var x = new XMLHttpRequest()
        x.onreadystatechange = function() {
            if (x.readyState !== XMLHttpRequest.DONE) return
            try { var j = JSON.parse(x.responseText); if (j && j.K) { cd.db = j.K; cd.dbv = v } } catch (e) {}
        }
        try { x.open("GET", "file:///tmp/.ndg_candb.json", true); x.send() } catch (e) {}
    }
    function row(key) { for (var i = 0; i < rows.length; i++) if (rows[i][0] + ":" + rows[i][1] === key) return rows[i]; return null }
    // decoded value of signal <name> in frame <key> ("1:386"), NaN if unknown/invalid
    function sig(key, name) {
        var e = db[key], r = row(key); if (!e || !r) return NaN
        for (var i = 0; i < e.s.length; i++) if (e.s[i][0] === name) { var v = r[12][i]; return (v === null || v === undefined) ? NaN : Number(v) }
        return NaN
    }
    Timer { interval: cd.interval; running: cd.active; repeat: true; triggeredOnStart: true; onTriggered: cd.load() }
}
