// Info chip. glyph "?" (default) = amber provisional-decode marker: use next to any value whose scale/meaning is inferred.
// glyph "i" = neutral details chip: holds the raw/technical text behind a human status line (debug builds only, unless
// user: true = a plain-language help text, e.g. a card's help).
// Tap it: the hub shows `info` (the hub's showTip, found through the parent chain).
import QtQuick 2.3
import "NdgText.js" as NT

Rectangle {
    id: pv
    property string info: ""
    property string glyph: "?"
    property bool amber: glyph === "?"
    property bool user: false
    property bool dbg: NT.dbg(pv)
    property bool hidden: glyph === "i" && !user && !NT.raw(pv)   // raw-status chips: debug-label builds or the Tweaks setting
    scale: hidden ? 0 : 1
    enabled: !hidden
    width: 22; height: 22; radius: 11
    color: amber ? (pvMa.pressed ? "#5A4618" : "#3A2E12") : (pvMa.pressed ? "#2E3B4C" : "#1C2430")
    border.color: amber ? "#D9A441" : "#6F8FB5"; border.width: 1
    Text { anchors.centerIn: parent; text: pv.glyph; color: pv.amber ? "#E8B04A" : "#A9C4E4"; font.family: "HKMC_FONT_B"; font.pixelSize: 15 }
    function tip() {
        var t = pv.info !== "" ? (pv.dbg ? pv.info : NT.clean(pv.info)) : "Provisional value: the decode is inferred (layout fits the bytes) but has not been confirmed against the car yet."
        var p = pv.parent; while (p && typeof p.showTip !== "function") p = p.parent
        if (p) p.showTip(t)
    }
    MouseArea { id: pvMa; anchors.fill: parent; anchors.margins: -14; onClicked: pv.tip() }   // generous touch target
}
