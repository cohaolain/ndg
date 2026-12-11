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
#      (PJ_HOLD s, default 3600) so the menu is free; unplug = teardown.
# NDG_AA_MODE=wired: S0-S3 only = the helper in AppProjection for the USB cable: AA size (DPI),
#      first-use notice skip, auto-open. No hotspot, no vbtd, no Bluetooth bridge, no vbtd-51 fingerprint (head units without
#      Wi-Fi run vbtd-63). Used at plug / after a settings change when wireless AA is off or the unit has no Wi-Fi chip.
#   NDG_REVERT=1 : teardown everything we started + restart AppProjection (unmaps the helper). The vbtd bridge stays
#                  mapped but DISARMED (vendor handler pointer restored) - vbtd is never restarted by us.
# Options: PJ_SSID PJ_PSK PJ_CH(149) PJ_WAIT(180) PJ_HOLD(3600) PJ_PHONE(bdaddr pin, optional) AA_VER16=1 AA_FORCE=1
# AA first-use notice / auto-open (late, the maintainer): LOGGING always; the two workarounds are OFF by default,
#   separately toggleable, "TBD whether needed":
#   AA_NOTICE_SKIP=1  RAM-only 1-byte patch: a stored "1" no longer requests the first-use notice (stored value untouched)
#   AA_AUTO_OPEN=1    once per phone connection, queue the factory slot onCBVideoChange(true) if AA is not in front
#                     AA_OPEN_DELAY s (4) after it is enabled and the start-up Confirm is done
#   Evidence: android-auto/_aa_notice_probe.sh reads the stored flag from /Data READ-ONLY at each stage (NOTICE_PROBE lines ->
#   aa_notice_probe.log), aastate/aawatch in native.log, AA_IDENTITY lines, dlt_aa_notice.txt (car's DLT, timestamps).
. "$(dirname "$0")/../_common.sh"
. "$(dirname "$0")/projection-config.sh"
sv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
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
  for p in /proc/[0-9]*; do case "$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null)" in *"$SSHD/dropbear"*) kill "${p#/proc/}" 2>/dev/null;; esac; done
  while iptables -D INPUT -i "$W0" -s 10.10.0.0/24 -d "$IP" -p tcp --dport 22 -j ACCEPT 2>/dev/null; do :; done
  grep -q " /etc/shells " /proc/mounts 2>/dev/null && [ -f "$SSHD/shells.bound" ] && umount /etc/shells 2>/dev/null
  rm -rf "$SSHD"; }
# <<< mod:ssh
probe(){ [ -f "$(dirname "$0")/_aa_notice_probe.sh" ] && sh "$(dirname "$0")/_aa_notice_probe.sh" "$1" >>"$L" 2>&1
  cp /tmp/.ndg_aa_notice.log "$OUT/aa_notice_probe.log" 2>/dev/null; }
