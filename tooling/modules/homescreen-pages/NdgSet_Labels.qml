// NDG Settings card (module hub): show CAN ids, sources and raw status on the dashboards (setting UI_SHOW_CAN_IDS; default =
// the build's debug_labels). Technical pages always show them. Live: the hub re-reads the setting every 2 s.
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 1000; height: 150; title: "Labels"; note: "applies right away"
    help: "Off: the dashboards show plain values and names only. On: every value also shows where it comes from (the CAN frame and byte), and status lines get a chip with the raw text behind them. Useful when comparing with other tools; the technical pages always show these."
    Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Show CAN IDs and sources on the dashboards" }
    NdgToggle { x: parent.width - 86; y: -8; on: cc.pg ? cc.pg.setting("UI_SHOW_CAN_IDS", (cc.hub && cc.hub.buildDebug) ? 1 : 0) === 1 : false
                onToggled: if (cc.pg) cc.pg.pick("UI_SHOW_CAN_IDS", on ? 0 : 1) }
    Text { x: 0; y: 46; width: parent.width - 100; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
           text: "Off = plain dashboards. Saved on the stick." }
}
