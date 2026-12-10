// Tools > Debug card (module screen): screen video / snapshots to the stick.
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property string scr: ""     // /tmp/.ndg_screen_status "on: N frames ..." / "off: ..." / "paused: ..." / "error: ..."
    property string vid: ""     // /tmp/.ndg_wrec_status "on: ..." / "off: ..." / "error: ..."
    Timer { interval: 2000; running: cc.visible && cc.pg !== null; repeat: true; triggeredOnStart: true
            onTriggered: { cc.pg.readTo("/tmp/.ndg_screen_status", function(t) { cc.scr = t }); cc.pg.readTo("/tmp/.ndg_wrec_status", function(t) { cc.vid = t }) } }
    property bool scrOn: scr.indexOf("on:") === 0 || scr.indexOf("paused:") === 0
    property bool vidOn: vid.indexOf("on:") === 0
    property bool err: vid.indexOf("error:") === 0 || scr.indexOf("error:") === 0
    width: pg ? pg.cw : 1000; height: 150; title: "Screen recording"; accent: vidOn || scrOn
    note: "→ recordings/screen/<time>/"
    help: "Video (10 fps .mkv) or snapshots every few seconds, to recordings/screen/<time>/ on the stick. Keeps going during Android Auto and includes the reversing camera."
    Text { x: 0; y: 0; width: parent.width - 160; elide: Text.ElideRight; font.family: "HKMC_FONT_B"; font.pixelSize: 26
           color: (cc.vidOn || cc.scrOn) ? "#5BD17A" : (cc.err ? "#F07A6A" : "#C9CDD2")
           text: cc.vidOn ? "● Video recording" : (cc.scrOn ? "● Taking snapshots" : (cc.err ? "Stopped with an error" : "Off")) }
    Row { x: 0; y: 34; spacing: 6; width: parent.width - 160
        Text { id: scrS; width: Math.min(implicitWidth, parent.width - 30); elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
               text: cc.vidOn || cc.scrOn ? "Tap again to stop" : "Video or snapshots to the stick" }
        NdgProv { anchors.verticalCenter: scrS.verticalCenter; glyph: "i"; visible: cc.vid !== "" || cc.scr !== ""
                  info: "Video: " + (cc.vid !== "" ? cc.vid : "(never started)") + "\nSnapshots: " + (cc.scr !== "" ? cc.scr : "(never started)") } }
    Column { x: parent.width - 150; y: -4; spacing: 10
        NdgActionPill { width: 150; text: cc.vidOn ? "Stop video" : "Video"; f: "screen.video"; pgRef: cc.pg }
        NdgActionPill { width: 150; text: cc.scrOn ? "Stop snaps" : "Snapshots"; f: "screen.record"; pgRef: cc.pg } }
}
