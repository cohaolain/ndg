#!/bin/sh
# Wireless CarPlay on the factory AppProjection receiver. RAM-only: vbtd handler patch, FIFOs,
# worker config, AP, DHCP and firewall are all in process memory or /run.
. "$(dirname "$0")/../_common.sh"
. "$NDG_MODS/android-auto/projection-config.sh"

BIN="$NDG_CODE/bin"
CPBIN="$BIN/iap2bt"
STOP=/tmp/.ndg_carplay_stop
PIDF=/tmp/.ndg_carplay.pid
STATE=/run/iap2bt/state
LOG=/run/iap2bt/iap2bt.log
CONF=/run/iap2bt/ndg.conf
. "$(dirname "$0")/_cpaac.sh"   # the media audio shim: paths, staging, bind (shared with cpaac-premount.sh)
STG=""
CHILD=""
AP_OWNED=0
FINISHED=0
# media audio / Siri / calls shim (libcpaac.so over the framework, AppProjection restarted once); see cp_audio_up
SHIM=0                                                # 1 = the running AppProjection has our shim (enabled)
sv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
mark(){ echo "### up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null) $*" >>"$L"; printf '%s %s\n' "$(ts)" "$*" >/tmp/.ndg_carplay_status; }
stop_listeners(){
  for spec in "00000000-DECA-FADE-DECA-DEAFDECACAFF iAP2" "EC884348-CD41-40A2-9727-575D50BF1FD3 CarPlay"; do
    set -- $spec
    T 4 dbus-send --session --type=method_call --print-reply --reply-timeout=2000 \
      --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 org.bluez.Adapter.Adapter.v2_0.StopListenSPP \
      string:"$1" string:"$2" >>"$L" 2>&1
  done
}
# Copy iap2bt's log (scrubbed) and the shim's lines to the stick. At stop, and every 10 s while running: a car switched
# off is not a clean stop, and the first car run (2026-12-17) left nothing but the launch line.
cp_log_sync(){
  if [ -f "$LOG" ]; then
    [ "$1" = final ] || { _sz=$(wc -c <"$LOG" 2>/dev/null); [ "${_sz:-0}" = "${_lsz:-x}" ] && return 0; _lsz=$_sz; }
    # PRIVACY: Apple Maps street / destination / lane text (Some("...")) and NowPlaying title/artist/album are
    # replaced before the usual filter (phone MACs / names hashed, passphrase hidden); kept only with LOG_RAW=1
    _src="$LOG"
    if ! ndg_raw && sed -e 's/Some("[^"]*\(\\"[^"]*\)*")/Some(<text>)/g' \
         -e 's/title="[^"]*"/title=<text>/g' -e 's/artist="[^"]*"/artist=<text>/g' -e 's/album="[^"]*"/album=<text>/g' \
         -e 's/\( len=[0-9]*\) [0-9a-fA-F]\{16,\}\(\.\.\)\{0,1\}/\1 <hex hidden: may carry iAP2 identification>/' \
         -e 's/bt_mac=[0-9a-fA-F:]\{12,17\}/bt_mac=<mac>/g' -e 's/\(identity: name=\)"[^"]*"/\1<name>/' -e 's/ssid="[^"]*"/ssid=<ssid>/g' \
         "$LOG" > /run/iap2bt/iap2bt.nav 2>/dev/null; then _src=/run/iap2bt/iap2bt.nav; fi
    ndg_scrub_cp "$_src" "$OUT/carplay.log"
    rm -f /run/iap2bt/iap2bt.nav
    [ -f "$STATE" ] && cp "$STATE" "$OUT/carplay.state" 2>/dev/null
  fi
  # the shared vbtd bridge's log: which service each Bluetooth serial connection was for (AA / CarPlay iAP2)
  for _v in /run/ndg_aa/vbtd.log /tmp/.ndg_vbtd.log; do [ -f "$_v" ] && { ndg_scrub_cp "$_v" "$OUT/vbtd-bridge.log"; break; }; done
  if [ "$1" = final ] && [ -f "$CPAACLOG" ]; then   # the shim's timestamped lines only (its /info plist dumps carry the receiver's IDs)
    grep '^\[' "$CPAACLOG" 2>/dev/null | tail -n 3000 > /run/iap2bt/cpaac.lines 2>/dev/null
    ndg_scrub_cp /run/iap2bt/cpaac.lines "$OUT/cpaac.log"; rm -f /run/iap2bt/cpaac.lines
  fi
  sync 2>/dev/null
}
cleanup(){
  [ "$FINISHED" = 1 ] && return
  FINISHED=1
  rm -f "$STOP" /tmp/.ndg_cp_shim_busy
  if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then kill "$CHILD" 2>/dev/null; wait "$CHILD" 2>/dev/null; fi
  stop_listeners
  _aa_pid=$(cat /tmp/.ndg_aa76.pid 2>/dev/null)
  [ -n "$_aa_pid" ] && kill -0 "$_aa_pid" 2>/dev/null && echo "Android Auto still owns the shared vbtd bridge (pid $_aa_pid)" >>"$L"
  [ "$AP_OWNED" = 1 ] && sh "$NDG_MODS/android-auto/projection-ap.sh" release carplay >>"$L" 2>&1
  rm -f "$PIDF" /tmp/.ndg_cp_nav.json /tmp/.ndg_cp_nav.json.tmp   # the guidance record dies with the worker
  cp_audio_down
  cp_log_sync final
  ( sh "$NDG_MODS/android-auto/bridge-reconcile.sh" ) >/dev/null 2>&1 </dev/null &
  mark "CarPlay stopped; shared AP released if no other projection owns it"
}
# ---- media audio, Siri and calls: libcpaac.so (cpaac/cpaac.c) in AppProjection --------------------------------------
# Over Wi-Fi the iPhone sends music as AAC-LC (AirPlay stream type 102) and Siri / calls as Opus, which this wired-only
# receiver neither advertises nor decodes. The shim adds them (decoding with the unit's own GStreamer) and carries
# NowPlaying + in-session iAP2. How it gets in, all RAM-only: the genuine framework is copied to $CPFW (tmpfs), the shim
# is bind-mounted over $FW (AppProjection runs AT_SECURE, so no LD_PRELOAD), and AppProjection is restarted once by
# killing it (the launcher relaunches the unmodified, signature-checked binary). Fail-closed: only the framework sha
# the shim was written against; no restart while an Android Auto or wired session lives in AppProjection; any sign of
# trouble -> unbound and AppProjection restarted as stock. Stop: kill switch cpaac.off (all hooks pass-through) and the
# bind removed; the running AppProjection is NOT restarted again (that would end an AA session); the next one is stock.
restart_ap(){   # kill AppProjection, the launcher relaunches it; prints the new pid (empty if none in 30 s)
  _old=$(pidof AppProjection 2>/dev/null); for _q in $_old; do kill "$_q" 2>/dev/null; done
  _i=0; while [ $_i -lt 60 ]; do
    for _q in $(pidof AppProjection 2>/dev/null); do case " $_old " in *" $_q "*) ;; *) echo "$_q"; return 0;; esac; done
    sleep 0.5; _i=$((_i+1)); done; return 1; }
