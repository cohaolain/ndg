// Tweaks page: true system tweaks, grouped (Startup, System). Its cards come from the build (NdgSlot "tweaks-startup",
// "tweaks-system"; tooling/modules/MODULES.conf), so the page names no module. NDG's own preferences live on NdgSettings.
import QtQuick 2.3

NdgActionPage {
    id: pg
    Flickable { id: fl; x: 0; y: 0; width: pg.width; height: pg.height - 26; contentWidth: pg.width; contentHeight: col.y + col.height + 12; clip: true
                flickableDirection: Flickable.VerticalFlick; boundsBehavior: Flickable.StopAtBounds
    Text { id: ttl; x: 0; y: 0; text: "Tweaks"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { id: subT; x: ttl.width + 18; y: 12; text: "small changes to how the car behaves · saved on the stick"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    Text { x: subT.x + subT.width + 24; y: 14; width: pg.cw - x; elide: Text.ElideRight; color: "#9FE0A0"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: pg.hub ? pg.hub.tapMsg : "" }
    Column {
        id: col; x: 0; y: 52; width: pg.cw; spacing: 10
        Repeater {
            model: [ { s: "tweaks-startup", t: "STARTUP" }, { s: "tweaks-system", t: "SYSTEM" } ]
            Column { width: pg.cw; spacing: 10; visible: !sl.empty
                Text { color: "#5BD17A"; opacity: 0.8; font.family: "HKMC_FONT_B"; font.pixelSize: 14; font.letterSpacing: 2; text: modelData.t }
                NdgSlot { id: sl; slot: modelData.s }
                Item { width: 1; height: 6 } }
        }
        Text { visible: pg.hub && pg.hub.cards("tweaks-startup").length + pg.hub.cards("tweaks-system").length === 0
               color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; text: "No tweaks in this build." }
    }
    }   // Flickable
    NdgScrollHint { flick: fl }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
