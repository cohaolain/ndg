.pragma library
// NdgText.js: helpers shared by the hub components (debug_labels, tooling/builds/builds.conf).
// clean(s): the user-facing version of a label for builds WITHOUT debug labels. Drops every " · "-separated part (and
// every "(...)" group) that carries technical detail: CAN ids "0x5F5", "CAN1"/"can0", byte/bit positions "B6", "B0B1",
// "byte4", message/signal names "CLU11", "WHL_SPD11", "SAS_Angle", file paths, raw scales "x0.5" / "×40 W".
var TECH = /\b[a-z]+[A-Z][a-zA-Z]+\b|0x[0-9A-Fa-f]{2,}|\b[Cc][Aa][Nn] ?[0-9]\b|\b[Bb]yte ?[0-9]|\bbits? ?[0-9]|\bB[0-9]{1,2}(?:B[0-9]{1,2})?\b|\b[A-Z][A-Z]+_?[A-Z]*[0-9]{2}\b|\b[A-Za-z]+_[A-Za-z_]+\b|\/tmp\/|\/app\/|\.log\b|\.json\b|\.sh\b|[x×] ?[0-9]+(?:\.[0-9]+)? ?(?:W\b|$)|\braw\b|\bD-Bus\b|\bdbus\b|opendbc|ndg_|\bvendor decode\b/
function isTech(p) { return TECH.test(p) }
function clean(s) {
    if (s === undefined || s === null) return ""
    var t = String(s)
    t = t.replace(/\s*\(([^()]*)\)/g, function(m, inner) { return isTech(inner) ? "" : m })
    var parts = t.split(" · "), out = []
    for (var i = 0; i < parts.length; i++) { var p = parts[i].trim(); if (p !== "" && !isTech(p)) out.push(p) }
    return out.join(" · ")
}
// hubOf(item): walk up the parent chain to the page / card file (it has a "hub" property) or the hub itself ("isNdgHub").
function hubOf(item) {
    for (var p = item; p; p = p.parent) {
        if (p.isNdgHub === true) return p
        if (p.hub !== undefined) return p.hub
    }
    return null
}
// dbg(item): show CAN ids / sources / raw status here? = the hub's debug (setting UI_SHOW_CAN_IDS, default = the build's
// debug_labels; always on for technical pages). No hub found (yet) = true.
function dbg(item) { var h = hubOf(item); return !h || h.debug !== false }
// raw(item): may raw-status "i" chips exist? = labels on, or a build with debug_labels=1.
function raw(item) { var h = hubOf(item); return !h || h.debug !== false || h.buildDebug !== false }