dltgrab(){   # the car's own DLT lines about the notice / resets / video focus / device identity, with timestamps
  PAT='handleSystemDefaultSet|onNotifySystemDefaultSet|NotifySystemDefaultSet|slotFactoryResetAll|FactoryReset|ResetAll|onNotifyFactoryReset|INITPOPUP|init poup|init popup|InitPopup|handleSystemPopupResponse|onCBServiceDiscoveryRequest|callbackServiceDiscoveryRequest|updateDevName|DevName|setBTConnectInfo|onCBVideoChange|pending. IsAgreed|requestScreenTransition|updatePendingVideoFocus|onStandbyStatus|IsAgreed|Let.s Start Android Auto|Connected  AndroidAuto|Enabled  AndroidAuto'
  { echo "### $1 $(ts) uptime $(cut -d' ' -f1 /proc/uptime)"
    for f in $(ls -t /log_data/dltlog/* 2>/dev/null | head -n 4); do echo "== $f"
      if command -v dlt-convert >/dev/null 2>&1; then dlt-convert -a "$f" 2>/dev/null | grep -E "$PAT" | tail -n 200
      else strings "$f" 2>/dev/null | grep -E "$PAT" | tail -n 150; fi; done; } >> "$OUT/dlt_aa_notice.txt" 2>&1; }
MODE="${NDG_AA_MODE:-selftest}"
BIN="$NDG_CODE/bin"
EXP_APP=8f0096bcc0734d4c9766c15bac54c42f302ed7057182c2573b5ac543913960e3,726c69ce627e9183771d11bdfac9acf9d92286a9b6c1a0d88bfbd6b5ac5a7d50
EXP_LHU=11048155923138422fa3028017172761d6b40810d344d697e87669336ec95267,59c31ae0359a8720e75afc3ee3037c3c18f15ffba71347fb46dd5d9691726865
EXP_VBT=55e21d077082e97f56fb113a1d3b216c0f2e63aa02fc4cd754a6593bc6cec9e0,e3347501b573d90e533ee915268d9cbe0a00931d8063d082e427c2af3061a387
EXP_RCV=124796e1c62220f62471d4ea8fb0372fdf90049aca698cd2284c594d26541718,0d71cefcd2b091c00cf6bc027c71b03552151ffa652bfef6d484534b94e5c563
D=/run/ndg_aa; CMD=$D/cmd; VCMD=$D/vbtd_cmd; NLOG=$D/native.log; VLOG=$D/vbtd.log
PJ_SSID="${PJ_SSID:-$PROJ_SSID}"; [ -n "$PJ_PSK" ] || PJ_PSK=$(tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 16)   # random fallback: the phone gets the key over BT (WifiInfo) each connection; payload.sh exports a per-stick one
[ ${#PJ_PSK} -ge 8 ] || PJ_PSK="ndg$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 13)"; CH="${PJ_CH:-$PROJ_CH}"; FREQ=$((5000 + CH * 5))
PJ_WAIT="${PJ_WAIT:-300}"; PJ_HOLD="${PJ_HOLD:-86400}"; # : hold = until unplug / STOP (was 1 h, cut long drives)
IP=10.10.0.1; W0=wlan0
# ONE instance (on-car: a tapped 77 + the auto-start 77 ran together; the 2nd one rebuilt the hotspot and
# re-armed the bridge under the live session -> AA dropped after ~1 min). Revert mode is never blocked.
LOCKP=/tmp/.ndg_aa76.pid
if [ "${NDG_REVERT:-0}" != 1 ]; then
  _op=$(cat "$LOCKP" 2>/dev/null)
  if [ -n "$_op" ] && [ "$_op" != $$ ] && tr '\0' ' ' < "/proc/$_op/cmdline" 2>/dev/null | grep -q "android-auto/wireless.sh"; then
    echo "wireless AA is already running (pid $_op) - not starting a second copy. Stop it first (81)."; exit 0; fi
  echo $$ > "$LOCKP"
fi
STOPF=/tmp/.ndg_aa_stop; [ "${NDG_REVERT:-0}" = 1 ] || rm -f "$STOPF"   # android-auto/wireless-stop.sh creates it -> clean teardown
AAUUID="4DE17A00-52CB-11E6-BDF4-0800200C9A66"
FORCE=""; [ "${AA_FORCE:-0}" = 1 ] && FORCE=" force"
pidof1(){ for p in $(pidof "$1" 2>/dev/null); do echo "$p"; return; done; }
send(){ [ -p "$1" ] && { echo "$2" > "$1"; return 0; }; echo "  (no command FIFO $1)" >>"$L"; return 1; }
wait_log(){ i=0; while [ $i -lt "$3" ]; do grep -qE "$2" "$1" 2>/dev/null && return 0; sleep 1; i=$((i+1)); done; return 1; }
mark(){ _up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null); echo "### up=${_up:-?} $*" >>"$L"; printf '%s %s\n' "$(ts)" "$*" > /tmp/.ndg_aa_status 2>/dev/null; }

# ---------------------------------------------------------------- teardown (idempotent; used by revert/unplug/timeout)
teardown(){
  echo "== teardown ($1) $(ts) ==" >>"$L"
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
  ( sh "$NDG_MODS/android-auto/bridge-reconcile.sh" ) >/dev/null 2>&1 </dev/null &
  cp "$NLOG" "$OUT/native.log" 2>/dev/null; cp "$VLOG" "$OUT/vbtd.log" 2>/dev/null; sync
}

if [ "${NDG_REVERT:-0}" = 1 ]; then
  sec "REVERT 76"; teardown revert
  P=$(pidof1 AppProjection); [ -n "$P" ] && grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null && { kill "$P"; echo "restarted AppProjection (pid $P) to unmap the helper" >>"$L"; }
  sleep 6; echo "AppProjection now pid=$(pidof1 AppProjection)" >>"$L"; finish 0
fi

sec "S0 guards (mode=$MODE)"
case "$MODE" in selftest|full|wired) ;; *) mark "REFUSED: unknown NDG_AA_MODE=$MODE"; finish 2;; esac
# no Wi-Fi chip (pcb_version 11/12, payload.sh WIFI_HW=0 -> core/_support.sh AA_WIRELESS_OK=0): wireless AA cannot work; wired can
if [ "$MODE" = full ] && grep -q '^AA_WIRELESS_OK=0' /tmp/.ndg_car.conf 2>/dev/null; then
  mark "REFUSED: this head unit has no Wi-Fi chip (pcb_version $(sed -n 's/^PCB=//p' /tmp/.ndg_car.conf)) - wireless Android Auto is not possible; the USB-cable features still work"; finish 2; fi
probe "76-start(before-native-helper)"   # READ-ONLY, before we inject/patch anything in this module
ok=1; _vb="/app/bin/vbtd-51 $EXP_VBT"; [ "$MODE" = wired ] && _vb=""   # wired: vbtd is never touched
for pair in "/app/bin/AppProjection $EXP_APP" "/app/lib/liblinux-head-unit.so $EXP_LHU" $([ -n "$_vb" ] && echo "VB") "/app/lib/libreceiver-lib.so $EXP_RCV"; do
  [ "$pair" = VB ] && pair=$_vb
  f=${pair% *}; want=${pair#* }; got=$(sha256sum "$f" 2>/dev/null | cut -c1-64)
  case ",$want," in *",${got:-none},"*) true;; *) false;; esac && echo "  fingerprint OK  $f" >>"$L" || { echo "  fingerprint MISMATCH $f got=$got" >>"$L"; ok=0; }
done
[ $ok = 1 ] || { mark "REFUSED: firmware differs from the validated build"; finish 2; }
# At-plug start (payload.sh AAEARLY): the head unit may still be booting -> wait for AppProjection (AA_WAIT_APP s).
P=$(pidof1 AppProjection); _w=0
while [ -z "$P" ] && [ "$_w" -lt "${AA_WAIT_APP:-0}" ]; do [ $_w = 0 ] && mark "waiting up to ${AA_WAIT_APP}s for AppProjection (head unit still booting)"
  [ -f "$STOPF" ] && { mark "stop requested while waiting"; finish 0; }; sleep 2; _w=$((_w+2)); P=$(pidof1 AppProjection); done
[ -n "$P" ] || { mark "REFUSED: AppProjection not running"; finish 3; }
[ "$_w" -gt 0 ] && mark "AppProjection up after ${_w}s; checking receiver libraries"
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

# AA session type for the hub (contract in android-auto/_aa_session_watch.sh: /tmp/.ndg_aa_session = "<wired|wireless|none> <since> <updated>")
[ -f "$NDG_MODS/android-auto/_aa_session_watch.sh" ] && ( sh "$NDG_MODS/android-auto/_aa_session_watch.sh" "$USB_ROOT" ) </dev/null >/dev/null 2>&1 &
# (the maintainer): pulling the stick is no longer a kill switch (only logging stops); Stop (81), "Revert features" or a
# head-unit reboot without the stick end it.

sec "S2 inject helper into AppProjection"
if grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null; then echo "  helper already loaded in pid $P" >>"$L"
else
  run 30 "$STG/ndg_inject" "$P" "$STG/ndg_aa_native.so"; sleep 1
  grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null || { mark "STOP: inject into AppProjection failed (alive=$([ -d /proc/$P ] && echo yes || echo NO))"; teardown inject-fail; finish 5; }
fi
mark "S2 INJECTED native helper (pid $P)"
wait_log "$NLOG" "worker: ready" 5 || mark "WARN: no helper log - SMACK may block AppProjection writing $D"
grep -E "landmarks|RESOLVE|LANDMARK" "$NLOG" >>"$L" 2>/dev/null
grep -q "landmarks VALIDATED" "$NLOG" || { mark "STOP: native landmarks not validated"; teardown landmarks; finish 6; }

sec "S3 status + coldstart"
send "$CMD" status
[ "$MODE" = wired ] || send "$CMD" coldstart; [ "$MODE" = wired ] || wait_log "$NLOG" "coldstart: (NATIVE_COLD_START_READY|not needed|interface=|REFUSED)" 15
grep -q "DeviceManager=0x" "$NLOG" && mark "S3 AA native ready (DeviceManager present)" || mark "S3 WARN DeviceManager not seen yet"
[ "${AA_VER16:-0}" = 1 ] && { send "$CMD" "ver16 on"; sleep 1; }
# AA size (DPI): taps 78/79/80 store the choice in /tmp/.ndg_aa_dpi (tmpfs); applied here, before the phone connects
_dpi=$(tr -cd '0-9' < /tmp/.ndg_aa_dpi 2>/dev/null); [ -n "$_dpi" ] && { send "$CMD" "density $_dpi"; sleep 1; grep "density:" "$NLOG" 2>/dev/null | tail -n 1 >>"$L"; }
# AA start-up behaviour (first-use notice + bring AA to the front). aastate logs the STORED notice flag before any phone
# session (evidence: "1" = the car's own store says show it) and starts a 2 Hz state watch (aawatch lines in native.log).
sv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
AAO=$(sv AA_AUTO_OPEN); AAO=${AA_AUTO_OPEN:-${AAO:-0}}; ANS=$(sv AA_NOTICE_SKIP); ANS=${AA_NOTICE_SKIP:-${ANS:-0}}
send "$CMD" aastate; sleep 1; probe "76-after-native-helper"
if [ "$MODE" != selftest ] && [ "$ANS" = 1 ]; then send "$CMD" "notice skip"; else send "$CMD" "notice factory"; fi
if [ "$MODE" != selftest ] && [ "$AAO" = 1 ]; then send "$CMD" "autoopen on ${AA_OPEN_DELAY:-4}"; else send "$CMD" "autoopen off"; fi
sleep 1; grep -E "AA start-up landmarks|^.{15}aastate:|notice: |autoopen: " "$NLOG" 2>/dev/null | tail -n 5 >>"$L"
grep -q "stored APP_PROJECTION_AA_INITPOPUP_SHOW" "$NLOG" 2>/dev/null && mark "S3 AA_NOTICE_SKIP=$ANS AA_AUTO_OPEN=$AAO; notice flag (PCL read in AppProjection): $(sed -n 's/.*stored APP_PROJECTION_AA_INITPOPUP_SHOW = \(.*\) ; notice patch.*/\1/p' "$NLOG" | tail -n 1)" \
  || mark "S3 AA_NOTICE_SKIP=$ANS AA_AUTO_OPEN=$AAO (helper without the start-up controls - AppProjection still has an older helper loaded?)"

if [ "$MODE" = wired ]; then
  mark "WIRED helper ready in AppProjection (pid $P): size $(cat /tmp/.ndg_aa_dpi 2>/dev/null || echo 240) dpi, notice skip $ANS, auto-open $AAO - plug the phone in"
  cp "$NLOG" "$OUT/native.log" 2>/dev/null; rm -f "$LOCKP"; finish 0
fi
if [ "$MODE" != full ]; then
  sec "S3b selftest (PTY as RFCOMM; we answer VersionResponse; expect the factory TcpServer on 127.0.0.1:5288)"
  send "$CMD" "selftest$FORCE"; wait_log "$NLOG" "selftest: RESULT|selftest: NO frame|REFUSED" 25; sleep 2
  grep -q "selftest: RESULT native TcpServer IS LISTENING" "$NLOG" && mark "VERDICT: PASS - factory AA TcpServer opened :5288 under our control" \
    || mark "VERDICT: selftest did not reach :5288 - first REFUSED/FAIL in native.log is the stop point"
  cp "$NLOG" "$OUT/native.log"; cat "$NLOG" >>"$L"
  finish 0
fi

# ================================================================ FULL MODE
sec "S4 shared 5 GHz projection AP: $PJ_SSID ch$CH ($FREQ MHz) $IP"
run 30 sh "$NDG_MODS/android-auto/projection-ap.sh" acquire aa "$$" "$PJ_SSID" "$PJ_PSK" "$CH" "$STG/busybox" "$APH" || { mark "STOP: shared AP setup failed"; teardown ap-start; finish 7; }
BSSID=$(tr 'A-F' 'a-f' < /sys/class/net/$W0/address 2>/dev/null)
mark "S4 AP-ENABLED shared AP ready $PJ_SSID bssid=$BSSID (AA owns a reference)"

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

sec "S6 native session armed (WifiInfo = our AP) - waits for the SPP bridge"
echo "$FREQ" > "$D/chan_mhz" 2>/dev/null; chmod 644 "$D/chan_mhz" 2>/dev/null   # AP channel for the WPP version request (fixes phone status -8)
send "$CMD" "start $IP 5288 $PJ_SSID $PJ_PSK $BSSID$FORCE"; sleep 1
wait_log "$NLOG" "bridge: waiting for the SPP bridge" 5 && mark "S6 native listening on $D/spp.sock" || { mark "STOP: native start failed"; teardown native-start; finish 7; }

sec "S7 inject + arm the vbtd SPP bridge (no vbtd restart)"
V=$(pidof1 vbtd-51); [ -n "$V" ] || V=$(for p in /proc/[0-9]*; do [ "$(readlink $p/exe 2>/dev/null)" = /app/bin/vbtd-51 ] && echo ${p#/proc/}; done | head -1)
[ -n "$V" ] || { mark "STOP: vbtd-51 not running"; teardown no-vbtd; finish 8; }
echo "  vbtd-51 pid=$V smack=$(cat /proc/$V/attr/current 2>/dev/null)" >>"$L"
run 30 sh "$NDG_MODS/android-auto/bridge-ensure.sh" "$STG" "$L" "$PROJ_VBT_HASHES"
grep -q "bridge: armed for Android Auto + CarPlay" "$L" || { mark "STOP: vbtd bridge injection/validation/arm failed"; cat "$VLOG" >>"$L" 2>/dev/null; teardown bridge; finish 11; }
mark "S7 shared vbtd bridge ARMED"

sec "S8 vendor ListenSPP (Android Auto UUID) - phone: open Android Auto / reconnect BT now"
_listen=0; _li=0; _lr=/tmp/.ndg_aa_listen.$$
while [ "$_li" -lt 8 ]; do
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
  sleep 0.25; _li=$((_li+1))
done
rm -f "$_lr"
[ "$_listen" = 1 ] && mark "S8 ListenSPP accepted after ${_li} retries" || mark "S8 ListenSPP failed after ${_li} retries (see D-Bus replies)"

sec "S9 waiting up to ${PJ_WAIT}s for the phone"
i=0; got=""
while [ $i -lt "$PJ_WAIT" ]; do
  # b markers: WifiStartRequest/WifiInfoResponse/WifiStartResponse (full WPP frame log in native.log),
  # HOLDING = phone closed BT and the session is kept up for it, AP-STA-CONNECTED / "sending ACK" = it joined our AP
  for m in SPP_CONNECTED "RX first bytes" "TX first bytes" WifiStartRequest WifiInfoResponse WifiStartResponse "HOLDING the session" \
           AP-STA-CONNECTED "sending ACK" TCP_LISTENING PHONE_TCP_CONNECTED "NATIVE_CONNECTED_DEVICE=1"; do
    case "$got" in *"[$m]"*) continue;; esac
    if grep -q "$m" "$VLOG" "$NLOG" "$L" 2>/dev/null; then got="$got[$m]"; mark "S9 $m  (+${i}s)"; fi
  done
  case "$got" in *PHONE_TCP_CONNECTED*) break;; esac
  [ -f "$STOPF" ] && { mark "STOP requested (81)"; break; }
  sleep 1; i=$((i+1))
done
echo "-- AP stations --" >>"$L"; T 4 iw dev "$W0" station dump 2>/dev/null | grep -iE '^Station|signal:' >>"$L"
cp "$NLOG" "$OUT/native.log"; cp "$VLOG" "$OUT/vbtd.log"
case "$got" in
  *PHONE_TCP_CONNECTED*)
    mark "VERDICT: PHONE CONNECTED over Wi-Fi to the native AA server - holding for ${PJ_HOLD}s (unplug = stop)"
    # 20 s later: what the factory did with this session (notice / IsAgreed / pending video focus / AA in front)
    # + the car's own DLT lines about the notice (who set the stored flag to 1: handleSystemDefaultSet = a "default set"
    #   D-Bus broadcast, onNotifyFactoryReset = factory reset; and what AppProjection did: init popup / video focus)
    _bt=$(sed -n "s/.*in_use opened=1 bd=\([0-9a-f:]*\).*<- AA.*/\1/p" "$VLOG" 2>/dev/null | tail -n 1)
    mark "AA_IDENTITY bt=${_bt:-?} $(grep 'AA_IDENTITY wpp' "$NLOG" 2>/dev/null | tail -n 1 | sed 's/.*AA_IDENTITY wpp //') ap=$PJ_SSID/$BSSID (fixed SSID, per-stick PSK, BSSID = wlan0 MAC, hidden=$APH)"
    ( sleep 20; send "$CMD" aastate; sleep 2; grep -E "aawatch|autoopen|aastate|AA_IDENTITY" "$NLOG" 2>/dev/null | tail -n 14 >>"$L"; cp "$NLOG" "$OUT/native.log" 2>/dev/null
      probe "76-phone-connected+20s"; dltgrab "phone connected +20s"; sync ) </dev/null >/dev/null 2>&1 &
    # >>> mod:aa-cluster-tbt
    # AA turn-by-turn -> cluster: (re)start the follower if the setting is on and it is not running (81 stops it)
    grep -q '^AA_CLUSTER_TBT=1' /tmp/.ndg_settings.conf 2>/dev/null && [ -f "$NDG_MODS/aa-cluster-tbt/follow.sh" ] && sh "$NDG_MODS/aa-cluster-tbt/follow.sh" start >>"$L" 2>&1
    # <<< mod:aa-cluster-tbt
    ( read -r _me _x < /proc/self/stat; echo "$_me" > "$LOCKP"   # the hold process now owns the one-instance lock
      echo "$_me" > /run/ndg_projection_ap/owners/aa 2>/dev/null
      s=0; while [ $s -lt "$PJ_HOLD" ]; do sleep 10; s=$((s+10)) # : no longer ends on unplug (Stop / reboot do)
        _na=$(grep -c "NOTICE_ANSWERED" "$NLOG" 2>/dev/null); [ "${_na:-0}" -gt "${_nb:-0}" ] && { _nb=$_na; sleep 2; probe "76-notice-answered#$_na"; cp "$NLOG" "$OUT/native.log" 2>/dev/null; dltgrab "notice answered"; }
        grep -q "bridge: closed\|ending native session" "$NLOG" 2>/dev/null && break; [ -f "$STOPF" ] && break; done
      teardown "hold ended after ${s}s"; mark "session ended" ) >/dev/null 2>&1 </dev/null &
    # before this short-lived process exits (and its AP owner record goes stale), wait for the hold
    # process to take over owners/aa so a concurrent CarPlay acquire/release never GCs the AA reference
    _ob=0; while [ "$_ob" -lt 20 ]; do _op=$(cat /run/ndg_projection_ap/owners/aa 2>/dev/null); [ -n "$_op" ] && [ -d "/proc/$_op" ] && [ "$_op" != "$$" ] && break; sleep 0.1; _ob=$((_ob+1)); done
    finish 0;;
  *) mark "VERDICT: not connected within ${PJ_WAIT}s - reached: ${got:-nothing} (next missing marker = stop point)"
     teardown "no phone"; finish 1;;
esac
