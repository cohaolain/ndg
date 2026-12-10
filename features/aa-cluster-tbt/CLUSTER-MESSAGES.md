# Every head unit → cluster message: who sends what, how it's laid out, and what the Inster uses (RE, cluster-ids)

Scope: AppNavi 260128 (`/navi2/Bin/AppNavi`, not stripped; our copy `tmp/navi_extract/Bin/AppNavi`). Also covered: the other
head-unit apps that call `SetCANMicomRecv` / `SetCANTPMicomRecv`, the drive-1 photo, and what Android Auto could fill.
Companion docs: `CLUSTER-IDS-APPNAVI.md` (function → ID table, 0x1E8) and `AA-CHARGER-SIGNALS.md` (the AA nav protos).
Addresses are file vaddr (Ghidra address = file vaddr + 0x100000). Decompiles: `tmp/ghidra_clusterids/out/s_<addr>.c`
(paths relative to `<workspace>/`).
Evidence: `<private recordings>` (drive 1: `CANTX_<time>.log`, `can_all.log`),
`<recording>/RESULT_aa-cluster-tbt.arm_<time>/aa_nav.log`, and `<recording>/NET_<time>/hu_can_tx.log`
(the only session where every head-unit `SetCAN*MicomRecv` call was captured).

Confidence: **[code]** = read in AppNavi's code. **[log]** = seen on the car. **[infer]** = reasoned, not proven.
Nothing here was sent to the car or the VM.

---

## 1. The photo explained (drive 1, about hh:mm:ss–hh:mm:ss, stopped at lights, AA: "80 m towards R100, right")

What the cluster showed, and where each element came from:

| On the cluster | Source | Evidence |
|---|---|---|
| L-shaped right-turn arrow + **"82 m"** | **Our** 0x115 `0D 00 00 0C 00 52 00 00`: type 0D (near-mode turn), direction 0C (right), 0x0052 = 82 m. Sent every second hh:mm:ss.s → hh:mm:ss, then 83 m at hh:mm:ss. | `CANTX_<time>.log` lines 2128–2200; `aa_nav.log` hh:mm:ss `0x8005 right(8) dist=82 m road='towards R100'` (Maps rounded it to "80 m"). |
| Vertical approach bar | **Our** 0x123 byte 7 = `0x15` = 21 % (ceil(82×100/400)). | CANTX line 2126 ff.: `0x123 [00 00 00 00 FF FF 00 15]`. |
| **"0 m" box next to the lane strip** | **Our** 0x123 bytes 0–2 = `00 00 00`. In AppNavi this field is **PE_07 `Remained_Distance` = the distance to the lane-guidance point**. `00 00` = 0, unit nibble 0 = metres → "0 m". AppNavi sends `FF FF FF` (invalid) whenever it has no lane guidance. The `00 00 00 00 FF FF 00 LL` template comes from MurzzZ's PLAN; on their car the field position was proven only for the bar byte. | [code] `FrameCluster::updateLaneInfo` 0x36de590: if `Navi::RG::Lane::IsNeedGuide()` and more than one lane, `convertDistance(lane.dist)` → `+0x34/+0x36`, i.e. bytes 0–2 of 0x123. `InitSendData` 0x36dc980 and `setClusterClearData` 0x36dd8e0 reset them to `FF FF / FF`. 0x123 packing: `sendClusterPatternDist_Linux` 0x2243cc0 (see §3.2). |
| **Lane strip** (left-turn, fork/Y, slight-right highlighted) | **Not sent by us, and not by Android Auto.** We never sent TP 0x4E1/0x4CF: CANService's allowlist refuses them, CANTX has none, and the phone was on AAP 1.5 (no 0x8006/0x8007, so no lanes reached us). The cluster can only get lane icons from the lane TP **0x4E1 / 0x4CF** (`F1 …`, 81 bytes; §3.4), and on this head unit only AppNavi sends that. So the cluster drew **lane icons it had in memory** under our valid "0 m" distance. | [code] the lane icons and the lane distance are two separate messages: icons in TP 0x4E1 (`sendClusterLaneInfoData_Linux` 0x223ec40), distance in 0x123 bytes 0–2. [log] no 0x4E1 in any of our TX logs. |
| "Android Auto · Jingle Bells" | **AppProjection's** own cluster media path: 0x122 (HU_CLU_PE_06 op-state, value 0x6F = projection) plus its media title TP (`CEngineMain::onSendTpMsg` / `onSendArtistTpMsg`). This is factory behaviour and does not involve us. | §4. [log] AppProjection sends `0x122 6F F7/F3 FF…` in `<recording>`. |
| **60** speed-limit sign | **The front camera's traffic-sign recognition (TSR/ISLA)**, not the head unit and not us. At t = 978.6 s (hh:mm:ss.s) can1 **0x53E LKAS12** byte 2 and can0 **0x157 GW_WARNING_PE_02** byte 1 changed to `0x3C` = 60. They stayed 60 until hh:mm:ss (then `0x78` = 120). The car stood still from about hh:mm:ss to hh:mm:ss (0x56E speed byte 0 = 2…4 km/h → 0). | `can_all.log` `978559 can0 157 8 00 3C 00 00 00 78 00 00`, `978624 can1 53E 8 02 00 3C 3C 08 05 3C 10`. |

