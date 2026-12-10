// Speed / Chassis page. Speed: our receive-only CAN decode via the runner (can0 0x56E CANSpeedValue, or can1 0x4F1
// CLU11 per SPD_SRC), else vendor AppNModeModel. Chassis values come straight from the explorer feed
// (can1 I-CAN mirror, opendbc layouts that fit the bytes = INFERRED, shown with the "?" chip until a drive confirms).
// g-force card (CAN1 0x220) replaced the old MICOM NotifySpeedValueEvent raw-bytes card (never decoded; CAN speed supersedes it).
import QtQuick 2.3

Item {
    id: pg
    property var hub: null
    function lbl(s) { return hub ? hub.dl(s) : s }           // debug_labels: technical detail only in debug builds
    property bool nmode: typeof AppNModeModel !== "undefined"
    property real vSpd: NaN
    property string vUnit: "km/h"
    property string src: ""

    function cs(k, n) { return cdf.sig(k, n) }
    function f1(v, d) { return isNaN(v) ? "--" : v.toFixed(d === undefined ? 1 : d) }

    function sample() {
        if (!hub) return
        var c = hub.num("SPD")
        if (!isNaN(c)) { vSpd = c; var u = hub.num("SPDU"); vUnit = (isNaN(u) || u === 0) ? "km/h" : (u === 1 ? "mph" : "unit " + u); src = (hub.srcTag(hub.srca("spd")) || "CAN") + hub.ago("spd") }
        else { vSpd = NaN; src = "no CAN speed yet"
          try { if (nmode) { var v = AppNModeModel.curVehicleSpeed; if (v !== undefined && v !== null) { vSpd = Number(v); vUnit = String(AppNModeModel.speedUnit); src = "vendor AppNModeModel" } } } catch (e) {} }
    }
    Timer { interval: 500; running: true; repeat: true; triggeredOnStart: true; onTriggered: pg.sample() }

    Text { x: 0; y: 0; text: "Speed"; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 34 }
    Text { x: 116; y: 12; text: pg.lbl("vehicle · chassis (can1 I-CAN mirror, 10 Hz)"); color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 20 }

    NdgCard {
        x: 0; y: 52; width: 520; height: 262; title: "Displayed speed"
        NdgBigValue { x: 0; y: 0; size: 96; value: isNaN(pg.vSpd) ? "--" : Math.round(pg.vSpd); unit: pg.vUnit; src: pg.src
                      sub: "can1 CLU11 " + pg.f1(pg.cs("1:4F1", "CF_Clu_Vanz")) + " km/h" }
        // traffic-sign recognition speed limit (can0 0x157 / can1 0x53E)
        Rectangle {
            x: parent.width - 118; y: 4; width: 112; height: 112; radius: 56; color: "#F4F5F6"; border.color: "#D23A2E"; border.width: 12
            Text { anchors.centerIn: parent; color: "#111"; font.family: "HKMC_FONT_B"; font.pixelSize: 40; text: { var v = pg.hub ? pg.hub.num("TSR") : NaN; return (isNaN(v) || v <= 0 || v >= 254) ? "---" : v } }   // no sign -> "---" like the cluster
        }
        Text { x: parent.width - 176; y: 124; width: 176; horizontalAlignment: Text.AlignHCenter; color: "#565B62"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: pg.lbl("sign 0x157 / 0x53E") }
    }
    // ---- top-down car: wheel speeds + live steering (drive-confirmed) ----
    // can1 0x386 WHL_SPD11 (x0.03125 km/h; = road speed, cluster reads ~4 % higher), can1 0x2B0 SAS_Angle (0.1 deg,
    // +left; corr 0.94 with yaw over the drive, lock-to-lock ~+-460 deg). Road-wheel angle = steering / ratio (ratio
    // assumed 15:1 -> ~+-31 deg at full lock; not measured). QML rotation is clockwise-positive, hence the minus signs.
    // Sign re-checked night against the drive's wheel speeds (steer > 60 deg -> right-rear faster = left turn):
    // + = left holds, so this page was right; the ADAS page's car had the sign flipped (fixed there).
    property real steer: NaN
    property real ratio: 15
    property var whl: [NaN, NaN, NaN, NaN]
    function wfmt(v) { return isNaN(v) ? "--" : v.toFixed(1) }
    function wcol(v) {                       // faster than the 4-wheel mean = warm, slower = cool (cornering / slip)
        var n = 0, m = 0; for (var k = 0; k < 4; k++) if (!isNaN(whl[k])) { m += whl[k]; n++ }
        if (isNaN(v) || n < 4 || m / n < 3) return "#5A5F66"
        var d = (v - m / n) / (m / n)
        return d > 0.02 ? "#F0B37A" : (d < -0.02 ? "#7AB8F0" : "#8A8F96")
    }
    // live numbers from the hub's 100 ms FAST feed (ndg_canrx /tmp/.ndg_fast.json); the explorer feed only for the slow rows
    NdgCanData { id: cdf; interval: 1000 }
    property var ff: hub ? hub.f : ({})
    onFfChanged: { if (!ff || ff.T === undefined) return
        if (ff.sok) pg.steer = ff.steer
        if (ff.wok) pg.whl = ff.w }
    NdgCard {
        id: carCard; x: 532; y: 52; width: 500; height: 262; title: "Wheels · steering"; note: "CAN1 0x386 · 0x2B0 · 10 Hz"
        Item {
            id: car; x: 0; y: 0; width: 300; height: 200
            property real rw: isNaN(pg.steer) ? 0 : Math.max(-35, Math.min(35, pg.steer / pg.ratio))
            // body
            Rectangle { x: 100; y: 8; width: 100; height: 184; radius: 28; color: "#1C1E22"; border.color: "#3A3E44"; border.width: 2 }
            Rectangle { x: 112; y: 42; width: 76; height: 34; radius: 8; color: "#2A2D33" }       // windscreen
            Rectangle { x: 116; y: 150; width: 68; height: 22; radius: 6; color: "#2A2D33" }      // rear window
            // wheels: [x, y, index, front]
            Repeater {
                model: [[80, 22, 0, true], [196, 22, 1, true], [80, 128, 2, false], [196, 128, 3, false]]
                Rectangle {
                    x: modelData[0]; y: modelData[1]; width: 24; height: 50; radius: 6
                    color: pg.wcol(pg.whl[modelData[2]]); border.color: "#0B0B0D"; border.width: 2
                    rotation: modelData[3] ? car.rw * -1 : 0
                    Behavior on rotation { NumberAnimation { duration: 90 } }
                }
            }
            // speeds beside each wheel
            Text { x: 0; y: 30; width: 74; horizontalAlignment: Text.AlignRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 26; text: pg.wfmt(pg.whl[0]) }
            Text { x: 226; y: 30; width: 74; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 26; text: pg.wfmt(pg.whl[1]) }
            Text { x: 0; y: 136; width: 74; horizontalAlignment: Text.AlignRight; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 26; text: pg.wfmt(pg.whl[2]) }
            Text { x: 226; y: 136; width: 74; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 26; text: pg.wfmt(pg.whl[3]) }
            Text { x: 0; y: 62; width: 74; horizontalAlignment: Text.AlignRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "FL km/h" }
            Text { x: 226; y: 62; width: 74; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "FR" }
            Text { x: 0; y: 168; width: 74; horizontalAlignment: Text.AlignRight; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "RL" }
            Text { x: 226; y: 168; width: 74; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14; text: "RR" }
        }
        // steering wheel
        Item {
            id: sw; x: 330; y: 14; width: 130; height: 130
            rotation: isNaN(pg.steer) ? 0 : -pg.steer
            Behavior on rotation { NumberAnimation { duration: 90 } }
            Rectangle { anchors.fill: parent; radius: width / 2; color: "transparent"; border.color: "#C9CDD2"; border.width: 10 }
            Rectangle { x: 8; y: parent.height / 2 - 6; width: parent.width - 16; height: 12; radius: 6; color: "#C9CDD2" }       // cross spoke
            Rectangle { x: parent.width / 2 - 6; y: parent.height / 2; width: 12; height: parent.height / 2 - 8; radius: 6; color: "#C9CDD2" } // lower spoke
            Rectangle { x: parent.width / 2 - 5; y: 0; width: 10; height: 14; color: "#F0B37A" }                                  // top-centre mark
        }
        Text { x: 330; y: 152; width: 130; horizontalAlignment: Text.AlignHCenter; color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 26
               text: isNaN(pg.steer) ? "--" : (Math.abs(pg.steer) < 0.5 ? "0°" : Math.abs(pg.steer).toFixed(0) + "° " + (pg.steer > 0 ? "L" : "R")) }
        Text { x: 330; y: 184; width: 130; horizontalAlignment: Text.AlignHCenter; color: "#6B7077"; font.family: "HKMC_FONT_R"; font.pixelSize: 14
               text: "wheels " + (isNaN(pg.steer) ? "--" : Math.abs(car.rw).toFixed(1) + "°") + " (≈1:" + pg.ratio + ")" }
    }
    NdgCard {
        x: 1044; y: 52; width: pg.width - 1044; height: 262; title: "Odometer · range"
        Column { x: 0; y: 0; width: parent.width; spacing: 2
            NdgRow { label: "Odometer"; value: pg.f1(pg.hub ? pg.hub.num("ODO") : NaN) + " km"; src: pg.hub ? pg.hub.srcTag(pg.hub.srca("odo")) + pg.hub.ago("odo") : "" }
            NdgRow { label: pg.lbl("Odometer (can1 CLU12)"); value: pg.f1(pg.cs("1:5B0", "CF_Clu_Odometer")) + " km"; src: "CAN1 0x5B0" }
            NdgRow { label: pg.lbl("Range (cluster CLU13)"); value: pg.f1(pg.cs("1:50C", "CF_Clu_DTE"), 0) + " km"; src: "CAN1 0x50C" }
            NdgRow { label: "Avg consumption"; value: pg.f1(pg.cs("1:50C", "CF_Clu_AvgFCI")) + " kWh/100"; src: "CAN1 0x50C · CAN0 0x1DA" }
        }
    }
    NdgCard {
        x: 0; y: 326; width: 1032; height: 256; title: "Chassis"; note: "can1 · opendbc layouts that fit the parked capture · unverified while parked"
        Grid {
            x: 0; y: 0; columns: 2; columnSpacing: 40; rowSpacing: 0; width: parent.width
            NdgRow { width: 476; label: "Steering angle"; value: pg.f1(pg.steer) + " ° (+ = left)"; src: "CAN1 0x2B0 SAS11 (drive-confirmed)" }
            NdgRow { width: 476; label: "Yaw rate"; value: pg.f1(pg.cs("1:220", "YAW_RATE"), 2) + " °/s"; src: "CAN1 0x220 ESP12 (corr 0.94 with steering)" }
            NdgRow { width: 476; tip: "ESP12 (0x220) layout from opendbc. Yaw on the same frame is drive-confirmed; the acceleration scale/sign is inferred (+3.3 m/s² lateral in a left turn)."; label: "Lat · long accel"; value: pg.f1(pg.cs("1:220", "LAT_ACCEL"), 2) + " · " + pg.f1(pg.cs("1:220", "LONG_ACCEL"), 2) + " m/s²"; src: "CAN1 0x220 ESP12"; prov: true }
            NdgRow { width: 476; tip: "EPB11 (0x490) layout from opendbc; on the car it reads 2 when the parking brake is on. Other values not mapped yet."; label: "Parking brake (EPB status)"; value: pg.f1(pg.cs("1:490", "EPB_STATUS"), 0); src: "CAN1 0x490 EPB11"; prov: true }
            NdgRow { width: 476; tip: "TCS13 (0x394) StandStill / PBRAKE_ACT, opendbc layout; consistent with parked/driving so far but not checked against every case."; label: "Standstill · P-brake"; value: pg.f1(pg.cs("1:394", "StandStill"), 0) + " · " + pg.f1(pg.cs("1:394", "PBRAKE_ACT"), 0); src: "CAN1 0x394 TCS13"; prov: true }
            NdgRow { width: 476; tip: "Bit positions on 0x200 are guesses. The 2D gear frame (0x1AD) never appears on the Inster, so gear is still unknown - a recording with P/R/N/D changes will settle it."; label: "READY? · gear code?"; value: pg.f1(pg.cs("1:200", "READY flag? (B1 bit7)"), 0) + " · " + pg.f1(pg.cs("1:200", "Gear display? (B5 hi nibble)"), 0); src: "CAN1 0x200 VCU1 (bit positions guessed)"; prov: true }
            NdgRow { width: 476; label: "Outside temp"; value: pg.f1(pg.hub ? pg.hub.num("AMB") : NaN, 0) + " °C"; src: "CAN0 0x1DF" }
        }
    }
    // g-force meter (replaces the old MICOM NotifySpeedValueEvent card: raw bytes, never decoded, superseded by CAN speed)
    // can1 0x220 ESP12 LAT_ACCEL / LONG_ACCEL (m/s², 10 Hz). The dot shows the force you FEEL: left turn -> dot right (LAT_ACCEL is +left, so +la plots right on
    // screen), up = accelerating. Ring = 0.5 g. Trail of the last ~5 s.
    property var gtrail: []
    function gSample() { var la = (ff && ff.eok) ? ff.lat : cs("1:220", "LAT_ACCEL"), lo = (ff && ff.eok) ? ff.lon : cs("1:220", "LONG_ACCEL"); if (isNaN(la) || isNaN(lo)) return
        var t = gtrail.slice(); t.push([la / 9.81, lo / 9.81]); if (t.length > 30) t.shift(); gtrail = t; gcan.requestPaint() }
    Timer { interval: 100; running: true; repeat: true; onTriggered: pg.gSample() }
    NdgCard {
        x: 1044; y: 326; width: pg.width - 1044; height: 256; title: "g-force"; note: "CAN1 0x220 · ring 0.5 g"
        Canvas {
            id: gcan; x: 0; y: 0; width: 190; height: 190
            onPaint: { var c = getContext("2d"), R = 90, cx = 95, cy = 95; c.reset()
                c.strokeStyle = "#3A3E44"; c.lineWidth = 2
                c.beginPath(); c.arc(cx, cy, R, 0, 2 * Math.PI); c.stroke()
                c.beginPath(); c.arc(cx, cy, R / 2, 0, 2 * Math.PI); c.stroke()
                c.beginPath(); c.moveTo(cx - R, cy); c.lineTo(cx + R, cy); c.moveTo(cx, cy - R); c.lineTo(cx, cy + R); c.stroke()
                var t = pg.gtrail, k = R / 0.5
                for (var i = 0; i < t.length; i++) { var x = cx + Math.max(-1, Math.min(1, t[i][0])) * k * 0.5, y = cy - Math.max(-1, Math.min(1, t[i][1])) * k * 0.5
                    c.fillStyle = i === t.length - 1 ? "#F0B37A" : "rgba(240,179,122," + (0.1 + 0.4 * i / t.length) + ")"
                    c.beginPath(); c.arc(x, y, i === t.length - 1 ? 9 : 4, 0, 2 * Math.PI); c.fill() } }
        }
        Column { x: 205; y: 10; spacing: 6
            Text { color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: "lateral" }
            Text { color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 30
                   text: { var v = pg.cs("1:220", "LAT_ACCEL"); return isNaN(v) ? "--" : Math.abs(v / 9.81).toFixed(2) + " g " + (v > 0.2 ? "L" : (v < -0.2 ? "R" : "")) } }
            Text { color: "#A3A8AE"; font.family: "HKMC_FONT_R"; font.pixelSize: 18; text: "longitudinal" }
            Text { color: "#F4F5F6"; font.family: "HKMC_FONT_B"; font.pixelSize: 30
                   text: { var v = pg.cs("1:220", "LONG_ACCEL"); return isNaN(v) ? "--" : (v / 9.81).toFixed(2) + " g" } }
        }
    }
    NdgStatusFooter { x: 0; y: pg.height - 22; msg: (pg.hub ? pg.hub.status() : "") + (cdf.ok ? "  ·  explorer feed ok" : "  ·  explorer feed missing") }
}