cp_audio_up(){
  _v=$(sv CP_AUDIO_SHIM); [ "${_v:-1}" = 1 ] || { echo "audio shim: off (CP_AUDIO_SHIM=0) - CarPlay video + touch only" >>"$L"; return 0; }
  [ -f "$BIN/libcpaac.so" ] || { echo "audio shim: libcpaac.so not in this build - skipped" >>"$L"; return 0; }
  if shim_in_ap; then   # mounted at plug before AppProjection started (cpaac-premount.sh), or kept from an earlier start
    cp_runfiles; SHIM=1; echo "audio shim: already in AppProjection pid $(ap_pid) - enabled, no restart" >>"$L"; return 0; fi
  _s=$( { fw_bound && cat "$CPFW/libCarPlayAppFramework.real.so" || cat "$FW"; } 2>/dev/null | sha256sum | cut -c1-64)
  cpaac_fw_known "$_s" || { echo "audio shim: SKIPPED (fail-closed): $FW sha256 ${_s:-missing} is not the framework the shim knows" >>"$L"; return 0; }
  apple_on_usb && { echo "audio shim: SKIPPED - an Apple device is on USB (a restart would end wired CarPlay / iPod)" >>"$L"; return 0; }
  . "$NDG_MODS/android-auto/_aa_rearm.sh"
  _ap=$(ap_pid); AA_IN=0
  { [ -n "$_ap" ] && grep -q ndg_aa_native.so "/proc/$_ap/maps" 2>/dev/null; } && AA_IN=1
  aa_session_active && AA_IN=1
  # At plug, wireless AA waits for this step (/tmp/.ndg_cp_shim_busy) before loading its helper, so AA_IN=1 here means a
  # session already up (a second plug in the same boot): never end it unasked. Started from the hub: restart projection.
  if [ "$AA_IN" = 1 ] && [ "${CP_AT_PLUG:-0}" = 1 ]; then
    echo "audio shim: SKIPPED at plug - Android Auto already lives in AppProjection (a restart would end it); Start CarPlay from the hub restarts projection with the shim" >>"$L"; return 0; fi
  cp_stage_bind || return 0
  if [ "$AA_IN" = 1 ]; then
    mark "CarPlay started from the hub: restarting phone projection once (Android Auto too; it comes back by itself) so media audio loads"
    sh "$NDG_MODS/android-auto/restart-projection.sh" >>"$L" 2>&1
  else
    mark "CarPlay: restarting the projection app once with the media audio shim"
    restart_ap >/dev/null
  fi
  _first=""; _bad=""; _i=0
  while [ $_i -lt 40 ]; do
    if [ -n "$_first" ]; then kill -0 "$_first" 2>/dev/null || { _bad="AppProjection pid $_first went away"; break; }
    else for _q in $(pidof AppProjection 2>/dev/null); do
        grep -q "loaded into pid $_q " "$CPAACLOG" 2>/dev/null && { _first=$_q; _i=30; break; }   # then watch it 5 s
      done; fi
    sleep 0.5; _i=$((_i+1))
  done
  [ -z "$_first" ] && [ -z "$_bad" ] && _bad="no shim hello from AppProjection (pid '$(ap_pid)') in 20 s"
  if [ -z "$_bad" ]; then
    SHIM=1; echo "audio shim: ON - AppProjection pid $_first runs with libcpaac.so (AAC media, Opus Siri/calls, NowPlaying)" >>"$L"
  else
    echo "audio shim: $_bad - reverting to stock" >>"$L"; : > /run/iap2bt/cpaac.off; unbind_fw
    if [ "$AA_IN" = 1 ]; then sh "$NDG_MODS/android-auto/restart-projection.sh" >>"$L" 2>&1; echo "audio shim: projection restarted as stock" >>"$L"
    else _np=$(restart_ap); echo "audio shim: AppProjection restarted as stock (pid ${_np:-NONE yet - the launcher relaunches it; a reboot restores it})" >>"$L"; fi
    rm -f /run/iap2bt/cptun.up /run/iap2bt/cptun.down /run/iap2bt/cpnp.down
  fi
  # our Android Auto patches lived in the old AppProjection (restart-projection.sh re-arms itself). Not at plug: payload.sh
  # launched every AA piece itself and each waits for this step (aa_cp_shim_wait); re-arming here ran them twice and the
  # second wireless start stopped the first mid bring-up (on-car 2026-12-20, stick inserted late: ~45 s lost).
  [ "$AA_IN" = 1 ] || [ "${CP_AT_PLUG:-0}" = 1 ] || aa_rearm_all 0
}
cp_audio_down(){   # never restarts AppProjection (see above)
  [ "$SHIM" = 1 ] || { fw_bound && unbind_fw; return 0; }
  : > /run/iap2bt/cpaac.off; chmod 644 /run/iap2bt/cpaac.off 2>/dev/null; smk '*' /run/iap2bt/cpaac.off
  unbind_fw; SHIM=0
  echo "audio shim: kill switch set (hooks pass-through), bind removed; the next AppProjection start is stock" >>"$L"
}
trap cleanup EXIT
trap 'exit 0' HUP INT TERM

