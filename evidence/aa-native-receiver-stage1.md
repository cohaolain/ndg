# Native wireless AA (MurzzZ-style) — stage 1 RE + build

Method: Ghidra headless (blacktop/ghidra, Ghidra addr = file + 0x100000) + objdump on OUR 260128 rootfs.
Work dir: `work/aa-native/` (decompiles in `out/lhu*`, `out/vbtd`). All addresses below are file/RVA addresses.

## Fingerprints == MurzzZ Appendix A (byte-identical)
AppProjection 8f0096bc…, liblinux-head-unit.so 11048155…, libreceiver-lib.so 124796e1…, iAP2Service-2.0 38419131…,
dbus-send a7f3eb2b…, AppSetup 5221ed11…, vbtd-51 55e21d07… — all match.

## Landmarks verified statically
| What | Where | Evidence |
|---|---|---|
| `CAAPCtrl::onStartAAPInterface` | AppProjection 0x14B9C0 | Q_FUNC_INFO string ref; prologue `41 55 41 54 55 53 48 89 fb`; name in moc stringdata (a slot → `QMetaObject::invokeMethod(...,QueuedConnection)`) |
| CAAPCtrl vtable | AppProjection 0x432AD8 | address point after typeinfo 0x432AB0; slot0 0x178B20 = metaObject() |
| CAndroidAutoMain vtable | lhu 0x29CB80 | `_ZTV16CAndroidAutoMain`(0x29CB70)+0x10, typeinfo reloc |
| `Timer::mAAMain` | lhu 0x29FCA8 | exported B symbol |
| DeviceManager | `CAndroidAutoMain+0x80160` | `CAndroidAutoMain::setWifiConnectionInfo` decompile |

DeviceManager fields: +0x28 RfcommManager*, +0x30 TcpServer*, +0x40 DeviceListManager*, +0x48 mutex,
+0x70 mController (0 default; `start()` sets 1 when a specific USB controller exists), +0x74 DeviceType
(0 USB / 1 wireless / 2 none), +0x79 mWifiService (byte; `setWifiService(bool)` just stores it).

WifiInfo (0xB0): +0x00 bssid str, +0x20 int(?), +0x28 ip str, +0x48 port int, +0x50 ssid str, +0x70 password str,
+0x90 security (4 WPA / 5 WPA2 / 6 WPA+WPA2 personal), +0x98 vector<int>.

## The native chain (why :5288 never opened before)
`CAndroidAutoMain::setWifiConnectionInfo(path, wi)` → `DeviceManager::setWifiConnectionInfo(wi)` +
`startBluetoothConnection(path)` → (if mController==0) registers DeviceInfo{type 1, id=path, rfcommPath=path} →
`RfcommManager::start(path)` → `BluetoothConnection::startReadingMessages` opens **path** `O_RDONLY|O_NOCTTY` and
`O_WRONLY|O_NOCTTY` (any char device works → PTY) → sends **VersionRequest(4)**.
WPP frame = u16be len, u16be id, protobuf. Ids: 1 StartRequest(HU→ph) 2 InfoRequest 3 InfoResponse(HU)
4 VersionRequest(HU) 5 VersionResponse 6 ConnectStatus 7 StartResponse.
VersionResponse(5) with status 0 (an empty protobuf) → `DeviceManagerCallback::handleWifiVersionResponse` →
`DeviceManager::sendStartWifiRequest` → `startTcpConnection` (requires +0x79 mWifiService != 0) →
`TcpServer::start(wi.ip, wi.port)` → then StartRequest(1){ip,port} to the phone.
So the vendor never opened :5288 simply because nobody called `setWifiConnectionInfo` with a stream + mWifiService.

## vbtd side (stage 2 — not built)
- `VBTSppManager::VBTSppReceivedDataCfm` (vbtd 0x490EC0) is a **no-op** (only logs on NULL) — RX bytes are dropped.
- RX path: `BrcmSpp_uipc_cback` (0x7864E0) event 3 → builds event {vptr, addr str @+8, ? @+0x28, uuid str @+0x30,
  data* @+0x50, len @+0x58} → `VBTSppManager` queue id **0x2916** → the no-op handler. Data only flows after
  `UIPC_Ioctl(ch, RX_READY=8)` (Fidel10). `BrcmSpp_open_tty` (0x77A530) is a stub (`return 1`).
- TX: `BrcmSpp_send(conn<7, buf, len)` (0x786D50), per-conn state `gBrcmSppCb` (stride 0xB0; +0 in_use, +1 opened,
  +3 bdaddr). `VBTSppManager::eventHandlerMap` (0xF786A0) is the handler table to hook.
