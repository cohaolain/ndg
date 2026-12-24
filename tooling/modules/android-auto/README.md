# aa-wireless — wireless Android Auto through the factory receiver

![Android Auto page](img/aa.jpg)

**What you see:** hub › Android Auto › Wireless: Start / Stop, "Start automatically when the stick is plugged in"
(`AA_WIRELESS_AUTO`), live status. With your phone paired over Bluetooth it connects by itself (5 GHz hotspot `InsterAA`).

## How it works (MurzzZ design; our 260128 binaries match their fingerprints)
`77-…full` runs `76-…native` in full mode:
1. Guards: firmware fingerprints, single instance (`/tmp/.ndg_aa76.pid`), **waits for AppProjection** (`AA_WAIT_APP`,
   180 s at plug).
2. `bin/ndg_aa_native.so` is injected into **AppProjection** (`bin/ndg_inject`, a guarded ptrace dlopen) and enables
   the factory wireless TcpServer (`:5288`); DPI patch `density N` (`AA_DPI`, 100-400).
3. 5 GHz AP: wpa_supplicant mode=2 + udhcpd on wlan0 (loads `bcmdhd` if wlan0 is missing early in boot), firewall:
   :5288 only from 10.10.0.0/24.
4. `bin/ndg_vbtd_bridge.so` is injected into **vbtd** (the Bluetooth daemon) to bridge the AA SPP/WPP channel; the
   vendor `ListenSPP` advertises AA. The phone gets WifiInfo (SSID/PSK/BSSID/IP), joins, and opens TCP 5288.
5. Holds the session (`PJ_HOLD`), re-arms on SPP close. Stop: hub Stop (`81`) or unplug, which tears down and
   restores normal Wi-Fi.

`PJ_WAIT` controls how long S9 waits for the phone before the shared hotspot is torn down. With `PJ_WAIT` unset (or
`0`), the wait is indefinite until the phone connects or Stop/WiFi teardown sets `STOPF`. It polls once per second for
the first minute, then every five seconds, and explicitly stopped waits finish with teardown status `0`. A positive
`PJ_WAIT` remains a finite override in seconds. The plug auto-start and re-arm paths and the developer Wi-Fi switch all
default `PJ_WAIT` to `0` while preserving an explicit caller override; wired AA does not set it. Run
`sh test_wireless_wait.sh` for the host test of S9 wait, Stop, finite timeout, launch defaults, and unchanged wired path.

**Race:** AA must win wlan0. At plug, home Wi-Fi/SSH is skipped when AA auto-start is on. A second instance is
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
- **AP country:** The shared Android Auto / CarPlay hotspot defaults to `PT`. If the car is in another country, put
  `COUNTRY=AU` (replace `AU` with your two-letter country code) in `<stick>/ndg-projection.conf`, one setting per line.
  This file is read as data, not executed. `AA_AP_COUNTRY` in the worker environment takes precedence; an invalid or
  absent value falls back to `PT`. Stop and start wireless projection to apply the change; it does not alter wired
  Android Auto or CarPlay. With the hotspot up, `cat /tmp/.ndg_ap_country` shows the selected code and
  `wl -i wlan0 country` shows the radio setting. If the phone reconnects repeatedly, compare these values with the
  country where the vehicle is operating before changing channels or Bluetooth settings. Remove the `COUNTRY` line
  and restart projection to restore the default. One Australian IONIQ 5 trial stopped recurring disconnects after
  selecting `AU`; this does not establish that every disconnect has the same cause.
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

## addioCable on the same car (`_addio.sh`, `addio-remove.sh`)

addioCable (LocalPaperAI's wireless CarPlay) installs itself persistently: a boot service
(`/etc/systemd/system/om-iap2-boot.service`) and its bundle in `/rw_data/om/iap2/`. It uses the same `wlan0` hotspot, the
same run folder (`/run/iap2bt`), the same binary name (`iap2bt`) and the same CarPlay library as NDG's wireless projection,
because both build on the ioniq5-mods bridge.

- At plug, `payload.sh` logs whether it is installed and running (`/tmp/.ndg_addio.json` for the hub).
- When NDG's wireless Android Auto or CarPlay starts (at plug or from the hub), and addioCable is running, NDG runs
  addioCable's own `iap2_bridge.sh off` first, once per boot. Nothing is deleted; its boot service starts it again on the
  next boot. This must happen before our start: its `off` kills every `iap2bt`, removes `/run/iap2bt` and restarts vbtd.
  If NDG's projection is already up, NDG leaves it alone and logs why.
- Projection settings › **addioCable found** › **Remove** (two taps) runs its own `uninstall --no-reboot`, then restarts
  NDG's wireless Android Auto / CarPlay if they were running. This is the one NDG action that permanently changes
  something NDG did not create, so it only runs from that confirmed button. To put addioCable back, use its own stick
  installer.
