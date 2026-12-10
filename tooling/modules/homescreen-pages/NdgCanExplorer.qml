// CAN Explorer: every ID on every CAN bus (can0/can1/can2...) from ndg_canrx (receive-only), with candidate labels from the
// compiled-in DB (vendor 2D/3D decoders, TmsRemoteApp names, opendbc INFERRED, Fidel10, ours) and decoded candidate values.
// Tabs: List / Detail / Recording / Sources. Recording (a developer tool: DEBUG_TOOLS=1 + CAN_RECORD=1 at plug, or Start here) -> recordings/can/<ts>/can_all.log;
// the Recording tab shows its status and Pause/Resume for this plug only (taps 41/40). Source switch = taps 42/43.
// Nothing here transmits. 0x515-0x517 (VIN-like ASCII) are shown as raw hex only.
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    property int tab: 0
    property string busF: "both"        // both (= all buses) | 0 | 1 | 2 | 3
    property string sortBy: "id"        // id | rate | changed
    property string q: ""               // search: hex ID part or label text; "!conflict" = conflicts only
    property bool keypad: false
    property string selKey: ""
    property int selSig: -1
    property var selHist: []
    property var order: []
    property int nTick: 0

    NdgCanData { id: cd; active: true; onUpdated: pg.refresh() }

    // ---------- list model maintenance (in-place updates keep the scroll position) ----------
    ListModel { id: lm }
    function keyOf(r) { return r[0] + ":" + r[1] }
    function match(r) {
        if (busF !== "both" && String(r[0]) !== busF) return false
        if (q === "") return true
        if (q === "!conflict") return r[11] === 1
        var Q = q.toUpperCase()
        return r[1].indexOf(Q) >= 0 || String(r[9]).toLowerCase().indexOf(q.toLowerCase()) >= 0
    }
    function resort() {
        var a = []
        for (var i = 0; i < cd.rows.length; i++) if (match(cd.rows[i])) a.push(cd.rows[i])
        a.sort(function(x, y) {
            if (sortBy === "rate") return y[4] - x[4] || (parseInt(x[1], 16) - parseInt(y[1], 16))
            if (sortBy === "changed") { var lx = x[8] < 0 ? 1e12 : x[8], ly = y[8] < 0 ? 1e12 : y[8]; return lx - ly }
            return (parseInt(x[1], 16) - parseInt(y[1], 16)) || (x[0] - y[0])   // by ID first (buses interleaved), then bus
        })
        var o = []; for (var j = 0; j < a.length; j++) o.push(keyOf(a[j])); order = o
    }
    function refresh() {
        nTick++
        var byKey = {}; for (var i = 0; i < cd.rows.length; i++) byKey[keyOf(cd.rows[i])] = cd.rows[i]
        var known = 0; for (var k = 0; k < order.length; k++) if (byKey[order[k]]) known++
        var nMatch = 0; for (var m = 0; m < cd.rows.length; m++) if (match(cd.rows[m])) nMatch++
        if (order.length === 0 || known !== order.length || nMatch !== order.length || (sortBy !== "id" && nTick % 4 === 0)) resort()
        var same = (lm.count === order.length)
        if (same) for (var c = 0; c < order.length; c++) if (lm.get(c).key !== order[c]) { same = false; break }
        var cy = lv.contentY
        if (!same) lm.clear()
        for (var n = 0; n < order.length; n++) {
            var r = byKey[order[n]]; if (!r) continue
            var o = { key: order[n], bus: r[0], cid: r[1], rate: r[4], age: r[5], hex: r[6], mask: r[7], label: r[9], conf: r[10], cf: r[11], cnt: r[3], dec: decSummary(order[n], r) }
            if (same) lm.set(n, o); else lm.append(o)
        }
        if (!same) lv.contentY = Math.min(cy, Math.max(0, lv.contentHeight - lv.height))
        // detail sparkline history
        if (selKey !== "" && selSig >= 0) {
            var rr = byKey[selKey], v = rr ? rr[12][selSig] : null
            var h = selHist.slice(); h.push(v === null || v === undefined ? NaN : Number(v)); if (h.length > 120) h.shift(); selHist = h
        }
    }
    onBusFChanged: { order = []; refresh() }
    onSortByChanged: { order = []; refresh() }
    onQChanged: { order = []; refresh() }

    // short "attempted decode" for the list: first decoded candidate values ("name value unit", "?" = provisional)
    function decSummary(key, r) {
        var e = cd.db ? cd.db[key] : null
        if (!e || !e.s || !e.s.length || !r[12]) return ""
        var out = []
        for (var i = 0; i < e.s.length && out.length < 2; i++) {
            var v = r[12][i]; if (v === null || v === undefined) continue
            var nm = String(e.s[i][0]); nm = nm.replace(/^(CR_|CF_|signal_?)/, ""); if (nm.length > 14) nm = nm.substring(0, 14)
            out.push(nm + " " + (Math.round(Number(v) * 100) / 100) + (e.s[i][1] ? e.s[i][1] : "") + (e.s[i][2] === 1 ? "?" : ""))
        }
        return out.join(" · ")
    }
    function confColor(c) { return c === "H" ? "#4CAF62" : (c === "M" ? "#D9A441" : "#6B7077") }
    // buses present (NB = IDs per bus, can0..can3)
    function busesTxt() {
        var nb = cd.all.NB || [], o = []
        for (var i = 0; i < nb.length; i++) if (nb[i] > 0 || i < 2) o.push("can" + i + " " + nb[i] + " IDs")
        return o.join(" · ")
    }
    property var busModel: { var m = [["both", "All"], ["0", "can0"], ["1", "can1"]]; var nb = (cd.all && cd.all.NB) ? cd.all.NB : []
                             for (var i = 2; i < nb.length; i++) if (nb[i] > 0) m.push([String(i), "can" + i]); return m }
    function busBg(b) { return ["#1E2E40", "#2E2440", "#203A2A", "#3A2E1C"][b] || "#2B2D33" }
    function busFg(b) { return ["#8EC1F0", "#C3A6F0", "#8FE0A8", "#F0C98E"][b] || "#E6E8EA" }
    function hms(s) { s = Math.max(0, Math.floor(s)); return Math.floor(s / 3600) + ":" + ("0" + Math.floor(s / 60) % 60).slice(-2) + ":" + ("0" + s % 60).slice(-2) }
    function byteAt(hex, i) { return hex.length >= 2 * i + 2 ? hex.substr(2 * i, 2) : "" }

    // ---------- header ----------
    Text { x: 0; y: 0; text: "CAN Explorer"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 0; y: 42; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
           text: cd.ok ? (pg.busesTxt() + " · receive-only" + (cd.all.REC && cd.all.REC.on ? "   ● REC" : (cd.all.REC && cd.all.REC.paused ? "   II REC paused" : ""))
                          + "   ·   car " + (cd.all.CAR ? cd.all.CAR.label : "?"))
                       : "no data from ndg_canrx (/tmp/.ndg_canall.json)" }
    NdgTabRow { x: 520; y: 4; tabs: ["List", "Detail", "Recording", "Sources"]; current: pg.tab; pillW: 140; onPicked: pg.tab = i }

    // =====================================================================================  LIST
    Item {
        id: listTab; visible: pg.tab === 0; x: 0; y: 72; width: pg.width; height: pg.height - 72
        Row {
            spacing: 8
            Repeater {
                model: pg.busModel
                Rectangle { width: 92; height: 40; radius: 20; color: pg.busF === modelData[0] ? "#2F3238" : "#1B1C20"
                    border.color: pg.busF === modelData[0] ? "#C9CDD2" : "#33363C"
                    Text { anchors.centerIn: parent; text: modelData[1]; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                    MouseArea { anchors.fill: parent; onClicked: pg.busF = modelData[0] } }
            }
            Item { width: 18; height: 1 }
            Text { anchors.verticalCenter: parent.verticalCenter; text: "sort"; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
            Repeater {
                model: [ ["id", "ID"], ["rate", "Rate"], ["changed", "Changed"] ]
                Rectangle { width: 104; height: 40; radius: 20; color: pg.sortBy === modelData[0] ? "#2F3238" : "#1B1C20"
                    border.color: pg.sortBy === modelData[0] ? "#C9CDD2" : "#33363C"
                    Text { anchors.centerIn: parent; text: modelData[1]; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                    MouseArea { anchors.fill: parent; onClicked: pg.sortBy = modelData[0] } }
            }
            Item { width: 18; height: 1 }
            Rectangle {
                width: 380; height: 40; radius: 20; color: "#141518"; border.color: pg.keypad ? "#5BD17A" : "#33363C"
                Text { x: 18; anchors.verticalCenter: parent.verticalCenter; color: pg.q === "" ? "#5C6168" : "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18
                       text: pg.q === "" ? "search ID or name…" : (pg.q === "!conflict" ? "conflicts only" : pg.q) }
                MouseArea { anchors.fill: parent; onClicked: pg.keypad = !pg.keypad }
            }
            Rectangle { visible: pg.q !== ""; width: 40; height: 40; radius: 20; color: "#2B2D33"
                Text { anchors.centerIn: parent; text: "X"; color: "#E6E8EA"; font.family: "HKMC_FONT_B"; font.pixelSize: 18 }
                MouseArea { anchors.fill: parent; onClicked: pg.q = "" } }
            Text { anchors.verticalCenter: parent.verticalCenter; text: lm.count + " shown"; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
        }
        // column header
        Row {
            y: 52; x: 12; spacing: 0
            Text { width: 62; text: "bus"; color: "#6B7077"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
            Text { width: 84; text: "ID"; color: "#6B7077"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
            Text { width: 96; text: "rate"; color: "#6B7077"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
            Text { width: 360; text: "data (changed in last 2 s highlighted)"; color: "#6B7077"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
            Text { width: 290; text: "best guess"; color: "#6B7077"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
            Text { width: 380; text: "attempted decode"; color: "#6B7077"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
            Text { text: "conf"; color: "#6B7077"; font.pixelSize: 15; font.family: "HKMC_FONT_R" }
        }
        ListView {
            id: lv
            y: 76; width: parent.width; height: parent.height - 76; clip: true; spacing: 3
            model: lm
            boundsBehavior: Flickable.StopAtBounds
            delegate: Rectangle {
                width: lv.width; height: 46; radius: 8
                color: dma.pressed ? "#26282D" : (pg.selKey === key ? "#1F3626" : "#17181C")
                Row {
                    x: 12; anchors.verticalCenter: parent.verticalCenter; spacing: 0
                    Item { width: 62; height: 30
                        Rectangle { width: 46; height: 26; radius: 6; anchors.verticalCenter: parent.verticalCenter
                            color: pg.busBg(bus)
                            Text { anchors.centerIn: parent; text: "can" + bus; color: pg.busFg(bus); font.pixelSize: 14; font.family: "HKMC_FONT_R" } } }
                    Text { width: 84; anchors.verticalCenter: parent.verticalCenter; text: "0x" + cid; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22 }
                    Text { width: 96; anchors.verticalCenter: parent.verticalCenter; text: rate.toFixed(1) + " Hz"; color: rate >= 5 ? "#C9CDD2" : "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                    Row {
                        width: 360; spacing: 4; anchors.verticalCenter: parent.verticalCenter
                        Repeater {
                            model: 8
                            Rectangle {
                                width: 40; height: 30; radius: 5
                                property bool ch: (mask >> index) & 1
                                color: ch ? "#4A3A12" : "#202227"
                                Text { anchors.centerIn: parent; text: pg.byteAt(hex, index); color: parent.ch ? "#FFD27A" : "#B5BAC0"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                            }
                        }
                    }
                    Text { width: 280; anchors.verticalCenter: parent.verticalCenter; text: label; elide: Text.ElideRight; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 19 }
                    Item { width: 10; height: 1 }
                    Text { width: 360; anchors.verticalCenter: parent.verticalCenter; text: dec === "" ? "—" : dec; elide: Text.ElideRight; color: dec === "" ? "#4E535A" : "#9FD8A8"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 }
                    Item { width: 10; height: 1 }
                    Rectangle { width: 30; height: 26; radius: 6; anchors.verticalCenter: parent.verticalCenter; color: "#202227"; border.color: pg.confColor(conf)
                        Text { anchors.centerIn: parent; text: conf; color: pg.confColor(conf); font.family: "HKMC_FONT_B"; font.pixelSize: 15 } }
                    Item { width: 8; height: 1 }
                    Rectangle { visible: cf === 1; width: 26; height: 26; radius: 13; anchors.verticalCenter: parent.verticalCenter; color: "#3A1C1C"; border.color: "#F07A6A"
                        Text { anchors.centerIn: parent; text: "!"; color: "#F07A6A"; font.family: "HKMC_FONT_B"; font.pixelSize: 16 } }
                }
                Text { anchors.right: parent.right; anchors.rightMargin: 14; anchors.verticalCenter: parent.verticalCenter
                       text: cnt; color: "#4E535A"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
                MouseArea { id: dma; anchors.fill: parent; onClicked: { pg.selKey = key; pg.selSig = -1; pg.selHist = []; pg.tab = 1 } }
            }
        }
        Text { visible: !cd.ok; y: 120; x: 20; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 22
               text: "Waiting for ndg_canrx… (it starts with the stick; the VM has no CAN traffic unless replayed)" }
        // ---- keypad for search (no on-screen keyboard in AppHomeScreen) ----
        Rectangle {
            visible: pg.keypad; z: 10
            x: 520; y: 46; width: 560; height: 256; radius: 12; color: "#1F2025"; border.color: "#43464D"
            Grid {
                x: 14; y: 14; columns: 8; spacing: 8
                Repeater {
                    model: ["0","1","2","3","4","5","6","7","8","9","A","B","C","D","E","F"]
                    Rectangle { width: 58; height: 50; radius: 8; color: kma.pressed ? "#3A3D44" : "#2B2D33"
                        Text { anchors.centerIn: parent; text: modelData; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 22 }
                        MouseArea { id: kma; anchors.fill: parent; onClicked: pg.q = (pg.q.charAt(0) === "!" ? "" : pg.q) + modelData } }
                }
            }
            Flow {
                x: 14; y: 136; width: parent.width - 28; spacing: 8
                Repeater {
                    model: ["power", "soc", "speed", "climate", "charge", "odometer", "unknown", "!conflict", "DEL", "done"]
                    Rectangle { width: ct.width + 28; height: 44; radius: 22; color: cma.pressed ? "#3A3D44" : "#26282D"; border.color: "#43464D"
                        Text { id: ct; anchors.centerIn: parent; text: modelData === "!conflict" ? "conflicts" : modelData; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                        MouseArea { id: cma; anchors.fill: parent
                            onClicked: { if (modelData === "done") pg.keypad = false
                                         else if (modelData === "DEL") pg.q = pg.q.substr(0, Math.max(0, pg.q.length - 1))
                                         else pg.q = modelData } } }
                }
            }
        }
    }

    // =====================================================================================  DETAIL
    Item {
        id: detTab; visible: pg.tab === 1; x: 0; y: 72; width: pg.width; height: pg.height - 72
        property var r: (pg.selKey !== "" && cd.rows) ? cd.row(pg.selKey) : null
        property var e: (pg.selKey !== "" && cd.db) ? cd.db[pg.selKey] : null
        property int dummy: cd.rows.length
        Text { visible: pg.selKey === ""; x: 0; y: 20; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 24; text: "Tap an ID in the List tab." }
        NdgCard {
            visible: pg.selKey !== ""
            x: 0; y: 0; width: 760; height: detTab.height - 4
            title: detTab.r ? ("can" + detTab.r[0] + " · 0x" + detTab.r[1]) : pg.selKey
            note: detTab.r ? (detTab.r[4].toFixed(1) + " Hz · " + detTab.r[3] + " frames · last " + detTab.r[5] + " ms ago") : "not seen"
            Text { x: 0; y: 0; width: parent.width; elide: Text.ElideRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 26
                   text: detTab.e ? detTab.e.g : (detTab.r ? detTab.r[9] : "") }
            Row {
                x: 0; y: 40; spacing: 6
                Repeater {
                    model: 8
                    Rectangle {
                        width: 70; height: 48; radius: 8
                        property bool ch: detTab.r ? ((detTab.r[7] >> index) & 1) : false
                        color: ch ? "#4A3A12" : "#202227"
                        Text { anchors.centerIn: parent; text: detTab.r ? pg.byteAt(detTab.r[6], index) : ""; color: parent.ch ? "#FFD27A" : "#E6E8EA"; font.family: "HKMC_FONT_B"; font.pixelSize: 24 }
                        Text { x: 4; y: 2; text: "B" + index; color: "#5C6168"; font.pixelSize: 11 }
                    }
                }
            }
            Text { x: 0; y: 96; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18
                   text: "Candidates" + (detTab.e && detTab.e.x ? "   — sources DISAGREE (conflict)" : "") }
            Flickable {
                x: 0; y: 124; width: parent.width; height: parent.height - 124; clip: true
                contentHeight: cc.height; boundsBehavior: Flickable.StopAtBounds
                Column {
                    id: cc; width: parent.width; spacing: 6
                    Repeater {
                        model: detTab.e ? detTab.e.c : []
                        Rectangle {
                            width: cc.width; height: ct2.y + ct2.height + 8; radius: 8; color: "#17181C"
                            border.color: modelData[3] === "MISMATCH" || modelData[3] === "ambiguous" ? "#7A3A34" : "#25272C"
                            Row { x: 10; y: 6; spacing: 8
                                Rectangle { height: 24; width: st.width + 16; radius: 6
                                    color: modelData[0] === "ours" ? "#1F3626" : (modelData[0].indexOf("vendor") === 0 ? "#1E2E40" : (modelData[0].indexOf("opendbc") === 0 ? "#2E2440" : "#2B2D33"))
                                    Text { id: st; anchors.centerIn: parent; text: modelData[0]; color: "#E6E8EA"; font.pixelSize: 14; font.family: "HKMC_FONT_R" } }
                                Text { text: modelData[1]; color: pg.confColor(modelData[1]); font.family: "HKMC_FONT_B"; font.pixelSize: 16 }
                                Text { visible: modelData[3] !== ""; text: modelData[3]; font.pixelSize: 15; font.family: "HKMC_FONT_B"
                                       color: modelData[3] === "fits" ? "#5BD17A" : (modelData[3] === "MISMATCH" || modelData[3] === "ambiguous" ? "#F07A6A" : "#8A8F96") }
                                Text { visible: modelData[0].indexOf("opendbc") === 0; text: "INFERRED"; color: "#C3A6F0"; font.pixelSize: 14; font.family: "HKMC_FONT_R" }
                            }
                            Text { id: cn; x: 10; y: 34; width: parent.width - 20; wrapMode: Text.Wrap; text: modelData[2]; color: "#F0F1F2"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                            Text { id: ct2; x: 10; y: cn.y + cn.height + 2; width: parent.width - 20; wrapMode: Text.Wrap; text: modelData[4]; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14 }
                        }
                    }
                }
            }
        }
        NdgCard {
            visible: pg.selKey !== ""
            x: 772; y: 0; width: pg.width - 772; height: detTab.height - 4
            title: "Decoded candidate values"; note: "tap a value for its history · ? = provisional"
            Flickable {
                x: 0; y: 0; width: parent.width; height: parent.height - 150; clip: true
                contentHeight: vc.height; boundsBehavior: Flickable.StopAtBounds
                Column {
                    id: vc; width: parent.width; spacing: 4
                    Repeater {
                        model: detTab.e ? detTab.e.s : []
                        Rectangle {
                            width: vc.width; height: 44; radius: 8
                            color: pg.selSig === index ? "#1F3626" : (vma.pressed ? "#26282D" : "#17181C")
                            property var val: (detTab.r && detTab.r[12]) ? detTab.r[12][index] : null
                            property var cand: (detTab.e && modelData[3] >= 0) ? detTab.e.c[modelData[3]] : null
                            Text { x: 10; y: 3; width: parent.width - 220; elide: Text.ElideRight; text: modelData[0]; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                            Text { x: 10; y: 25; width: parent.width - 220; elide: Text.ElideRight; color: "#5C6168"; font.family: "HKMC_FONT_R"; font.pixelSize: 13
                                   text: (parent.cand ? parent.cand[0] + " · " : "") + modelData[4] + (modelData[5] !== 1 ? " ×" + modelData[5] : "") + (modelData[6] !== 0 ? " " + (modelData[6] > 0 ? "+" : "") + modelData[6] : "") }
                            Row { anchors.right: parent.right; anchors.rightMargin: 10; anchors.verticalCenter: parent.verticalCenter; spacing: 6
                                NdgProv { visible: modelData[2] === 1; anchors.verticalCenter: parent.verticalCenter }
                                Text { text: (parent.parent.val === null || parent.parent.val === undefined) ? "invalid" : (Math.round(parent.parent.val * 1000) / 1000) + (modelData[1] !== "" ? " " + modelData[1] : "")
                                       color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 20 } }
                            MouseArea { id: vma; anchors.fill: parent; onClicked: { pg.selSig = index; pg.selHist = [] } }
                        }
                    }
                }
            }
            Text { visible: !detTab.e || detTab.e.s.length === 0; x: 0; y: 10; color: "#8A8F96"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; width: parent.width; wrapMode: Text.Wrap
                   text: "No decode formula for this ID yet (raw bytes only)." }
            Text { x: 0; y: parent.height - 142; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 16
                   text: pg.selSig >= 0 && detTab.e && detTab.e.s[pg.selSig] ? ("history: " + detTab.e.s[pg.selSig][0] + " (last 60 s)") : "history: tap a value" }
            NdgSpark { x: 0; y: parent.height - 118; width: parent.width; height: 116; values: pg.selHist }
        }
    }

    // =====================================================================================  RECORDING
    Item {
        id: recTab; visible: pg.tab === 2; x: 0; y: 72; width: pg.width; height: pg.height - 72
        property var rr: (cd.all && cd.all.REC) ? cd.all.REC : ({})
        property bool paused: rr.paused === 1
        property bool on: rr.on === 1
        property real mbh: rr.bps > 0 ? rr.bps * 3600 / 1048576 : 48 // measured after ~60 s, else the estimate
        NdgCard {
            x: 0; y: 0; width: 900; height: recTab.height - 30; title: "Recording"; note: (pg.hub && pg.hub.dbgOn) ? "developer tool · every bus · ms timestamps · to the USB stick" : "a developer tool: NDG Settings › Developer tools"; accent: recTab.on
            Row { x: 0; y: 4; spacing: 14
                Rectangle { width: 26; height: 26; radius: 13; anchors.verticalCenter: parent.verticalCenter; color: recTab.on ? "#E0483C" : (recTab.paused ? "#D9A441" : "#3A3D43") }
                Text { color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 40
                       text: recTab.on ? ("REC  " + pg.hms(recTab.rr.secs)) : recTab.paused ? ("PAUSED  " + pg.hms(recTab.rr.secs)) : (recTab.rr.active === 1 ? "not writing" : "Off") }
            }
            Column {
                x: 0; y: 62; width: parent.width; spacing: 0
                NdgRow { vsize: 21; label: "File"; value: recTab.rr.path ? String(recTab.rr.path).split("/").slice(-2).join("/") + (recTab.rr.part > 0 ? "  (+ part ." + recTab.rr.part + ")" : "") : "--" }
                NdgRow { vsize: 21; label: "Size / frames"; value: recTab.rr.bytes !== undefined ? (recTab.rr.bytes / 1048576).toFixed(2) + " MB · " + recTab.rr.frames + " frames" : "--" }
                NdgRow { vsize: 21; label: "Frames per bus"; value: recTab.rr.bf ? recTab.rr.bf.map(function(n, i) { return "can" + i + " " + n }).filter(function(t, i) { return i < 2 || recTab.rr.bf[i] > 0 }).join(" · ") : "--"
                         src: "buses listening: " + ((cd.all && cd.all.BUSES) ? cd.all.BUSES : "?") }
                NdgRow { vsize: 21; label: "Rate"; value: (recTab.rr.bps > 0 ? "" : "≈ ") + recTab.mbh.toFixed(1) + " MB/h"
                         src: recTab.rr.bps > 0 ? "measured (60 s window)" : "estimate (capture: 13 KB/s); measured after 60 s" }
                NdgRow { vsize: 21; label: "Stick free"; value: recTab.rr.free_mb > 0 ? (recTab.rr.free_mb / 1024).toFixed(1) + " GB · ~" + Math.floor(recTab.rr.free_mb / recTab.mbh) + " h" : "--" }
                NdgRow { vsize: 20; label: "Status"; value: recTab.rr.err ? recTab.rr.err : (!cd.ok ? "ndg_canrx not running" : recTab.paused ? "paused for this plug (next plug records again)" : recTab.on ? "writing · new part every 50 MB" : "recording off (CANREC=0?)")
                         valueColor: recTab.rr.err ? "#F07A6A" : recTab.paused ? "#E0B070" : "#A3D9B1" }
            }
            Row {
                x: 0; y: parent.height - 60; spacing: 14
                Rectangle { width: 300; height: 56; radius: 28; color: pma.pressed ? "#7A5A20" : (recTab.on ? "#5A4416" : "#2E7D3E")
                    visible: recTab.on || !!(pg.hub && pg.hub.dbgOn) // starting a recording = developer tools only
                    Text { anchors.centerIn: parent; text: recTab.on ? "II  Pause (this plug)" : "●  Start"; color: "#FFFFFF"; font.family: "HKMC_FONT_B"; font.pixelSize: 23 }
                    MouseArea { id: pma; anchors.fill: parent; onClicked: if (pg.hub) pg.hub.tap(recTab.on ? "can-explorer.record-stop" : "can-explorer.record-start") } }
                Text { anchors.verticalCenter: parent.verticalCenter; width: 500; elide: Text.ElideRight; color: "#9FE0A0"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; text: pg.hub ? pg.hub.tapMsg : "" }
            }
        }
        NdgCard {
            x: 912; y: 0; width: pg.width - 912; height: recTab.height - 30; title: "How it works"
            Text { x: 0; y: 0; width: parent.width; wrapMode: Text.WordWrap; color: "#C9CDD2"; font.family: "HKMC_FONT_R"; font.pixelSize: 17; lineHeight: 1.12
                   text: "A developer tool (NDG Settings › Developer tools). With CAN_RECORD=1 every plug starts recording by itself, or tap Start: ndg_canrx (receive-only) appends every frame of every CAN bus to recordings/can/<time>/can_all.log on this stick, one line per frame: ms since start, bus, ID, length, bytes (same format as the old can_capture.txt; ndg_canrx --replay reads it).\n\nPause closes the file for this plug only and marks the gap; Resume appends again. Unplugging or a reboot ends it; the next plug starts a new session folder. Nothing is written to the car." }
        }
        NdgStatusFooter { x: 0; y: recTab.height - 24; msg: pg.hub ? ("runner " + (pg.hub.d.RUN || "offline") + "  ·  index: logs/<time>/INDEX.txt") : "" }
    }

    // =====================================================================================  SOURCES
    Item {
        id: srcTab; visible: pg.tab === 3; x: 0; y: 72; width: pg.width; height: pg.height - 72
        property var sel: (pg.hub && pg.hub.d && pg.hub.d.SRCSEL) ? pg.hub.d.SRCSEL : ({})
        function v(k, n, f) { var x = cd.sig(k, n); return isNaN(x) ? "--" : (f ? f(x) : String(Math.round(x * 10) / 10)) }
        function kw(x) { return (x / 1000).toFixed(2) + " kW" }
        NdgCard {
            x: 0; y: 0; width: 1100; height: srcTab.height - 30; title: "Active source per value"; note: "new = can1 10 Hz (CAN-INVENTORY §5) · old = can0 on-change (vendor decode)"
            Row { x: 0; y: 0; spacing: 0
                Repeater { model: [["Value", 260], ["Configured", 150], ["Active now", 260], ["can0 (old)", 200], ["can1 (new)", 200]]
                    Text { width: modelData[1]; text: modelData[0]; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 16 } } }
            Column {
                x: 0; y: 28; width: parent.width; spacing: 4
                Repeater {
                    model: [
                        ["A/C compressor", "CLIM", "acw", srcTab.v("0:56A", "CR_Datc_AcnCompPwrCon_W", srcTab.kw), srcTab.v("1:5F5", "A/C compressor power", srcTab.kw)],
                        ["PTC heater", "CLIM", "ptcw", srcTab.v("0:56B", "CR_Datc_PTCPwrCon_W", srcTab.kw), srcTab.v("1:5F6", "PTC heater power", srcTab.kw)],
                        ["Climate total", "CLIM", "clim", "", ""],
                        ["Display SoC", "SOC", "soc", srcTab.v("0:55D", "CR_Bms_DisplaySoc") + " %", srcTab.v("1:5D8", "Display SoC (BMS22)") + " %"],
                        ["Range", "DTE", "dte", srcTab.v("0:56A", "CR_Vcu_DistEmpty_km") + " km", srcTab.v("1:50C", "CF_Clu_DTE") + " km"],
                        ["Motor power", "KW", "kw", srcTab.v("0:57D", "CR_Mcu_MotPwrAvn_Kw") + " kW", "(none found yet)"],
                        ["Speed", "SPD", "spd", srcTab.v("0:56E", "CANSpeedValue") + " km/h", srcTab.v("1:4F1", "CF_Clu_Vanz") + " km/h"],
                        ["Odometer", "ODO", "odo", srcTab.v("0:56E", "CF_Clu_Odometer") + " km", srcTab.v("1:5B0", "CF_Clu_Odometer") + " km"] ]
                    Rectangle {
                        width: parent.width; height: 48; radius: 8; color: "#17181C"
                        Row { x: 0; anchors.verticalCenter: parent.verticalCenter; spacing: 0
                            Text { width: 260; x: 10; text: "  " + modelData[0]; color: "#E6E8EA"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }
                            Text { width: 150; text: srcTab.sel[modelData[1]] || "--"; color: srcTab.sel[modelData[1]] === "can1" ? "#C3A6F0" : "#8EC1F0"; font.family: "HKMC_FONT_B"; font.pixelSize: 19 }
                            Text { width: 260; elide: Text.ElideRight; text: pg.hub ? (pg.hub.srcTag(pg.hub.srca(modelData[2])) || "--") : "--"; color: "#F4F5F6"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                            Text { width: 200; text: modelData[3]; color: "#B5BAC0"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                            Text { width: 200; text: modelData[4]; color: "#B5BAC0"; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                        }
                    }
                }
            }
        }
        NdgCard {
            x: 1112; y: 0; width: pg.width - 1112; height: srcTab.height - 30; title: "How sources are chosen"
            Text { x: 0; y: 0; width: parent.width; wrapMode: Text.WordWrap; color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 17
                   text: "Both buses are always decoded and shown here side by side; a value can exist on one bus and not the other. "
                       + "The dash uses can1 for A/C + PTC power and speed (10 Hz) and falls back to can0 automatically when can1 is quiet for 3 s. "
                       + "Range and odometer come from can0. 'Active now' shows which bus each value is coming from at this moment." }
        }
        NdgStatusFooter { x: 0; y: srcTab.height - 24; msg: "both buses decoded · dash prefers can1, falls back to can0" }
    }
}