### Where did the lane icons come from? (ranked; the first two cannot be told apart with the data we have)
1. **The cluster's last lane picture from AppNavi** [infer, most likely]. The cluster keeps the last 0x4E1 payload. AppNavi
   clears it only when **its own** state changes (route end, state 2/3/8: it sends `F1 00 00 …`, §3.4). The lane strip shows
   once a valid lane distance arrives, and our 0x123 sent one (`00 00 00`) on every frame of the drive. So any lane set AppNavi
   left in the cluster would come back as soon as our follower ran. It could have been left there by AppNavi's own guidance
   earlier that day, or by AppNavi lane guidance running in the background (next point).
2. **AppNavi lane guidance without a factory route** [infer, possible]. `Navi::RG::Lane::CInformation::IsNeedGuide`
   (0x39a13b0) does **not** require a route: with no route it skips the route-index check and asks the road-guidance engine
   for a lane target (`GetRGTargetItem(1,4,0)` → `IsNeedRGDisplay`). `FrameCluster::ClusterUpdate` runs on every
   `Application::Update` tick (`s_3783540.c`), even with no route and while AA is in the foreground. If the engine had
   lane data for the R100 junction on the most-probable path, AppNavi would send a real lane set at that junction. Our "0 m"
   then sat under it, because our 0x123 overwrote AppNavi's real lane distance every second (MICOM keeps the last frame).
   This fits a real-looking junction layout (left / straight-or-right / slight-right).
3. **A cluster default drawn for "distance valid, no lane data"** [infer, least likely]. A default is usually blank, not
   three specific icons.

**What the "0 m" is not:** it is not 0x1E7. 0x1E7 was never sent on drive 1 (0 frames; old AAP 1.5 messages have no
destination data).

**How to settle it (no new IDs needed; 0x115/0x123 hand tests are already approved, parked only):**
- (a) Parked, no route, AA off: send our near-mode 0x115 plus 0x123 with bytes 0–2 `00 00 00`, then the same with `FF FF FF`.
  If the strip appears only with `00 00 00`, the cluster holds a lane picture (1 or 2). If it never appears, the drive-1
  strip was fresh AppNavi lane data (2).
- (b) Next drive (hu_can_tx works now): look in `hu_can_tx.log` for AppNavi TP **0x4E1/0x4CF** with **no factory route**.
  If it is there, hypothesis 2 is proven and we get real payloads for the icon table (§5).
- (c) Ask the maintainer: did the strip appear only near that junction, or whenever the follower drove the nav page?

**Fix we should make anyway** (approved ID, only the values change; the owner is nav-cluster, see §5 R1): 0x123 bytes 0–2 =
**`FF FF FF`** (no lane distance), as AppNavi sends when it has no lanes. On every stop send **AppNavi's idle frame
`FF FF FF C0 FF FF FF 00`**, not `00 00 00 00 FF FF 00 00`. Otherwise the "0 m" box (and any held lane picture) can stay
after AA ends: AppNavi re-sends 0x123 only when **its** values change, and its cache already holds the idle value.

---

## 2. Master table

Bus: every ID below goes through MICOM (`com.lge.car.micom` `/Can` `SetCANMicomRecv` for 8-byte frames, `SetCANTPMicomRecv`
for ISO-TP). **None of them appear on can0/can1** [log]. That includes the HU's harmless periodic frames (0x12F clock,
0x2A4 GPS, 0x54F): MICOM does not echo its own TX to the SoC's sockets. The cluster's own frames to the HU (e.g. 0x1D4
`CLU_HU_PE`, 0x1DA) arrive on **can0 = M-CAN**. So the HU→cluster frames almost certainly go out on that same M-CAN
[infer]. We just can't see our side of it.

"Classic" = `SystemVariantData` field < 2 (our car, 2D). The ccNC/3rd-gen IDs are listed only to make clear they are not ours.
Inster use: **yes** = seen working on our cluster; **?** = unknown, never tried; **n/a** = not a cluster function.

