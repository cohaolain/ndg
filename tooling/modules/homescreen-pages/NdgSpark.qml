// Sparkline: small line chart of an array of numbers (auto-scaled), with min/max labels.
import QtQuick 2.3

Item {
    id: sp
    property var values: []
    property color line: "#5BD17A"
    onValuesChanged: cv.requestPaint()
    Rectangle { anchors.fill: parent; radius: 8; color: "#141518" }
    Canvas {
        id: cv; anchors.fill: parent; anchors.margins: 8
        onPaint: {
            var c = getContext("2d"); c.reset()
            var v = sp.values, n = v.length; if (n < 2) return
            var lo = 1e30, hi = -1e30
            for (var i = 0; i < n; i++) { if (v[i] === null || isNaN(v[i])) continue; lo = Math.min(lo, v[i]); hi = Math.max(hi, v[i]) }
            if (lo > hi) return
            if (hi - lo < 1e-9) { hi += 1; lo -= 1 }
            var W = width, H = height
            c.strokeStyle = sp.line; c.lineWidth = 2; c.beginPath(); var st = false
            for (var j = 0; j < n; j++) {
                if (v[j] === null || isNaN(v[j])) { st = false; continue }
                var x = j / (n - 1) * W, y = H - (v[j] - lo) / (hi - lo) * H
                if (!st) { c.moveTo(x, y); st = true } else c.lineTo(x, y)
            }
            c.stroke()
            c.fillStyle = "#6B7077"; c.font = "13px sans-serif"
            c.fillText(String(Math.round(hi * 1000) / 1000), 2, 12); c.fillText(String(Math.round(lo * 1000) / 1000), 2, H - 2)
        }
    }
}
