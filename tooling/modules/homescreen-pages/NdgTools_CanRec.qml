// Tools > Debug card (module can-explorer): CAN recording state + Pause / Resume for this plug.
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    NdgCanData { id: cd }
    property bool recOn: !!(cd.all && cd.all.REC && cd.all.REC.on)
    property bool recPaused: !!(cd.all && cd.all.REC && cd.all.REC.paused === 1)
    property string f: recOn ? "can-explorer.record-stop" : "can-explorer.record-start"
    property string st: pg ? pg.runOf(f) : ""
    width: pg ? pg.cw : 1000; height: 150; title: "CAN recording"; accent: recOn
    note: "every bus → recordings/can/<time>/"
    help: "Receive-only. With CAN_RECORD=1 every CAN frame of every bus goes to the stick (recordings/can/<time>/can_all.log) from plug to unplug. Pause stops it for this plug only (the file is closed and stays on the stick)."
    Text { x: 0; y: 0; width: parent.width - 160; elide: Text.ElideRight; font.family: "HKMC_FONT_B"; font.pixelSize: 26
           color: cc.recOn ? "#5BD17A" : (cc.recPaused ? "#D9A441" : "#C9CDD2")
           text: cc.recOn ? "● Recording" : (cc.recPaused ? "Paused for this plug" : "Not running") }
    Text { x: 0; y: 40; width: parent.width - 160; elide: Text.ElideRight; color: cc.st !== "" ? cc.pg.stColor(cc.st) : "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
           text: cc.st !== "" ? cc.pg.stText(cc.st) : (cc.recOn ? "Pause stops it until the next plug" : "Resume records again") }
    NdgActionPill { x: parent.width - width; y: -4; text: cc.recOn ? "Pause" : "Resume"; f: cc.f; pgRef: cc.pg }
}
