// Tools > Debug card (module recon): the heavy recon and the telemetry check, on demand. Read-only probes.
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property var items: [ { t: "Full recon", d: "D-Bus, MICOM, crash logs, ~90 s → logs/<time>_recon/", f: "recon.full-recon" },
                          { t: "Telemetry check", d: "Do the logs the car can upload mention our tools? → Telemetry page", f: "recon.telemetry-scan" } ]
    width: pg ? pg.cw : 1000; height: 190; title: "Probes"; note: "read-only · results on the stick"
    Row { x: 0; y: 0; spacing: 12
        Repeater { model: cc.items
            Rectangle {
                id: b; width: (cc.width - 36 - 12) / 2; height: 120; radius: 14
                property string st: cc.pg ? cc.pg.runOf(modelData.f) : ""
                color: bMa.pressed ? "#3A3D44" : "#23252B"; border.color: st === "running" ? "#D9A441" : (st === "rc=0" ? "#3E8E55" : "#4A4230")
                Text { x: 16; y: 12; width: parent.width - 32; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22; text: modelData.t }
                Text { x: 16; y: 46; width: parent.width - 32; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.d }
                Text { x: 16; y: 86; width: parent.width - 32; elide: Text.ElideRight; color: b.st !== "" ? cc.pg.stColor(b.st) : "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
                       text: b.st !== "" ? cc.pg.stText(b.st) : "tap to run" }
                MouseArea { id: bMa; anchors.fill: parent; onClicked: if (cc.pg) cc.pg.tap(modelData.f) }
            } } }
}
