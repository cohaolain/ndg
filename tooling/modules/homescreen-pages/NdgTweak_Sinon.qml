// Tweaks card (module sinon-entry): hide / show the "SINON" row in Settings > General > Software information.
// PERSISTENT (the one change NDG makes that survives a reboot; explicitly allowed: it is what SINON's own uninstaller does).
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property var items: [ { t: "Hide the SINON row", f: "sinon-entry.remove" }, { t: "Show it again", f: "sinon-entry.restore" } ]
    width: pg ? pg.cw : 1000; height: 170; title: "SINON in Software information"; note: "PERSISTENT · survives a reboot"
    help: "SINON's installer adds a 'SINON' row to Settings > General > Software information. Hide removes exactly that row, the way SINON's own uninstaller does (SINON itself stays installed); Show adds it back. The original files are saved to the stick first. Unlike everything else here, this change stays after a reboot."
    Row { x: 0; y: 0; spacing: 12
        Repeater { model: cc.items
            Rectangle {
                id: b; width: 300; height: 96; radius: 14
                property string st: cc.pg ? cc.pg.runOf(modelData.f) : ""
                color: bMa.pressed ? "#3A3D44" : "#23252B"; border.color: st === "running" ? "#D9A441" : (st === "rc=0" ? "#3E8E55" : "#5A4A30")
                Text { x: 16; y: 14; width: parent.width - 32; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22; text: modelData.t }
                Text { x: 16; y: 56; width: parent.width - 32; elide: Text.ElideRight; color: b.st !== "" ? cc.pg.stColor(b.st) : "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                       text: b.st !== "" ? cc.pg.stText(b.st) : "tap to run · persistent" }
                MouseArea { id: bMa; anchors.fill: parent; onClicked: if (cc.pg) cc.pg.tap(modelData.f) }
            } }
        Text { width: cc.width - 36 - 2 * 312; wrapMode: Text.WordWrap; color: "#B08A4A"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
               text: "Takes effect the next time Software information is opened. The result is written to the stick (logs/<time>/…/log.txt)." } }
}
