#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Wireless AA: native receiver self-test (no phone)
# MENU-DESC: Loads our helper into AppProjection and checks the car's own AA server opens :5288. ~1 min, no Wi-Fi change.
# Native wireless Android Auto through the FACTORY receiver (MurzzZ design; our 260128 == their Appendix A).
# RAM-ONLY: process memory + /run tmpfs + iptables + a tmpfs wpa_supplicant AP. Nothing on disk. No CAN, no MICOM.
#
#   NDG_AA_MODE=selftest (default, this menu row)  : S0-S3 + selftest (PTY plays the phone; 127.0.0.1:5288)
#   NDG_AA_MODE=full     (77-… menu row)           : parked + phone BT-paired with the car:
#      S4 5 GHz AP (wpa_supplicant mode=2 + udhcpd, from 75)   S5 firewall: :5288 only from 10.10.0.0/24
#      S6 native 'start' (WifiInfo = our AP: ip 10.10.0.1:5288, SSID/PSK/BSSID)   S7 inject+arm the vbtd SPP bridge
#      S8 vendor ListenSPP(AA UUID)   S9 wait for: SPP_CONNECTED -> RX/TX first bytes -> TCP_LISTENING ->
#      PHONE_TCP_CONNECTED -> NATIVE_CONNECTED_DEVICE=1 ; then HOLD the session in the background
#      (PJ_HOLD s, default 86400) so the menu is free; unplug = teardown.
# NDG_AA_MODE=wired: S0-S3 only = the helper in AppProjection for the USB cable: AA size (DPI),
#      first-use notice skip, auto-open, navigation priority (AA_NAV_FOCUS). No hotspot, no vbtd, no Bluetooth bridge, no vbtd-51 fingerprint (head units without
#      Wi-Fi run vbtd-63). Used at plug / after a settings change when wireless AA is off or the unit has no Wi-Fi chip.
#   NDG_REVERT=1 : teardown everything we started + restart AppProjection (unmaps the helper). The vbtd bridge stays
#                  mapped but DISARMED (vendor handler pointer restored) - vbtd is never restarted by us.
# Options: PJ_SSID PJ_PSK PJ_CH(149) PJ_WAIT(0 = until phone/STOP) PJ_HOLD(86400) PJ_PHONE(bdaddr pin, optional) AA_VER16=1 AA_FORCE=1
# AA first-use notice / auto-open (late, the maintainer): LOGGING always; the two workarounds are OFF by default,
#   separately toggleable, "TBD whether needed":
#   AA_NOTICE_SKIP=1  RAM-only 1-byte patch: a stored "1" no longer requests the first-use notice (stored value untouched)
#   AA_AUTO_OPEN=1    once per phone connection, queue the factory slot onCBVideoChange(true) if AA is not in front
#                     AA_OPEN_DELAY s (4) after it is enabled and the start-up Confirm is done
#   Evidence: android-auto/_aa_notice_probe.sh reads the stored flag from /Data READ-ONLY at each stage (NOTICE_PROBE lines ->
#   aa_notice_probe.log), aastate/aawatch in native.log, AA_IDENTITY lines, dlt_aa_notice.txt (car's DLT, timestamps).
. "$(dirname "$0")/../_common.sh"
. "$(dirname "$0")/projection-config.sh"
. "$(dirname "$0")/_aa_state.sh"
sv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
# AA_FAST_START (MODULES.conf android-auto, default 1; env overrides): the faster bring-up. 0 = the previous flow step for
# step (every fast-only part below sits behind "$FAST" = 1). What it changes:
#   S0  the 4 firmware fingerprints run in parallel in the background, joined (fail-closed: missing/late = mismatch)
#       before anything is injected; the notice probe is skipped when payload.sh's plug probe already logged this boot
#   S2  one stable-pid wait, not two (_aa_pid.sh trusts the pid it just confirmed), but never before uptime
#       AA_FAST_MIN_UP (45 s): the app manager's one AppProjection restart was seen at ~37 s
#   S3  the fixed 1 s sleeps become polls of native.log for each command's answer (max 3 s each)
#   S4/S7 the shared AP and the vbtd bridge come up in the background right after the fingerprints, joined before S6/S8
#   S2b ListenSPP waits (bounded, AA_SHIM_WAIT 40 s) for the EV model / cluster TBT shims that are switched on to be armed
#       in AppProjection, so the phone's first service discovery has them (idea: Oldcustard 59baa46 / 749aeda)
#   S8/S9 ListenSPP retried while vbtd's adapter is not ready (up to AA_SPP_READY_WAIT 45 s), then re-asserted every
#       AA_SPP_KEEPALIVE s (15; 0 = off) until the phone's Bluetooth link opens, at most AA_SPP_KEEPALIVE_MAX s (180),
#       re-arming the bridge if vbtd restarted (idea: beckershoff 19cc94f, from Fidel10)
#   guard: AppProjection restarted after our inject and before the phone connected -> clean teardown + ONE fresh start
FAST=$(sv AA_FAST_START); FAST=${AA_FAST_START:-${FAST:-1}}; [ "$FAST" = 1 ] || FAST=0; [ "${NDG_REVERT:-0}" = 1 ] && FAST=0
export AA_FAST_START=$FAST   # _aa_pid.sh (here and in bridge-ensure.sh) reads it
# AP options: AA_AP_HIDDEN=1 -> no SSID in beacons (ignore_broadcast_ssid=1; UNTESTED on car: the phone
#   must then actively probe for it).
# >>> mod:ssh
# AA_AP_SSH=1 (full build) -> dropbear on 10.10.0.1:22 while the AP is up, key-only (SSH_PUBKEY from <stick>/ndg-private.conf),
#   :22 only from 10.10.0.0/24, torn down with the AP.
APS=$(sv AA_AP_SSH); APS=${AA_AP_SSH:-${APS:-0}}; [ "$(sv DEBUG_TOOLS)" = 1 ] || [ -n "${AA_AP_SSH:-}" ] || APS=0 # developer tool
APH=$(sv AA_AP_HIDDEN); APH=${AA_AP_HIDDEN:-${APH:-$PROJ_HIDDEN}}; APS=0
ap_extra_down(){ :; }   # no-op unless the ssh module is in this build
SSHD=/run/.ndg_aa_ssh   # set to the exec-capable tmpfs in S1 (before the unplug watchdog forks)
ap_extra_down(){
  [ -f "$SSHD/pid" ] && kill "$(cat "$SSHD/pid")" 2>/dev/null
  for p in $(pidof dropbear 2>/dev/null); do case "$(tr '\0' ' ' 2>/dev/null <"/proc/$p/cmdline")" in *"$SSHD/dropbear"*) kill "$p" 2>/dev/null;; esac; done
  while iptables -D INPUT -i "$W0" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 22 -j ACCEPT 2>/dev/null; do :; done
  grep -q " /etc/shells " /proc/mounts 2>/dev/null && [ -f "$SSHD/shells.bound" ] && umount /etc/shells 2>/dev/null
  rm -rf "$SSHD"; }
# <<< mod:ssh
probe(){ [ -f "$(dirname "$0")/_aa_notice_probe.sh" ] && sh "$(dirname "$0")/_aa_notice_probe.sh" "$1" >>"$L" 2>&1
  ndg_scrub_cp /tmp/.ndg_aa_notice.log "$OUT/aa_notice_probe.log"; }
