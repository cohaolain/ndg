// Tools page: troubleshooting (reload / restart) and, in builds that carry them, a clearly marked DEBUG group.
// Its cards come from the build (NdgSlot "tools" and "debug"; tooling/modules/MODULES.conf), so it names no module.
import QtQuick 2.3

NdgActionPage {
    id: pg
    Flickable { id: fl; x: 0; y: 0; width: pg.width; height: pg.height - 26; contentWidth: pg.width; contentHeight: col.y + col.height + 12; clip: true
                flickableDirection: Flickable.VerticalFlick; boundsBehavior: Flickable.StopAtBounds
    Text { x: 0; y: 0; text: "Tools"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { id: subT; x: 104; y: 12; text: "troubleshooting · RAM-only"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    Text { x: subT.x + subT.width + 24; y: 14; width: pg.cw - x; elide: Text.ElideRight; color: "#9FE0A0"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: pg.hub ? pg.hub.tapMsg : "" }
    Column {
        id: col; x: 0; y: 52; width: pg.cw; spacing: 10
        Text { color: "#5BD17A"; opacity: 0.8; font.family: "HKMC_FONT_B"; font.pixelSize: 14; font.letterSpacing: 2; text: "TROUBLESHOOTING" }
        NdgSlot { slot: "tools" }
        Item { width: 1; height: 8; visible: !dbgSlot.empty }
        Row { visible: !dbgSlot.empty; spacing: 12
            Text { color: "#D9A441"; font.family: "HKMC_FONT_B"; font.pixelSize: 14; font.letterSpacing: 2; text: "DEBUG" }
            Text { color: "#8A7A55"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "developer tools · this build only" } }
        NdgSlot { id: dbgSlot; slot: "debug" }
    }
    }   // Flickable
    NdgScrollHint { flick: fl }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
