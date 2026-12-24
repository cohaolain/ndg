// Info page: what the hub can see (vendor model availability + daemon feeds). Read-only.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    function yes(b) { return b ? "ok" : "missing" }
    function f(k, dflt) { return (hub && hub.d && hub.d[k] !== undefined && hub.d[k] !== null) ? String(hub.d[k]) : dflt }
    NdgCanData { id: cd; interval: 2000 }
    Text { x: 0; y: 0; text: "Info"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 90; y: 12; text: "what this hub can see"; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    NdgCard {
        x: 0; y: 52; width: 760; height: 262; title: "Vendor models (AppHomeScreen)"
        Column { x: 0; y: 0; width: parent.width; spacing: 2
            Repeater {
                model: [ ["AppPHEVModel", typeof AppPHEVModel !== "undefined"], ["appClimateModel", typeof appClimateModel !== "undefined"],
                         ["AppNModeModel", typeof AppNModeModel !== "undefined"], ["AppHomeModel", typeof AppHomeModel !== "undefined"] ]
                NdgRow { label: modelData[0]; value: pg.yes(modelData[1]); valueColor: modelData[1] ? "#5BD17A" : "#8A8F96" }
            }
        }
    }
    NdgCard {
        x: 772; y: 52; width: pg.width - 772; height: 262; title: "Our feeds (tmpfs)"
        Column { x: 0; y: 0; width: parent.width; spacing: 2
            NdgRow { label: pg.hub && pg.hub.debug ? "Runner (/tmp/.ndg_ui.json)" : "Runner"; value: (hub && hub.d && hub.d.RUN !== undefined) ? pg.f("RUN", "") : "no data"; vsize: 20 }
            NdgRow { label: "CAN decode"; value: pg.f("CAN", "0") === "1" ? "live · family " + pg.f("CANFAM", "?") : "no data"; vsize: 20 }
            NdgRow { label: "CAN frames seen"; value: cd.ok ? (cd.all.NB[0] + " + " + cd.all.NB[1] + " IDs") : "no data"; vsize: 20 }
            NdgRow { visible: !!(pg.hub && pg.hub.debug); label: "Session bus / SoC source"; value: pg.f("SRC", "--"); vsize: 18 }
            NdgRow { label: "Head-unit uptime"; value: Math.floor(Number(pg.f("UPT", "0")) / 60) + " min"; vsize: 20 }
        }
    }
    // this stick's build (/tmp/.ndg_build.json via the hub; written by payload.sh at plug)
    property var bj: (hub && hub.bj) ? hub.bj : null
    property var sup: (hub && hub.sup) ? hub.sup : null
    NdgCard {
        x: 0; y: 326; width: 760; height: 262; title: "This stick"
        Column { x: 0; y: 0; width: parent.width; spacing: 2
            NdgRow { label: "Build"; value: pg.bj ? ((pg.bj.missing > 0 ? "UPDATE INCOMPLETE (" + pg.bj.missing + " files missing): install again · " : "") + (pg.bj.name || "?") + (pg.bj.ver ? " · " + pg.bj.ver : "") + (pg.bj.built ? " · built " + pg.bj.built : "")) : "unknown (older stick)"; vsize: 20 }
            NdgRow { label: "Car"; value: pg.sup ? (pg.sup.name + (pg.sup.car ? " (" + pg.sup.car + ")" : "") + " · " + (pg.sup.class === "inster" ? "tested" : (pg.sup.class === "unknown" ? "not identified: untested" : "untested: see NDG Settings"))) : (!pg.bj ? "--" : (pg.bj.car || "type unknown")); vsize: 20 }
            NdgRow { label: "Head-unit software"; value: pg.sup && pg.sup.fw ? pg.sup.fw + (pg.sup.fwok === 1 ? " · recommended" : (pg.sup.fwok === 2 ? (pg.sup.fwt === "try" ? " · community-tested: " : " · expected: ") + (pg.sup.fwn || "") : " · not a validated build: the in-app patches switch themselves off")) : "--"; valueColor: pg.sup && (pg.sup.fwok === 0 || pg.sup.fwt === "try") ? "#D9A441" : "#E6E8EA"; vsize: 18 }
        }
        Text { x: 0; y: 124; width: parent.width; wrapMode: Text.WordWrap; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
               text: pg.bj && pg.bj.features ? ("Modules: " + pg.bj.features.join(", ")) : "" }
    }
    NdgCard {
        x: 772; y: 326; width: pg.width - 772; height: 262; title: "About"
        Text { x: 0; y: 0; width: parent.width; wrapMode: Text.WordWrap; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
               text: "RAM-only: switch the car off and on without the USB stick and the head unit is stock again. Pulling the stick only stops logging (and CAN transmit); \"Revert features\" stops the rest. The hub only reads; buttons run scripts from a RAM copy of the stick made at plug-in. Values marked ? are provisional decodes." + (pg.hub && pg.hub.debug ? " Each value shows its source (CAN0 = M-CAN gateway frames, CAN1 = I-CAN mirror)." : " NDG Settings › Labels shows where each value comes from.") }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: pg.hub ? pg.hub.status() : "" }
}
