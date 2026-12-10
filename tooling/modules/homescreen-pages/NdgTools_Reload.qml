// Tools card (module hub): reload / restart without unplugging. RAM-only. Card file: loaded by NdgSlot "tools".
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property var fixes: {
        var a = [ { t: "Reload NDG", d: "Re-reads the settings from the stick and refreshes these pages. Nothing restarts.", f: "core.ndg-reload" } ]
        // >>> mod:android-auto
        a.push({ t: "Restart projection", d: "Restarts the Android Auto / CarPlay app and re-applies every Android Auto feature that is on.", f: "android-auto.restart-projection" })
        // <<< mod:android-auto
        a.push({ t: "Reload home screen", d: "Brings back a missing NDG tile in Settings. The screen blinks for ~10 s.", f: "core.reload-homescreen" })
        return a
    }
    width: pg ? pg.cw : 1000; height: 214; title: "Reload or restart"; note: "fixes most glitches without unplugging"
    Row { x: 0; y: 0; spacing: 12
        Repeater { model: cc.fixes
            Rectangle {
                id: sb; width: (cc.width - 36 - 12 * (cc.fixes.length - 1)) / cc.fixes.length; height: 146; radius: 14
                property string st: cc.pg ? cc.pg.runOf(modelData.f) : ""
                property bool on: cc.pg ? cc.pg.has(modelData.f) : false
                opacity: on || !cc.pg || !cc.pg.menuKnown ? 1 : 0.4
                color: sbMa.pressed ? "#3A3D44" : "#23252B"; border.color: st === "running" ? "#D9A441" : (st === "rc=0" ? "#3E8E55" : "#3A3D44")
                Text { x: 16; y: 14; width: parent.width - 32; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 23; text: modelData.t }
                Text { x: 16; y: 50; width: parent.width - 32; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: modelData.d }
                Text { x: 16; y: 112; width: parent.width - 32; elide: Text.ElideRight; color: sb.st !== "" ? cc.pg.stColor(sb.st) : "#6B7077"
                       font.family: "HKMC_FONT_R"; font.pixelSize: 15; text: sb.st !== "" ? cc.pg.stText(sb.st) : (sb.on ? "tap to run" : "not on this stick") }
                MouseArea { id: sbMa; anchors.fill: parent; onClicked: if (cc.pg) cc.pg.tap(modelData.f) }
            } } }
}
