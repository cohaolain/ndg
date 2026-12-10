// Gauge: needle + ticks from min..max kW (240 deg sweep). Regen ticks green, high-power ticks amber.
// Readouts: value (big), peak and regen (session extremes, kept by the page). Canvas only, repaints on change.
import QtQuick 2.3
import "NdgText.js" as NT

Item {
    id: g
    property real value: 0
    property real min: -100
    property real max: 160
    property real peak: 0
    property real regen: 0
    property string unit: "kW"
    property string src: ""
    property string foot: ""          // non-empty = replaces the "peak · regen" line under the value
    onValueChanged: cv.requestPaint()
    Canvas {
        id: cv
        anchors.fill: parent
        onPaint: {
            var c = getContext("2d"); c.reset()
            var cx = width / 2, cy = height * 0.56, r = Math.min(width / 2, height * 0.56) - 14
            var a0 = Math.PI * 0.833, sweep = Math.PI * 1.333
            function ang(v) { return a0 + (Math.max(g.min, Math.min(g.max, v)) - g.min) / (g.max - g.min) * sweep }
            for (var v = g.min; v <= g.max + 0.1; v += 10) {
                var a = ang(v), major = (v % 50 === 0)
                var r1 = r - (major ? 22 : 13)
                c.strokeStyle = v < 0 ? "#4CBF68" : (v > 100 ? "#E8A23A" : "#7C8087")
                c.lineWidth = major ? 4 : 3
                c.beginPath(); c.moveTo(cx + Math.cos(a) * r1, cy + Math.sin(a) * r1); c.lineTo(cx + Math.cos(a) * r, cy + Math.sin(a) * r); c.stroke()
            }
            var an = ang(g.value)
            c.strokeStyle = "#F4F5F6"; c.lineWidth = 4
            c.beginPath(); c.moveTo(cx, cy); c.lineTo(cx + Math.cos(an) * (r - 6), cy + Math.sin(an) * (r - 6)); c.stroke()
            c.fillStyle = "#F4F5F6"; c.beginPath(); c.arc(cx, cy, 7, 0, 2 * Math.PI); c.fill()
        }
    }
    Text { x: 0; y: cv.height * 0.56 - 10; text: g.min; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
    Text { anchors.right: parent.right; y: cv.height * 0.56 - 10; text: g.max; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
    Column {
        anchors.horizontalCenter: parent.horizontalCenter; y: parent.height * 0.62
        Text { anchors.horizontalCenter: parent.horizontalCenter; text: g.value.toFixed(1) + " " + g.unit
               color: g.value < 0 ? "#6FD98A" : "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 38 }
        Text { anchors.horizontalCenter: parent.horizontalCenter; text: g.foot !== "" ? g.foot : ("peak " + g.peak.toFixed(0) + " kW  ·  regen " + g.regen.toFixed(0) + " kW")
               color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 17 }
        Text { anchors.horizontalCenter: parent.horizontalCenter; text: NT.dbg(g) ? g.src : NT.clean(g.src); color: "#565B62"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
    }
}
