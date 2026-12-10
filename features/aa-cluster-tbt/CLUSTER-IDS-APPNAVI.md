# AppNavi → cluster CAN IDs, and what 0x1E8 is (RE, navi-1e8)

Binary: `/navi2/Bin/AppNavi` (260128). Our copy: `tmp/navi_extract/Bin/AppNavi`. It is not stripped, so the names below are
the vendor's own. Addresses are file vaddr (objdump). Ghidra address = file vaddr + 0x100000. Decompiles: `tmp/ghidra_1e8/out/`
(new) and `tmp/ghidra_navcluster/out/` (earlier).
On-car evidence: `<private recordings>`. Sender `:1.82` is
`/navi2/Bin/AppNavi` (per `hu_can_tx.senders`).

## 1. 0x1E8 = HU_CLU_PE_14 "Advanced TBT / pattern guide" (a junction-view pattern on the cluster)

### Who builds and sends it
| Step | Function | Addr |
|---|---|---|
| Builds the turn item. Fills the pattern fields only when `IsILSGuide()` is true. | `Navi::CLUSTER::Turn::CInformation::MakeClusterData` | 0x54b1ec0 (writes at 0x54b1f8f..0x54b1fe3) |
| Source of the pattern: the HU's own ILS (illustrated junction/lane image, the same data as `FrameRG::updateILSImage`). It uses `Navi::RG::ILS::GetItem` and requires ILS type 0x0B and an index below 20000. | `CInformation::IsILSGuide` | 0x54b28e0 |
| Copies turn item → `FrameCluster` +0x64..+0x6b | `FrameCluster::SetPatternData` | 0x36dd5d0 |
| Reset to "invalid" | `FrameCluster::InitSendData` 0x36dc980 (every cycle) and `setClusterClearData` 0x36dd8e0 (skipped when the 0x115 state is 9) |
| Change check, then send | `FrameCluster::sendClusterMessage(bool)` 0x36e5030 (static `prevClu_PE_14_Data`, initial value `FF FF FF FF FF FF 00 00`). Also `ClusterUpdate` 0x36e7550 (a 200 ms re-send after a TBT-list change). |
| Packs it as message type 4 with five fields, ids 10000..10004. Log: `[PE14] Advanced_TBT_Display %d, Advanced_TBT_Direction %d, Advanced_TBT_Direction1 %d, Pattern_Guide_Lane %d, Pattern_Guide_Color %d` (0x613b170) | `FrameCluster::sendPatternData(CLU_PE_14_Data)` | 0x36e0080 |
| Dispatch | `NaviDrivingAssistManager::sendClusterMessage` → `sendClusterPattern_Linux` | 0x22707b0 → call at 0x2270c24 |
| Byte packing plus a second change check (static `arPrevPatternData_Linux`, memcmp of 0x20 bytes). Calls `g_pVehicleSetting->vt+0x108(id, 0, buf, 8)`, which ends in SetCANMicomRecv. **The classic-CAN variant (`SystemVariantData` field < 2) sends 0x1E8** (0x2237af0). The ccNC/3rd-gen variant sends **0x642** instead. | `NaviDrivingAssistManager::sendClusterPattern_Linux` | 0x22374a0 |

### Layout of the classic 0x1E8 frame (Motorola/big-endian; `SetBitwideValue(dst,start,len,src)` = `dst |= (src & mask(len)) << start`)
| Byte | Field (vendor name) | Meaning | Invalid / none |
|---|---|---|---|
| 0–1 | `Advanced_TBT_Display` u16 BE | ILS/junction **pattern index**: which pre-stored junction diagram the cluster draws. Valid when < 20000. | **0x0000** = a turn item exists but has no pattern. **0xFFFF** = cleared/unavailable. |
| 2–3 | `Advanced_TBT_Direction` u16 BE | Arrow pattern code (which branch of the diagram to take). From the ILS item. | 0xFFFF |
| 4–5 | `Advanced_TBT_Direction1` u16 BE | Second arrow code. Copied only if it is 1..0xFFFE; otherwise the previous value is kept. | 0xFFFF |
| 6 | `Pattern_Guide_Lane` u8 | Lane bitmask: bit i = lane i highlighted, i = 0..7. Source: ILS lane codes 0x10..0x17. Set only when the ILS colour/flag bytes are both non-zero. | 0x00 |
| 7 | bits 7..4 `Pattern_Guide_Color` (4 bits); bits 3..0 = 0 | Enum 1..7 from the ILS item byte (1..6 pass through; 10 → 7). Probably the colour/style of the guide arrow. | 0 |

