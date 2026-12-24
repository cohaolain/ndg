// Android Auto page card (slot "aa"): the EV range + charging model for Google Maps. Loaded by NdgSlot with pg + hub.
import QtQuick 2.3

Item {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 400
    height: (pg ? pg.ch : 280) + sizeH      // = the card's own height (was pg.ch: the slot placed the next card over its bottom)
    property string evStatus: ""
    property int evSent: 0
    property string capSrc: ""              // the shim's own log: "capacity N Wh (source)", "charging curve SENT / NOT sent"
    property int curveSent: -1
    property int capWh: 0                   // the shim's "capacity N Wh" (BMS, cars.json entry or fallback)
    property string curveName: ""           // "charging curve SENT: <car name> (...)"
    property string carName: ""             // "car data: <car name> (why matched)"
    property string varName: ""             // "variant: <variant name> [status, verified] (why)" or "variant: none (why); ..."
    property string varWhy: ""
    property string varTag: ""              // "tested, verified" / "estimate, unverified"
    property bool inster: !(cc.hub && cc.hub.sup && cc.hub.sup.class && cc.hub.sup.class !== "inster")
    // ---- battery size (stick setting AA_EV_CAP_WH: 0 = Auto, else Wh) ----
    property int capSet: (cc.pg && cc.pg.set && cc.pg.set.AA_EV_CAP_WH !== undefined) ? cc.pg.set.AA_EV_CAP_WH : 0
    property real bmsWh: cc.hub ? cc.hub.num("CAPWH") : NaN
    property bool fromCar: cc.capSet === 0 && !isNaN(cc.bmsWh)              // Auto, and the car told us: nothing to decide
    property int sizeUser: -1                                               // -1 = not toggled: open only when it needs a look
    property bool sizeOpen: cc.sizeUser >= 0 ? cc.sizeUser === 1 : (!cc.fromCar && cc.capSet === 0)
    property int useWh: cc.capSet > 0 ? cc.capSet : (!isNaN(cc.bmsWh) ? Math.round(cc.bmsWh) : (cc.capWh > 0 ? cc.capWh : (cc.inster ? 49000 : 0)))
    property string autoText: !isNaN(cc.bmsWh) ? "the car reports " + cc.kwh(cc.bmsWh) + " kWh (battery management, CAN)"
                            : (cc.inster ? "49 kWh, the Inster default (not read from this car yet)"
                            : "not read from this car: NDG's default for it, else a 49 kWh estimate")
    function kwh(wh) { return wh > 0 ? (Math.round(wh / 100) / 10).toFixed(1).replace(/\.0$/, "") : "--" }
    // named sizes, this car's first (hub.sup.car = car type code, e.g. AX / CV1 / NE)
    property var sizes: {
        var all = [ { w: 42000, n: "Inster Standard", c: "AX" }, { w: 49000, n: "Inster Long Range", c: "AX" },
                    { w: 58000, n: "EV6 / Ioniq 5 Standard", c: "CV NE" }, { w: 63000, n: "Ioniq 5 Standard (2024)", c: "NE" },
                    { w: 72600, n: "Ioniq 5 Long Range (early, 72.6)", c: "NE" }, { w: 74000, n: "EV6 Long Range (early)", c: "CV" }, { w: 77400, n: "EV6 / Ioniq 5 / 6 Long Range", c: "CV NE CE" },
                    { w: 84000, n: "Ioniq 5 / EV6 Long Range (2024)", c: "NE CV" }, { w: 53000, n: "Ioniq 6 Standard", c: "CE" },
                    { w: 39200, n: "Kona / Niro (first gen) 39", c: "OS DE" }, { w: 64000, n: "Kona / Niro 64", c: "OS DE SG2" },
                    { w: 48400, n: "Kona (second gen) Standard", c: "SX2" }, { w: 64800, n: "Kona (second gen) Long Range", c: "SX2" } ]
        var car = (cc.hub && cc.hub.sup && cc.hub.sup.car) ? String(cc.hub.sup.car) : ""
        var mine = function (x) { return car !== "" && x.c.split(" ").some(function (k) { return car.indexOf(k) === 0 }) }
        return all.filter(mine).concat(all.filter(function (x) { return !mine(x) }))
    }
    property real sizeH: 62 + (cc.sizeOpen ? 84 + 22 + Math.ceil(cc.sizes.length / 2) * 52 : 0)
    function refreshEv() {
        if (!cc.pg) return
        cc.pg.readFile("/tmp/ev_aa_model.log", function(t) {
            if (t === "") { cc.evStatus = ""; return }
            var n = t.split("ENERGY MODEL SENT").length - 1; cc.evSent = n
            var m = t.match(/capacity \d+ Wh \(([^)]*)\)/g); if (m) { var lm = m[m.length - 1]; cc.capSrc = lm.replace(/^capacity \d+ Wh \(/, "").replace(/\)$/, ""); cc.capWh = parseInt(lm.replace(/^capacity /, ""), 10) || 0 }
            var c = t.lastIndexOf("charging curve SENT"), d = t.lastIndexOf("charging curve NOT sent"); if (c >= 0 || d >= 0) cc.curveSent = c > d ? 1 : 0
            if (c >= 0 && c > d) { var cl = t.substring(c + 21, t.indexOf("\n", c) < 0 ? t.length : t.indexOf("\n", c)); cc.curveName = cl.replace(/ \(.*$/, "") }
            var vi = t.lastIndexOf("variant: "); if (vi >= 0) { var vl = t.substring(vi + 9, t.indexOf("\n", vi) < 0 ? t.length : t.indexOf("\n", vi))
                var vb = vl.indexOf(" ["), ve = vl.indexOf("] (")
                if (vl.indexOf("none (") === 0) { cc.varName = "none"; cc.varTag = ""; cc.varWhy = vl.substring(6, vl.indexOf("); ") < 0 ? vl.length - 1 : vl.indexOf("); ")) }
                else if (vb > 0 && ve > vb) { cc.varName = vl.substring(0, vb); cc.varTag = vl.substring(vb + 2, ve); cc.varWhy = vl.substring(ve + 3, vl.length - 1) }
                else { cc.varName = vl; cc.varTag = ""; cc.varWhy = "" } }
            var k = t.lastIndexOf("car data: "); if (k >= 0) { var kl = t.substring(k + 10, t.indexOf("\n", k) < 0 ? t.length : t.indexOf("\n", k)); cc.carName = kl.replace(/ \(.*$/, "") }
            cc.evStatus = n > 0 ? "Sending to Maps"
                        : (t.indexOf("PHONE REQUESTED") >= 0 ? "Phone asked for it, sending"
                        : (t.indexOf("ARMED") >= 0 ? "Ready for the next phone connection"
                        : (t.indexOf("LOADED") >= 0 ? "Loaded" : "")))
        })
    }
    // the shim's reason, in plain words: "48999 Wh from car BMS via CAN is in its 45500..53000 Wh band" -> "battery 49.0 kWh (car's BMS) fits 45.5-53 kWh"
    function whyText(w) {
        var m = w.match(/^(\d+) Wh from (.*) is in its (\d+)\.\.(\d+) Wh band$/)
        if (m) return "battery " + (parseInt(m[1], 10) / 1000).toFixed(1) + " kWh (" + (m[2] === "EV_AA_CAPACITY_WH" ? "your setting" : "car's BMS") + ") fits " + (parseInt(m[3], 10) / 1000) + "-" + (parseInt(m[4], 10) / 1000) + " kWh"
        m = w.match(/^(\d+) Wh from (.*) is in no variant's band/)
        if (m) return "battery " + (parseInt(m[1], 10) / 1000).toFixed(1) + " kWh (" + (m[2] === "EV_AA_CAPACITY_WH" ? "your setting" : "car's BMS") + ") fits no known variant: no curve"
        if (w.indexOf("no battery size known: the default") === 0) return "battery size not read from the car: the default variant (set it below if wrong)"
        return w
    }
    Timer { interval: 6000; running: true; repeat: true; triggeredOnStart: true; onTriggered: cc.refreshEv() }
    // ---------------- EV model ----------------
    NdgCard {
        width: cc.pg ? cc.pg.cw : 400; height: cc.height; title: "EV range in Google Maps"; note: "battery + charging model"
        accent: cc.evSent > 0
        help: "Sends Google Maps an energy model of the car (sensor 23): current charge, battery size and, where we have one, the charging curve, so Maps can plan charging stops and show arrival charge. The battery size comes from your setting, else the car's own battery-management message when it can be read, else NDG's car data (ev-model/cars.json). The size picks the variant (for example Inster 42 or 49 kWh): each has its own curve, weight and motor. Variant shows which one and why; unverified = from published specs, not checked on a car. A size no variant fits gets no curve, and Maps shows the charge time as unknown. Curves can be added or fixed by a pull request with a published source (ev-model README). It is offered when the phone connects."
        Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Send battery + charging model to Maps" }
        NdgToggle { x: parent.width - 86; y: -8; on: cc.pg.set.AA_EV_MODEL === 1; onToggled: cc.pg.pick("AA_EV_MODEL", on ? 0 : 1) }
        Column { x: 0; y: 52; width: parent.width; spacing: 0
            NdgRow { label: "Status"; vsize: 20; valueColor: cc.evSent > 0 ? "#5BD17A" : "#F0F1F2"
                     value: cc.pg.set.AA_EV_MODEL === 1 ? (cc.evStatus !== "" ? cc.evStatus : "Starts with the next phone connection") : "Off"
                     detail: cc.evSent > 0 ? (cc.evSent + " updates sent this session") : "" }
            NdgRow { label: "Battery"; vsize: 20
                     value: (cc.hub && !isNaN(cc.hub.num("SoC")) ? cc.hub.num("SoC").toFixed(1) + " %" : "--") + " of " + (cc.capWh > 0 ? (cc.capWh / 1000).toFixed(1) : (cc.hub && !isNaN(cc.hub.num("CAPWH")) ? (cc.hub.num("CAPWH") / 1000).toFixed(1) : "49.0")) + " kWh"
                     src: "SoC from CAN (cluster value) · size: " + (cc.capSrc !== "" ? (cc.capSrc === "EV_AA_CAPACITY_WH" ? "your setting (below)" : cc.capSrc) : (cc.hub && !isNaN(cc.hub.num("CAPWH")) ? "car BMS via CAN" : "the Inster's 49 kWh (not read from this car)")) + (cc.carName !== "" ? " · car data: " + cc.carName : "") }
            NdgRow { label: "Variant"; vsize: 20; visible: cc.varName !== ""
                     value: cc.varName === "none" ? "none matches this battery" : cc.varName
                     valueColor: cc.varName === "none" ? "#D9A441" : (cc.varTag.indexOf("unverified") >= 0 ? "#E8C46A" : "#F0F1F2")
                     src: (cc.varTag !== "" ? cc.varTag + " · " : "") + cc.whyText(cc.varWhy) }
            NdgRow { label: "Charging curve"; vsize: 20
                     value: (cc.curveSent === 0 || (cc.curveSent < 0 && !cc.inster)) ? "not sent: none known for this car" : (cc.curveName !== "" ? cc.curveName : "EVKX Inster LR · 80 kW peak")
                     valueColor: (cc.curveSent === 0 || (cc.curveSent < 0 && !cc.inster)) ? "#D9A441" : "#F0F1F2"
                     src: (cc.curveSent === 1 || (cc.curveSent < 0 && cc.inster)) ? (cc.curveName === "" || cc.curveName.indexOf("Inster Long Range") >= 0 ? "10→80 % 31 min (DC) · 10.5 kW AC · 9 charger tables" : "from cars.json · 9 charger tables") : "Maps shows the charge time as unknown" } }
        // ---- battery size: one line, expands to the choices (collapsed when the car reports its own size) ----
        Item { x: 0; y: cc.pg.ch - 56; width: parent.width; height: cc.sizeH - 8
            Rectangle { x: 0; y: 0; width: parent.width; height: 1; color: "#2E3036" }
            Text { x: 0; y: 12; text: "Battery size"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
            Text { x: 150; y: 8; width: parent.width - 150 - 130; elide: Text.ElideRight; color: "#F0F1F2"; font.family: "HKMC_FONT_R"; font.pixelSize: 20
                   text: cc.kwh(cc.useWh) + " kWh" + (cc.capSet === 0 ? "  · Auto" : "  · your choice") }
            Text { x: 150; y: 34; width: parent.width - 150 - 130; elide: Text.ElideRight; font.family: "HKMC_FONT_R"; font.pixelSize: 14
                   color: cc.fromCar ? "#5BD17A" : (cc.capSet > 0 ? "#8A8F96" : "#D9A441")
                   text: cc.fromCar ? "read from the car" : (cc.capSet > 0 ? "set by you · Auto goes back to the car's value" : "⚠ not read from the car: please check") }
            Rectangle { anchors.right: parent.right; y: 6; width: 120; height: 42; radius: 12; color: "#2B2D33"; border.color: "#43464D"
                Text { anchors.centerIn: parent; text: cc.sizeOpen ? "Hide" : "Change"; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 17 }   // no ▴ / ▾: the car font lacks them (drawn as a box)
                MouseArea { anchors.fill: parent; onClicked: cc.sizeUser = cc.sizeOpen ? 0 : 1 } }
            Rectangle { visible: cc.sizeOpen; x: 0; y: 62; width: parent.width; height: 72; radius: 12
                color: cc.pg ? cc.pg.chip(cc.capSet === 0) : "#2B2D33"; border.color: cc.capSet === 0 ? "#4CAF62" : "#43464D"
                Text { x: 14; y: 10; text: "Auto (recommended)"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 19 }
                Text { x: 14; y: 40; width: parent.width - 28; elide: Text.ElideRight; text: "uses " + cc.autoText
                       color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
                MouseArea { anchors.fill: parent; onClicked: if (cc.pg) cc.pg.pick("AA_EV_CAP_WH", 0) } }
            Text { visible: cc.sizeOpen; x: 0; y: 142; text: "Or pick your car's battery (usable capacity):"; color: "#8A8F96"
                   font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
            Grid { visible: cc.sizeOpen; x: 0; y: 166; columns: 2; spacing: 8
                Repeater { model: cc.sizes
                    Rectangle { width: (cc.pg.cw - 36 - 8) / 2; height: 44; radius: 12
                        color: cc.pg ? cc.pg.chip(cc.capSet === modelData.w) : "#2B2D33"; border.color: cc.capSet === modelData.w ? "#4CAF62" : "#43464D"
                        Text { x: 12; anchors.verticalCenter: parent.verticalCenter; width: parent.width - 24; elide: Text.ElideRight
                               color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 16; text: cc.kwh(modelData.w) + " kWh · " + modelData.n }
                        MouseArea { anchors.fill: parent; onClicked: if (cc.pg) cc.pg.pick("AA_EV_CAP_WH", modelData.w) } } } }
        }
    }

}
