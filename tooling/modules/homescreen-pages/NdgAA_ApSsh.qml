// Android Auto page card (slot "aa", full build only): SSH on the Android Auto hotspot. Loaded by NdgSlot with pg + hub.
import QtQuick 2.3

Item {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 400
    height: 150
    NdgCard {
        width: cc.width; height: cc.height; title: "SSH on the hotspot"; note: "wireless Android Auto"
        help: "While the Android Auto hotspot is on, the car's own Wi-Fi client is off, so SSH over the home network is gone. With this on, SSH also listens on the hotspot (for the phone or a laptop that joins it). Off by default."
        Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "SSH on the hotspot" }
        NdgToggle { x: parent.width - 86; y: -8; on: cc.pg && (cc.pg.set.AA_AP_SSH || 0) === 1; onToggled: if (cc.pg) cc.pg.pick("AA_AP_SSH", on ? 0 : 1) }
        Text { x: 0; y: 46; width: parent.width - 10; wrapMode: Text.WordWrap; maximumLineCount: 2; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
               text: "Applies the next time the hotspot starts." }
    }
}
