// ActionPill: a pill button that taps a runner script (pgRef.hub.tap(f)) and shows a spinner while that script runs.
// pgRef = the page; it must provide has(f), isRunning(f), runOf(f) and hub (see NdgActionPage.qml). Dimmed when the script
// is not on the stick.
import QtQuick 2.3

Rectangle {
    id: ap
    property string text: ""
    property string f: ""
    property var pgRef: null
    property string st: pgRef ? pgRef.runOf(f) : ""
    property bool can: pgRef ? (pgRef.has(f) && !pgRef.isRunning(f)) : false
    width: 140; height: 48; radius: 24
    color: apMa.pressed ? "#3A3D44" : "#2B2D33"; border.color: st === "running" ? "#D9A441" : "#43464D"; border.width: 1
    opacity: can || st === "running" ? 1 : 0.4
    Text { anchors.centerIn: parent; visible: ap.st !== "running"; text: ap.text; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    // spinner while the script runs. Timer-stepped, not RotationAnimation: in the VM the animation driver never
    // advanced (frame stayed frozen); a Timer property change always repaints.
    Item { id: spin; anchors.centerIn: parent; width: 28; height: 28; visible: ap.st === "running"
        property int step: 0
        rotation: step * 30
        Rectangle { width: 28; height: 28; radius: 14; color: "transparent"; border.color: "#3A3D44"; border.width: 4 }
        Rectangle { width: 8; height: 8; radius: 4; color: "#D9A441"; x: 10; y: 0 }
        Timer { interval: 80; repeat: true; running: spin.visible; onTriggered: spin.step = (spin.step + 1) % 12 } }
    MouseArea { id: apMa; anchors.fill: parent; onClicked: if (ap.can && ap.pgRef && ap.pgRef.hub) ap.pgRef.hub.tap(ap.f) }
}