(The 3rd-gen 0x642 variant uses the same fields little-endian, with the colour in bits 3..0.)

### When AppNavi sends it
- Only when the value changes, and two separate caches must both see the change. There is no periodic repeat.
- `Display` = **0x0000** whenever a turn item was fetched (`Turn::GetItem` OK) and it has no ILS pattern. That is the normal case
  for an ordinary turn arrow, so **during real turn guidance the factory frame is expected to be `00 00 FF FF FF FF 00 00`**.
  This is inferred from the code. We have no on-car AppNavi log while it was guiding through turns (hu_can_tx only worked while parked).
- `Display` goes back to **0xFFFF** (`FF FF FF FF FF FF 00 00`) when the 0x115 state is 2, 3 or 8 (route active with no turn, and the
  no-route/compass family), when the cluster/route flags drop (`setClusterClearData`), or on every cycle where no turn item
  exists. State 9 keeps the current value.
- Real pattern values (Display < 20000, arrows, lane bitmask) appear only when the HU's ILS junction view is active. That is
  motorway exits/forks and complex junctions, with the HU's own map data.
- On-car (parked, 4 routes to chargers): route 1 `00 00 FF…` then `FF FF…` 1.5 s later. Route 2 was the same. Route 3 sent **no 0x1E8 at
  all**, but 0x115/0x1E7/TP were sent normally. So the cluster does not need 0x1E8 to start a route.
- **What the cluster would show** with real values: the "Advanced TBT" junction diagram (pattern image by index) with the
  arrow(s) and highlighted lanes, in place of or next to the plain arrow. With 0x0000/0xFFFF, nothing extra is shown.
  Open question: does the Inster cluster draw it at all? The HU has a variant flag `ClusterAdvancedTBTSupport`
  (`SystemVariant::getClusterAdvancedTBTSupport` 0x1baf930), but nothing calls it directly on this path, and the send path does not check it.

## 2. Every cluster/vehicle CAN ID AppNavi sends (NaviDrivingAssistManager, all through vt+0x108/0x110 → SetCANMicomRecv / TP)
Where a function has two IDs, one is the classic variant and the other the ccNC/3rd-gen (0x6xx / 0x4xx) variant. **Bold** =
seen from AppNavi on our car. Approved = in `dev/AGENTS.md` CAN TX scope.

