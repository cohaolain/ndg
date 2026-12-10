// NDG live power panel — Inster 260128, AppSetup (Qt 5.4.1).
// Root is the vendor Q_BoderMain (same contract validated for the menu) so AppSetup's
// screen stack accepts it; content sits BELOW y~180 to clear the title bar.
// Reads /tmp/.ndg_ui.json (written by ndg_runner.sh) via XMLHttpRequest(file://) — Qt 5.4 allows
// local XHR reads by default. Shows live kW/HP/SoC + a Tesla-style power-vs-time graph.
// Uses OUR OWN MICOM data via the daemon — NOT the vendor ElectricityUseWidget.
// Reversible: delete file + bind-mount; nothing persists. Reach it by bind-mounting over a
// reachable screen slot and navigating via qmlSendEvtKey (see payload.sh MENU_TRY).

import QtQuick 2.0
import "components"
import "components/common"
import HMIEVENTS 1.0

Q_BoderMain {
    id: ndg
    x: ConstantModel.X_COORDINATE_DEFAULT
    y: ConstantModel.Y_COORDINATE_DEFAULT
    width: ConstantModel.SCREEN_WIDTH
    height: ConstantModel.SCREEN_HEIGHT
    property real soc: 0; property real kw: 0; property real hp: 0; property real dte: 0
    property var hist: []

    function refresh() {
        // MUST be ASYNC — Qt QML's XMLHttpRequest throws "Synchronous ... not supported" on open(...,false).
        var x = new XMLHttpRequest();
        x.onreadystatechange = function(){
            if (x.readyState === XMLHttpRequest.DONE) {
                try { var d = JSON.parse(x.responseText); if (!d) return
                      soc = d.SoC||0; kw = d.kW||0; hp = d.HP||0; dte = d.DTE||0; hist = d.HIST||[]
                      graph.requestPaint() } catch(e) {}
            }
        };
        try { x.open("GET", "file:///tmp/.ndg_ui.json", true); x.send() } catch(e) {}
    }
    Timer { interval: 1000; running: true; repeat: true; onTriggered: ndg.refresh() }
    Component.onCompleted: refresh()

    Rectangle { anchors.fill: parent; color: "#0B0B0D" }
    Column {
        x: 80; y: 182; spacing: 10
        Text { color: "#FFFFFF"; font.pixelSize: 34; text: "Power " + ndg.kw.toFixed(1) + " kW  (" + ndg.hp.toFixed(0) + " hp)" }
        Text { color: "#9FE0A0"; font.pixelSize: 22; text: "SoC " + ndg.soc.toFixed(0) + "%   Range " + ndg.dte.toFixed(0) + " km" }
    }
    Canvas {
        id: graph; x: 80; y: 260; width: ndg.width - 160; height: 380
        property real pmax: 120; property real pmin: -48
        onPaint: {
            var ctx = getContext("2d"); ctx.reset()
            var W = width, H = height, n = ndg.hist.length
            ctx.fillStyle = "#0B0B0D"; ctx.fillRect(0,0,W,H)
            function y(v){ return H - (v - pmin)/(pmax - pmin)*H }
            ctx.strokeStyle = "#333"; ctx.beginPath(); ctx.moveTo(0,y(0)); ctx.lineTo(W,y(0)); ctx.stroke()
            if (n < 2) return
            var dx = W/(n-1)
            for (var pass=0; pass<2; pass++) {
                ctx.beginPath(); ctx.moveTo(0,y(0))
                for (var i=0;i<n;i++){ var v=ndg.hist[i]; v=(pass===0)?Math.max(0,v):Math.min(0,v); ctx.lineTo(i*dx,y(v)) }
                ctx.lineTo((n-1)*dx,y(0)); ctx.closePath()
                ctx.fillStyle=(pass===0)?"rgba(80,200,120,0.35)":"rgba(80,150,230,0.35)"; ctx.fill()
            }
            ctx.beginPath()
            for (var j=0;j<n;j++){ var px=j*dx, py=y(ndg.hist[j]); if(j===0)ctx.moveTo(px,py); else ctx.lineTo(px,py) }
            ctx.strokeStyle="#7CF08A"; ctx.lineWidth=2; ctx.stroke()
        }
    }
}
