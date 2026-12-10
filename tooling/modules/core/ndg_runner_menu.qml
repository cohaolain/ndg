// NDG payload runner menu — Inster 260128, AppSetup (Qt 5.4.1).
// VALIDATED in the live inster-ax VM: renders inside the vendor Settings UI.
// The root MUST be the vendor's Q_BoderMain (a plain Item/Rectangle is silently rejected by
// AppSetup's screen stack). Content goes as children BELOW y~180 to clear the title bar.
// Reached by bind-mounting over Screen_AppSettingFG.qml + firing QML_Handler.qmlSendEvtKey(523)
// from a tappable row injected into the General detail screen (see payload.sh MENU_TRY).
//
// Lists *.sh in the USB payloads folder (Qt.labs.folderlistmodel — imports DO load here), runs
// the tapped one by READING /tmp/.ndg_tap/<script> (ndg_runner.sh watches its atime), and shows
// running/done+rc read back from /tmp/.ndg_ui.json via XMLHttpRequest(file://).
// SECURITY: tapping a row runs that .sh as root — keep the USB payloads folder curated.
// __NDG_PAYURL__ is rewritten by payload.sh to the real USB payloads path at stage time.

import QtQuick 2.0
import Qt.labs.folderlistmodel 2.1
import "components"
import "components/common"
import HMIEVENTS 1.0

Q_BoderMain {
    id: ndgRoot
    x: ConstantModel.X_COORDINATE_DEFAULT
    y: ConstantModel.Y_COORDINATE_DEFAULT
    width: ConstantModel.SCREEN_WIDTH
    height: ConstantModel.SCREEN_HEIGHT

    property string payUrl: "__NDG_PAYURL__"      // rewritten to file:///mnt/.../payloads
    property string status: "idle"
    property string pending: ""     // tapped but the daemon hasn't reported it yet
    property string err: "" // shown on screen: a failed tap must NOT look like "idle" (on-car)

    // TAP = read /tmp/.ndg_tap/<script> (async XHR). The runner sees the atime move. AppSetup writes nothing.
    function run(script){
        var x = new XMLHttpRequest()
        x.onreadystatechange = function(){
            if (x.readyState === XMLHttpRequest.DONE) {
                if (x.responseText.indexOf("tap") === 0) { ndgRoot.pending = script; ndgRoot.err = "" }
                else ndgRoot.err = "no tap file for " + script + " (runner not set up?)"
            }
        }
        try { x.open("GET","file:///tmp/.ndg_tap/" + script, true); x.send() } catch(e){ err = "tap failed: " + e }
    }
    function readRun(){
        // MUST be ASYNC — Qt QML's XMLHttpRequest throws "Synchronous ... not supported" on open(...,false).
        var x = new XMLHttpRequest()
        x.onreadystatechange = function(){
            if (x.readyState === XMLHttpRequest.DONE) {
                try {
                    var d = JSON.parse(x.responseText)
                    if (d && d.RUN) {
                        if (ndgRoot.pending !== "" && d.RUN.indexOf(ndgRoot.pending) >= 0) ndgRoot.pending = ""
                        ndgRoot.status = ndgRoot.pending !== "" ? ("sent " + ndgRoot.pending + ", waiting for runner...") : d.RUN
                    }
                } catch(e){ if (ndgRoot.pending !== "") ndgRoot.status = "sent " + ndgRoot.pending + ", no runner reply" }
            }
        }
        try { x.open("GET","file:///tmp/.ndg_ui.json", true); x.send() } catch(e){}
    }
    Timer { interval: 1000; running: true; repeat: true; onTriggered: ndgRoot.readRun() }

    Rectangle { anchors.fill: parent; color: "#0B0B0D" }
    Text { id: hdr; x: 80; y: 182; width: ndgRoot.width-160; elide: Text.ElideRight; color: ndgRoot.err !== "" ? "#FF6B6B" : "#7CF08A"; font.pixelSize: 30
           text: "NDG Payloads — " + (ndgRoot.err !== "" ? ndgRoot.err : ndgRoot.status) }
    // Built-in entry: the live power panel lives in the e-manual slot (EVT_GOTO_SETUP_EMANUAL 487, bound by payload.sh)
    Rectangle {
        id: pwr; x: 80; y: 236; width: ndgRoot.width-160; height: 64; radius: 6; color: pma.pressed ? "#1E3A1E" : "#12361B"
        border.color: "#7CF08A"; border.width: 1
        Text { x: 18; y: 6; color: "#7CF08A"; font.pixelSize: 26; text: "Live power: Settings grid > NDG tile > Battery / Power" }
        Text { x: 18; y: 38; color: "#9FD8A8"; font.pixelSize: 18; text: "Real kW, battery, climate + charge info live there (this Settings app cannot see them)" }
        Text { anchors.verticalCenter: parent.verticalCenter; anchors.right: parent.right; anchors.rightMargin: 24; color: "#7CF08A"; font.pixelSize: 22; text: "" }
        MouseArea { id: pma; anchors.fill: parent } // info only: the e-manual slot (487) does not exist on this trim (on-car)
    }
    ListView {
        id: list; x: 80; y: 310; width: ndgRoot.width-160; height: 400; clip: true; spacing: 8
        // only numbered payloads are user features; _common.sh etc. are helpers
        model: FolderListModel { folder: ndgRoot.payUrl; nameFilters: ["[0-9]*.sh"]; showDirs: false; sortField: FolderListModel.Name }
        delegate: Rectangle {
            id: row; width: list.width; height: hidden ? 0 : 72; visible: !hidden; color: ma.pressed ? "#2A2A2E" : "#17171F"; radius: 6
            property bool hidden: false      // "# MENU-HIDE: 1" = driven from the NDG hub pages, not listed here
            property string title: fileName
            property string desc: ""
            // read the payload's "# MENU-TITLE:" / "# MENU-DESC:" header lines (async XHR, read-only)
            Component.onCompleted: {
                var x = new XMLHttpRequest()
                x.onreadystatechange = function(){
                    if (x.readyState === XMLHttpRequest.DONE) {
                        var ls = x.responseText.split("\n")
                        for (var i = 0; i < ls.length && i < 12; i++) {
                            if (ls[i].indexOf("# MENU-TITLE:") === 0) row.title = ls[i].substring(13).trim()
                            if (ls[i].indexOf("# MENU-DESC:") === 0) row.desc = ls[i].substring(12).trim()
                            if (ls[i].indexOf("# MENU-HIDE: 1") === 0) row.hidden = true
                        }
                    }
                }
                try { x.open("GET", ndgRoot.payUrl + "/" + fileName, true); x.send() } catch(e){}
            }
            Text { x: 18; y: 6; width: parent.width-160; elide: Text.ElideRight; color: "#EEEEEE"; font.pixelSize: 26; text: row.title }
            Text { x: 18; y: 40; width: parent.width-160; elide: Text.ElideRight; color: "#A0A0A8"; font.pixelSize: 18; text: row.desc }
            Text { anchors.verticalCenter: parent.verticalCenter; anchors.right: parent.right; anchors.rightMargin: 24; color: "#7CF08A"; font.pixelSize: 22; text: "RUN >" }
            MouseArea { id: ma; anchors.fill: parent; onClicked: ndgRoot.run(fileName) }
        }
    }
}
