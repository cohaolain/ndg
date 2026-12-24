# Sourced helper (not a menu entry). Our Android Auto patches live INSIDE AppProjection, and the phone only reads the
# advertised services / screen density at connection time. So: after AppProjection restarts, re-arm whatever is
# enabled; and a patch switched on while a phone is connected needs one reconnect to take effect.
# Needs: $L (log), $NDG_DIR (payloads dir). Reads /tmp/.ndg_settings.conf. RAM-only like the modules it starts.
. "$NDG_MODS/android-auto/_aa_state.sh"
_aa_set(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
# 0 = a phone session is up right now. Wireless: our wireless-AA status says the phone's TCP is connected. Wired: a phone is
# on the bus in Android accessory mode AND AppProjection holds a USB device node open (the AA accessory link goes through
# libusb on /dev/bus/usb). The fd alone is not enough: AppProjection holds USB nodes with no phone (the NDG stick).
aa_session_active(){
  _p=$(pidof AppProjection 2>/dev/null | cut -d' ' -f1)
  aa_connected && { AA_SESSION=wireless; return 0; }   # live instance + phone socket / device type (_aa_state.sh)
  [ -n "$_p" ] && aa_aoa_present && ls -l "/proc/$_p/fd" 2>/dev/null | grep -q '/dev/bus/usb/' && { AA_SESSION=wired; return 0; }
  AA_SESSION=none; return 1; }
# >>> mod:ev-model
# EV model is the Inster's: payload.sh writes EV_MODEL_OK=0 to /tmp/.ndg_car.conf on another car (release: also when the
# car type is unknown). Absent file/line = allowed (older payload).
aa_ev_ok(){ ! grep -q '^EV_MODEL_OK=0' /tmp/.ndg_car.conf 2>/dev/null; }
# <<< mod:ev-model
# wireless AA possible on this head unit? (no Wi-Fi chip = pcb_version 11/12 -> core/_support.sh writes AA_WIRELESS_OK=0)
aa_wireless_ok(){ ! grep -q '^AA_WIRELESS_OK=0' /tmp/.ndg_car.conf 2>/dev/null; }
# the helper in AppProjection is wanted for the USB cable too when a size / notice / auto-open / navigation-priority choice is set
aa_wired_wanted(){ _d=$(_aa_set AA_DPI); _f=$(_aa_set AA_NAV_FOCUS); { [ -n "$_d" ] && [ "$_d" != 240 ]; } || [ "$(_aa_set AA_NOTICE_SKIP)" = 1 ] || [ "$(_aa_set AA_AUTO_OPEN)" = 1 ] || { [ -n "$_f" ] && [ "$_f" != 0 ]; }; }
aa_helper_loaded(){ _p=$(pidof AppProjection 2>/dev/null | cut -d' ' -f1); [ -n "$_p" ] && grep -q ndg_aa_native.so /proc/$_p/maps 2>/dev/null; }
# wired-only helper (76 NDG_AA_MODE=wired): DPI / notice / auto-open over the cable, no hotspot. $1 = seconds to wait for AppProjection
aa_wired_start(){ [ -f "$NDG_MODS/android-auto/wireless.sh" ] || return 1
  ( NDG_AA_MODE=wired AA_WAIT_APP=${1:-60} sh "$NDG_MODS/android-auto/wireless.sh" ) >/dev/null 2>&1 </dev/null &
  echo "Android Auto helper (USB cable: size / notice / auto-open) starting" >>"$L"; }
# re-arm everything that is switched on (after AppProjection came back). $1 = 1 if wireless AA was running before.
aa_rearm_all(){
  _w=${1:-0}
# >>> mod:ev-model
  [ "$(_aa_set AA_EV_MODEL)" = 1 ] && aa_ev_ok && [ -f "$NDG_MODS/ev-model/arm.sh" ] && { ( EV_AA_WAIT=60 sh "$NDG_MODS/ev-model/arm.sh" ) >/dev/null 2>&1 </dev/null & echo "re-arm: EV model" >>"$L"; }
# <<< mod:ev-model
# >>> mod:aa-cluster-tbt
  _pc=$(_aa_set AA_PRECOND)
  { [ "$(_aa_set AA_CLUSTER_TBT)" = 1 ] || [ "$_pc" = 1 ] || [ "$_pc" = 2 ]; } && [ -f "$NDG_MODS/aa-cluster-tbt/arm.sh" ] && \
    { ( AA_NAV_WAIT=60 sh "$NDG_MODS/aa-cluster-tbt/arm.sh" ) >/dev/null 2>&1 </dev/null & echo "re-arm: nav receiver + cluster/precond follower (86)" >>"$L"; }
# <<< mod:aa-cluster-tbt
  # wireless last and a few seconds later: the phone must not connect before the receivers above are in
  if { [ "$_w" = 1 ] || [ "$(_aa_set AA_WIRELESS_AUTO)" = 1 ]; } && aa_wireless_ok && [ -f "$NDG_MODS/android-auto/wireless-start.sh" ]; then
    ( sleep 4; PJ_WAIT="${PJ_WAIT:-0}" AA_WAIT_APP=60 sh "$NDG_MODS/android-auto/wireless-start.sh" ) >/dev/null 2>&1 </dev/null &
    echo "re-arm: wireless Android Auto (77, in 4 s)" >>"$L"
  elif aa_wired_wanted; then aa_wired_start 60; fi; }