_old=$(cat "$PIDF" 2>/dev/null)
if [ -n "$_old" ] && [ "$_old" != "$$" ] && [ -d "/proc/$_old" ] && \
   tr '\000' ' ' <"/proc/$_old/cmdline" 2>/dev/null | grep -q 'carplay/worker.sh'; then
  echo "CarPlay already running (pid $_old)" >>"$L"; exit 0
fi
echo $$ > "$PIDF"; chmod 600 "$PIDF"; rm -f "$STOP"

sec "CarPlay wireless start: runtime guards"
[ -x "$CPBIN" ] || { mark "REFUSED: iap2bt binary missing; this build was not assembled with CarPlay"; exit 2; }
if grep -q '^AA_WIRELESS_OK=0' /tmp/.ndg_car.conf 2>/dev/null; then
  mark "REFUSED: this head unit has no Wi-Fi radio; CarPlay wireless is unavailable"; exit 3
fi
VHASH=$(sha256sum /app/bin/vbtd-51 2>/dev/null | cut -c1-64)
case ",$PROJ_VBT_HASHES," in *",${VHASH:-none},"*) ;; *)   # unlisted: only with TRY_UNTESTED=1 (bridge-ensure.sh's landmark check decides)
  if [ -n "$VHASH" ] && grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null; then mark "vbtd-51 fingerprint UNKNOWN ($VHASH) - TRY_UNTESTED=1: tried"
  else mark "REFUSED: new firmware build (vbtd-51 $VHASH), not validated - switch on Untested features (NDG Settings) to try it"; exit 4; fi;; esac

