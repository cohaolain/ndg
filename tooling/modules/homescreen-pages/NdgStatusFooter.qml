// StatusFooter: one muted line of daemon / source state at the bottom of a page.
import QtQuick 2.3
import "NdgText.js" as NT

Text {
    id: sf
    property string msg: ""
    visible: NT.dbg(sf)                              // runner / source state: debug builds only
    text: msg
    width: parent ? parent.width : 800
    elide: Text.ElideRight
    color: "#5F646B"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
}