| Function (file addr) | CAN ID(s) (send site) | Purpose | Approved? |
|---|---|---|---|
| `sendClusterTurnData_Linux` 0x22447e0 | **0x115** (0x2244dca) | PE_02 turn arrow / route state / distance | yes |
| `sendClusterTurnData_3GEN_Linux` 0x223a560 | 0x4CC | 3rd-gen turn data | no (Ioniq 5 test only) |
| `sendClusterPatternDist_Linux` 0x2243cc0 | 0x123 (0x224446b); 3gen 0x640 | PE_13 approach bar / pattern distance | yes |
| `sendClusterSubInfoData_Linux` 0x226fa80 | **0x1E7** (0x22705cb); 3gen 0x4E8 | destination distance/ETA | yes |
| `sendClusterPattern_Linux` 0x22374a0 | **0x1E8** (0x2237af5); 3gen 0x642 | PE_14 advanced TBT / junction pattern (above) | **no** (the maintainer: conditional) |
| `clusterInfoSendOnTimer` 0x2231b00 | **TP 0x49B** (0x2231d36); 3gen TP 0x6E7 | street / destination name text | yes |
| `sendClusterLaneInfoData_Linux` 0x223ec40 | TP 0x4E1, 0x4CF; 3DH 0x680/0x681 | lane guidance (81-byte payloads) | no |
| `sendClusterTBTListInfo_Linux` 0x223f260 | 0x507, 0x3CA; 3gen 0x63E | TBT list (next manoeuvres) | no |
| `sendClusterCamDistData_Linux` 0x22405c0, `sendPopUpInfoData` | 0x11E; 3gen 0x641 | speed-camera distance / pop-up | no |
| `sendClusterTrapInfoData_2GEN_Linux` 0x2233ad0 / `_3GEN` 0x22341f0 | 0x1E5 / 0x4E7 | camera/trap (speed-limit zone) info | no |
| `sendClusterCamSettingData_Linux` 0x2237020 | 0x197 (+0x4F2 fixed) | camera-alert settings | no |
| `sendHUDCameraWarningStatus` | 0x244, 0x1E6 | HUD camera warning | no |
| `sendClusterISLARouting_PE_03` 0x2241470 | 0x195; 3gen 0x646 | ISLA speed limit from map | no |
| `sendISLWInfo_Linux` 0x2238e80 | 0x4A3, 0x544, 0x49F, 0x1E1 | ISLW speed-limit warning | no |
| `sendBorderSignal_Linux` 0x223bb70 | 0x4A4, 0x1E2, 0x49F | border crossing | no |
| `sendClusterWeatherInfoData_Linux` / `_3GEN` / `WeatherCoord` | 0x509 / 0x643 / 0x51C | weather | no |
| `sendNaviNomalOperationMessage_Linux` 0x22386b0 | 0x4D8, 0x173, 0x197, 0x4F2 | navi alive / normal operation | no |
| `sendColorTheme_Linux`, `sendDistanceUnit_Linux` | 0x4D8, 0x173 | theme / units | no |
| `sendClusterTheme_Linux` | 0x644 | cluster theme (3gen) | no |
| `sendGreenZoneMsg_Linux` | 0x41E | green zone (HEV) | no |
| `sendHU_EV_Msg_Linux` 0x2234e00 | **0x227** (0x22353eb) | charger-on-route preconditioning | yes (parked) |
| `sendHU_GW_07_Msg_Linux` 0x2235470 | **0x558** (0x22357e7), 0x4ED | km/min to charger | yes (parked) |
| `sendDteRoadClass1/2`, `RoadLength1/2_Linux` | 0x4E9/0x54D, 0x4EA/0x54E, 0x4EC/0x557, 0x4ED/**0x558** | DTE road class/length | 0x558 only |
| ADASIS `send*Msg_Linux` (Pos/Seg/Stub/…) | not through these immediates (not mapped) | ADASIS v2/v3 horizon | no |

Seen from AppNavi in `<recording>`: 0x115 ×13, 0x1E7 ×13, **0x1E8 ×6**, 0x227 ×11, 0x558 ×55, TP 0x49B ×8. None of these
HU-sent frames show up in `can_all.log` (the HU's raw CAN sockets do not see MICOM's TX).

## 3. Recommendation for the AA → cluster follower
**Verdict: not needed.** The cluster draws our arrows without it (drive 1), and AppNavi's route 3 sent none. **Android Auto cannot fill
real values.** `Display` is an index into Hyundai's own junction-pattern library, taken from the HU's map (ILS). AA's
navigation-state proto has maneuver type, lanes (direction + highlighted flags), distance, road name and ETA, but no junction-view
pattern or anything that maps to these indices. A lane bitmask without a pattern has nothing to draw on. AA also has no
speed-camera data, and this frame is not a camera frame anyway.

If the maintainer wants the factory sequence mirrored exactly (it is harmless and matches AppNavi), send only AppNavi's two non-pattern
values, on change only, from the existing approved follower paths:
- `0x1E8 00 00 FF FF FF FF 00 00`: when the follower sends a 0x115 **with a turn arrow** (any state other than 2/3/8). Send it once,
  at the first such frame.
- `0x1E8 FF FF FF FF FF FF 00 00`: when the follower sends the 0x115 route-no-turn (state 02), the compass/clear (08), or on
  any stop/cancel/disconnect. Send it only if the last 0x1E8 we sent was `00 00 …`.
- **Always finish with `FF FF FF FF FF FF 00 00`.** That is also the initial value of AppNavi's own caches
  (`prevClu_PE_14_Data` = `FF FF FF FF FF FF 00 00`). AppNavi only sends on change against its own cache. If we left `00 00 …` on the
  cluster, AppNavi would never correct it. The same caveat applies to every ID we share with AppNavi.
- Never send a Display other than 0x0000/0xFFFF, a non-0xFFFF direction, or a non-zero lane/colour value.