- Plan: inject a small .so into vbtd (same `ndg_inject`, no vbtd restart): replace eventHandlerMap[0x2916] with a
  forwarder (UUID 4de17a00… only) → `/run/ndg_aa/spp.sock`; TX from the socket via `BrcmSpp_send`; ensure RX_READY.

## Stage 2 — built (vbtd bridge + full session)
- **eventHandlerMap** (vbtd 0xF786A0) = `std::unordered_map<u16, std::function<void(T_VBT_EVENT_BASE*)>>`; node
  `{next@0, key@8, functor fnptr@0x10, _M_manager@0x20, _M_invoker@0x28}`; every entry is a plain fn pointer
  (invoker 0x499B40, manager 0x499B80 — static init @0x32F45x). `VBTProfileBase` keeps a POINTER to the global map
  (+0x10) and `EventHandler` (0x4E15F0, vtable slot 0) calls `*(node+0x28)` **synchronously** — the hook is one
  validated pointer swap of the 0x2916 functor; restored on `disarm`.
- RX event `T_VBT_SPP_RECEIVED_DATA_CFM` (vptr `_ZTV27…`+0x10 = 0xF3E030): +0x08 bdaddr str, +0x30 service str
  (= `gBrcmSppCb[conn]+0x90`), +0x50 data*, +0x58 u32 len — built on the stack in `BrcmSpp_uipc_cback` and dispatched
  before `GKI_freebuf` (data valid for the duration of the call).
- `BrcmSppRxOpenEvt` opens the SPP UIPC channel (`UIPC_Open_Client(ch, BrcmSpp_uipc_cback)`) but nothing ever sends
  `UIPC_Ioctl(ch, RX_READY=8)` (the only ioctl call is 7/TX_READY inside `BrcmSpp_send`) → the bridge sends it on
  connect and after each packet. `gBrcmSppCb` slot: +0 in_use, +1 opened, +3 bdaddr, +0x0C uipc ch, +0x90 service.
- WPP is answered by the **native RfcommManager** (InfoRequest(2) → sendResponseInfo with our WifiInfo; StartResponse(7)
  and ConnectStatus(6) handled natively); our code only moves bytes. Negotiation starts when the bridge connects to
  spp.sock on SPP-open (native sends VersionRequest first), never on the phone's first packet.
- **AAP version:** libreceiver-lib `Controller::sendVersionRequest` (0xF2E30) sends 1.5 (`c6 40 05 05` @0xF2E73).
  Wired AA already works on 1.5 and MurzzZ ties 1.6 to navigation metadata → NOT patched by default;
  `ver16 on|off` (opt-in, context-validated, mprotect in memory) is available (`AA_VER16=1`).
- **AP:** ConnMan has no wifi technology while payload.sh masks supplicantmanager → use 75's wpa_supplicant mode=2 +
  udhcpd (no AppSetup nop needed: that nop only stops AppSetup reacting to ConnMan Tethering=true).

## VM dry-run (inster-ax) — against a LIVE AppProjection
AppProjection does not run under the VM harness; started manually with AppHomeScreen's launcher args/env.
It dies on its own ~10.2 s after every launch (with or without our helper; VM-only: ApplicationManager logs
"NOT REGISTERED -> AppProjection", CarPlay asserts no MAC / no MFi chip; the vendor kernel has no dummy/tun/veth).
Within that window, with the shipped artifacts:
- `ndg_inject` → "main thread parked in syscall 35 -> safe to inject", `__libc_dlopen_mode` resolved from
  /lib/libc-2.25.so, "dlopen … LOADED".
- helper: all symbols resolved, **landmarks VALIDATED** at runtime; onStartAAPInterface prologue OK;
  **CAAPCtrl scan: 1 vtable hit, 1 validated (className CAAPCtrl)**; `+0x70` interface = NULL → cold start needed.
- `coldstart`: invokeMethod → 1, and AppProjection's own log then shows
  `CAAPCtrl::onStartAAPInterface() ###### Let's Start Android Auto` → `[AA-Interface] CAndroidAutoInterface() create
  success` → `[AA-DM] start() mController:0` (mController 0 → no `force` needed).
- Not reached in the VM: DeviceManager readout + `selftest` (:5288) — the process died at the usual ~10 s mark right
  after the cold start ran. vbtd-51 is not running in the VM harness → bridge not exercised there.
