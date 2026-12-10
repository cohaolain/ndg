// NDG Settings card (core/hub): developer tools in one switch (setting DEBUG_TOOLS). The modules marked `debug = 1` in
// MODULES.conf (CAN TX test, Telemetry + recon, Wi-Fi/SSH, screen capture, packet capture, the split-screen kW widget) ship in
// the build; their pages appear at once, their plug-time parts run from the next plug. SSH also needs SSH_AUTO=1.
import QtQuick 2.3

NdgCard {
    id: cc
    property var pg: null
    property var hub: null
    property bool on: cc.pg ? cc.pg.setting("DEBUG_TOOLS", 0) === 1 : false
    width: pg ? pg.cw : 1000; height: cc.on ? 270 : 150; title: "Developer tools"; note: cc.on ? "on · pages shown now, plug-time parts from the next plug" : "off"
    help: "One switch for everything meant for development: the CAN transmit test page, the Telemetry page and full recon, Wi-Fi + SSH, screen recording, packet capture and the split-screen power graph. Off: their pages are hidden and nothing of theirs starts at plug. SSH additionally needs \"Start SSH at plug\" and your own ndg-private.conf on the stick."
    Text { x: 0; y: 0; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21; text: "Show developer tools" }
    NdgToggle { x: parent.width - 86; y: -8; on: cc.on; onToggled: if (cc.pg) cc.pg.pick("DEBUG_TOOLS", on ? 0 : 1) }
    Text { x: 0; y: 46; width: parent.width - 20; elide: Text.ElideRight; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
           text: (cc.hub && cc.hub.bj && cc.hub.bj.dbgmods) ? "Includes: " + cc.hub.bj.dbgmods.join(", ") : "" }
    Text { visible: cc.on; x: 0; y: 92; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21
           text: "Start SSH at plug (home Wi-Fi from ndg-private.conf)" }
    NdgToggle { visible: cc.on; x: parent.width - 86; y: 84; on: cc.pg ? cc.pg.setting("SSH_AUTO", 0) === 1 : false
                onToggled: if (cc.pg) cc.pg.pick("SSH_AUTO", on ? 0 : 1) }
    Text { visible: cc.on; x: 0; y: 128; width: parent.width - 20; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
           text: "Off by default. Takes effect at the next plug." }
    Text { visible: cc.on; x: 0; y: 162; width: parent.width - 100; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 21
           text: "Record CAN at plug (recordings/can/<time>/)" }
    NdgToggle { visible: cc.on; x: parent.width - 86; y: 154; on: cc.pg ? cc.pg.setting("CAN_RECORD", 0) === 1 : false
                onToggled: if (cc.pg) cc.pg.pick("CAN_RECORD", on ? 0 : 1) }
    Text { visible: cc.on; x: 0; y: 198; width: parent.width - 20; elide: Text.ElideRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 15
           text: "~50 MB per hour. Or start one now: CAN Explorer › Recording." }
}
