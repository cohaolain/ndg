// NDG Settings card (module hub): untested features on THIS car (setting TRY_UNTESTED; tiers from /tmp/.ndg_support.json,
// written by payloads/_support.sh from MODULES.conf `support =`). Off = untested pages sit behind a warning and their
// scripts refuse; on = they run, including the Inster's CAN transmit on another 2D-CAN car. 3D-CAN cars never transmit
// (CANService checks the car itself).
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property var sup: hub && hub.sup ? hub.sup : null
    function listOf(tr) { var o = []; if (cc.sup && cc.sup.t) for (var k in cc.sup.t) if (cc.sup.t[k] === tr) o.push(k); return o }
    property var untested: listOf("try")
    property var locked: listOf("no")
    property var theory: listOf("theory")
    width: pg ? pg.cw : 1000; height: cc.theory.length ? 230 : 170; title: "Untested features"; note: cc.sup ? ("this car: " + cc.sup.name) : "car not identified yet"
    help: "NDG is tested on the Hyundai Inster. On other Gen5W cars some features have never been tried: they are shown with an \"untested\" tag and open behind a warning. Switch this on to let them run. Everything stays RAM-only. On a car with the same 2D CAN layout as the Inster, this also lets the Inster's CAN messages (cluster guidance, preconditioning) be sent: untested, every frame logged to the stick. Cars with a 3D CAN layout (Ioniq 5/6, EV6) never send them. We have no EV model or charge curve for other cars: Maps and the Battery page use the Inster's."
    Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Allow untested features on this car" }
    NdgToggle { x: parent.width - 86; y: -8; on: cc.pg ? cc.pg.setting("TRY_UNTESTED", 0) === 1 : false
                onToggled: if (cc.pg) cc.pg.pick("TRY_UNTESTED", on ? 0 : 1) }
    Text { x: 0; y: 46; width: parent.width - 20; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
           text: !cc.sup ? "No support information yet (it is written at plug)."
                 : (cc.untested.length ? "Untested here: " + cc.untested.join(", ") + "." : "Nothing is untested on this car.")
                   + (cc.theory.length ? "  Theory only: " + cc.theory.join(", ") + "." : "")
                   + (cc.locked.length ? "  Locked: " + cc.locked.join(", ") + "." : "") }
    Text { visible: cc.theory.length > 0; x: 0; y: 112; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21
           text: "Also allow theoretical 3D-CAN messages (never tried)" }
    NdgToggle { visible: cc.theory.length > 0; x: parent.width - 86; y: 104; on: cc.pg ? cc.pg.setting("TRY_3D_CAN", 0) === 1 : false
                onToggled: if (cc.pg) cc.pg.pick("TRY_3D_CAN", on ? 0 : 1) }
}
