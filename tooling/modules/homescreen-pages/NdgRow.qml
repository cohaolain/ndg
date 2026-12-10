// Row: label left, value right; optional tiny source tag under the label, a provisional "?" chip (prov) or a neutral
// "i" details chip (detail = raw/technical text shown on tap). Never overflows: the label keeps its natural width
// unless the value needs the room, and the value elides ("…") at whatever is left (long raw status text
// ran out of the AA page's cards).
import QtQuick 2.3
import "NdgText.js" as NT

Item {
    id: r
    property string label: ""
    property string value: "--"
    property string src: ""
    property bool prov: false
    property string tip: ""             // prov chip text (default: label + source + "not confirmed")
    property string detail: ""          // non-empty = "i" chip with this text (raw status behind a human value)
    property color valueColor: "#F0F1F2"
    property int vsize: 24
    property bool dbg: NT.dbg(r)                     // build flag debug_labels: off = no source line, no raw "i" chip
    property string srcShown: dbg ? src : NT.clean(src)
    property bool showDetail: detail !== "" && NT.raw(r)
    property real chipW: (prov || showDetail) ? 30 : 0
    width: parent ? parent.width : 400
    height: srcShown !== "" ? 46 : 36
    Text { id: lT; y: 2; text: r.label; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20; elide: Text.ElideRight
           width: Math.max(0, Math.min(implicitWidth, r.width - Math.min(vT.implicitWidth, r.width * 0.5) - r.chipW - 16)) }
    Text { y: lT.height + 1; text: r.srcShown; visible: r.srcShown !== ""; color: "#565B62"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
           width: Math.max(0, r.width - (r.vsize > 20 ? vRow.width : 0) - 12); elide: Text.ElideRight }
    Row {
        id: vRow
        anchors.right: parent.right; y: 0; spacing: 8
        NdgProv { visible: r.chipW > 0; anchors.verticalCenter: vT.verticalCenter; glyph: r.prov ? "?" : "i"
                  info: r.prov ? (r.label + (r.srcShown !== "" ? "  (" + r.srcShown + ")" : "") + ":  " + (r.tip !== "" ? r.tip : "provisional - the decode is inferred from the frame layout and not yet confirmed against the car."))
                               : (r.label + ":  " + r.detail) }
        Text { id: vT; text: r.value; color: r.valueColor; font.family: "HKMC_FONT_B"; font.pixelSize: r.vsize; elide: Text.ElideRight
               width: Math.max(0, Math.min(implicitWidth, r.width - lT.width - r.chipW - 16)) }
    }
}