# On the bring-up path the probe runs in the BACKGROUND: it is read-only evidence (the store file is not touched by the
# helper), but on a fresh boot its one-off file search over /Data took 50-100 s (on-car: S0 probe finished at uptime
# 68-120 s while AppProjection was already up) and held the whole wireless start back by that much.
probe_bg(){ ( probe "$1" ) </dev/null >/dev/null 2>&1 & }
dltgrab(){   # the car's own DLT lines about the notice / resets / video focus / device identity, with timestamps
  PAT='handleSystemDefaultSet|onNotifySystemDefaultSet|NotifySystemDefaultSet|slotFactoryResetAll|FactoryReset|ResetAll|onNotifyFactoryReset|INITPOPUP|init poup|init popup|InitPopup|handleSystemPopupResponse|onCBServiceDiscoveryRequest|callbackServiceDiscoveryRequest|onCBVideoChange|pending. IsAgreed|requestScreenTransition|updatePendingVideoFocus|onStandbyStatus|IsAgreed|Let.s Start Android Auto|Connected  AndroidAuto|Enabled  AndroidAuto'
  ndg_raw && PAT="$PAT|updateDevName|DevName|setBTConnectInfo"   # PRIVACY: phone name / BT connect lines only with LOG_RAW=1
  [ -n "${2:-}" ] && PAT=$2   # $2 = another pattern, $3 = its file in $OUT, $4 = how many of the newest DLT files (4)
  { echo "### $1 $(ts) uptime $(cut -d' ' -f1 /proc/uptime)"
    for f in $(ls -t /log_data/dltlog/* 2>/dev/null | head -n "${4:-4}"); do echo "== $f"
      if command -v dlt-convert >/dev/null 2>&1; then dlt-convert -a "$f" 2>/dev/null | grep -E "$PAT" | tail -n 200
      else strings "$f" 2>/dev/null | grep -E "$PAT" | tail -n 150; fi; done; } 2>&1 | ndg_scrub >> "$OUT/${3:-dlt_aa_notice.txt}"; }
# Hold phase: a phone session that ends while the hold runs (the phone's TCP connection on :5288 is gone; the phone
# normally comes back by itself) used to leave nothing on the stick: native.log / vbtd.log were last copied 20 s after the
# first connect. drop_report N HOLD_S writes what tells the causes apart, at the drop:
#   log.txt             the helper's and the bridge's lines since the last report (who closed first: Bluetooth, TCP),
#                       the hotspot's station events (did the phone leave the Wi-Fi, and with which reason), the stations
#                       still associated (signal, failed / retried frames), the Wi-Fi driver's kernel lines
#   dlt_aa_drop.txt     the head unit's own reason, from its DLT: a ByeBye from the phone (and its reason), a ping timeout,
#                       a TCP error, a framing error
#   native.log, vbtd.log copied again (also once a minute while held, when they grew)
AA_DROP_PAT='BYEBYE|[Bb]ye[Bb]ye|UNRECOVERABLE_ERROR|TCP_CONNECTION_ERROR|handleTcpConnectionError|Ping Timeout|[Ff]raming [Ee]rror|Disconnected +AndroidAuto|was disconnected from the mobile|disconnect from client|WifiDisconnect|AA-TCP'
# Untested (only with Untested features on; after addioCable, not seen on our car): while a phone holds the wireless session,
# the Bluetooth daemon is told not to auto-connect. With a second paired phone that is not in the car it otherwise pages
# for it every 1-3 minutes on the antenna the Wi-Fi chip shares, heard as short audio / video stutters. "pause" when the
# phone's connection is up, "resume" when it is lost and at teardown; the marker is in RAM, so a reboot starts factory.
# A run that finds the marker without a session (a hold that died) resumes first.
BTPG=/tmp/.ndg_bt_page_paused
bt_page(){
  case "$1" in
    pause) grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null || return 0; [ -f "$BTPG" ] && return 0; _b=false;;
    *) [ -f "$BTPG" ] || return 0; _b=true;;
  esac
  _r=$(T 3 dbus-send --session --type=method_call --print-reply --reply-timeout=2000 --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 \
       org.bluez.Adapter.Adapter.v2_0.setAutoConnectableAttribute boolean:$_b 2>&1 | tr -s ' \n' ' ' | cut -c1-120)
  if [ "$_b" = false ]; then : > "$BTPG"
    _r2=$(T 3 dbus-send --session --type=method_call --print-reply --reply-timeout=2000 --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 \
          org.bluez.Adapter.Adapter.v2_0.StartAutoConnect uint32:0 2>&1 | tr -s ' \n' ' ' | cut -c1-120)
    mark "Bluetooth auto-connect paused for this session (untested): $_r; stop current: $_r2"
  else rm -f "$BTPG"; mark "Bluetooth auto-connect back on: $_r"; fi; }
drop_report(){
  mark "session lost #$1 after ${2}s held: no phone connection on :5288 (evidence: lines below, dlt_aa_drop.txt, native.log, vbtd.log)"
  { echo "-- helper + Bluetooth bridge since the last report --"; { tail -n +$((${_rn:-$_n0}+1)) "$NLOG"; tail -n +$((${_rv:-$_v0}+1)) "$VLOG"; } 2>/dev/null | grep -v "aawatch:" | tail -n 40
    echo "-- hotspot station events (wpa_supplicant, epoch times) --"; grep -E "AP-STA-|EAPOL|deauth|disassoc|AP-DISABLED" /run/ndg_projection_ap/wpa.log 2>/dev/null | tail -n 8
    echo "-- stations associated now --"; _sd=$(T 4 iw dev "$W0" station dump 2>/dev/null | grep -iE "^Station|signal|inactive|tx failed|tx retries|bitrate|connected time")
    [ -n "$_sd" ] && echo "$_sd" || T 4 wpa_cli -p /run/ndg_projection_ap/ctrl -i "$W0" all_sta 2>&1 | grep -iE "^[0-9a-f]{2}:|signal|rx_packets|tx_packets|inactive|connected_time|Failed"
    echo "-- kernel, Wi-Fi driver --"; dmesg 2>/dev/null | grep -iE "dhd|cfg80211|$W0" | tail -n 12; } 2>&1 | ndg_scrub >>"$L"
  _rn=$(wc -l < "$NLOG" 2>/dev/null); _rn=${_rn:-0}; _rv=$(wc -l < "$VLOG" 2>/dev/null); _rv=${_rv:-0}   # own counters: the hold's end check keeps reading from _n0
  ndg_scrub_cp "$NLOG" "$OUT/native.log"; ndg_scrub_cp "$VLOG" "$OUT/vbtd.log"
  ( dltgrab "session lost #$1" "$AA_DROP_PAT" dlt_aa_drop.txt 8; ndg_sync_bg ) </dev/null >/dev/null 2>&1 & }
MODE="${NDG_AA_MODE:-selftest}"
BIN="$NDG_CODE/bin"
# 240710 (cheesedasher): AppProjection / head-unit / receiver only. Its vbtd-51 is not listed (never checked against
# the bridge), so a wireless start there needs TRY_UNTESTED=1 (see fp_generic_ok); wired mode runs without it.
EXP_APP=8f0096bcc0734d4c9766c15bac54c42f302ed7057182c2573b5ac543913960e3,726c69ce627e9183771d11bdfac9acf9d92286a9b6c1a0d88bfbd6b5ac5a7d50,2ee895c2dcd3574150095ad2dfc51c7b651f5d269e549814f319e144e96afde8,282841b2221205a4aa5cf89857848e48af20bd9c963b9280df2754a1a2bc0a55
EXP_LHU=11048155923138422fa3028017172761d6b40810d344d697e87669336ec95267,59c31ae0359a8720e75afc3ee3037c3c18f15ffba71347fb46dd5d9691726865,791a6321ad200be2019906a19170869a676e7067c9402cb7a14b7cca6f1b02aa,8ede4130ca78f39002bb9ef2819f2bda34e6e6778ddf77213b1c408785a93348
EXP_VBT=55e21d077082e97f56fb113a1d3b216c0f2e63aa02fc4cd754a6593bc6cec9e0,e3347501b573d90e533ee915268d9cbe0a00931d8063d082e427c2af3061a387,36276845dce4d3ff0e7236d30b6e011762f57a3333e22708b37ada248b630b16
EXP_RCV=124796e1c62220f62471d4ea8fb0372fdf90049aca698cd2284c594d26541718,0d71cefcd2b091c00cf6bc027c71b03552151ffa652bfef6d484534b94e5c563,4b676f817032513515967ed2dd308e811b737858b9ad180990fec70336e838dd,70e12aed5a5b5c450ad8498dd5fcf75b2946f5f82f0d52df0a1a9f1e2d6c5561
# Unlisted builds: an AppProjection / liblinux-head-unit not listed above is tried automatically (no opt-in) - the native
# helper derives what the wireless start needs at run time and refuses by itself if anything does not check out
# (native.log "GENERIC mode", wireless start only); this can only improve the chances of connecting, never make them
# worse. An unlisted vbtd-51 still needs TRY_UNTESTED=1: the vbtd bridge finds vbtd-51's landmarks by symbol name and
# byte-checks the receive handler before hooking (bridge-ensure.sh stops unless vbtd.log says "landmarks VALIDATED"), but
# NOT checked at run time is the layout of vbtd's connection table and receive event (7 slots x 0xB0, field offsets; the
# same on 260128 / 260319 / 260820) - on a build where it differs the bridge should find no link, but that is untested.
# libreceiver-lib stays strict: its shims pin addresses (byte-identical across every validated build).
fp_generic_ok(){ case "$1" in
  /app/bin/AppProjection|/app/lib/liblinux-head-unit.so) return 0;;                                  # native helper: automatic run-time fallback, no opt-in
  /app/bin/vbtd-51) grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null;;                  # vbtd bridge on an unlisted build: behind Untested features
  *) return 1;; esac; }
# what the Android Auto page shows on a refusal: say so when "Untested features" would let this build be tried
_fpstrict=0
fp_refuse(){ if [ "$_fpstrict" = 0 ] && ! grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null; then
    mark "REFUSED: new firmware build, not validated - switch on Untested features (NDG Settings) to try it"
  else mark "REFUSED: firmware differs from the validated build"; fi; }
D=/run/ndg_aa; CMD=$D/cmd; VCMD=$D/vbtd_cmd; NLOG=$D/native.log; VLOG=$D/vbtd.log
# key: payload.sh exports the per-stick one; a start from the hub / a re-arm reads the same file (on-car: a re-armed start
# used a random key, and CarPlay then refused the shared AP as "different config")
[ -n "$PJ_PSK" ] || PJ_PSK=$(tr -cd 'A-Za-z0-9' 2>/dev/null <"$USB_ROOT/.ndg_aa_psk" | head -c 32); [ ${#PJ_PSK} -ge 12 ] || PJ_PSK=""
PJ_SSID="${PJ_SSID:-$PROJ_SSID}"; [ -n "$PJ_PSK" ] || PJ_PSK=$(tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 16)   # random fallback: the phone gets the key over BT (WifiInfo) each connection; payload.sh exports a per-stick one
[ ${#PJ_PSK} -ge 8 ] || PJ_PSK="ndg$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 13)"; CH="${PJ_CH:-$PROJ_CH}"; FREQ=$((5000 + CH * 5))
PJ_WAIT="${PJ_WAIT:-0}"; PJ_HOLD="${PJ_HOLD:-86400}"; # : 0 = wait until phone/STOP; hold = until unplug / STOP
case "$PJ_WAIT" in ''|*[!0-9]*) PJ_WAIT=0;; esac
IP=10.10.0.1; W0=wlan0
# ONE instance (on-car: a tapped 77 + the auto-start 77 ran together; the 2nd one rebuilt the hotspot and
# re-armed the bridge under the live session -> AA dropped after ~1 min). Revert mode is never blocked.
# The lock (/tmp/.ndg_aa76.pid, see _aa_state.sh) is the WIRELESS session only: the short wired/selftest runs use their
# own (/tmp/.ndg_aa76w.pid), otherwise the hub read a wired helper run as "wireless AA starting". A full start waits for
# a wired run to finish (S0-S3 only); a wired run is skipped while wireless runs (the full run applies the same settings).
LOCKP=$AA_LOCKP; LOCKW=/tmp/.ndg_aa76w.pid
_w_pid(){ _p=$(cat "$LOCKW" 2>/dev/null); [ -n "$_p" ] && [ "$_p" != $$ ] && [ -d "/proc/$_p" ] && tr '\0' ' ' 2>/dev/null <"/proc/$_p/cmdline" | grep -q "android-auto/wireless.sh" && echo "$_p"; }
if [ "${NDG_REVERT:-0}" != 1 ]; then
  [ "${NDG_AA_MODE:-selftest}" = full ] && { _i=0; while [ -n "$(_w_pid)" ] && [ "$_i" -lt 60 ]; do sleep 1; _i=$((_i+1)); done; }
  # check-and-claim under a short mkdir lock (two starts in the same second both saw "no owner" before)
  _lk=/tmp/.ndg_aa76.lk; _i=0; while ! mkdir "$_lk" 2>/dev/null; do _i=$((_i+1)); [ "$_i" -ge 20 ] && { rm -rf "$_lk"; mkdir "$_lk" 2>/dev/null; break; }; sleep 0.25; done
  _op=$(aa_owner_pid)
  if [ -n "$_op" ] && [ "$_op" != $$ ]; then rmdir "$_lk" 2>/dev/null
    echo "wireless AA is already running (pid $_op) - not starting a second copy. Stop it first (81) or tap Start again to restart it."; exit 0; fi
  if [ "${NDG_AA_MODE:-selftest}" = full ]; then echo $$ > "$LOCKP"
  else
    _op=$(_w_pid); [ -n "$_op" ] && { rmdir "$_lk" 2>/dev/null; echo "the Android Auto helper is already being set up (pid $_op)"; exit 0; }
    echo $$ > "$LOCKW"
  fi
  rmdir "$_lk" 2>/dev/null
fi
# release our lock on every exit through finish (a stale pid is ignored by readers anyway, but a clean file avoids doubt)
finish(){ command -v aa_timings >/dev/null 2>&1 && aa_timings   # breakdown even on an early exit (stop / inject fail / timeout)
  for _lf in "$LOCKP" "$LOCKW"; do [ "$(cat "$_lf" 2>/dev/null)" = "$$" ] && rm -f "$_lf"; done
  echo "== module $MOD done rc=${1:-0} $(ts) -> $OUT ==" >>"$L"; ndg_sync_bg; exit "${1:-0}"; }
STOPF=/tmp/.ndg_aa_stop; [ "${NDG_REVERT:-0}" = 1 ] || rm -f "$STOPF"   # android-auto/wireless-stop.sh creates it -> clean teardown
PHT=/tmp/.ndg_aa_phase.$$; rm -f "$PHT"   # last mark's uptime: every mark logs the gap since the one before (aa_timings sums it up)
AAUUID="4DE17A00-52CB-11E6-BDF4-0800200C9A66"
FORCE=""; [ "${AA_FORCE:-0}" = 1 ] && FORCE=" force"
pidof1(){ for p in $(pidof "$1" 2>/dev/null); do echo "$p"; return; done; }
send(){ [ -p "$1" ] && { [ "$FAST" = 1 ] && { fifo_put "$1" "$2"; return $?; }; echo "$2" > "$1"; return 0; }; echo "  (no command FIFO $1)" >>"$L"; return 1; }
# fast mode: a FIFO whose reader died (AppProjection restarted under us) would block `echo >` forever: write it from a
# subshell and give up after 3 s (a flag file, not kill -0, tells us it finished)
fifo_put(){ _ff=/tmp/.ndg_aa_fput.$$; rm -f "$_ff"; ( echo "$2" > "$1" && : > "$_ff" ) </dev/null >/dev/null 2>&1 & _fq=$!; _fi=0
  while [ ! -f "$_ff" ] && [ "$_fi" -lt 12 ]; do sleep 0.25; _fi=$((_fi+1)); done
  [ -f "$_ff" ] && { rm -f "$_ff"; return 0; }; kill -9 "$_fq" 2>/dev/null; echo "  (command FIFO $1: no reader within 3 s - helper gone?)" >>"$L"; return 1; }
# fast mode: lines of native.log now / wait (0.25 s steps, max $3 quarter-seconds) for PATTERN in lines after line $1
nlc(){ _c=$(wc -l < "$NLOG" 2>/dev/null); echo "${_c:-0}"; }
nl_wait(){ _nw=0; while [ "$_nw" -lt "${3:-12}" ]; do tail -n +$(($1+1)) "$NLOG" 2>/dev/null | grep -qE "$2" && return 0; sleep 0.25; _nw=$((_nw+1)); done; return 1; }
# S3 settle: the old flow slept 1 s after a command; fast mode waits for the command's answer line instead (max 3 s)
settle(){ if [ "$FAST" = 1 ]; then nl_wait "$1" "$2" 12; else sleep 1; fi; }
# S2b (fast mode): state of each shim that must be in AppProjection before ListenSPP: none (off / not for this car / not
# in this build) | want (switched on, not armed yet) | armed | refused (its own start refused / failed this run)
T0F=/tmp/.ndg_aa_fast.t0; EV_A0=0; EV_R0=0; EV_PRE=0
shim_tbt(){ echo none; }
shim_ev(){ echo none; }
# >>> mod:aa-cluster-tbt
shim_tbt(){ _pc=$(sv AA_PRECOND)
  { [ "$(sv AA_CLUSTER_TBT)" = 1 ] || [ "$_pc" = 1 ] || [ "$_pc" = 2 ]; } && [ -f "$NDG_MODS/aa-cluster-tbt/arm.sh" ] || { echo none; return 0; }
  _st=$(cat /tmp/.ndg_aa_tbt_status 2>/dev/null)   # its arm.sh's last progress line (mark)
  if grep -q aa_nav.so "/proc/$P/maps" 2>/dev/null; then
    case "$_st" in *"RECEIVER ARMED"*|*FOLLOWER*|*"follower did not start"*|*AA_TBT_VER16*|*"NOTE: "*|*"READY:"*) echo armed; return 0;; esac; fi
  if [ /tmp/.ndg_aa_tbt_status -nt "$T0F" ]; then case "$_st" in *REFUSED*|*"STOP:"*|*"wrote nothing"*) echo refused; return 0;; esac; fi
  echo want; }
# <<< mod:aa-cluster-tbt
# >>> mod:ev-model
ev_cnt(){ _c=$(grep -cE "$1" /tmp/ev_aa_model.log 2>/dev/null); echo "${_c:-0}"; }
shim_ev(){ [ "$(sv AA_EV_MODEL)" = 1 ] && [ -f "$NDG_MODS/ev-model/arm.sh" ] || { echo none; return 0; }
  # EV model = EV car: payload.sh appends EV_MODEL_OK= to ndg_car.conf a moment after writing it (wait for the LINE)
  _ok=$(sed -n 's/^EV_MODEL_OK=\([01]\)$/\1/p' /tmp/.ndg_car.conf 2>/dev/null | tail -n 1)
  [ "$_ok" = 0 ] && { echo none; return 0; }
  if [ "$_ok" = 1 ] && grep -q ev_aa_model.so "/proc/$P/maps" 2>/dev/null; then
    { [ "$EV_PRE" = 1 ] || [ "$(ev_cnt 'ARMED:|arm: already armed')" -gt "$EV_A0" ]; } && { echo armed; return 0; }
    [ "$(ev_cnt 'NOT validated|arm: REFUSED|arm: FAILED')" -gt "$EV_R0" ] && { echo refused; return 0; }; fi
  echo want; }
# <<< mod:ev-model
# fast mode: our helper must still be in AppProjection until the phone is connected. The app manager may restart
# AppProjection early in boot (seen at ~37 s); the helper dies with it and the phone would find nothing. Then: clean
# teardown and ONE fresh start of this script (same pid, same lock), which waits for the new AppProjection.
helper_check(){ grep -q ndg_aa_native.so "/proc/$P/maps" 2>/dev/null && return 0
  if [ -z "${AA_FAST_RERUN:-}" ]; then mark "$1: AppProjection pid $P went away / lost our helper (restarted) - tearing down and starting once more"
    teardown "appprojection-restarted-$1"; echo "== module $MOD re-run (AA_FAST_RERUN=1) $(ts) ==" >>"$L"
    exec env AA_FAST_RERUN=1 NDG_AA_MODE="$MODE" sh "$0"
  fi
  mark "STOP: AppProjection restarted again after our helper was injected ($1)"; teardown "appprojection-restarted-$1"; finish 5; }
# fast mode, S9: until the phone's Bluetooth link opens, re-assert ListenSPP every AA_SPP_KEEPALIVE s (15; 0 = off) for at
# most AA_SPP_KEEPALIVE_MAX s (180): a record registered while vbtd's stack was still settling can be lost. A vbtd restart
# (new pid) = the bridge is gone with it -> bridge-ensure.sh again. Never once SPP_CONNECTED was seen (mid-connect).
# (beckershoff 19cc94f, from Fidel10's aa-on.sh; setConnectableAttribute deliberately NOT called: a write we never needed.)
spp_keepalive(){ _kai=${AA_SPP_KEEPALIVE:-15}; [ "$_kai" -gt 0 ] 2>/dev/null || return 0
  case "$got" in *"[SPP_CONNECTED]"*) return 0;; esac
  [ "$i" -le "${AA_SPP_KEEPALIVE_MAX:-180}" ] || return 0
  [ $((i - ${_ka:-0})) -ge "$_kai" ] || return 0; _ka=$i
  # CarPlay's worker registered its iAP2 / CarPlay services with vbtd: re-registering ours then got 13 (2026-12-17) and
  # may push CarPlay's out. While it runs, leave the registrations alone (S8's own ListenSPP stays).
  _cpw=$(cat /tmp/.ndg_carplay.pid 2>/dev/null)
  if [ -n "$_cpw" ] && [ -d "/proc/$_cpw" ]; then [ "${_kacp:-0}" = 1 ] || { _kacp=1; echo "  S9 keepalive paused: CarPlay is running (pid $_cpw)" >>"$L"; }; return 0; fi
  _cv=$(pidof1 vbtd-51)
  if [ -n "$_cv" ] && [ "$_cv" != "$V" ]; then mark "S9 keepalive: vbtd restarted (pid $V -> $_cv) - re-arming the shared bridge"
    run 45 sh "$NDG_MODS/android-auto/bridge-ensure.sh" "$STG" "$L" "$PROJ_VBT_HASHES"; V=$_cv; fi
  _kr=/tmp/.ndg_aa_ka.$$
  T 2 dbus-send --session --type=method_call --print-reply --reply-timeout=700 --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 \
    org.bluez.Adapter.Adapter.v2_0.ListenSPP string:"$AAUUID" string:"Android Auto" >"$_kr" 2>&1
  echo "  S9 keepalive +${i}s: ListenSPP re-asserted: $(tr -s ' \n' ' ' < "$_kr" 2>/dev/null | cut -c1-160)" >>"$L"; rm -f "$_kr"; }
wait_log(){ i=0; while [ $i -lt "$3" ]; do grep -qE "$2" "$1" 2>/dev/null && return 0; sleep 1; i=$((i+1)); done; return 1; }
# /tmp/.ndg_aa_status = the WIRELESS start's progress line (the AA page + session watcher read it): only full mode
# writes it. A wired/selftest run's "receiver libraries ready" / "WIRED helper ready in AppProjection" lines made the page
# show "Starting..." for wireless AA that was never started.
mark(){ _up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null); _up=${_up:-0}
  _pl=$(cat "$PHT" 2>/dev/null); echo "$_up" > "$PHT" 2>/dev/null; _d=""
  [ -n "$_pl" ] && _d=$(A="$_up" B="$_pl" awk 'BEGIN{d=ENVIRON["A"]-ENVIRON["B"]; if(d<0)d=0; print "+" int(d*10+0.5)/10 "s"}')
  echo "### up=$_up${_d:+ $_d} $*" >>"$L"
  [ "$MODE" = full ] && printf '%s %s\n' "$(ts)" "$*" > /tmp/.ndg_aa_status 2>/dev/null; return 0; }
# the ordered bring-up timeline: the gap before each step, from the ### up= marks, with the slowest steps called out.
# Where the ~20-45 s to a connected phone actually goes. Printed once (full mode) at the connect decision and at exit.
aa_timings(){ [ -n "$_TIMED" ] && return 0; _TIMED=1; [ "$MODE" = full ] || return 0; [ -f "$L" ] || return 0
  { echo "===== AA start timing: gap before each step (from the up= marks) ====="
    awk '/^### up=/ { up=$2; sub(/^up=/,"",up); up=up+0
           line=$0; sub(/^### up=[^ ]+ /,"",line); sub(/^\+[0-9.]+s /,"",line)
           if (seen) { n++; dd[n]=up-prev; ll[n]=line }
           prev=up; seen=1 }
         END { for (i=1;i<=n;i++){ x=int(dd[i]*10+0.5)/10; print "  +" x "s  " ll[i] }
               for (i=1;i<=n;i++) for (j=i+1;j<=n;j++) if (dd[j]>dd[i]) { t=dd[i];dd[i]=dd[j];dd[j]=t; s=ll[i];ll[i]=ll[j];ll[j]=s }
               print "  --- slowest steps ---"
               for (i=1;i<=n && i<=6;i++){ x=int(dd[i]*10+0.5)/10; print "  +" x "s  " ll[i] } }' "$L"
    echo "===== end timing ====="; } >>"$L"; }
# a Stop (81) / restart during bring-up: honoured between stages, not only once S9 is reached
chk_stop(){ [ -f "$STOPF" ] || return 0; mark "STOPPED during bring-up ($1) - Stop / restart requested"; teardown "stop at $1"; finish 0; }

# ---------------------------------------------------------------- teardown (idempotent; used by revert/unplug/timeout)
teardown(){
  echo "== teardown ($1) $(ts) ==" >>"$L"
  bt_page resume
  # fast mode: let a background AP acquire / bridge arm finish first (each is bounded to ~45-60 s) so release wins
  [ -n "${BGD:-}" ] && { bg_rc ap 100 >/dev/null; bg_rc br 50 >/dev/null; rm -rf "$BGD"; BGD=""; }
  _cp_pid=$(cat /tmp/.ndg_carplay.pid 2>/dev/null)
  if [ -z "$_cp_pid" ] || ! kill -0 "$_cp_pid" 2>/dev/null; then send "$VCMD" disarm 2>/dev/null
  else echo "CarPlay worker pid $_cp_pid still owns the shared bridge; leaving vbtd hook armed" >>"$L"; fi
  send "$CMD" stop 2>/dev/null
  send "$CMD" aastate 2>/dev/null; send "$CMD" "autoopen off" 2>/dev/null; send "$CMD" "notice factory" 2>/dev/null; sleep 2
  probe "76-before-teardown($1)"; dltgrab "teardown"
  T 6 dbus-send --session --type=method_call --print-reply --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 \
    org.bluez.Adapter.Adapter.v2_0.StopListenSPP string:"$AAUUID" string:"Android Auto" >>"$L" 2>&1
  while iptables -D INPUT -i "$W0" -p tcp --dport 5288 -s 10.10.0.0/24 -j ACCEPT 2>/dev/null; do :; done
  while iptables -D INPUT -p tcp --dport 5288 -j DROP 2>/dev/null; do :; done
  ap_extra_down
  sh "$NDG_MODS/android-auto/projection-ap.sh" release aa >>"$L" 2>&1
  # our one-instance lock: released by whoever ends the session (bring-up process or hold subshell)
  _lp=$(cat "$LOCKP" 2>/dev/null); { [ "$_lp" = "$$" ] || [ "$_lp" = "${_me:-x}" ]; } && rm -f "$LOCKP"
  ( sh "$NDG_MODS/android-auto/bridge-reconcile.sh" ) >/dev/null 2>&1 </dev/null &
  ndg_scrub_cp "$NLOG" "$OUT/native.log"; ndg_scrub_cp "$VLOG" "$OUT/vbtd.log"; ndg_sync_bg
}

if [ "${NDG_REVERT:-0}" = 1 ]; then
  sec "REVERT 76"; teardown revert
  P=$(pidof1 AppProjection); [ -n "$P" ] && grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null && { kill "$P"; echo "restarted AppProjection (pid $P) to unmap the helper" >>"$L"; }
  sleep 6; echo "AppProjection now pid=$(pidof1 AppProjection)" >>"$L"; finish 0
fi

sec "S0 guards (mode=$MODE)"
AAPRIO=0; [ "$(cat /tmp/.ndg_aa_prio 2>/dev/null)" = "$$" ] && { AAPRIO=1; echo "  start-up priority: nice -10 until the phone can connect (untested; AA_START_PRIO=0 keeps it off)" >>"$L"; }
[ -f "$BTPG" ] && { echo "  a Bluetooth auto-connect pause was left over from an earlier session - switching it back on" >>"$L"; bt_page resume; }
case "$MODE" in selftest|full|wired) ;; *) mark "REFUSED: unknown NDG_AA_MODE=$MODE"; finish 2;; esac
mark "S0 starting wireless Android Auto (checks)"   # replaces the previous run's last line at once (full mode only)
# no Wi-Fi chip (pcb_version 11/12, payload.sh WIFI_HW=0 -> core/_support.sh AA_WIRELESS_OK=0): wireless AA cannot work; wired can
if [ "$MODE" = full ] && grep -q '^AA_WIRELESS_OK=0' /tmp/.ndg_car.conf 2>/dev/null; then
  mark "REFUSED: this head unit has no Wi-Fi chip (pcb_version $(sed -n 's/^PCB=//p' /tmp/.ndg_car.conf)) - wireless Android Auto is not possible; the USB-cable features still work"; finish 2; fi
# READ-ONLY evidence, meant to run before we inject anything: inline when the store's file list is already known
# (a few small reads), in the background when the slow one-off /Data search would still have to run first.
if [ "$FAST" = 1 ]; then
  # the plug-time probe (payload.sh) already logged the stored flag before anything of ours ran: no second read here
  if grep -q "NOTICE_PROBE plug " /tmp/.ndg_aa_notice.log 2>/dev/null; then echo "  notice probe: plug-time probe already logged this boot - skipped (AA_FAST_START=1)" >>"$L"
  else probe_bg "76-start(before-native-helper,async)"; fi
  # fingerprints: 4 sha256 in parallel in the background (serially ~15 s at boot), joined below before S1/S2
  : > "$T0F"   # S2b: a shim status written after this = this run's
  FPD=/tmp/.ndg_aa_fp.$$; rm -rf "$FPD"; mkdir -p "$FPD"; FPN=0
  for _pr in "/app/bin/AppProjection $EXP_APP" "/app/lib/liblinux-head-unit.so $EXP_LHU" "/app/bin/vbtd-51 $EXP_VBT" "/app/lib/libreceiver-lib.so $EXP_RCV"; do
    [ "$MODE" = wired ] && [ "${_pr%% *}" = /app/bin/vbtd-51 ] && continue   # wired: vbtd is never touched
    FPN=$((FPN+1)); echo "$_pr" > "$FPD/$FPN.want"
    ( _g=$(sha256sum "${_pr%% *}" 2>/dev/null | cut -c1-64); echo "${_g:-none}" > "$FPD/$FPN.tmp" && mv -f "$FPD/$FPN.tmp" "$FPD/$FPN.got" ) </dev/null >/dev/null 2>&1 &
  done
  mark "S0 starting wireless Android Auto (checks; fingerprints in parallel)"
else
if [ -s /tmp/.ndg_aa_notice.files ]; then probe "76-start(before-native-helper)"; else probe_bg "76-start(before-native-helper,async)"; fi
ok=1; _vb="/app/bin/vbtd-51 $EXP_VBT"; [ "$MODE" = wired ] && _vb=""   # wired: vbtd is never touched
for pair in "/app/bin/AppProjection $EXP_APP" "/app/lib/liblinux-head-unit.so $EXP_LHU" $([ -n "$_vb" ] && echo "VB") "/app/lib/libreceiver-lib.so $EXP_RCV"; do
  [ "$pair" = VB ] && pair=$_vb
  f=${pair% *}; want=${pair#* }; got=$(sha256sum "$f" 2>/dev/null | cut -c1-64)
  if case ",$want," in *",${got:-none},"*) true;; *) false;; esac; then echo "  fingerprint OK  $f" >>"$L"
  elif [ -n "$got" ] && fp_generic_ok "$f"; then echo "  fingerprint UNKNOWN $f got=$got - not listed: tried (its own run-time checks decide)" >>"$L"
  else echo "  fingerprint MISMATCH $f got=$got" >>"$L"; ok=0; case "$f" in /app/bin/AppProjection|/app/lib/liblinux-head-unit.so|/app/bin/vbtd-51) [ -n "$got" ] || _fpstrict=1;; *) _fpstrict=1;; esac; fi
done
[ $ok = 1 ] || { fp_refuse; finish 2; }
fi
# At-plug start (payload.sh AAEARLY): the head unit may still be booting -> wait for AppProjection (AA_WAIT_APP s).
P=$(pidof1 AppProjection); _w=0
while [ -z "$P" ] && [ "$_w" -lt "${AA_WAIT_APP:-0}" ]; do [ $_w = 0 ] && mark "waiting up to ${AA_WAIT_APP}s for AppProjection (head unit still booting)"
  [ -f "$STOPF" ] && { mark "stop requested while waiting"; finish 0; }; sleep 2; _w=$((_w+2)); P=$(pidof1 AppProjection); done
[ -n "$P" ] || { mark "REFUSED: AppProjection not running"; finish 3; }
[ "$_w" -gt 0 ] && mark "AppProjection up after ${_w}s; checking receiver libraries"
# Fresh boot: the app manager restarts AppProjection once (~30-40 s after start-up); injecting into the first pid failed
# on-car ("TracerPid=-1 (missing ...)" -> STOP). Wait for a pid that stays (8 s watched; immediate on a warm head unit).
. "$NDG_MODS/android-auto/_aa_pid.sh"; AA_PID_STOPF=$STOPF
# The watch exists so the injector gets a pid that stays. When the helper is already inside this AppProjection (loaded at
# its start through CarPlay's audio shim, stick in at boot: on-car at uptime 15 s) nothing is injected, and a restarted
# AppProjection loads it again the same way: no watch (it cost 17-22 s of the start on-car, 2026-12-24).
if [ "$FAST" = 1 ] && grep -q ndg_aa_native.so "/proc/$P/maps" 2>/dev/null; then _src=0
  echo "  helper already in AppProjection pid $P (loaded at its start): no settle watch" >>"$L"
else
P=$(aa_stable_pid AppProjection "${AA_STABLE_S:-8}" 60 "$L"); _src=$?
fi
[ "$_src" = 2 ] && { mark "stop requested while AppProjection settles"; finish 0; }
[ -n "$P" ] || { mark "REFUSED: AppProjection not running (it went away while settling)"; finish 3; }
[ "$_src" = 0 ] || mark "WARN: AppProjection pid still changing after 60 s; trying pid $P"
if [ "$FAST" = 1 ]; then   # join the background fingerprints (bounded); a hash not computed in time counts as a MISMATCH
  _fw=0; while [ "$_fw" -lt $((${AA_FP_WAIT:-90}*4)) ]; do
    _fd=0; _k=1; while [ "$_k" -le "$FPN" ]; do [ -f "$FPD/$_k.got" ] && _fd=$((_fd+1)); _k=$((_k+1)); done
    [ "$_fd" -ge "$FPN" ] && break; [ -f "$STOPF" ] && { rm -rf "$FPD"; mark "stop requested while checking fingerprints"; finish 0; }
    sleep 0.25; _fw=$((_fw+1)); done
  ok=1; _k=1; while [ "$_k" -le "$FPN" ]; do
    _pr=$(cat "$FPD/$_k.want" 2>/dev/null); f=${_pr% *}; want=${_pr#* }; got=$(cat "$FPD/$_k.got" 2>/dev/null)
    case ",$want," in *",${got:-none},"*) echo "  fingerprint OK  $f" >>"$L";;
      *) if [ -n "$got" ] && [ "$got" != none ] && fp_generic_ok "$f"; then echo "  fingerprint UNKNOWN $f got=$got - not listed: tried (its own run-time checks decide)" >>"$L"
         else echo "  fingerprint MISMATCH $f got=${got:-not computed within ${AA_FP_WAIT:-90}s}" >>"$L"; ok=0; case "$f" in /app/bin/AppProjection|/app/lib/liblinux-head-unit.so|/app/bin/vbtd-51) [ -n "$got" ] && [ "$got" != none ] || _fpstrict=1;; *) _fpstrict=1;; esac; fi;; esac
    _k=$((_k+1)); done
  [ "$FPN" -ge 3 ] || { ok=0; _fpstrict=1; }; rm -rf "$FPD"; echo "  fingerprints (parallel) joined after $((_fw/4))s" >>"$L"
  [ $ok = 1 ] || { fp_refuse; finish 2; }
  # S2b baselines: the EV shim's log counts, and whether it is already in this AppProjection
# >>> mod:ev-model
  EV_A0=$(grep -cE 'ARMED:|arm: already armed' /tmp/ev_aa_model.log 2>/dev/null); EV_A0=${EV_A0:-0}
  EV_R0=$(grep -cE 'NOT validated|arm: REFUSED|arm: FAILED' /tmp/ev_aa_model.log 2>/dev/null); EV_R0=${EV_R0:-0}
  grep -q ev_aa_model.so "/proc/$P/maps" 2>/dev/null && EV_PRE=1
# <<< mod:ev-model
fi
# Do not pay a blind 5 s settle after AppProjection appears. Wait only for the two receiver
# libraries that the injector/native helper actually needs; they are already mapped on a warm boot.
_ready=0; _rw=0
while [ "$_rw" -lt 10 ]; do
  if grep -q 'liblinux-head-unit.so' /proc/$P/maps 2>/dev/null && grep -q 'libreceiver-lib.so' /proc/$P/maps 2>/dev/null; then _ready=1; break; fi
  [ -f "$STOPF" ] && { mark "stop requested while receiver libraries load"; finish 0; }
  sleep 0.5; _rw=$((_rw+1))
done
[ "$_ready" = 1 ] && mark "receiver libraries ready after ${_rw} checks" || mark "receiver libraries not both mapped after ${_rw} checks; continuing to guarded injection"
echo "  AppProjection pid=$P smack=$(cat /proc/$P/attr/current 2>/dev/null) TracerPid=$(sed -n 's/^TracerPid:[[:space:]]*//p' /proc/$P/status)" >>"$L"
mkdir -p "$D"; chmod 777 "$D"
command -v chsmack >/dev/null 2>&1 && chsmack -a '*' "$D" >>"$L" 2>&1
echo "  $D smack=$(cat /proc/self/attr/current 2>/dev/null)->dir $(ls -Zd "$D" 2>/dev/null | awk '{print $1}')" >>"$L"

sec "S1 stage binaries on an exec-capable tmpfs (USB is noexec)"
STG=""; for c in /run /tmp; do
  # NOT awk -v (crashes on the car's busybox, on-car); shell parse; require a RAM-only tmpfs, not noexec
  fs=""; o=""; while read -r _d mp t opts _r; do [ "$mp" = "$c" ] && { fs="$t"; o="$opts"; }; done < /proc/mounts
  [ "$fs" = tmpfs ] || { echo "  $c is not tmpfs ($fs)" >>"$L"; continue; }
  case ",$o," in *,noexec,*) echo "  $c is noexec" >>"$L";; *) STG="$c/.ndg_aa_bin"; break;; esac
done
[ -n "$STG" ] || { mark "REFUSED: no exec-capable tmpfs"; finish 4; }
# copy-then-rename: never overwrite a file a running process may have mapped (cp truncates in place -> SIGBUS in
# AppProjection/vbtd when the helper is already loaded and the tap is re-run). rename gives a NEW inode.
stage_cp(){ _src=$1; _dst=$2; cp "$_src" "$_dst.ndgnew" && mv -f "$_dst.ndgnew" "$_dst"; }
mkdir -p "$STG"; chmod 755 "$STG"
# >>> mod:ssh
SSHD="${STG%/*}/.ndg_aa_ssh"
# <<< mod:ssh
_stage="ndg_inject ndg_aa_native.so ndg_vbtd_bridge.so"; [ "$MODE" = wired ] && _stage="ndg_inject ndg_aa_native.so"
for _f in $_stage; do stage_cp "$BIN/$_f" "$STG/$_f" || { mark "REFUSED: copy failed"; finish 4; }; done
[ -f "$BIN/ndg_busybox" ] && stage_cp "$BIN/ndg_busybox" "$STG/busybox" && chmod 755 "$STG/busybox" # static busybox: the car has NO DHCP server (on-car: phone stuck "Obtaining IP address")
chmod 755 "$STG/ndg_inject"; chmod 644 "$STG"/*.so
command -v chsmack >/dev/null 2>&1 && chsmack -a '*' "$STG" "$STG"/*.so >>"$L" 2>&1
sha256sum "$STG"/* >>"$L" 2>&1

# AA_FAST_START=1, full mode: S4 (shared AP) and S7 (vbtd bridge) need neither AppProjection nor our helper -> start them
# now, in the background, AFTER the fingerprints passed (nothing touches Wi-Fi/vbtd on an unknown firmware). Each writes
# its rc to $BGD/<ap|br>; joined (bounded) before S6 / S8, and by teardown() so a release never races an acquire.
# The bridge is the same shared one CarPlay arms on its own at plug: armed before the native 'start' it simply retries
# its connect to spp.sock until the phone's SPP opens (bridge: connect ... retrying).
BGD=""
bg_rc(){ _bw=0; while [ ! -f "$BGD/$1" ] && [ "$_bw" -lt $(($2*4)) ]; do sleep 0.25; _bw=$((_bw+1)); done; cat "$BGD/$1" 2>/dev/null || echo 124; }
if [ "$FAST" = 1 ] && [ "$MODE" = full ]; then
  BGD=/tmp/.ndg_aa_bg.$$; rm -rf "$BGD"; mkdir -p "$BGD"
  sec "S4+S7 started in the background (AA_FAST_START=1): shared AP + vbtd bridge, alongside S2/S3"
  ( _r=1; for _try in 1 2; do
      if run 45 sh "$NDG_MODS/android-auto/projection-ap.sh" acquire aa "$$" "$PJ_SSID" "$PJ_PSK" "$CH" "$STG/busybox" "$APH" && \
         run 8 sh "$NDG_MODS/android-auto/projection-ap.sh" verify aa "$$"; then _r=0; break; fi
      [ -f "$STOPF" ] && break
      [ "$_try" = 1 ] && echo "### S4 shared AP not up after attempt 1 - retrying once" >>"$L"
    done; echo "$_r" > "$BGD/ap" ) </dev/null >/dev/null 2>&1 &
  ( run 45 sh "$NDG_MODS/android-auto/bridge-ensure.sh" "$STG" "$L" "$PROJ_VBT_HASHES"; echo "$?" > "$BGD/br" ) </dev/null >/dev/null 2>&1 &
fi

# AA session type for the hub (contract in android-auto/_aa_session_watch.sh: /tmp/.ndg_aa_session = "<wired|wireless|none> <since> <updated>")
[ -f "$NDG_MODS/android-auto/_aa_session_watch.sh" ] && ( sh "$NDG_MODS/android-auto/_aa_session_watch.sh" "$USB_ROOT" ) </dev/null >/dev/null 2>&1 &
# (the maintainer): pulling the stick is no longer a kill switch (only logging stops); Stop (81), "Revert features" or a
# head-unit reboot without the stick end it.

sec "S2 inject helper into AppProjection"
# CarPlay's worker may be restarting AppProjection once for its media audio shim (carplay/worker.sh): wait for it, then
# inject into the new process (aa_inject_stable re-resolves the pid). Bounded; a stale marker (worker gone) is ignored.
[ -f /tmp/.ndg_cp_shim_busy ] && mark "S2 waiting for CarPlay's audio shim to restart AppProjection first (up to ${AA_CP_SHIM_WAIT:-90}s)"
aa_cp_shim_wait "" "chk_stop S2"; _cw=$AA_CPW
[ "$_cw" -gt 0 ] && { mark "S2 CarPlay's audio step done after ${_cw}s"; P=$(pidof1 AppProjection); }
# shared shim (carplay/_cpaac.sh cp_stage_preload): CarPlay's audio shim may be loading the helper itself - wait for it
aa_shim_preload_wait ndg_aa_native.so "" "chk_stop S2" && { P=$(pidof1 AppProjection); mark "S2 helper loaded by CarPlay's audio shim at AppProjection start (no inject)"; }
if grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null; then echo "  helper already loaded in pid $P" >>"$L"
else
  chk_stop S2
  # fast mode: never inject before uptime AA_FAST_MIN_UP (45 s): the app manager's one AppProjection restart came at ~37 s
  # (an inject just before it died "alive=NO"). The AP and the bridge keep coming up in the background meanwhile.
  if [ "$FAST" = 1 ] && [ "$(aa_uptime)" -lt "${AA_FAST_MIN_UP:-45}" ]; then
    mark "S2 waiting until uptime ${AA_FAST_MIN_UP:-45}s before injecting (now $(aa_uptime)s; AppProjection may still be restarted once)"
    _fm=0; while [ "$(aa_uptime)" -lt "${AA_FAST_MIN_UP:-45}" ] && [ "$_fm" -lt 60 ]; do chk_stop S2; sleep 1; _fm=$((_fm+1)); done
  fi
  # stable pid + bounded retry: a refusal because the pid vanished re-resolves it (AppProjection restarted) and tries again
  aa_inject_stable AppProjection "$STG/ndg_inject" "$STG/ndg_aa_native.so" "${AA_INJECT_WAIT:-90}"; _irc=$?
  [ "$_irc" = 2 ] && chk_stop S2
  [ -n "$AA_IPID" ] && P=$AA_IPID
  [ "$_irc" = 0 ] && grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null || { mark "STOP: inject into AppProjection failed (pid ${P:-none} alive=$([ -n "$P" ] && [ -d /proc/$P ] && echo yes || echo NO))"; teardown inject-fail; finish 5; }
fi
mark "S2 native helper in AppProjection (pid $P)"
wait_log "$NLOG" "worker: ready" 5 || mark "WARN: no helper log - SMACK may block AppProjection writing $D"
grep -E "landmarks|RESOLVE|LANDMARK" "$NLOG" >>"$L" 2>/dev/null
grep -q "landmarks VALIDATED" "$NLOG" || { mark "STOP: native landmarks not validated"; teardown landmarks; finish 6; }

sec "S3 status + coldstart"
if [ "$FAST" = 1 ]; then   # the same commands; this session's answer lines polled at 0.25 s instead of whole-file 1 s polls
  _s3=$(nlc); send "$CMD" status; nl_wait "$_s3" "DeviceManager=0x|status: " 12
  [ "$MODE" = wired ] || { _s3=$(nlc); send "$CMD" coldstart; nl_wait "$_s3" "coldstart: (NATIVE_COLD_START_READY|not needed|interface=|REFUSED)" 60; }
else
send "$CMD" status
[ "$MODE" = wired ] || send "$CMD" coldstart; [ "$MODE" = wired ] || wait_log "$NLOG" "coldstart: (NATIVE_COLD_START_READY|not needed|interface=|REFUSED)" 15
fi
grep -q "DeviceManager=0x" "$NLOG" && mark "S3 AA native ready (DeviceManager present)" || mark "S3 WARN DeviceManager not seen yet"
[ "${AA_VER16:-0}" = 1 ] && { _s3=$(nlc); send "$CMD" "ver16 on"; settle "$_s3" "ver16"; }
# AA size (DPI): taps 78/79/80 store the choice in /tmp/.ndg_aa_dpi (tmpfs); applied here, before the phone connects
_dpi=$(tr -cd '0-9' < /tmp/.ndg_aa_dpi 2>/dev/null); [ -n "$_dpi" ] && { _s3=$(nlc); send "$CMD" "density $_dpi"; settle "$_s3" "density:"; grep "density:" "$NLOG" 2>/dev/null | tail -n 1 >>"$L"; }
# AA start-up behaviour (first-use notice + bring AA to the front). aastate logs the STORED notice flag before any phone
# session (evidence: "1" = the car's own store says show it) and starts a 2 Hz state watch (aawatch lines in native.log).
sv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
AAO=$(sv AA_AUTO_OPEN); AAO=${AA_AUTO_OPEN:-${AAO:-0}}; ANS=$(sv AA_NOTICE_SKIP); ANS=${AA_NOTICE_SKIP:-${ANS:-0}}
_s3=$(nlc); send "$CMD" aastate; settle "$_s3" "aastate: (stored|REFUSED)"; probe_bg "76-after-native-helper"
if [ "$MODE" != selftest ] && [ "$ANS" = 1 ]; then send "$CMD" "notice skip"; else send "$CMD" "notice factory"; fi
if [ "$MODE" != selftest ] && [ "$AAO" = 1 ]; then send "$CMD" "autoopen on ${AA_OPEN_DELAY:-4}"; else send "$CMD" "autoopen off"; fi
# navigation priority (AA_NAV_FOCUS, 0 = stock): car navigation vs Android Auto (features/aa-nav-focus/README.md)
ANF=$(sv AA_NAV_FOCUS); ANF=${AA_NAV_FOCUS:-${ANF:-0}}; [ "$MODE" = selftest ] && ANF=0
_s3=$(nlc); . "$(dirname "$0")/_aa_navfocus.sh"; aa_nf_apply "$CMD" "$ANF"
settle "$_s3" "navfocus: "; grep -E "AA start-up landmarks|navigation-focus landmarks|^.{15}aastate:|notice: |autoopen: |navfocus: " "$NLOG" 2>/dev/null | tail -n 7 >>"$L"
grep -q "stored APP_PROJECTION_AA_INITPOPUP_SHOW" "$NLOG" 2>/dev/null && mark "S3 AA_NOTICE_SKIP=$ANS AA_AUTO_OPEN=$AAO; notice flag (PCL read in AppProjection): $(sed -n 's/.*stored APP_PROJECTION_AA_INITPOPUP_SHOW = \(.*\) ; notice patch.*/\1/p' "$NLOG" | tail -n 1)" \
  || mark "S3 AA_NOTICE_SKIP=$ANS AA_AUTO_OPEN=$AAO (helper without the start-up controls - AppProjection still has an older helper loaded?)"

if [ "$MODE" = wired ]; then
  mark "WIRED helper ready in AppProjection (pid $P): size $(cat /tmp/.ndg_aa_dpi 2>/dev/null || echo 240) dpi, notice skip $ANS, auto-open $AAO, navigation priority $ANF - plug the phone in"
  ndg_scrub_cp "$NLOG" "$OUT/native.log"; finish 0
fi
if [ "$MODE" != full ]; then
  sec "S3b selftest (PTY as RFCOMM; we answer VersionResponse; expect the factory TcpServer on 127.0.0.1:5288)"
  send "$CMD" "selftest$FORCE"; wait_log "$NLOG" "selftest: RESULT|selftest: NO frame|REFUSED" 25; sleep 2
  grep -q "selftest: RESULT native TcpServer IS LISTENING" "$NLOG" && mark "VERDICT: PASS - factory AA TcpServer opened :5288 under our control" \
    || mark "VERDICT: selftest did not reach :5288 - first REFUSED/FAIL in native.log is the stop point"
  ndg_scrub_cp "$NLOG" "$OUT/native.log"; ndg_scrub < "$NLOG" >>"$L"
  finish 0
fi

# ================================================================ FULL MODE
sec "S4 shared 5 GHz projection AP: $PJ_SSID ch$CH ($FREQ MHz) $IP"
chk_stop S4
# acquire is bounded inside projection-ap.sh; on-car it took 7-30 s (once killed by a 30 s watchdog with rc=137 while the
# log still said AP-ENABLED, and the phone then never got a WifiStartRequest). So: real rc (run returns it), then an
# independent check that the AP really is up (wpa_supplicant + udhcpd alive, wlan0 in AP mode, our owner record); one retry.
_apok=0
if [ -n "$BGD" ]; then   # fast mode: started in the background after S1; join it (bounded)
  _r=$(bg_rc ap 100); [ "$_r" = 0 ] && _apok=1 || echo "  background AP acquire rc=$_r" >>"$L"
else
for _try in 1 2; do
  if run 45 sh "$NDG_MODS/android-auto/projection-ap.sh" acquire aa "$$" "$PJ_SSID" "$PJ_PSK" "$CH" "$STG/busybox" "$APH" && \
     run 8 sh "$NDG_MODS/android-auto/projection-ap.sh" verify aa "$$"; then _apok=1; break; fi
  [ -f "$STOPF" ] && break
  [ "$_try" = 1 ] && mark "S4 shared AP not up after attempt 1 - retrying once"
done
fi
[ "$_apok" = 1 ] || { chk_stop S4; mark "STOP: shared AP setup failed (see the projection-ap lines above)"; teardown ap-start; finish 7; }
BSSID=$(tr 'A-F' 'a-f' < /sys/class/net/$W0/address 2>/dev/null)
mark "S4 AP-ENABLED shared AP ready $PJ_SSID bssid=$(ndg_hash "$BSSID" mac) (AA owns a reference)"

sec "S5 firewall: :5288 only from the AP subnet; DHCP on $W0"
iptables -I INPUT 1 -p tcp --dport 5288 -j DROP
iptables -I INPUT 1 -i "$W0" -p tcp --dport 5288 -s 10.10.0.0/24 -j ACCEPT
iptables -S INPUT 2>/dev/null | head -5 >>"$L"

# >>> mod:ssh
# ---- optional SSH on the AA hotspot (AA_AP_SSH=1). Same patched dropbear + key-only auth as payload.sh's home SSH. ----
if [ "$APS" = 1 ]; then
  sec "S5b SSH on the AA hotspot ($IP:22, key-only, AP subnet only)"
  PRIV="$USB_ROOT/ndg-private.conf"; KEY=$(sed -n 's/^SSH_PUBKEY=//p' "$PRIV" 2>/dev/null | head -n 1 | tr -d '"\\\r')
  if [ ! -f "$BIN/dropbear" ] || [ ! -f "$BIN/dropbearkey" ]; then mark "S5b SSH SKIPPED: no dropbear on this stick (full build only)"
  elif [ -z "$KEY" ]; then mark "S5b SSH SKIPPED: no SSH_PUBKEY in ndg-private.conf (we never ship a key)"
  else
    ap_extra_down; mkdir -p "$SSHD/.ssh"; chmod 700 "$SSHD" "$SSHD/.ssh"
    stage_cp "$BIN/dropbear" "$SSHD/dropbear"; stage_cp "$BIN/dropbearkey" "$SSHD/dropbearkey"; chmod 755 "$SSHD/dropbear" "$SSHD/dropbearkey"
    echo "$KEY" > "$SSHD/.ssh/authorized_keys"; chmod 600 "$SSHD/.ssh/authorized_keys"
    run 15 "$SSHD/dropbearkey" -t ed25519 -f "$SSHD/hostkey"
    # dropbear rejects root unless root's shell is listed in /etc/shells: RAM-only bind of a copy that lists it
    RSH=$(grep '^root:' /etc/passwd 2>/dev/null | cut -d: -f7)
    if [ -n "$RSH" ] && [ -f /etc/shells ] && ! grep -qx "$RSH" /etc/shells 2>/dev/null; then
      cp /etc/shells "$SSHD/shells"; echo "$RSH" >> "$SSHD/shells"
      mount --bind "$SSHD/shells" /etc/shells 2>>"$L" && : > "$SSHD/shells.bound" && echo "  /etc/shells bound (+$RSH, RAM-only)" >>"$L"; fi
    iptables -I INPUT 1 -i "$W0" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 22 -j ACCEPT
    "$SSHD/dropbear" -D "$SSHD/.ssh" -r "$SSHD/hostkey" -p "$IP:22" -s -g -P "$SSHD/pid" >>"$L" 2>&1; sleep 1
    [ -f "$SSHD/pid" ] && [ -d "/proc/$(cat "$SSHD/pid")" ] && mark "S5b SSH UP on $IP:22 (key-only; from the hotspot only) host key $("$SSHD/dropbearkey" -y -f "$SSHD/hostkey" 2>/dev/null | sed -n 's/^Fingerprint: //p')" \
      || { mark "S5b SSH FAILED to start (see dropbear lines)"; ap_extra_down; }
  fi
fi
# <<< mod:ssh

chk_stop S5
sec "S6 native session armed (WifiInfo = our AP) - waits for the SPP bridge"
echo "$FREQ" > "$D/chan_mhz" 2>/dev/null; chmod 644 "$D/chan_mhz" 2>/dev/null   # AP channel for the WPP version request (fixes phone status -8)
# native.log / vbtd.log are APPENDED for the whole boot (helper + bridge open them "a"; neither AppProjection nor vbtd
# restarts clear them). This session's markers must come from lines written after this point, otherwise a second start
# in the same boot "reached" SPP_CONNECTED/WifiStartRequest/bridge: closed from the previous session's lines.
_n0=$(wc -l < "$NLOG" 2>/dev/null); _n0=${_n0:-0}; _v0=$(wc -l < "$VLOG" 2>/dev/null); _v0=${_v0:-0}
newlines(){ _nc=$(wc -l < "$NLOG" 2>/dev/null); [ "${_nc:-0}" -lt "$_n0" ] && _n0=0   # file replaced -> from its start
  _vc=$(wc -l < "$VLOG" 2>/dev/null); [ "${_vc:-0}" -lt "$_v0" ] && _v0=0
  { tail -n +$((_n0+1)) "$NLOG"; tail -n +$((_v0+1)) "$VLOG"; } 2>/dev/null; }
send "$CMD" "start $IP 5288 $PJ_SSID $PJ_PSK $BSSID$FORCE"
if [ "$FAST" = 1 ]; then   # poll for the helper's answer at 0.25 s (was: sleep 1, then 1 s polls; 3-6 s on-car)
  _i6=0; while [ "$_i6" -lt 24 ] && ! newlines | grep -q "bridge: waiting for the SPP bridge"; do sleep 0.25; _i6=$((_i6+1)); done
else sleep 1
_i6=0; while [ "$_i6" -lt 5 ] && ! newlines | grep -q "bridge: waiting for the SPP bridge"; do sleep 1; _i6=$((_i6+1)); done
fi
newlines | grep -q "bridge: waiting for the SPP bridge" && mark "S6 native listening on $D/spp.sock" || { mark "STOP: native start failed"; teardown native-start; finish 7; }

chk_stop S7
sec "S7 inject + arm the vbtd SPP bridge (no vbtd restart)"
V=$(pidof1 vbtd-51); [ -n "$V" ] || V=$(for p in /proc/[0-9]*; do [ "$(readlink $p/exe 2>/dev/null)" = /app/bin/vbtd-51 ] && echo ${p#/proc/}; done | head -1)
[ -n "$V" ] || { mark "STOP: vbtd-51 not running"; teardown no-vbtd; finish 8; }
echo "  vbtd-51 pid=$V smack=$(cat /proc/$V/attr/current 2>/dev/null)" >>"$L"
if [ -n "$BGD" ]; then _r=$(bg_rc br 50); echo "  background bridge-ensure rc=$_r" >>"$L"; rm -rf "$BGD"; BGD=""   # fast: joined
else
run 45 sh "$NDG_MODS/android-auto/bridge-ensure.sh" "$STG" "$L" "$PROJ_VBT_HASHES"
fi
grep -q "bridge: armed for Android Auto + CarPlay" "$L" || { mark "STOP: vbtd bridge injection/validation/arm failed"; ndg_scrub < "$VLOG" >>"$L" 2>/dev/null; teardown bridge; finish 11; }
mark "S7 shared vbtd bridge ARMED"

if [ "$FAST" = 1 ]; then
  # ---- S2b (fast mode): the phone reads AppProjection's services ONCE per session, at its first connection, so the shims
  # that are switched on must be armed BEFORE ListenSPP (else no cluster turn-by-turn / no Maps battery % for the whole
  # drive). payload.sh arms them; we only wait (bounded) - never inject them here (two injectors racing = double inject).
  # Idea + measurements: Oldcustard 59baa46 (S2b gate) and 749aeda (wait for the EV_MODEL_OK line, not just the file).
  _sg=0; _sgm=${AA_SHIM_WAIT:-40}; _sgs=""
  while :; do
    _t=$(shim_tbt); _e=$(shim_ev); _sgs="cluster-tbt=$_t ev-model=$_e"
    case "$_t $_e" in *want*) ;; *) break;; esac
    [ "$_sg" -ge "$_sgm" ] && break; [ "$_sg" = 0 ] && mark "S2b waiting up to ${_sgm}s for the Android Auto shims before ListenSPP ($_sgs)"
    chk_stop S2b; sleep 1; _sg=$((_sg+1))
  done
  [ "$_sg" -gt 0 ] || [ "$_sgs" != "cluster-tbt=none ev-model=none" ] && mark "S2b shims before ListenSPP after ${_sg}s: $_sgs"
  # guards: our helper still in AppProjection (a restart since S2 = start once more), the shared AP still ours
  helper_check S2b
  run 12 sh "$NDG_MODS/android-auto/projection-ap.sh" guard   # home client stopped again / our IP back (Oldcustard 59baa46 ap_guard)
  run 8 sh "$NDG_MODS/android-auto/projection-ap.sh" verify aa "$$" || { mark "S2b shared AP no longer verified - re-acquiring once"
    run 45 sh "$NDG_MODS/android-auto/projection-ap.sh" acquire aa "$$" "$PJ_SSID" "$PJ_PSK" "$CH" "$STG/busybox" "$APH" || { mark "STOP: shared AP lost before ListenSPP"; teardown ap-lost; finish 7; }; }
fi

sec "S8 vendor ListenSPP (Android Auto UUID) - phone: open Android Auto / reconnect BT now"
_listen=0; _li=0; _lr=/tmp/.ndg_aa_listen.$$; _lmax=8; [ "$FAST" = 1 ] && _lmax=$((8 + ${AA_SPP_READY_WAIT:-45}))
while [ "$_li" -lt "$_lmax" ]; do
  T 1 dbus-send --session --type=method_call --print-reply --reply-timeout=700 --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 \
    org.bluez.Adapter.Adapter.v2_0.ListenSPP string:"$AAUUID" string:"Android Auto" >"$_lr" 2>&1
  cat "$_lr" >>"$L"
  if grep -q 'method return' "$_lr"; then
    if grep -Eq 'int32 7([[:space:]]|$)' "$_lr"; then : # vbtd says SPP is not ready yet; retry at 250 ms
    elif grep -Eq 'int32 [1-9][0-9]*([[:space:]]|$)' "$_lr"; then break
    else _listen=1; break
    fi
  fi
  [ -f "$STOPF" ] && break
  if [ "$_li" -lt 8 ]; then sleep 0.25; else sleep 1; fi; _li=$((_li+1))   # fast mode only gets past 8: vbtd adapter not ready yet
done
rm -f "$_lr"
[ "$_listen" = 1 ] && mark "S8 ListenSPP accepted after ${_li} retries" || mark "S8 ListenSPP failed after ${_li} retries (see D-Bus replies)"

# the start is done: back to the normal priority, and the daemons it started with it (hotspot, DHCP)
if [ "$AAPRIO" = 1 ]; then ndg_nopri; rm -f /tmp/.ndg_aa_prio
  for _pp in $(pidof wpa_supplicant udhcpd dropbear 2>/dev/null); do renice -n 0 -p "$_pp" >/dev/null 2>&1; done; fi
if [ "$PJ_WAIT" -eq 0 ]; then
  sec "S9 waiting indefinitely for the phone (Stop exits)"
else
  sec "S9 waiting up to ${PJ_WAIT}s for the phone"
fi
i=0; loop=0; idle_step=1; got=""; stop_reason=""; SNAP=$D/.s9snap.$$
while :; do
  [ "$PJ_WAIT" -eq 0 ] || [ "$i" -lt "$PJ_WAIT" ] || break
  [ -f "$STOPF" ] && { stop_reason=stop; mark "STOP requested (81)"; break; }
  newlines > "$SNAP"
  # b markers: WifiStartRequest/WifiInfoResponse/WifiStartResponse (full WPP frame log in native.log),
  # HOLDING = phone closed BT and the session is kept up for it, AP-STA-CONNECTED / "sending ACK" = it joined our AP
  for m in SPP_CONNECTED "RX first bytes" "TX first bytes" WifiStartRequest WifiInfoResponse WifiStartResponse "HOLDING the session" \
           AP-STA-CONNECTED "sending ACK" TCP_LISTENING PHONE_TCP_CONNECTED "NATIVE_CONNECTED_DEVICE=1"; do
    case "$got" in *"[$m]"*) continue;; esac
    # the shared bridge logs "SPP_CONNECTED: CarPlay iAP2 ..." too: only an Android Auto link is the phone we wait for
    _pat=$m; [ "$m" = SPP_CONNECTED ] && _pat="SPP_CONNECTED: Android Auto"
    if grep -q "$_pat" "$SNAP" 2>/dev/null; then got="$got[$m]"; mark "S9 $m  (+${i}s)"; fi
  done
  case "$got" in *"[CP_SPP]"*) ;; *) grep -q "SPP_CONNECTED: CarPlay" "$SNAP" 2>/dev/null && { got="$got[CP_SPP]"; mark "S9 an iPhone opened CarPlay iAP2 on the shared bridge (CarPlay's link, not ours)  (+${i}s)"; };; esac
  case "$got" in *PHONE_TCP_CONNECTED*) break;; esac
  [ "$FAST" = 1 ] && { helper_check S9; spp_keepalive; }
  # Every 6 loops: home client stopped again, our IP back, a dead udhcpd restarted (Oldcustard 0540683).
  # Iteration counts keep this cadence bounded after an indefinite wait switches to five-second sleeps.
  [ $((loop % 6)) -eq 5 ] && sh "$NDG_MODS/android-auto/projection-ap.sh" guard 2>&1 | grep -v "^guard: no shared AP" >>"$L"
  [ $((loop % 30)) -eq 29 ] && { ndg_scrub_cp "$NLOG" "$OUT/native.log"; ndg_scrub_cp "$VLOG" "$OUT/vbtd.log"; }   # a car switched off keeps them
  sleep "$idle_step"; i=$((i+idle_step)); loop=$((loop+1))
  [ "$PJ_WAIT" -eq 0 ] && [ "$i" -ge 60 ] && idle_step=5
