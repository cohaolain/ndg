# aa-wireless — wireless Android Auto through the factory receiver

![Android Auto page](img/aa.jpg)

**What you see:** hub › Android Auto › Wireless: Start / Stop, "Start automatically when the stick is plugged in"
(`AA_WIRELESS_AUTO`), live status. With your phone paired over Bluetooth it connects by itself (shared 5 GHz projection
hotspot; default SSID `InsterAA`).

## How it works (MurzzZ design; our 260128 binaries match their fingerprints)
`77-…full` runs `76-…native` in full mode:
1. Plug-time auto-start is launched immediately after the deadline-sensitive startup-confirm bind and RAM handoff,
   before hub/CAN initialization. It checks firmware fingerprints, keeps one instance (`/tmp/.ndg_aa76.pid`), and
   waits for AppProjection (`AA_WAIT_APP`, 180 s at plug).
2. `bin/ndg_aa_native.so` is injected into **AppProjection** (`bin/ndg_inject`, a guarded ptrace dlopen) and enables
   the factory wireless TcpServer (`:5288`); DPI patch `density N` (`AA_DPI`, 100-400).
3. Shared 5 GHz AP: `android-auto/projection-ap.sh` owns wpa_supplicant mode=2 + DHCP on wlan0. It is reference-counted
   with CarPlay, and the AP remains until both projection workers release it. The firewall limits :5288 to the hotspot
   subnet. Unsupported ConnMan tether calls and a fixed 10 s supplicant delay have been removed.
4. `bin/ndg_vbtd_bridge.so` is injected into **vbtd** (the Bluetooth daemon) to bridge the AA SPP/WPP channel; the
   vendor `ListenSPP` advertises AA. The phone gets WifiInfo (SSID/PSK/BSSID/IP), joins, and opens TCP 5288.
5. Holds the session (`PJ_HOLD`), re-arms on SPP close. Stop: hub Stop (`81`) releases AA's AP claim and closes its SPP
   advertisement. The shared AP remains up if CarPlay is active; otherwise wlan0 returns to managed mode. Reboot
   reverts all runtime changes; pulling the stick does not stop features.

**Shared radio:** AA and CarPlay use the same SSID, per-stick WPA2 passphrase, channel and AP. At plug, home Wi-Fi/SSH
is skipped when either wireless projection auto-starts. A second AA instance is
refused (two at once crashed AA after a minute). **Persistence:** process memory + tmpfs + iptables only.
`75-…` (ConnMan/test) and the old `aa_wireless.sh` are superseded (see `../attic`). Docs: `features/aa-wireless/`.

## Start-up: AA first-use notice + AA not opening by itself — evidence first (night)
**Symptom (on-car):** at start-up the car showed AA's first-use notice ("While Android Auto is running, some user
and vehicle information will be provided…") instead of opening AA; not again on a reconnect in the same boot; on a
reconnect AA did not come to the front.

**How the factory decides (RE, AppProjection 260128, VMA = Ghidra − 0x100000):**
- Notice: `CAAPCtrlBase::onCBServiceDiscoveryRequest` (0x7D7B0) reads the persistence key `APP_PROJECTION_AA_INITPOPUP_SHOW`
  (public, user 0 / seat 0, a fixed global key — no phone/device id in it). Exactly `1` → notice; anything else → none.
  Closing it with a button writes `0` (`handleSystemPopupResponse`). `1` is written only by `handleSystemDefaultSet`
  (0x80AC0; session-bus `NotifySystemDefaultSet` with FrsStatus=false, sent by AppSetup `AppSettingEngine::slotFactoryResetAll`
  = settings/profile reset) and `onNotifyFactoryReset` (0x80D20).
