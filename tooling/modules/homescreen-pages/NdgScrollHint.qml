// ScrollHint: makes a vertical Flickable look scrollable. Put it NEXT TO the Flickable (same parent, declared after it)
// with flick: <the Flickable>. Shows a scrollbar on the right edge, a fade at the top/bottom edge that has more content,
// and a "More below" pill (tap = scroll down most of a screen). Invisible when everything fits. Touches pass through
// except on the pill.
import QtQuick 2.3

Item {
    id: sh
    property Item flick: null
    property color bg: "#0B0B0D"            // hub page background
    property string moreText: "More below"
    property real ch: flick ? flick.contentHeight : 0
    property real vh: flick ? flick.height : 0
    property real cy: flick ? flick.contentY : 0
    property bool can: ch > vh + 4
    property bool more: can && cy + vh < ch - 4
    property bool less: can && cy > 4
    x: flick ? flick.x : 0; y: flick ? flick.y : 0; width: flick ? flick.width : 0; height: vh
    visible: can
    // scrollbar (inside the right edge)
    Rectangle { x: sh.width - 7; y: 2; width: 6; height: sh.height - 4; radius: 3; color: "#1C1E23" }
    Rectangle { x: sh.width - 7; width: 6; radius: 3; color: sh.flick && sh.flick.moving ? "#B5BAC0" : "#6B7077"
                height: Math.max(48, (sh.height - 4) * sh.vh / Math.max(1, sh.ch))
                y: 2 + (sh.height - 4 - height) * Math.max(0, Math.min(1, sh.cy / Math.max(1, sh.ch - sh.vh))) }
    // edge fades
    Rectangle { visible: sh.less; width: sh.width - 12; height: 28
                gradient: Gradient { GradientStop { position: 0; color: sh.bg } GradientStop { position: 1; color: "#000B0B0D" } } }
    Rectangle { visible: sh.more; y: sh.height - 64; width: sh.width - 12; height: 64
                gradient: Gradient { GradientStop { position: 0; color: "#000B0B0D" } GradientStop { position: 0.75; color: sh.bg } GradientStop { position: 1; color: sh.bg } } }
    NumberAnimation { id: an; target: sh.flick; property: "contentY"; duration: 250; easing.type: Easing.OutCubic }
    Rectangle {
        visible: sh.more; anchors.horizontalCenter: parent.horizontalCenter; y: sh.height - 40; height: 36; radius: 18
        width: mt.width + 62; color: mMa.pressed ? "#3A3D44" : "#2B2D33"; border.color: "#5C6168"; border.width: 1
        Text { id: mt; x: 20; anchors.verticalCenter: parent.verticalCenter; text: sh.moreText; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
        // down chevron drawn with two bars (the car font has no ▾ glyph)
        Item { x: mt.x + mt.width + 10; y: 13; width: 14; height: 10
            Rectangle { x: 0; y: 3; width: 9; height: 2; radius: 1; color: "#E6E8EA"; rotation: 40 }
            Rectangle { x: 5; y: 3; width: 9; height: 2; radius: 1; color: "#E6E8EA"; rotation: -40 } }
        MouseArea { id: mMa; anchors.fill: parent; anchors.margins: -8
                    onClicked: { an.stop(); an.from = sh.cy; an.to = Math.min(sh.ch - sh.vh, sh.cy + sh.vh * 0.8); an.start() } }
    }
}
