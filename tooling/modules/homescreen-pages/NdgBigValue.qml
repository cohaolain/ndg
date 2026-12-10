// BigValue: large headline number + unit, a muted secondary line and a tiny source line (provenance).
// prov = true adds the small amber "?" marker = provisional decode (scale/meaning not yet confirmed on the car).
import QtQuick 2.3
import "NdgText.js" as NT

Item {
    id: bv
    property string value: "--"
    property string unit: ""
    property string sub: ""
    property string src: ""
    property bool prov: false
    property bool dbg: NT.dbg(bv)
    property int size: 72
    property color color: "#F4F5F6"
    width: Math.max(row.width, subT.width, srcT.width)
    height: srcT.y + srcT.height
    Row {
        id: row; spacing: 8
        Text { id: vT; text: bv.value; color: bv.color; font.family: "HKMC_FONT_B"; font.pixelSize: bv.size }
        Text { anchors.baseline: vT.baseline; text: bv.unit; color: "#C3C7CC"; font.family: "HKMC_FONT_R"; font.pixelSize: Math.round(bv.size * 0.42) }
        NdgProv { anchors.verticalCenter: vT.verticalCenter; visible: bv.prov }
    }
    Text { id: subT; y: row.height; text: bv.dbg ? bv.sub : NT.clean(bv.sub); visible: text !== ""; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 22 }
    Text { id: srcT; y: subT.y + (subT.visible ? subT.height + 2 : 0); text: bv.dbg ? bv.src : NT.clean(bv.src); color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
}
