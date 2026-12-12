# On-car afternoon — ADAS drive with wireless Android Auto, telemetry check

Archive: `<private recordings>` (CAN logs gzipped; the 945 MB Wi-Fi pcap was reduced to its non-AA
packets — the AA video stream was in it, see "Fixes"). Main session `NET_boot1_up5s` (clock not set at boot; new naming):
hh:mm:ss – hh:mm:ss (50 min), parked + one 6.5 km drive hh:mm – hh:mm (exact odometer readings omitted, max 60.5 km/h).

## ADAS (can1, opendbc hyundai_2015_ccan layouts — fit the bytes; tool: `tooling/analysis/adas_timeline.py`)
| Time | Event | Signals |
|---|---|---|
| hh:mm:ss–hh:mm:ss | radar target appears/disappears | SCC11 0x420 ObjValid / ACC_ObjStatus |
| **hh:mm:ss** | **Smart Cruise ON**, set 55 → raised to 60 km/h in 3 s; gap 4 | SCC11 MainMode_ACC 0→1, VSetDis, TauGapSet; SCC12 0x421 ACCMode 0→1(→2→1) |
| hh:mm:ss – hh:mm:ss | **Lane Following Assist steering** (toggling on/off with the road), torque request −0.97…+1.48 | LKAS11 0x340 CF_Lkas_ActToi (106 changes), CR_Lkas_StrToqReq |
| hh:mm:ss – hh:mm:ss | set speed lowered 60 → 50 (TSR sign 60 → 50) | VSetDis; can0 0x157 / can1 0x53E TSR |
| **hh:mm:ss** | SCC **cancelled** (brake/cancel) | ACCMode 1→0, TauGapSet 4→0 |
| hh:mm:ss–03 | main switch off/on, re-set 57 → 61 → 60 | MainMode_ACC, VSetDis |
| **hh:mm:ss** | SCC cancelled again | ACCMode 1→0 |
Lead-vehicle distance seen 2.9 – 204.6 m (ACC_ObjDist). Driver steering torque −5.2…+8.0 (MDPS12 0x251).
`CF_VSM_Warn` on 0x421 changes with every SCC state change on this car — its meaning differs from opendbc's (U).
Nothing here is decoded by AppHomeScreen; it is the 10 Hz chassis/ADAS mirror on can1 (CAN-INVENTORY §5).

## Energy (since ignition, can0 0x56F/0x57E)
Driving 884 Wh, regen 170 Wh, climate 102 → 366 Wh (parked with A/C on most of the 50 min), electronics 90 → 310 Wh.
SoC 67 → 64.5 %.

## Wireless Android Auto — connected twice, in 8–28 s
Full WPP handshake logged (`RESULT_76-…143015/native.log`): HU VersionRequest (+5745 MHz) → phone VersionResponse status 0 →
WifiStartRequest `10.10.0.1:5288` → WifiInfoRequest → WifiInfoResponse (SSID, key, BSSID, WPA2) → WifiStartResponse →
WifiConnectStatus 0 → TCP hh:mm:ss → `NATIVE_CONNECTED_DEVICE=1`. Session ran ~48 min until unplug.
EV shim (old frame): sensor 23 advertised, **phone requested it**, models sent (Maps: SoC yes, "Unknown charge time" — fixed
frame now deployed).

## Telemetry check — do upload-able logs mention our tools?
| Where | Uploaded as (our RE) | Mentions found |
|---|---|---|
| DLT offline traces `/log_data/dltlog` | `Standard_Log.zip` (periodic / on server request) | **yes**: ApplicationManager's watchdog (DLT ECU `MANG`, app/ctx `WTD`) dumps a top-style process list naming `/tmp/.ndg/ndg_canrx`, `ndg_runner.sh`, `payload.sh` (with `/media/usb/1/EBD4-FA7A/`), `tcpdump`, the AA `wpa_supplicant /tmp/.ndg_ap_wpa.conf` + `busybox udhcpd`, 76/85 and `/app/share/sinon/sinon` |
| audit log | via Standard/Error logs | `tcpdump` (34 lines: NFLOG socket syscalls), SINON (3) |
| dmesg | — | "Started SINON runtime" (factory service) |
| VCRM spool `/log_data/vcrm` | queued zips | **empty** at the time |
| MOF / backtraces | crash reports | none of ours (AppManager_info/deregister updated by normal app lifecycle) |
"CANService" hits in DLT are the vendor's own `/navi2/Bin/CANService` (that is why the name is on MICOM's allowlist).
**SINON** = the car's factory USB-script runner (systemd "SINON runtime"). **NDG = NetDiag**: `payload.sh` began as the
"NETDIAG one-shot research session" (iptables chains `NETDIAG_IN/OUT`); `ndg_` is its short prefix.
The hub's new **Telemetry** page + tap 66 repeat this check at every plug (read-only, counts only).

## Fixes from this stick
- recon `tcpdump` excluded the AA session (port 5288, 10.10.0.0/24) and is capped at 256 B/packet (the pcap was 945 MB).
- 76: a connected session is held until STOP/unplug (was 1 h); tap 81 stops it cleanly.
- New: 61/63/64 reloads (home screen / projection / NDG settings+pages+widget), 66 telemetry scan, menu cleanup (MENU-HIDE).
