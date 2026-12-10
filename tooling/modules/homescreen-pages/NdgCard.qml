// Card: rounded dark panel with a small grey title (top-left), optional muted note and an optional action pill.
// Children go into the body (x 18, y 46). Shared by all hub pages. Plain QtQuick 2.3, no effects.
import QtQuick 2.3
import "NdgText.js" as NT

Rectangle {
    id: card
    property string title: ""
    property string note: ""          // small muted text right of the title (e.g. source)
    property string action: ""        // action pill text (top-right); empty = none
    property bool accent: false       // green outline (active / selected)
    property string help: ""          // non-empty = neutral "i" chip at the top-right of the header; tap shows this text
    signal actionClicked()
    property bool dbg: NT.dbg(card)                  // build flag debug_labels (via the page's hub): off = plain-language labels
    default property alias content: body.data
    radius: 12
    color: "#1B1C20"
    border.color: accent ? "#3E8E55" : "#2A2C31"
    border.width: accent ? 2 : 1
    Text { id: tt; x: 18; y: 12; text: card.title; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
    Text { anchors.left: tt.right; anchors.leftMargin: 12; anchors.baseline: tt.baseline; text: card.dbg ? card.note : NT.clean(card.note)
           width: Math.max(0, card.width - tt.width - 12 - 18 - (card.help !== "" || card.action !== "" ? 60 : 18)); elide: Text.ElideRight
           color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 15 }
    NdgProv { visible: card.help !== "" && card.action === ""; glyph: "i"; user: true; info: card.title + ":  " + card.help
              anchors.right: parent.right; anchors.rightMargin: 16; y: 12 }
    Rectangle {
        visible: card.action !== ""
        anchors.right: parent.right; anchors.rightMargin: 12; y: 8
        height: 34; width: at.width + 32; radius: 17
        color: ama.pressed ? "#3A3D44" : "#2B2D33"; border.color: "#43464D"; border.width: 1
        Text { id: at; anchors.centerIn: parent; text: card.action; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
        MouseArea { id: ama; anchors.fill: parent; onClicked: card.actionClicked() }
    }
    Item { id: body; x: 18; y: 46; width: card.width - 36; height: card.height - 56 }
}
