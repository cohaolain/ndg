// Slot: the cards of one page slot, in build order. Which cards exist = ndg_nav.json "cards" (generated per build from
// tooling/modules/MODULES.conf; hub.cards(slot)), so a page never names a module's card itself: a build without that
// module simply has no such file and no entry. Each card file gets `pg` (its page) and `hub`. Usage: NdgSlot { slot: "x" }
import QtQuick 2.3

Column {
    id: sl
    property string slot: ""
    // the page = the nearest ancestor with `hub` and `cw` (found by walking up; do NOT write `pg: pg` on an NdgSlot:
    // inside the slot that name is the slot's own property, a self-binding)
    property var pg: { for (var p = sl.parent; p; p = p.parent) if (p.hub !== undefined && p.cw !== undefined) return p; return null }
    property var hub: pg ? pg.hub : null
    property bool empty: rep.count === 0
    spacing: 10
    Repeater {
        id: rep
        model: sl.hub ? sl.hub.cards(sl.slot) : []
        Loader {
            source: modelData            // same pattern as the hub's page Loader (proven on the car); props set on load
            onLoaded: { item.pg = sl.pg; item.hub = sl.hub }
            onStatusChanged: if (status === Loader.Error) console.log("NDG: card " + modelData + " failed to load")
        }
    }
}