- Per-device state (the maintainer's hypothesis): AppProjection has **no** per-phone persistent record (its PCL keys are all fixed
  names; the factory receiver's device list in liblinux-head-unit is RAM-only, rebuilt every boot for wired too). So
  "the wireless phone looks new" cannot by itself set the notice flag. Our side is stable across plugs: fixed SSID/PSK,
  BSSID = wlan0 MAC, same BT pairing (vendor bluez/vbtd store untouched). Only an AppSetup reset path writes 1; that is
  now caught in `dlt_aa_notice.txt` if it happens.
- NDG writes no persistence and mounts nothing over `/Data`.
- Front: AA comes to the front only from `CAAPCtrl::onCBVideoChange(true)` (phone's video-focus request) →
  `requestScreenTransition(1002)`; parked as *pending* until the start-up Confirm (`IsAgreed`).

**Logging (always on):**
- `android-auto/_aa_notice_probe.sh STAGE` reads the stored flag straight from the `/Data/mnt-wt|mnt-c|mnt-backup` file READ-ONLY
  (no injection, no PCL, no D-Bus) → `NOTICE_PROBE` lines in `log.txt` and `aa_notice_probe.log`. Stages: `85-before-ev-inject`,
  `85-after-ev-inject`, `76-start(before-native-helper)`, `76-after-native-helper`, `76-phone-connected+20s`,
  `76-notice-answered#N`, `76-before-teardown(…)` (+ `plug` if payload.sh calls it first). md5/mtime change = the store was written.
- native.log: `aastate:` (flag via AppProjection's own `pclKeyReadData`), `aawatch:` state changes incl. `NOTICE_SHOWN` /
  `NOTICE_ANSWERED … stored flag now …`, `AA_IDENTITY wpp WifiVersionResponse field N = "…"`; log.txt: `AA_IDENTITY bt=…`.
- `dlt_aa_notice.txt`: the car's DLT lines (dlt-convert -a, timestamps) for resets, notice, video focus, device name —
  appended at phone-connected+20 s, when the notice is answered, and at teardown.

**Workarounds — OFF by default, separately toggleable, TBD whether needed (RAM-only; unplug/STOP restores factory):**
- `AA_NOTICE_SKIP=1` → `notice skip`: the `cmp r12d,1` after the read becomes `cmp r12d,0x7f`, so a stored `1` no longer
  requests the notice. The stored value is never written (writing `0` would be persistent → only with the maintainer's OK).
- `AA_AUTO_OPEN=1` → `autoopen on`: once per phone connection, if AA is enabled, Confirm is done, the notice is not up
  and AA did not come to the front by itself within `AA_OPEN_DELAY` s (4), queue the factory slot `onCBVideoChange(true)`
  on AppProjection's main thread (= the phone's own request; factory gates apply).
- Manual (hub/shell): `echo fg > /run/ndg_aa/cmd`, `echo aastate > /run/ndg_aa/cmd`.
All refused unless the exact bytes match (`AA start-up landmarks … VALIDATED (0)`).

**Untested:** the VM has no phone and AppProjection is not running there; only offline byte checks + build. The car is the test.

## Hotspot options + session state for the hub
- **`AA_AP_SSH`** (full build only, default 0): while the AA hotspot is up, dropbear listens on **10.10.0.1:22 only**,
  key-only (the `SSH_PUBKEY` line of `<stick>/ndg-private.conf`, read like payload.sh; no key → skipped, we never ship
  one; no dropbear on the stick → skipped), firewall `-i wlan0 -s 10.10.0.0/24 -d 10.10.0.1 --dport 22 ACCEPT`, root's
  shell added to a RAM-only bind of `/etc/shells` if needed. Torn down with the AP (STOP / unplug / end of hold).
  log.txt: `S5b SSH UP on 10.10.0.1:22 … host key <fingerprint>` or `S5b SSH SKIPPED: …`.
  From the phone that runs AA: probably only if Android routes ordinary apps over the AA Wi-Fi. That Wi-Fi has no
  internet, so with mobile data on Android keeps cellular as the default network, and if AA joins it as an app-scoped
  (network-specifier) network, no other app can use it at all. Untested; try Termux `ssh root@10.10.0.1` (mobile data
  off if it times out). Reliable: a laptop/tablet joining the hotspot (2 clients max) with the per-stick PSK
  (in `native.log`, `cmd: start … <ssid> <psk> …`).
- **`AA_AP_HIDDEN`** (default 0, UNTESTED on car): `ignore_broadcast_ssid=1` → beacons without the SSID. The vendor's own
  AP config (CarPlay, `carplay_hidden`) and the reference projects default to a visible SSID. AA connects with the
  SSID/BSSID/PSK it gets over Bluetooth, but whether it actively probes for a hidden SSID is unknown → it may fail to
  find the AP. Hiding adds little: the SSID still appears in the phone's probe/association frames and the BSSID is always
  beaconed; the real protection is WPA2 with the per-stick random PSK. Recommendation: leave visible.
- **Session state** (`android-auto/_aa_session_watch.sh`, started by 76 and ideally by payload.sh at plug): `/tmp/.ndg_aa_session` =
  one line `<wired|wireless|none> <since_epoch> <updated_epoch>`, rewritten on change + every 30 s. wireless = a phone TCP
  connection ESTABLISHED on :5288; wired = AppProjection holds a `/dev/bus/usb` node open; updated older than 60 s =
  watcher not running. `/tmp/.ndg_aa_status` stays the wireless module's free-text progress line, not a session state.
