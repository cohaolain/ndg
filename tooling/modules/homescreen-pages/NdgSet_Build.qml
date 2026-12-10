// NDG Settings card (core/hub): which NDG build runs from this stick. A stick can carry several (root + NDG-<id>/ folders,
// tooling/deploy-to-stick.sh --both); <root>/ndg-switch.conf picks one at plug. Tap 47 = switch to the other build from
// the NEXT plug / start (nothing changes now). State: /tmp/.ndg_builds.json {"here","next","builds":[{"id","name","ver"}]}.
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property var b: ({})
    function nm(id) { var l = cc.b.builds || []; for (var i = 0; i < l.length; i++) if (l[i].id === id) return l[i].name + (l[i].ver ? " · " + l[i].ver : ""); return id || "?" }
    property int n: (cc.b.builds || []).length
    property string st: cc.pg ? cc.pg.runOf("core.switch-build") : ""
    Timer { interval: 2000; running: cc.visible; repeat: true; triggeredOnStart: true
        onTriggered: if (cc.pg) cc.pg.readTo("/tmp/.ndg_builds.json", function(t) { try { var j = JSON.parse(t); if (j && j.builds) cc.b = j } catch (e) {} }) }
    visible: cc.n > 1                          // only on a stick that carries more than one build (deploy-to-stick.sh --both)
    width: pg ? pg.cw : 1000; height: cc.n > 1 ? 170 : 0; title: "Build on this stick"; note: cc.n > 1 ? "switch takes effect at the next plug" : ""
    help: "A stick can carry more than one NDG build, for example the full one and the release one. This picks which one runs the next time the stick is plugged in or the car starts. Each build keeps its own settings and results folder. Unplug and plug the stick back in to switch now."
    Text { x: 0; y: 0; width: parent.width - 420; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21
           text: "Running now: " + cc.nm(cc.b.here) }
    Text { x: 0; y: 36; width: parent.width - 420; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 18
           color: cc.b.next && cc.b.next !== cc.b.here ? "#D9A441" : "#8A8F96"
           text: cc.n < 2 ? "Only this build is on the stick." : ("Next plug: " + cc.nm(cc.b.next) + (cc.b.next !== cc.b.here ? "  (unplug and plug the stick back in)" : "")) }
    Text { x: 0; y: 72; width: parent.width - 20; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
           text: cc.n > 1 ? "On the stick: " + (cc.b.builds || []).map(function(x) { return x.name }).join(", ") : "" }
    Rectangle {
        visible: cc.n > 1; x: parent.width - 400; y: -6; width: 390; height: 54; radius: 27
        color: swMa.pressed ? "#3A3D44" : "#2B2D33"; border.color: cc.st === "running" ? "#D9A441" : "#5BD17A"; border.width: 2
        Text { anchors.centerIn: parent; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 20
               text: { var l = cc.b.builds || [], nx = cc.b.next, o = ""; for (var i = 0; i < l.length; i++) if (l[i].id !== nx) { o = l[i].name; break } return "Switch to " + o + " next plug" } }
        MouseArea { id: swMa; anchors.fill: parent; onClicked: if (cc.pg) cc.pg.tap("core.switch-build") }
    }
}
