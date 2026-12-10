// TabRow: pill tabs. tabs = ["A","B",...]; current = index; picked(i) on tap.
import QtQuick 2.3

Row {
    id: tr
    property var tabs: []
    property int current: 0
    property int pillW: 150
    signal picked(int i)
    spacing: 10
    Repeater {
        model: tr.tabs
        Rectangle {
            width: Math.max(tr.pillW, tl.width + 40); height: 44; radius: 22
            color: tr.current === index ? "#2F3238" : (tma.pressed ? "#26282D" : "#1B1C20")
            border.color: tr.current === index ? "#C9CDD2" : "#33363C"; border.width: tr.current === index ? 2 : 1
            Text { id: tl; anchors.centerIn: parent; text: modelData; color: tr.current === index ? "#FFFFFF" : "#B5BAC0"
                   font.family: tr.current === index ? "HKMC_FONT_B" : "HKMC_FONT_R"; font.pixelSize: 20 }
            MouseArea { id: tma; anchors.fill: parent; onClicked: tr.picked(index) }
        }
    }
}
