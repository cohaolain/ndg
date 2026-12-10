# AA wireless — wireless Android Auto bring-up

**Status: 🧪 validated-method ported; on-car AP+SPP test PENDING; real blocker = `:5288` TcpServer gate** (shared across the platform).

## What
Bring up wireless Android Auto (phone connects over WiFi). Software-only; the stack (AppProjection,
iAP2Service, mdnsd, the AA libs) is present and service-enabled on 260128.

## How it works (VALIDATED method — Fidel10/SCOURGE, on-car Ioniq5, same Gen5W/260128)
The earlier `connmanctl tether` approach was **wrong** — confirmed on-car (failed) and by the SCOURGE
repo which explicitly abandons ConnMan. The proven chain:
1. **AP = `wpa_supplicant` in AP mode (`mode=2`), NOT ConnMan.** Take `wlan0` off ConnMan + supplicantmanager, kill
   client supplicants, `iw dev wlan0 set type __ap` **while down**, prime 5 GHz chanspec (`wl ... chanspec 149/20`;
   FullMAC beacons 5 GHz only on 149/153/157/161/165), `ip addr add 10.10.0.1/24`, then `wpa_supplicant -Dnl80211`
   with `carplay_*` vendor fields + `model_number=260128`; wait `AP-ENABLED`; `busybox udhcpd` for DHCP. **No AppSetup nop needed.**