done
rm -f "$SNAP"
echo "-- AP stations --" >>"$L"; T 4 iw dev "$W0" station dump 2>/dev/null | grep -iE '^Station|signal:' | ndg_scrub >>"$L"
ndg_scrub_cp "$NLOG" "$OUT/native.log"; ndg_scrub_cp "$VLOG" "$OUT/vbtd.log"   # PRIVACY: phone MACs hashed
aa_timings   # the full bring-up -> connect (or timeout) timeline, once
case "$got" in
  *PHONE_TCP_CONNECTED*)
    mark "VERDICT: PHONE CONNECTED over Wi-Fi to the native AA server - holding for ${PJ_HOLD}s (unplug = stop)"
    bt_page pause
    # 20 s later: what the factory did with this session (notice / IsAgreed / pending video focus / AA in front)
    # + the car's own DLT lines about the notice (who set the stored flag to 1: handleSystemDefaultSet = a "default set"
    #   D-Bus broadcast, onNotifyFactoryReset = factory reset; and what AppProjection did: init popup / video focus)
    _bt=$(sed -n "s/.*in_use opened=1 bd=\([0-9a-f:]*\).*<- AA.*/\1/p" "$VLOG" 2>/dev/null | tail -n 1)
    echo "### AA_IDENTITY bt=$(ndg_hash "${_bt:-?}" mac) $(grep 'AA_IDENTITY wpp' "$NLOG" 2>/dev/null | tail -n 1 | sed 's/.*AA_IDENTITY wpp //' | ndg_scrub) ap=$PJ_SSID/$(ndg_hash "$BSSID" mac) (fixed SSID, per-stick PSK, BSSID = wlan0 MAC, hidden=$APH)" >>"$L"   # log only: the status line keeps "PHONE CONNECTED"
    ( sleep 20; send "$CMD" aastate; sleep 2; grep -E "aawatch|autoopen|aastate|AA_IDENTITY" "$NLOG" 2>/dev/null | tail -n 14 | ndg_scrub >>"$L"; ndg_scrub_cp "$NLOG" "$OUT/native.log"
      probe "76-phone-connected+20s"; dltgrab "phone connected +20s"; sync ) </dev/null >/dev/null 2>&1 &
    # >>> mod:aa-cluster-tbt
    # AA turn-by-turn -> cluster: (re)start the follower if the setting is on and it is not running (81 stops it)
    grep -q '^AA_CLUSTER_TBT=1' /tmp/.ndg_settings.conf 2>/dev/null && [ -f "$NDG_MODS/aa-cluster-tbt/follow.sh" ] && sh "$NDG_MODS/aa-cluster-tbt/follow.sh" start >>"$L" 2>&1
    # <<< mod:aa-cluster-tbt
    ( read -r _me _x < /proc/self/stat; echo "$_me" > "$LOCKP"   # the hold process now owns the one-instance lock
      echo "$_me" > /run/ndg_projection_ap/owners/aa 2>/dev/null
      # 2 s steps (was 10): Stop / restart answer within ~2 s. Also ends when AppProjection is gone (restart-projection,
      # a crash): the helper and the phone session died with it, and a hold kept alive after that showed "connected".
      s=0; while [ $s -lt "$PJ_HOLD" ]; do sleep 2; s=$((s+2)) # : no longer ends on unplug (Stop / reboot do)
        [ -d "/proc/$P" ] || break
        [ $((s % 10)) = 0 ] || { [ -f "$STOPF" ] && break; continue; }
        sh "$NDG_MODS/android-auto/projection-ap.sh" guard 2>&1 | grep "^guard: re" >>"$L"   # every 10 s while held (Oldcustard 0540683)
        _na=$(grep -c "NOTICE_ANSWERED" "$NLOG" 2>/dev/null); [ "${_na:-0}" -gt "${_nb:-0}" ] && { _nb=$_na; sleep 2; probe "76-notice-answered#$_na"; ndg_scrub_cp "$NLOG" "$OUT/native.log"; dltgrab "notice answered"; }
        newlines | grep -q "bridge: closed\|ending native session" && break; [ -f "$STOPF" ] && break
        # the phone's connection ended / came back while held (helper: "no established :5288 connection" /
        # "PHONE_TCP_CONNECTED"): report each drop with its evidence (at most 40 a plug), note each return
        _dc=$(grep -c "no established :" "$NLOG" 2>/dev/null); _pc=$(grep -c "PHONE_TCP_CONNECTED on" "$NLOG" 2>/dev/null)
        [ -n "${_dc0:-}" ] || { _dc0=${_dc:-0}; _pc0=${_pc:-0}; _dk=0; _lc=0; }
        if [ "${_dc:-0}" -gt "$_dc0" ]; then _dc0=$_dc; _dk=$((_dk+1)); _dt0=$s
          bt_page resume
          if [ "$_dk" -le 40 ]; then drop_report "$_dk" "$s"; else mark "session lost #$_dk after ${s}s held (no more evidence this plug: 40 reports written)"; fi; fi
        [ "${_pc:-0}" -gt "$_pc0" ] && { _pc0=$_pc; bt_page pause; mark "phone connected again (#$_pc on this boot; $((s - ${_dt0:-$s}))s after the loss was seen, checked every 10 s)"; }
        # once a minute: native.log / vbtd.log to the stick when they grew (a car switched off mid-drive keeps them)
        if [ $((s % 60)) = 0 ]; then _lz=$(wc -c < "$NLOG" 2>/dev/null); [ "${_lz:-0}" != "$_lc" ] && { _lc=$_lz; ndg_scrub_cp "$NLOG" "$OUT/native.log"; ndg_scrub_cp "$VLOG" "$OUT/vbtd.log"; }; fi
      done
      teardown "hold ended after ${s}s"; mark "session ended" ) >/dev/null 2>&1 </dev/null &
    # before this short-lived process exits (and its AP owner record goes stale), wait for the hold
    # process to take over owners/aa so a concurrent CarPlay acquire/release never GCs the AA reference
    _ob=0; while [ "$_ob" -lt 20 ]; do _op=$(cat /run/ndg_projection_ap/owners/aa 2>/dev/null); [ -n "$_op" ] && [ -d "/proc/$_op" ] && [ "$_op" != "$$" ] && break; sleep 0.1; _ob=$((_ob+1)); done
    finish 0;;
  *)
     if [ "$stop_reason" = stop ]; then
       mark "VERDICT: stopped while waiting for the phone - reached: ${got:-nothing}"
       teardown "stopped before phone"; mark "session ended"; finish 0
     fi
     mark "VERDICT: not connected within ${PJ_WAIT}s - reached: ${got:-nothing} (next missing marker = stop point)"
     teardown "no phone"; finish 1;;
esac
