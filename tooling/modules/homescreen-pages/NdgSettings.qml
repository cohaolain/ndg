// NDG Settings page: NDG's own preferences (labels now; later defaults/units). Cards come from the build (NdgSlot
// "settings"; tooling/modules/MODULES.conf). Saved on the stick (ndg-settings.conf) like every other choice.
import QtQuick 2.3

NdgActionPage {
    id: pg
    Flickable { id: fl; x: 0; y: 0; width: pg.width; height: pg.height - 26; contentWidth: pg.width; contentHeight: col.y + col.height + 12; clip: true
                flickableDirection: Flickable.VerticalFlick; boundsBehavior: Flickable.StopAtBounds
    Text { x: 0; y: 0; text: "NDG Settings"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { id: subT; x: 230; y: 12; text: "how these pages look · saved on the stick"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    Column {
        id: col; x: 0; y: 52; width: pg.cw; spacing: 10
        NdgSlot { id: sl; slot: "settings" }
        Text { visible: sl.empty; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "No settings in this build." }
    }
    }   // Flickable
    NdgScrollHint { flick: fl }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
