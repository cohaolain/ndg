// Android Auto page card (slot "aa"): the Android Auto connection version the receiver asks the phone for (AA_NAV_MODE),
// a three-way choice in the style of the other multi-option cards. Loaded by NdgSlot with pg (the Android Auto page: set,
// pick(), cw, chip()) and hub.
//   0 Stock   - factory protocol 1.5. No rich guidance; the cluster turn-by-turn and Maps charger preconditioning have
//               nothing to read, so they do little.
//   1  1.6    - rich guidance 0x8006/0x8007 (destination distance / ETA, lanes, waypoints); this is what feeds cluster
//               turn-by-turn and Google Maps -> battery preconditioning (charger detection).
//   2 Latest  - the newest protocol the phone knows (6.2 as of Android Auto 18.2): everything 1.6 has plus parked video
//               apps (YouTube etc., the phone must also allow it). Message types the car's 1.5 receiver has no handler for
//               are logged (aa_nav.log) and discarded instead of ending the session. Default.
// The version is agreed when the phone connects, so a change applies from the next phone connection
// (core/settings-apply.sh hands the new mode to an armed receiver over /tmp/aa_nav.cmd).
import QtQuick 2.3

Item {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 400
    height: 210
    property int mode: cc.pg && cc.pg.set && cc.pg.set.AA_NAV_MODE !== undefined ? cc.pg.set.AA_NAV_MODE : 2

    NdgCard {
        width: cc.width; height: cc.height; title: "Android Auto connection"; note: "from next connect"
        help: "The Android Auto protocol version the car asks your phone for when it connects (one byte in the car's Android Auto library, in memory only). "
            + "Stock is the factory version 1.5. 1.6 adds the richer guidance the car can use: destination distance and time, lanes and waypoints - this is what drives the cluster turn-by-turn and the Google Maps battery preconditioning (charger detection), so keep at least 1.6 for those. "
            + "Latest asks for the newest version your phone supports (6.2 on current Android Auto), which also unlocks video apps while parked, such as YouTube - your phone has to allow that on its side too (Android Auto settings show \"Parked video playback available\" when it does). "
            + "The car's receiver is version 1.5, so on Latest any message it does not understand is logged and dropped instead of ending the session. "
            + "The version is agreed at connection time, so a change takes effect the next time the phone connects. If Android Auto will not start or misbehaves, drop back to 1.6 or Stock. Latest also adds some load to the car while video plays."
        Row { x: 0; y: 0; spacing: 12
            Repeater {
                model: [ { v: 0, t: "Stock", d: "factory · 1.5" },
                         { v: 1, t: "1.6", d: "nav info · charger" },
                         { v: 2, t: "Latest", d: "parked video · 6.2" } ]
                Rectangle { width: (cc.width - 36 - 24) / 3; height: 76; radius: 14
                    color: cc.pg ? cc.pg.chip(cc.mode === modelData.v) : "#2B2D33"
                    border.color: cc.mode === modelData.v ? "#4CAF62" : "#43464D"
                    Text { x: 14; y: 10; width: parent.width - 24; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 24; text: modelData.t }
                    Text { x: 14; y: 46; width: parent.width - 24; elide: Text.ElideRight; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 15; text: modelData.d }
                    MouseArea { anchors.fill: parent; onClicked: if (cc.pg) cc.pg.pick("AA_NAV_MODE", modelData.v) } } } }
        Text { x: 0; y: 92; width: parent.width; wrapMode: Text.WordWrap; maximumLineCount: 3; elide: Text.ElideRight
               color: cc.mode === 2 ? "#D9A441" : "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
               text: cc.mode === 0 ? "Stock: factory 1.5. Cluster turn-by-turn and Maps preconditioning have no guidance data to use at this setting."
                   : cc.mode === 1 ? "1.6: rich guidance for the cluster turn-by-turn and Maps charger preconditioning. No parked video."
                   : "Latest: parked video apps (YouTube) when your phone allows it, plus everything 1.6 has. Applies from the next phone connection." }
    }
}
