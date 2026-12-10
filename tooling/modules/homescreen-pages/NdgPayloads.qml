// Payloads page: the user's OWN scripts, run on demand. Drop *.sh files into payloads/ on the stick (with a
// "# MENU-TITLE:" and "# MENU-DESC:" header); the runner lists them (u=1, tap name "u_<file>") and runs a tapped one in
// the background, as root, output to logs/<time>/u_<file>.log. Module scripts (Android Auto, Tools, ...) are not
// payloads: their own pages run them.
import QtQuick 2.3

NdgActionPage {
    id: pg
    property var menu: (hub && hub.d && hub.d.MENU) ? hub.d.MENU.filter(function(m) { return m.u === 1 }) : []
    Text { x: 0; y: 0; text: "Payloads"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { id: subT; x: 160; y: 12; text: "your own scripts from payloads/ on the stick · run as root"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    Text { x: subT.x + subT.width + 24; y: 14; width: pg.width - x; elide: Text.ElideRight; color: "#9FE0A0"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: pg.hub ? pg.hub.tapMsg : "" }
    ListView {
        x: 0; y: 52; width: pg.width; height: pg.height - 52 - 30; clip: true; spacing: 8
        model: pg.menu; boundsBehavior: Flickable.StopAtBounds
        delegate: Rectangle {
            id: rw; width: parent ? parent.width : 0; height: 72; radius: 12; color: rma.pressed ? "#26282D" : "#1B1C20"; border.color: "#2A2C31"
            property string st: pg.runOf(modelData.f)
            Text { x: 18; y: 8; width: parent.width - 200; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 24; text: modelData.t }
            Text { x: 18; y: 42; width: parent.width - 200; elide: Text.ElideRight; color: rw.st !== "" ? pg.stColor(rw.st) : "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
                   text: rw.st !== "" ? pg.stText(rw.st) : (modelData.d + "   ·   " + modelData.f.substring(2)) }
            Rectangle { anchors.verticalCenter: parent.verticalCenter; anchors.right: parent.right; anchors.rightMargin: 16; width: 120; height: 46; radius: 23
                color: "#2B2D33"; border.color: "#43464D"
                Text { anchors.centerIn: parent; text: rw.st === "running" ? "…" : "Run"; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 } }
            MouseArea { id: rma; anchors.fill: parent; onClicked: pg.tap(modelData.f) }
        }
    }
    Column {
        visible: pg.menu.length === 0; x: 0; y: 70; width: Math.min(pg.width, 1100); spacing: 14
        Text { color: "#C9CDD2"; font.family: "HKMC_FONT_B"; font.pixelSize: 26; text: pg.menuKnown ? "No scripts of your own yet" : "Waiting for the runner…" }
        Text { width: parent.width; wrapMode: Text.WordWrap; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 21
               text: "Drop your own scripts into payloads/ on the stick (a # MENU-TITLE: and # MENU-DESC: header at the top) and they'll appear here to run on demand." }
        Rectangle { width: parent.width; height: ex.height + 28; radius: 10; color: "#141518"; border.color: "#2A2C31"
            Text { id: ex; x: 16; y: 14; color: "#8FBF9A"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; lineHeight: 1.2
                   text: "#!/bin/sh\n# MENU-TITLE: My script\n# MENU-DESC: What it does, in one line\necho hello" } }
        Text { width: parent.width; wrapMode: Text.WordWrap; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
               text: "They run as root in the background; their output goes to logs/<time>/ on the stick. New files show up within 30 s." }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
