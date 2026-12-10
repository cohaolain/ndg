// Tweaks card (module startup-confirm): press the start-up safety notice's Confirm automatically (setting STARTUP_CONFIRM).
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    width: pg ? pg.cw : 1000; height: 150; title: "Startup notice"; note: "applies from the next start with the stick in"
    help: "The 'obey traffic laws' notice after each start. The car enables its Confirm after a wait; pressing it selects the driver profile and tells the other apps to continue. With this on, the notice's own button is pressed the moment the car enables it (same as your finger, incl. the car's own checks). Nothing else changes; with the stick out the notice is back to normal. It has to be in place before the notice first appears, so it only works when the stick is in at start-up."
    Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Press the safety notice's Confirm automatically" }
    NdgToggle { x: parent.width - 86; y: -8; on: cc.pg ? cc.pg.setting("STARTUP_CONFIRM", 1) === 1 : false; onToggled: if (cc.pg) cc.pg.pick("STARTUP_CONFIRM", on ? 0 : 1) }
    Text { x: 0; y: 46; width: parent.width - 100; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
           text: "Same as pressing it yourself once the car allows it. Stick out = normal notice." }
}