sec "CarPlay: choose per-stick projection identity"
PSK=$(tr -cd 'A-Za-z0-9' <"$USB_ROOT/.ndg_aa_psk" 2>/dev/null | head -c 32)
if [ ${#PSK} -lt 12 ]; then
  PSK=$(tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 16)
  [ ${#PSK} -ge 12 ] || PSK="ndg$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 13)"
  ndg_stick_in && printf '%s\n' "$PSK" >"$USB_ROOT/.ndg_aa_psk"
fi
[ ${#PSK} -ge 8 ] || { mark "REFUSED: could not create a WPA2 key"; exit 5; }
mkdir -p /run/iap2bt
# cptun.* / cpnp.down (in-session iAP2 + NowPlaying) are created only with the audio shim (cp_runfiles). A shim mounted at
# plug (cpaac-premount.sh) or still in AppProjection uses them and needs /run/iap2bt open to it: leave both alone then.
if fw_bound || shim_in_ap; then rm -f "$STATE" "$LOG" /run/iap2bt/rx /run/iap2bt/tx
else chmod 700 /run/iap2bt; rm -f "$STATE" "$LOG" /run/iap2bt/rx /run/iap2bt/tx /run/iap2bt/cptun.up /run/iap2bt/cptun.down /run/iap2bt/cpnp.down; fi
mkfifo /run/iap2bt/rx /run/iap2bt/tx || { mark "REFUSED: could not create iAP2 FIFOs"; exit 6; }
chmod 600 /run/iap2bt/rx /run/iap2bt/tx

# Media audio first, before Android Auto loads its helper into AppProjection: the shim needs one AppProjection restart,
# which would end an AA helper / session, so after AA's S2 it is skipped (2026-12-17: skipped on both plugs, CarPlay
# had no media audio). /tmp/.ndg_cp_shim_busy makes wireless AA's S2 wait (bounded) until AppProjection is back.
sec "CarPlay: media audio, Siri and calls (libcpaac.so shim, CP_AUDIO_SHIM)"
: > /tmp/.ndg_cp_shim_busy
. "$NDG_MODS/android-auto/_aa_pid.sh"; AA_PID_STOPF=$STOP
_ap=$(ap_pid); if [ -n "$_ap" ] && ! grep -q ndg_aa_native.so "/proc/$_ap/maps" 2>/dev/null; then
  aa_stable_pid AppProjection "${AA_STABLE_S:-8}" 90 "$L" >/dev/null   # never restart it while the launcher still settles it
fi
cp_audio_up
rm -f /tmp/.ndg_cp_shim_busy

sec "CarPlay: stage shared bridge on exec-capable tmpfs"
for c in /run /tmp; do
  fs=""; opts=""; while read -r _d mp t o _r; do [ "$mp" = "$c" ] && { fs=$t; opts=$o; }; done < /proc/mounts
  [ "$fs" = tmpfs ] || continue
  case ",$opts," in *,noexec,*) continue;; esac
  STG="$c/.ndg_aa_bin"; break
done
[ -n "$STG" ] || { mark "REFUSED: no exec-capable tmpfs for the shared bridge"; exit 7; }
mkdir -p "$STG"; chmod 755 "$STG"
for f in ndg_inject ndg_vbtd_bridge.so ndg_busybox; do
  [ -f "$BIN/$f" ] || { mark "REFUSED: missing $f"; exit 8; }
  cp "$BIN/$f" "$STG/$f.ndgnew" && mv -f "$STG/$f.ndgnew" "$STG/$f" || { mark "REFUSED: staging $f failed"; exit 8; }
done
chmod 755 "$STG/ndg_inject" "$STG/ndg_busybox"; chmod 644 "$STG/ndg_vbtd_bridge.so"
# busybox picks its applet from its own name: "ndg_busybox udhcpd" fails ("applet not found"), so stage a copy named
# busybox, as android-auto/wireless.sh does (Sportage fix).
# Copy aside and rename: Android Auto, started alongside, may already be running its udhcpd from this very file, and
# writing into a running program's file fails ("Text file busy"; on-car: CarPlay refused on every plug where AA won the race).
cp "$STG/ndg_busybox" "$STG/busybox.ndgnew" && chmod 755 "$STG/busybox.ndgnew" && mv -f "$STG/busybox.ndgnew" "$STG/busybox" || { mark "REFUSED: staging busybox failed"; exit 8; }
run 45 sh "$NDG_MODS/android-auto/bridge-ensure.sh" "$STG" "$L" "$PROJ_VBT_HASHES"
grep -q "bridge: armed for Android Auto + CarPlay" "$L" || { mark "REFUSED: shared vbtd bridge did not validate and arm"; exit 9; }

sec "CarPlay: claim shared SoftAP"
# run returns the real rc now (it always returned 0, so a failed/killed acquire went unnoticed); then check the AP serves
run 45 sh "$NDG_MODS/android-auto/projection-ap.sh" acquire carplay "$$" "$PROJ_SSID" "$PSK" "$PROJ_CH" "$STG/busybox" "$PROJ_HIDDEN" || {
  mark "REFUSED: shared projection AP could not be claimed"; exit 10; }
AP_OWNED=1
run 8 sh "$NDG_MODS/android-auto/projection-ap.sh" verify carplay "$$" || { mark "REFUSED: shared projection AP is not serving (see the verify line)"; exit 10; }

sec "CarPlay: launch iAP2 accessory worker"
{
  echo "wifi_iface=wlan0"
  echo "ssid=$PROJ_SSID"
  echo "passphrase=$PSK"
  echo "channel=$PROJ_CH"
  [ -n "$PROJ_NAME" ] && echo "name=$PROJ_NAME"
  echo "fifo=/run/iap2bt/rx"
  echo "tx_fifo=/run/iap2bt/tx"
  echo "mfi_dev=/dev/i2c-1"
  echo "mfi_addr=0x10"
  echo "airplay_ports=7000"
  # Apple Maps EV routing (UNTESTED: only with TRY_UNTESTED=1; CP_EV=0 keeps it off): battery size, plugs, charging
  # curve and consumption come from ev-model/cars.json (the Android Auto model's file) by the car type / PVV; the
  # charge level is read from ndg_canrx's RAM state. No car data in the log beyond the profile id.
  if [ "$(sv CP_EV)" != 0 ] && [ "$(sv TRY_UNTESTED)" = 1 ] && ! grep -q '^EV_MODEL_OK=0' /tmp/.ndg_car.conf 2>/dev/null; then
    echo "ev=1"
    echo "ev_cartype=$(sed -n 's/^CARTYPE=\([A-Za-z0-9]*\)$/\1/p' /tmp/.ndg_car.conf 2>/dev/null | tail -n 1)"
    echo "ev_pvv=$(sed -n 's/^PVV=\([A-Za-z0-9]*\)$/\1/p' /tmp/.ndg_car.conf 2>/dev/null | tail -n 1)"
    echo "ev_cap_wh=$(sv AA_EV_CAP_WH)"
    echo "ev_soc_file=/tmp/.ndg_can.json"
  else echo "ev=0"; fi
  echo "hud_tty="   # the binary ignores any UART path anyway (iap2bt/NOTICE-upstream.md); cluster frames only via CANService
  echo "hud_own="
  # RAM guidance record for CANService nav-follow (CarPlay -> cluster, CP_CLUSTER_TBT=1 + TRY_UNTESTED=1): the phone's
  # directions only; the frames are built, checked and logged by CANService. Cleared (no names) when guidance ends.
  echo "nav_record=/tmp/.ndg_cp_nav.json"
  echo "state_file=$STATE"
  # with the shim /info says 950.7.1 (LIVI's receiver version); the bridge's CarPlayStartSession must agree
  if [ "$SHIM" = 1 ]; then echo "source_version=950.7.1"; else echo "source_version="; fi
  echo "listen=00000000-DECA-FADE-DECA-DEAFDECACAFF:iAP2,EC884348-CD41-40A2-9727-575D50BF1FD3:CarPlay"
  # cold boot: the phone's Bluetooth reconnects before ListenSPP is registered and never opens iAP2 by itself, so the car
  # opens it: 1 s after the phone's Bluetooth connects (was 3 s; addioCable runs 1 s), and 20 s / 60 s after ListenSPP (each
  # only if no session started). CP_CONNECT_AFTER_BT (seconds, 1-10) overrides.
  _cab=$(sv CP_CONNECT_AFTER_BT); case "$_cab" in [1-9]|10) ;; *) _cab=1;; esac
  echo "connect_after_bt=$_cab"
  # phone switcher (UNTESTED: only with CP_SWITCHER=1 and TRY_UNTESTED=1; default off): the bridge lists the paired phones in RAM (/run/iap2bt/phones, root 0600, and
  # phones.ui without addresses for the hub page) and takes a switch request on 127.0.0.1:7099 (carplay/switch.sh)
  if [ "$(sv CP_SWITCHER)" = 1 ] && [ "$(sv TRY_UNTESTED)" = 1 ]; then echo "switch_port=7099"; echo "phones_file=/run/iap2bt/phones"
    [ -d /tmp/.ndg_tap ] && { mkdir -p /tmp/.ndg_tap/cpsw; for _r in 1 2 3 4 5 6 7 8; do echo p > /tmp/.ndg_tap/cpsw/$_r; done; }
  else rm -f /run/iap2bt/phones /run/iap2bt/phones.ui; fi
  echo "connect_early=20,60"
} > "$CONF"
chmod 600 "$CONF"
"$CPBIN" run "$CONF" >>"$LOG" 2>&1 & CHILD=$!; [ -f "$NDG_MODS/carplay/cp-marker.sh" ] && { setsid sh "$NDG_MODS/carplay/cp-marker.sh" "$CHILD" "$L" </dev/null >/dev/null 2>&1 & }   # Sportage fix: channel-open record + wlan0 link-local
mark "CarPlay iAP2 worker running (pid $CHILD); advertising starts when vbtd accepts both SPP registrations"
# CarPlay -> cluster (UNTESTED feature): the shared follower (aa-cluster-tbt/follow.sh = CANService nav-follow) reads the
# record above; it only transmits while CP_CLUSTER_TBT=1 AND TRY_UNTESTED=1 (checked inside CANService on every frame).
if grep -q '^CP_CLUSTER_TBT=1' /tmp/.ndg_settings.conf 2>/dev/null && [ -f "$NDG_MODS/aa-cluster-tbt/follow.sh" ]; then
  ( sh "$NDG_MODS/aa-cluster-tbt/follow.sh" start ) >>"$L" 2>&1 </dev/null &
  grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null || echo "CP_CLUSTER_TBT=1 but TRY_UNTESTED is off: the follower stays idle for CarPlay" >>"$L"
fi

# watchdog (after addioCable c55119b): iap2bt exiting on its own (crash, phone-side stall) is restarted with the same
# config, at most 5 times per CarPlay start and not faster than every 5 s; a stop request always wins
RESTARTS=0
while :; do
  while kill -0 "$CHILD" 2>/dev/null; do
    [ -f "$STOP" ] && { mark "CarPlay stop requested"; break 2; }
    _t=$(( ${_t:-0} + 1 )); [ $((_t % 10)) = 0 ] && cp_log_sync
    sleep 1
  done
  [ -f "$STOP" ] && break
  wait "$CHILD" 2>/dev/null; rc=$?; CHILD=""
  if [ "$RESTARTS" -ge 5 ]; then mark "CarPlay worker exited rc=$rc; watchdog cap reached (5 restarts); see $LOG"; exit "$rc"; fi
  RESTARTS=$((RESTARTS+1))
  mark "CarPlay worker exited rc=$rc - watchdog restart #$RESTARTS in 5 s"
  sleep 5
  [ -f "$STOP" ] && break
  "$CPBIN" run "$CONF" >>"$LOG" 2>&1 & CHILD=$!; [ -f "$NDG_MODS/carplay/cp-marker.sh" ] && { setsid sh "$NDG_MODS/carplay/cp-marker.sh" "$CHILD" "$L" </dev/null >/dev/null 2>&1 & }   # Sportage fix: channel-open record + wlan0 link-local
done
exit 0