2. **SPP record = the VENDOR's bluez `ListenSPP`** (not a custom record): `dbus-send --session --dest=org.bluez.Adapter.Adapter.v2_0_lge1
   /lge1 …ListenSPP string:"4DE17A00-52CB-11E6-BDF4-0800200C9A66" string:"Android Auto"`. Vendor opens RFCOMM on its own channel.
3. **WPP bridge = the vbtd TAP** (patched vbtd-51 `55e21d07`→`7be16555`, FIFOs `/run/iap2bt/{rx,tx}`) + an LD_PRELOAD
   adapter answering the phone's `WifiInfoResponse(3)` → **phone joins the AP and starts AA**. ⚠️ **This CORRECTS our
   earlier "vbtd needs NO patch": that was true only of SPP *advertisement*; WPP *data* needs the tap.**
4. **Last gate = no listener on `10.10.0.1:5288`.** Vendor `DeviceManager::startTcpConnection()` builds the `TcpServer(5288)`
   but is gated by `PersistenceInterface::GetSupportWirelessAA()` — a **stub `xor eax,eax;ret` (=0)** in vbtd-51. Fix: an
   AppProjection shim to call `setWifiConnectionInfo`+`startTcpConnection`, or our own TLS server on :5288. **SCOURGE hit this
   exact wall too** (phone shows "Connecting…" then a red error) — it's the real open blocker, shared across the platform.

## Code / refs
`dev/tooling/modules/aa-wireless/attic/75-aa-wireless.sh (superseded)` (bring-up + connman-API discovery; logs where it stalls) ·
`aa_wireless.sh` · evidence `../evidence/vbtd-aa-spp-gate.md` · memory `carplay-aa-projection-feasibility`.

## Reference projects (external — study these for the bring-up mechanism)
- **Fidel10/ioniq5-gen5w-car-tweaks** — https://github.com/Fidel10/ioniq5-gen5w-car-tweaks ⭐⭐ *transport validated on-car (BT SPP + WPP → phone joins AP and starts AA), but STOPS at :5288 — not a
  working AA session* (cloned at `extras/ioniq5-gen5w-car-tweaks/`). `docs/12-aa-wireless-findings.md` = the proven chain above;
  `scripts/ap-up.sh` = the wpa_supplicant-AP recipe; `scripts/aa/` = ListenSPP + toggle + USB payload. Ioniq5 UI (gui=3)
  differs from ours (gui=1) but **the AA chain is all backend (bluez/AppProjection/vbtd) and ports directly**; only its QML pages need rework.
- **MurzzZ/gen5w_l-s5w_l** — https://github.com/MurzzZ/gen5w_l-s5w_l ⭐ *closest match*: our exact platform
  (Gen5W_L / S5W_L), RAM-only projection approach. The primary reference for the AA bring-up + any mem-patch pattern.
- **LocalPaperAI/ioniq6-carplay** — https://github.com/LocalPaperAI/ioniq6-carplay : wireless CarPlay on the sibling
  Gen5W build; same AppProjection/iAP2 stack, the P2P/SoftAP bring-up and cred handoff.
- **nickles-lee/hkg_SCOURGE** — https://github.com/nickles-lee/hkg_SCOURGE (also cloned at `extras/hkg_SCOURGE/`):
  build/tooling + platform notes.
- **hmg-api** / `egmp-aa-ev-feat` — the receiver-patch pattern for EV data over AA (see `../ev-model-publishing/README.md`).

## Validation / open
- `attic/75-aa-wireless.sh (superseded)` now implements the **validated wpa_supplicant-AP + vendor-ListenSPP** method (RAM-only,
  not SCOURGE's `/rw_data` install). Next on-car run should **beacon the AP + advertise AA over SDP** — the phone should
  see "Android Auto" and show "Connecting…".
- **Two gates remain, both build-specific RE on our 260128 binaries (the agent thread):**
  1. **WPP bridge** — the patched vbtd-51 tap (`7be16555`) + the WPP `WifiInfoResponse` adapter. Source/port from
     LocalPaperAI / SCOURGE; re-verify offsets on our vbtd-51 (pcb=10 ✓).
  2. **`:5288` TcpServer** — un-stub / bypass `GetSupportWirelessAA()` or inject `startTcpConnection` in AppProjection,
     or run our own TLS server on :5288. **This is where SCOURGE also stopped** → the headline open problem.
- **Wired USB AA is the easier first test** and needs none of the wireless chain — do it first.

## — the:5288 gap is solved by MurzzZ (design only, no code), and their build == ours
- **MurzzZ/gen5w_l-s5w_l** (cloned `extras/gen5w_l-s5w_l/`) documents wireless AA **working through the factory receiver**
  (video, touch, controls; cold start without USB). Method: inject `projection.so` into AppProjection (guarded ptrace attach),
  cold-start AA by queuing `CAAPCtrl::onStartAAPInterface` via native Qt, bridge real BT SPP → **PTY** →
  `DeviceManager::startBluetoothConnection`; the native lib then builds DeviceInfo + its own **TcpServer :5288**.
  Also: libreceiver-lib version negotiation 1.6 vs 1.5 (memory patch), AppSetup AP nop, ConnMan AP.
- **All 7 fingerprints in their Appendix A match our 260128 rootfs byte-for-byte** (AppProjection, liblinux-head-unit,
  libreceiver-lib, iAP2Service-2.0, dbus-send, AppSetup, vbtd-51) → their ABI landmarks apply as-is:
  AppProjection `0x14B9C0` onStartAAPInterface, `0x432AD8` CAAPCtrl vtable, CAAPCtrl+0x70; head-unit `0x29CB80`
  CAndroidAutoMain vtable, +0x80160 DeviceManager, DeviceManager +0x74 type / +0x79 wifi service.
- Fidel10's vbtd tap (`55e21d07…` → `7be16555…`) targets the same stock vbtd-51 → their RX/TX FIFO tap can feed the PTY.
- Work left = write the injector + projection.so + SPP bridge ourselves (none is published). RAM-only is feasible
  (MurzzZ's persistence is just their install style).

## Native stage 1 — BUILT: `android-auto/wireless.sh` (no phone, no Wi-Fi changes)
- `bin/ndg_inject` — guarded ptrace dlopen injector (refuses if traced / already loaded; resolves
  `__libc_dlopen_mode` from the target's own libc file; only injects while the main thread is parked in
  poll/epoll/select/nanosleep; restores regs+stack incl. orig_rax). Tested on host incl. a target running the
  **car's glibc 2.25** via its loader: constructor ran, target unharmed, re-inject refused.
- `bin/ndg_aa_native.so` — loaded into AppProjection; commands via FIFO `/run/ndg_aa/cmd`, log `/run/ndg_aa/native.log`:
  `status`, `coldstart` (Qt-queued onStartAAPInterface), `selftest` (PTY as RFCOMM, plays the phone's
  VersionResponse, ip 127.0.0.1:5288 → expects the FACTORY TcpServer listening), `start IP PORT SSID PSK BSSID`
  (real session: PTY ⇄ `/run/ndg_aa/spp.sock`, native start on SPP connect), `stop`.
- Source + build: `modules/aa-wireless/native/` (`build_aa_native.sh`, debian:jessie, max GLIBC_2.17).
- RE write-up: `dev/evidence/aa-native-receiver-stage1.md`.
- **Stage 2 (not built):** vbtd SPP bridge (hook `VBTSppManager::eventHandlerMap[0x2916]` + `BrcmSpp_send`) and the
  AP session (75's wpa_supplicant AP + ListenSPP; ConnMan has no wifi technology while payload.sh masks
  supplicantmanager — that's why `SetProperty` failed).

## Native stage 2 — BUILT: full chain, `android-auto/wireless-start.sh`
`76` = self-test (no phone). `77` = `76` in full mode: AP (wpa_supplicant mode=2 + udhcpd, 10.10.0.1/24) → firewall
(:5288 only from 10.10.0.0/24) → native `start` (WifiInfo = our AP) → inject + `arm` `bin/ndg_vbtd_bridge.so` into the
running vbtd-51 (no restart; hooks event 0x2916, RX_READY, TX via BrcmSpp_send) → vendor ListenSPP → log markers
`SPP_CONNECTED`, `RX first bytes`, `TX first bytes`, `TCP_LISTENING`, `PHONE_TCP_CONNECTED`, `NATIVE_CONNECTED_DEVICE=1`
→ background hold (PJ_HOLD, default 1 h; unplug = teardown). RE: `dev/evidence/aa-native-receiver-stage1.md`.

## On-car — native chain reaches the WPP version step; phone answers status -8
Logs: `<private recordings>`, DLT in `NET_up5s/telemetry_after/dlt_offlinetrace.0000628919*`.
- ✅ inject + landmarks + CAAPCtrl + AP (`S4 AP-ENABLED`) + vbtd bridge (`S7 ARMED`) + `SPP_CONNECTED`, bytes both ways.
- ✅ Native lib took it: `[AA-DLM] addDeviceInfo() new devicetype : DEVICE_TYPE_WIRELESS`, `startReadingMessages()`,
  `sendVersionRequestMessage() channel type = CHANNELS_5GHZ_ONLY` (HU→phone `00 06 00 04 08 01 10 00 18 00`).
- ❌ Phone → `00 1f 00 05 … 1a 0e "58281FDCG002N7" 20 f8ff…01` = WifiVersionResponse **version_status = -8** →
  `handleVersionResponse() unsupported RFCOMM version` → `wifiSupported = 0` → `setWifiConnectionFail` → no WifiStartRequest,
  so the phone never gets AP creds and :5288 never opens. (Earlier runs: phone joined InsterAA manually but stuck at
  "Obtaining IP" — the car has NO DHCP server; fixed by shipping `bin/ndg_busybox` udhcpd.)
- FIX shipped (untested): `ndg_aa_native.so` rewrites a complete phone→HU type-5 frame's field 4 (status) to 0
  (`AA_FIX_VERSION=0` disables; logged as "VersionResponse status rewritten"). If the phone then still refuses, next
  suspect is the HU's `CHANNELS_5GHZ_ONLY` channel type (field 3 of the request).
- `85` EV model: `AppProjection … shim NOT mapped` — the app launcher ignores `/tmp/session_appmgr.env`, so the LD_PRELOAD
  route never worked on-car (not a wired/wireless issue). Needs loading via `ndg_inject` (shim must install its hooks at
  runtime instead of relying on preload interposition).
- **ROOT CAUSE of -8 (Open Headunit `app/src/main/proto/wireless.proto` + `WppSessionChannelPolicy.kt`):**
  `STATUS_NO_SUPPORTED_WIFI_CHANNELS = -8` — the phone cannot match the HU's bands. WifiVersionRequest fields:
  1 major, 2 minor, 3 supported_wifi_channel_type (0 CHANNELS_5GHZ_ONLY, 1 2.4-only, 2 dual, 3 none),
  4 repeated packed supported_wifi_channels (centre MHz), 5 car_info, 6 wpp_info. Our HU (liblinux-head-unit)
  sends only 1-3 (5GHZ_ONLY, **no channel list**). OHU: "a phone that matches no channel answers -8 and stops";
  their HU always sends a real channel (tests: 5GHZ_ONLY + 5745). MurzzZ's phone (Nothing 2 / Android 16) evidently
  tolerated it; current AA on ours doesn't.
  **FIX shipped:** `ndg_aa_native.so` appends field 4 = [AP MHz from /run/ndg_aa/chan_mhz, written by 76; default 5745]
  to the HU→phone type-4 frame (`AA_FIX_CHANNELS=0` disables). The phone→HU status rewrite stays as a fallback.
- **On-car (after the channel-list fix): `S9 TCP_LISTENING` — the factory AA server opened:5288** for the
  first time, and the phone JOINED InsterAA (`AP-STA-CONNECTED <phone MAC>`, WPA handshake done). It then got no IP:
  `ndg_busybox: applet not found` — busybox picks the applet from argv[0], so the DHCP server never started. FIXED by staging it
  as `$STG/busybox` (`busybox udhcpd`). Phone now also auto-retries wireless AA as soon as it sees the car (it remembers the HU).

## On-car — handshake COMPLETE, phone got DHCP; we closed:5288 too early (FIXED)
Logs: `<private recordings>,native.log,vbtd.log}`, Wi-Fi capture
`NET_<time>/wlan_capture.pcap`. Full timeline: `features/power-charts/RECORDING-drive1.md` §7.
- ✅ HU VersionRequest + our channel list (5745) → phone **VersionResponse status 0** natively (`… 20 00`): the -8 fix works,
  the status rewrite was not even needed.
- ✅ Start/Info exchange ran (HU→phone 76 B, phone→HU 36 B over 2 s), factory **:5288 listening** (hh:mm:ss).
- ✅ Phone **joined InsterAA and got 10.10.0.43 from our udhcpd** (hh:mm:ss–hh:mm:ss), then only DNS/connectivity checks.
- ❌ **Our bug**: the phone closes RFCOMM ~2 s after the exchange (normal hand-over to Wi-Fi). The bridge treated that as "session
  over" → `cmd_stop()` → `closeTcpConnection` → :5288 gone at hh:mm:ss, a minute before the phone was on Wi-Fi. Its RFCOMM
  retries (hh:mm:ss–hh:mm:ss, every second) then hit "spp.sock: No such file" (listener was one-shot).
- **FIX (built evening, `ndg_aa_native.so` 5837841…):**
  - bridge listener is persistent (`BRIDGE_ON`), every SPP connection is accepted;
  - on SPP close the session is **HELD** (PTY + :5288 stay up) for `AA_HOLD_S` = 180 s, then stopped if the phone never connected
    over TCP; a held session with a live phone TCP connection is never stopped by SPP events;
  - a new SPP while no phone TCP exists → fresh native exchange (stop + new PTY + begin);
  - **every WPP frame is logged** with type names (`wpp HU->phone … [1 WifiStartRequest len …]`) so the 76/36 bytes are decodable next time;
  - `76`: wait 300 s; new markers `WifiStartRequest`, `WifiInfoResponse`, `WifiStartResponse`, `HOLDING the session`,
    `AP-STA-CONNECTED`, `sending ACK`; staging check no longer uses `awk -v`.
- Next run: tap `77` parked with the phone paired (+ optionally `85` first). Read `RESULT_76-*/native.log` for `wpp` lines and
  `PHONE_TCP_CONNECTED`. If the phone joins but still never SYNs to :5288, decode WifiStartRequest's ip/port from the `wpp` line.

## On-car (late): WIRELESS AA WORKS. AA size (DPI) control added
`liblinux-head-unit.so` `TargetStatusSetting::getTargetDensity(int)` returns a constant **240 dpi** (`b8 f0 00 00 00` at
+0xD1, file 0x6de11, then `75 0a`). The helper's new `density <N>` command patches that imm32 in AppProjection's memory
(context-verified, mprotect briefly, RAM-only); it takes effect at the next phone connection. Taps: 78 = 200 dpi,
79 = 160 dpi, 80 = factory 240. The choice is kept in `/tmp/.ndg_aa_dpi` and applied by 76/77 right after injection.
Lower dpi = the phone lays out more content at a smaller size. Unverified on-car: whether another code path rescales it
(`calculateScaleResolution` logs "density / real_Density").
