// Toggle: on/off switch look. Display-only unless the page handles toggled() (actions go through the tap channel).
import QtQuick 2.3

Rectangle {
    id: tg
    property bool on: false
    property bool busy: false
    signal toggled()
    width: 84; height: 44; radius: 22
    color: on ? "#2E7D3E" : "#3A3D43"
    border.color: on ? "#4CAF62" : "#50545B"; border.width: 1
    opacity: busy ? 0.6 : 1
    Rectangle { width: 36; height: 36; radius: 18; y: 4; x: tg.on ? tg.width - 40 : 4; color: "#F2F2F2" }
    MouseArea { anchors.fill: parent; onClicked: tg.toggled() }
}