| ID (type) | Vendor name / meaning | Sender (function, addr) | Layout summary | HU data source | Inster cluster uses it? | Could AA fill it? | Approval |
|---|---|---|---|---|---|---|---|
| 0x115 | HU_CLU_PE_02 turn arrow, route state, distance | AppNavi `sendClusterTurnData_Linux` 0x22447e0 (from `FrameCluster::sendTurnData`) | [type, side-street u16, direction, dist u16 BE, unit<<4 \| combined-street, bar-level<<4 \| tenth] | HU route guidance (own map) | **yes** (drive 1) | **yes** (doing it) | approved (follower + parked hand tests) |
| 0x123 | **HU_CLU_PE_07** "road event / lane distance / bar" (the earlier doc called it PE_13; PE_13 is 0x1E7) | AppNavi `sendClusterPatternDist_Linux` 0x2243cc0 (from `FrameCluster::sendRoadEventData` 0x36e0da0, field ids 2000–2008) | B0-1 **lane-point distance**, B2 decimal/unit, B3 DisplayTG(2b)/RoadEvent(4b), B4-5 event distance, B6 event decimal/unit, B7 bar % (§3.2) | HU lane guidance + TPEG traffic events + turn distance | **yes** (bar seen; "0 m" lane box seen) | bar: yes. Lane distance: yes (AAP 1.6 lanes + step distance). Event: no | approved |
| 0x1E7 | HU_CLU_PE_13 destination/next-point distance + ETA | AppNavi `sendClusterSubInfoData_Linux` 0x226fa80 (`FrameCluster::sendTurnSubData`, ids 5000–5009) | [unit<<4\|tenth, HH, MM, next-turn dir, dist u16, time-type\|fmt<<2\|point<<4, waypoint sym] | HU route | not seen yet (no data on drive 1) | yes (AAP 1.6 0x8007) | approved |
| TP 0x49B | text: **F0** street/turn name, **F2** TBT-list names, **F4 00** destination name (UTF-16LE) | AppNavi `clusterInfoSendOnTimer` 0x2231b00 (queue). F0 from `sendClusterTurnNameData_Linux` 0x224b120, F2 from `sendClusterTBTListTPInfo_Linux` 0x224b6a0, F4 from `sendClusterDestNameData_Linux` 0x226ee20 | first byte = text kind, then UTF-16LE, NUL-terminated | HU route | F0 yes (near mode); F4 seen on ("Co. Middle"); F2 ? | F0/F4 yes. F2 only if we send a list | F0/F4 approved; **F2 not explicitly** (same ID, new kind) |
| 0x1E8 | HU_CLU_PE_14 advanced TBT / junction pattern | AppNavi `sendClusterPattern_Linux` 0x22374a0 | see `CLUSTER-IDS-APPNAVI.md` §1 | HU ILS junction-view images | ? (`ClusterAdvancedTBTSupport` never read on the send path) | **no** (pattern index into Hyundai's library) | not approved (not needed) |
| **TP 0x4E1 + TP 0x4CF** | **lane guidance** (`stTPLaneInfo`, 81 bytes, header `F1`); both IDs get the same payload | AppNavi `sendClusterLaneInfoData_Linux` 0x223ec40 (JSON from the guidance engine → `ParserLaneInfoJson` 0x223d7e0) | §3.4: lane count, per-lane highlight 2-bit × 3, per-lane icon codes × 3, bus/skip masks | HU guidance engine lane data (own map), on change only | **probably yes** (the photo's strip) | **partly**: AAP 1.6 lanes (shape list + highlighted). Needs the cluster icon table | **not approved** |
| 0x507 + 0x3CA | TBT list (2nd/3rd upcoming maneuver: icon + distance) + PE_10 nibbles | AppNavi `sendClusterTBTListInfo_Linux` 0x223f260 (`FrameCluster::sendTBTListData` 0x36e0620, ids 11000–11005 + 3003–3005) | two 8-byte frames, nibble icons + u16 distances (§3.5) | HU route | ? | partly (AA 1.6 sends steps; Maps usually gives only the current step + a lookahead) | not approved |
| 0x11E | PE_10 camera / warning distance, pop-up | AppNavi `sendClusterCamDistData_Linux` 0x22405c0, `sendPopUpInfoData` 0x2240100 (`FrameCluster::sendCamDistData` 0x36e1d30, ids 3000–3010) | warn distance u16 + decimal/scale nibbles, display country, pop-up info/distance | HU **camera database** (map POIs) | ? | **no** (AA has no camera data) | not approved |
| 0x1E5 | PE_11 camera/trap: safety-alert type, over-speed alarm, speed limit, unit, colours/ranges, average-speed zone | AppNavi `sendClusterTrapInfoData_2GEN_Linux` 0x2233ad0 (`FrameCluster::sendTrapInfoData` 0x36e2d30, ids 4000–4011 + 2000/2001) | bit-packed: `Navi_CameraSafetyAlert`, `Navi_OverSpdAlarm`, `Navi_SpdLimit(_Unit/_Type)`, `Navi_OverSpd_Color1/2`, `_Range1/2`, `Navi_RangeCamAvgSpd` | HU camera DB + link speed limits | ? | **no** | not approved |
| 0x197 (+0x4F2) | camera-alert settings (which alert types are on), also "navi normal operation" | AppNavi `sendClusterCamSettingData_Linux` 0x2237020, `sendNaviNomalOperationMessage_Linux` 0x22386b0 | setting bitfields | HU settings | ? | n/a | not approved |
| 0x244, 0x1E6 | HUD camera warning status | AppNavi `sendHUDCameraWarningStatus` 0x2237e50 | status enum + 2 ints | HU camera DB | n/a (Inster has no HUD) | no | not approved |
| 0x195 | **ISLA_PE_03** "ISLA routing": map speed-limit side info **for the ADAS camera** (`byOverLapSignDis, byNoPassingInfoDis, bySubCondinfoSta1/2, bySpdDisSubCond1/2, byIcyWrn, byCntry`) | AppNavi `sendClusterISLARouting_PE_03` 0x2241470 | 8 bytes = those 8 args | HU map (sign overlap, sub-conditions, country) | n/a (consumer = front camera ISLA fusion) | **no, and must not**: it feeds speed-limit assist | not approved, **do not** |
| 0x4A3, 0x544 (type 3), 0x49F (type 3), 0x1E1 | **ISLW** map speed limit: `ISLW_SpdLimit, ISLW_SpdUnit, LinkClass, FrwInfo, CountryCode, MapSource, TollExist, TunnelExist, TimeSpd, TimeZone` | AppNavi `sendISLWInfo_Linux` 0x2238e80 (from `CISLWMsgMgr`) | 8 bytes each | HU map link speed limits | n/a (ADAS/ISLA consumer). The cluster's sign comes from the camera (§1) | AA has no speed limit in its nav protos | not approved, **do not** (safety function) |
| 0x4A4, 0x1E2, 0x49F | border crossing (country, side, popup) | AppNavi `sendBorderSignal_Linux` 0x223bb70 (3 bytes in) | small enums | HU map borders | ? | no | not approved |
| 0x509 / 0x51C | weather info / weather coordinates | AppNavi `sendClusterWeatherInfoData_Linux` 0x22454c0, `sendClusterWeatherCoordData_Linux` 0x2236ca0 | icon/temperature/precipitation; coordinates | **online** (TomTom/MCP weather, Bluelink) | ? (`getClusterWeatherSupport` exists; not called on this path) | no | not approved |
| 0x4D8, 0x173 | navi alive/status (`Navi Status = 0x1, Navi Alive Status = 0x1`), colour theme, distance unit (0 km / 1 mile) | AppNavi `sendNaviNomalOperationMessage_Linux` 0x22386b0, `sendColorTheme_Linux` 0x223a820, `sendDistanceUnit_Linux` 0x223b530 | status bits, theme enum, unit bit | HU settings | probably (gates the nav page?) [infer] | n/a | not approved; **never touch** (AppNavi owns them) |
| 0x41E | green zone (HEV EV-mode zones) | AppNavi `sendGreenZoneMsg_Linux` 0x2239ce0 | zone distance/priority | HU map + bookmarks | n/a (BEV) | no | not approved |
| 0x4E9/0x54D, 0x4EA/0x54E, 0x4EC/0x557, 0x4ED/**0x558** | DTE road class / road length along the route (range prediction for the VCU/BMS) | AppNavi `sendDteRoadClass1/2_Linux` 0x2235810/0x2235c10, `sendDteRoadLength1/2_Linux` 0x2236010/0x2236760 | road-class counts, lengths. 0x558 = km/min to the charger (precond, see `features/power-charts`) | HU route + map | n/a (powertrain) | no | **0x558 only** (parked precond) |
| 0x227 | HU_EV charger-on-route (preconditioning) | AppNavi `sendHU_EV_Msg_Linux` 0x2234e00 | see precond docs | HU route | n/a (BMS) | relay only | approved (parked) |
| 0x122 | **HU_CLU_PE_06** media/phone op-state (source, flags) | **AppProjection** (code at 0x460e7; 3rd-gen 0x4CE at 0x42247), **BluetoothHMI**, AppMediaPlayer/AppEURadio [infer] | B0 op-state (0x6F projection, 0x71–0x73 BT call states), B1 flags (bit 2 toggles), rest FF | the media/phone apps | **yes** ("Android Auto" line) | n/a (factory already does it) | not ours |
| TP 0x4F8, TP 0x485 (+0x5F2) | media / phone text for the cluster (title, artist, caller number/name); `02 00 00` = clear | AppProjection `CEngineMain::onSendTpMsg / onSendArtistTpMsg / onSendClearTpMsg`; BluetoothHMI `setCANTPMicomRecv(int, QString)` (on-car: 0x485 = caller number, 0x4F8 cleared) | UTF-16 text | the media/phone apps | **yes** ("Jingle Bells") | n/a | not ours |
| TP 0x4E8 | on 2D: AppEURadio sends TP `02 00 00` here (radio text clear) [log]. **Same ID as the 8-byte Ioniq 5 test frame in our allowlist**: on the Inster that ID is the radio-text TP, so the Ioniq 5 test frame lands on a live 2D ID (harmless so far, but worth knowing) | AppEURadio | text | radio | ? | n/a | (our 8-byte 0x4E8 is the separate approved Ioniq 5 test) |
| 0x12F, 0x11F, 0x2A4, 0x54F | clock/date (AppStandbyClock), time (TimeManager), GPS position (LocationManager), AppHomeScreen periodic | those apps, 1 Hz | — | — | yes (cluster clock) | n/a | not ours |

---

## 3. Deep dives (AppNavi)

### 3.1 How AppNavi produces all of this
`Application::Update` (0x3783540) runs `FrameCluster::ClusterUpdate` (0x36e7550) **every tick, route or not**. At most
every 500 ms it rebuilds the frame set (`InitSendData` → `updateTurnData` / `updateLaneInfo` / `updateRoadEventInfo` /
`updateTBTList` / …) and calls `sendClusterMessage(bool)` (0x36e5030). That function sends each message **only when its
fields differ from a static "previous" copy**, in this order: PE_02 (0x115), PE_13 (0x1E7), dis-warning/trap (0x1E5), turn
name (TP F0), TBT-list names (TP F2), TBT list (0x507/0x3CA), cam distance (0x11E), coordinates, PE_14 (0x1E8), **PE_07
(0x123)**, lane info (TP 0x4E1/0x4CF). Each `Frame*` call turns the struct into `{field-id, value}` pairs →
`CExternalNaviEngineManager::setClusterSignals(type, …)` → `NaviDrivingAssistManager::sendClusterMessage` (0x22707b0) →
`send*_Linux` → `g_pVehicleSetting->vt+0x108(id, kind, buf, len)` → MICOM D-Bus.
`kind` 0 = 8-byte CAN (`SetCANMicomRecv`), 2 = ISO-TP (`SetCANTPMicomRecv`), 3 = used for 0x49F/0x544 (another channel
class; not traced). Message-type numbers: 1 turn, 2 cam-dist, 3 trap, 4 pattern, 5 road-event/0x123, 6 sub-info/0x1E7,
7 TBT list, 8 weather coord, 9 weather, 0xB turn name, 0xC dest name, 0xD lane, 0xE TBT-list TP, 0xF cam setting.
**Consequence for us:** AppNavi never re-sends a value it thinks the cluster already has. Whatever we leave on a shared
ID stays until AppNavi's own value changes. So every ID we touch must end on AppNavi's idle value.

### 3.2 0x123 = HU_CLU_PE_07 (fully decoded) [code]
`FrameCluster::sendRoadEventData` 0x36e0da0 unpacks the 8-byte `CLU_PE_07_Data` (FrameCluster +0x34) into field ids. Then
`sendClusterPatternDist_Linux` packs them, classic layout:

| Byte | Bits | Field (id; vendor log name) | Set by | Idle (`InitSendData`) |
|---|---|---|---|---|
| 0–1 | u16 BE | 2003 `Remained_Distance` / `RemainOverDist` = **distance to the lane-guidance point**, integer part | `updateLaneInfo` (lane item distance → `convertDistance`) | `FF FF` |
| 2 | 7..4 | 2002 `RemainUnderDist` (decimal) | same | `F` |
| 2 | 3..0 | 2004 `Scale_Unit` (0 m, 1 km, 2 mi, 3 ft, 4 yd) | same | `F` |
| 3 | 7..6 | 2000 `DisplayTG`: 3 = none. Copied from the turn item (`SetTollgateData`). For tollgate RG codes 0xB2/0xB8 within 999 m it is forced to 1 and the bar = dist/100 (`CheckDisplatTG`). Also gates the street text for types ≥ 0x40 | turn item | `3` (→ byte `C0`) |
| 3 | 3..0 | 2005 `RoadEvent` (TPEG traffic event class, `ConvertTrafficEventToCluster_RoadEventInfo`) | `updateRoadEventInfo` (only events < 2000 m) | 0 |
| 4–5 | u16 BE | 2006 `Event_OverDec` = distance to the road event | `updateRoadEventInfo` | `FF FF` |
| 6 | 7..4 / 3..0 | 2007 `Event_Under` / 2008 `Event_Scale` | same | `F` / `F` |
| 7 | u8 | 2001 `TBT_BarLevel` (percent; AppNavi uses steps of 10 = item level × 10, `0x0F` → 0) | turn item | `00` |

- **AppNavi idle frame: `FF FF FF C0 FF FF FF 00`** [code]. **We send `00 00 00 00 FF FF 00 LL`** (MurzzZ). The `00 00 00`
  is a *valid* lane distance of 0 m → the photo's "0 m". Byte 3 `00` = DisplayTG 0 + no event. Byte 6 `00` = event
  decimal 0 / unit m, harmless while the event distance is `FF FF`.
- Not seen from AppNavi in `<recording>` (it sent its idle value once before the monitor started, then never changed it:
  parked, no lanes, no bar) [infer from the on-change rule].

### 3.3 0x115 (PE_02) and 0x1E7 (PE_13): see `README.md` "Factory reference". 0x115 type `09 FF FF 00 FF…` = route
calculating/start, `08 … F0` = compass/clear, `02 … F0` = route without a turn. Near-mode type `0D` is MurzzZ's on-car code;
AppNavi's `ConvertRGIcoidToClusterID` (0x36deaf0) produces far codes 0x41–0x49, roundabouts 0x60+k / 0xC0+k, motorway/ramp
codes 0x51–0x5B and 0xA0–0xB7, and charger codes 0x6D–0x6F (only when `getSupportRecommendChargingStation` == 2).

### 3.4 Lane guidance: TP 0x4E1 + TP 0x4CF (`stTPLaneInfo`, 81 bytes) [code]
Flow: guidance engine → `onClusterLaneInfoUpdated` → `FrameCluster::setLaneInfoData(json)` (+0x98) →
`sendClusterMessage` sends **when the JSON changes, or when the 0x115 state is 2/3/8** → `sendLaneInfoData` 0x36e49d0
(type 0xD, id 6008: value 1 + JSON, or value 0 = clear when `+0x11 == 0`) → `sendClusterLaneInfoData_Linux` 0x223ec40.
That function parses the JSON with `ParserLaneInfoJson` 0x223d7e0 into the struct below, then sends the same 81 bytes as TP
to **0x4E1 and 0x4CF** (3DH: 0x680/0x681). It sends only if they differ from the static `prevLaneInfo_linux`. Value 0 →
logs "`sendClusterLaneInfoData_Linux() Clear`" and sends the zeroed struct = **`F1` + 80 × `00`** (the lane clear).

JSON keys (strings at 0x5e97cd5…0x5e97d92): `lane.condition`, `lane.info.{totalLaneNumber, skip[], busPriority[], hipass[],
nonHipass[], hipassLaneNumber[], remainDistance, remainDistanceUnit, individualDirection[i].{icon[], possibility[]},
overpass[], underpass[], leftPocket[], rightPocket[]}`.

| Offset | Content | Notes |
|---|---|---|
| 0 | `F1` | fixed header (the TP "kind" byte, like F0/F2/F4 on 0x49B) |
| 1 | `totalLaneNumber` (capped at 8) | |
| 2 | hi nibble = left/right pocket-lane bits | **forced to 0 on Linux** (cleared before sending) |
| 3 + i (i = lane 0..15) | per-lane `possibility`, 2 bits per icon slot k (bits 2k..2k+1): 0 none, 1 possible, **2 recommended (highlighted)** | a 2 becomes 1 if hi-pass lanes are defined and this lane isn't one |
| 0x13 + 3·i + k | per-lane icon code k (k = 0..2) from `individualDirection[i].icon[k]` | the **icon enum is the guidance engine's** (not in AppNavi's code). **Unknown to us**: needs a capture |
| 0x43–0x46 | overpass / underpass lane masks (u16) | forced 0 on Linux |
| 0x47–0x48 | `busPriority` lane mask (bit n-1 = lane n) | sent |
| 0x49–0x4A | `skip` lane mask | sent |
| 0x4B–0x50 | hipass / hipassLaneNumber / nonHipass masks | forced 0 on Linux |

`remainDistance`/`remainDistanceUnit` are parsed but **not** put in the TP. The distance travels in 0x123 bytes 0–2 (§3.2).
So a lane display = TP 0x4E1 (+0x4CF) **plus** 0x123 B0–2.

### 3.5 TBT list: 0x507 + 0x3CA, names on TP 0x49B `F2` [code, partial]
`FrameCluster::updateTBTList` 0x36def40 → `sendTBTListData(PE_10, P_01)` 0x36e0620 → ids **11000–11005** (`CLU_P_01`:
nibbles 4..7 / 8..11 / 12..15 = maneuver kinds/scales, u16 at 16, 32, 48 = distances of list items 1–3) and **3003–3005**
(PE_10 scale/decimal nibbles) → `sendClusterTBTListInfo_Linux` packs two 8-byte frames (0x507 = nibble pairs + 6 bytes,
0x3CA = the second set). Bit-exact byte order **not finished** (the packer is a 40-step `SetBitwideValue` chain).
`ClusterUpdate` re-sends list + cam-dist + pattern 200 ms after a list change (`+0xb8` flag). Names: `sendTBTListTPData`
→ TP 0x49B kind `F2` with a list index (`sendClusterTBTListTPInfo_Linux` 0x224b6a0).

### 3.6 Speed cameras / warnings: 0x11E, 0x1E5, 0x197/0x4F2, 0x244/0x1E6 [code, field names]
- PE_10 (0x11E, ids 3000–3010): `Navi_WarnDist_OverDec` (u16), `Navi_WarnDist_UnderDec`, `Navi_WarnDist_Scale`,
  `Navi_DisplayCountry` (5 bits, 3010), `Navi_PopupInfo`, `Navi_PopupDist_OverDec/_UnderDec/_Scale`. Car-model tweaks
  check for "HMPE221". Source: the HU's safety-camera DB (`Navi::RG` camera targets, `ConvertClusterWarning::*`).
- PE_11 (0x1E5, ids 4000–4011): `Navi_CameraSafetyAlert`, `Navi_OverSpdAlarm`, `Navi_SpdLimit_Unit/_Type`, `Navi_SpdLimit`,
  `Navi_OverSpd_Color1/2`, `Navi_OverSpd_Range1/2`, `Navi_RangeCamAvgSpd`; also carries PE_07 DisplayTG/bar (2000/2001).
- 0x197/0x4F2: which camera alert types are enabled (user settings). 0x244/0x1E6: HUD only.
- **AA has no camera or speed-limit content**, so none of these can be filled honestly.

### 3.7 Speed limits: 0x195 (ISLA_PE_03), ISLW 0x4A3/0x544/0x49F/0x1E1 [code]
These are **map speed-limit inputs for the ADAS Intelligent Speed Limit Assist** (camera fusion), not cluster graphics. The log
strings list the fields (§2). The Inster's cluster sign is the camera's fused value: TSR on can1 0x53E LKAS12 / can0 0x157
`CF_Lkas_TsrSpeed_Display` (§1). **Spoofing them would change a safety function. Never send them.**

### 3.8 Border 0x4A4/0x1E2/0x49F, weather 0x509/0x51C, green zone 0x41E, DTE 0x4E9…0x558, alive/theme/units 0x4D8/0x173
See the table. Their sources are the map (borders, road classes), online services (weather: TomTom/MCP, needs Bluelink data),
HEV-only (green zone) and HU settings. None of them has an AA equivalent. 0x4D8/0x173 are AppNavi's "I'm alive / theme /
units" frames: **never send them**, they are how the cluster knows the navigation owner is there.

---

## 4. Other head-unit senders (not AppNavi)
On-car proof = `<recording>/hu_can_tx.log` + `hu_can_tx.senders`. Parser: `tmp/ghidra_clusterids/tools/hutx.py hu_can_tx.log hu_can_tx.senders [IDs]`. Counts for the 56-min session:

| Sender | ID(s) | Seen payload | Meaning |
|---|---|---|---|
| AppProjection | 0x122 ×6 | `6F F7 FF…` / `6F F3 FF…` | HU_CLU_PE_06 op-state = projection media (AA/CarPlay). Code: the 0x122 builder at 0x460e7; the 3rd-gen 0x4CE builder at 0x42247 (string `[CAN][HU_CLU_PE_06] op_state`) |
| AppProjection (code) | TP media title/artist, clear | (not in this session) | `CEngineMain::onSendTpMsg` / `onSendArtistTpMsg` / `onSendClearTpMsg`. Clear uses **0x4F8 / 0x5F2**. 3rd-gen IDs 0x6DE/0x6D2/0x6D6/0x684. The title text for "Jingle Bells" goes this way [infer; the 2D title ID is not pinned, likely 0x4F8 or 0x485] |
| BluetoothHMI | 0x122 (`71..73 C7/C3`), TP 0x485 (`+353…` = caller number, UTF-16), TP 0x4F8 (`02 00 00` clear) | | call / BT-audio info for the cluster |
| AppEURadio | TP 0x4E8 `02 00 00` | | radio text clear (2D) |
| AppStandbyClock 0x12F, TimeManager 0x11F, LocationManager 0x2A4, AppHomeScreen 0x54F | 1 Hz | | clock, time, GPS, homescreen periodic |
| AppNavi | 0x115, 0x1E7, 0x1E8, 0x227, 0x558, TP 0x49B | | §2 |
| CANService (us) | 0x115, 0x123, 0x1E7, TP 0x49B | | follower + hand tests |

Static scan (heuristic, **unverified**: it picks up RX tables too): AppSetup and AppHomeScreen contain byte pairs for
0x173, 0x197, 0x4D8, 0x49F, 0x4F2, 0x41D, 0x4A0…0x4AE (USM/settings and the cluster theme). AppCamera: 0x4D8/0x4D9, 0x1E6.
None of them was seen sending a nav-cluster ID on the car.

---

## 5. Recommendations for the AA follower

**R1, no new approval needed (values on approved 0x123; owner: nav-cluster, `modules/can-tx/ndg_cantx.c`):**
- Normal frame: `0x123 FF FF FF 00 FF FF 00 LL`. Bytes 0–2 = no lane distance (removes the false "0 m" box). Keep MurzzZ's
  byte 3 `00`, because byte 3 `C0` (DisplayTG = 3 "none") is untested with a bar. Test both parked with the CAN TX page
  before the next drive.
- Every stop/clear: `0x123 FF FF FF C0 FF FF FF 00` (AppNavi's idle value).
- Optional, only if test (a) in §1 shows the cluster holds a lane picture: nothing more we can do without 0x4E1. Note it as
  a cosmetic leftover after AA (a replug or the next factory route clears it).

**R2: lane guidance from AA (worth asking the maintainer; needs approval of TP 0x4E1, and 0x4CF if the cluster wants both).**
- Data: AAP 1.6 0x8006 step lanes (`lanes` = per-lane shapes + highlighted flag; we already parse and log them), plus the
  step distance.
- Frames: TP 0x4E1 (and 0x4CF) `F1 N 00 [possibility ×16] [icon ×3 ×16] 00…00` (81 bytes) with possibility 2 on
  highlighted shapes, 1 on the others. 0x123 bytes 0–2 = the step distance (same units as 0x115). Clear on step change, stop
  or SIGTERM with `F1` + 80 × `00` **and** 0x123 bytes 0–2 `FF FF FF`. On change only, ≤ 2 Hz, nav-follow interlock as now.
- **Blocker:** the cluster lane-icon codes (guidance-engine enum) are unknown. Get them from **one real capture**: a factory
  route through 2–3 junctions with lanes while `hu_can_tx` runs (AppNavi's TP 0x4E1 payloads + what the cluster drew). That
  also settles the photo (§1). Until then, do not send invented icon codes.
- Risks: wrong icons mislead the driver (mitigation: only map shapes we've seen in a capture, otherwise send nothing).
  Stale lanes after a step (mitigation: clear on every step change). Fighting AppNavi if the factory nav also guides
  (mitigation: the existing "no factory route" rule). AppNavi does not re-send its lane clear unless its own JSON changes, so we
  must always leave the zeroed `F1` frame behind.

**R3: TBT list 0x507/0x3CA + 0x49B `F2`: not now.** Unknown whether the Inster cluster shows a list; the packer isn't
fully decoded; Maps' 0x8006 usually carries only the current step. Revisit only if the capture in R2 shows AppNavi lists on
our cluster.

**Do not ask for:** 0x195 / 0x4A3 / 0x544 / 0x49F / 0x1E1 (speed limits feed ISLA, a safety function; AA has no speed limit),
0x11E / 0x1E5 / 0x197 / 0x244 / 0x1E6 (no camera data in AA), 0x1E8 (no pattern data), 0x4D8 / 0x173 (AppNavi's alive and
settings), weather / border / green zone / DTE (no AA source; powertrain consumers).

**For a later drive (no approval needed):** keep `hu_can_tx` on. Note whether the lane strip appears with the R1 fix. With
AAP 1.6 note whether Maps sends lanes for the junctions where the cluster showed them.
