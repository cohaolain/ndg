// BarMeter: horizontal bar 0..max with an optional target marker (e.g. SoC with the charge target).
import QtQuick 2.3

Item {
    id: bm
    property real value: NaN
    property real max: 100
    property real target: NaN
    property color fill: "#5BD17A"
    height: 12
    Rectangle { anchors.fill: parent; radius: height / 2; color: "#2A2C31" }
    Rectangle {
        visible: !isNaN(bm.value)
        width: isNaN(bm.value) ? 0 : Math.max(height, Math.min(1, Math.max(0, bm.value / bm.max)) * bm.width)
        height: parent.height; radius: height / 2; color: bm.fill
    }
    Rectangle {
        visible: !isNaN(bm.target)
        x: Math.min(1, Math.max(0, bm.target / bm.max)) * bm.width - 2; y: -5
        width: 4; height: bm.height + 10; radius: 2; color: "#F4F5F6"
    }
}
