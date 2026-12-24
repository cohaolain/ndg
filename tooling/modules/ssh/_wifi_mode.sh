#!/bin/sh
# Wi-Fi switch engine (module ssh, developer tool). Not a menu entry: the Wi-Fi / SSH page's buttons run
# wifi-home.sh / wifi-aa.sh / wifi-status.sh, which call this with one word:
#
#   home    wireless projection stops (Android Auto: wireless-stop.sh, CarPlay: carplay/stop.sh; the shared hotspot is
#           released by its owners) and our home-Wi-Fi client takes wlan0: _home_wifi.sh up, the same path as at plug
#           (networks from ndg-private.conf, firewall, DHCP / static address, dropbear on :22). No reboot.
#   aa      the reverse: our client off wlan0 (_home_wifi.sh down; dropbear keeps running), then the normal wireless
#           Android Auto start (wireless-start.sh: hotspot + receiver + SPP bridge + ListenSPP, ~30-40 s) with the
#           stick's hotspot key, so the phone sees the network it knows. A bare hotspot would advertise nothing: the
#           AA session is gone after `home`.
#   status  what wlan0 (and the second link, wlan1) is doing now. Also written to /tmp/.ndg_wifi_mode.txt for the page.
#
# Adapted from Oldcustard's wifi-mode.sh (5f1edfd): there the home client was the vendor-side wifi-connect.service of his
# install; here it is NDG's own client (payload.sh's, now modules/ssh/_home_wifi.sh), and the AP is the shared projection
# AP (android-auto/projection-ap.sh), never raised or torn down by hand here.
# Developer tool: refuses unless DEBUG_TOOLS=1. RAM-only: /tmp/.ndg_wifi_mode*, iptables, processes. Reboot = gone.
D=$(cd "$(dirname "$0")" && pwd); M=$(cd "$D/.." && pwd)
W0=wlan0; STATEF=/tmp/.ndg_wifi_mode; TXT=/tmp/.ndg_wifi_mode.txt; PJ=/run/ndg_projection_ap
# (ash: a failed `.` ends the script, so test first)
if [ -f "$M/android-auto/_aa_state.sh" ]; then . "$M/android-auto/_aa_state.sh"
else aa_owner_pid(){ return 1; }; aa_connected(){ return 1; }; AA_STOPF=/tmp/.ndg_aa_stop; fi
sv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
say(){ echo "$(date +%H:%M:%S 2>/dev/null) $*"; }
type_of(){ iw dev "$1" info 2>/dev/null | sed -n 's/.*type \([A-Za-z_]*\).*/\1/p'; }
ip4(){ ip -4 -o addr show dev "$1" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/[0-9]*.*/\1/p' | head -n 1; }
alive(){ [ -n "$1" ] && [ -d "/proc/$1" ]; }
cp_pid(){ _c=$(cat /tmp/.ndg_carplay.pid 2>/dev/null); alive "$_c" && echo "$_c"; }
home_client(){ for _q in $(pidof wpa_supplicant 2>/dev/null); do
  case "$({ tr '\0' ' ' <"/proc/$_q/cmdline"; } 2>/dev/null)" in *"/tmp/.ndg/wpa.conf"*) echo "$_q"; return 0;; esac; done; return 1; }
ap_owners(){ ls "$PJ/owners" 2>/dev/null | tr '\n' ' '; }

status(){
  _t=$(type_of $W0); _a=$(ip4 $W0)
  case "$_t" in
    AP) _r="projection hotspot ($(sed -n 1p "$PJ/channel" 2>/dev/null | sed 's/^/channel /'))";;
    managed) _r="client$( [ -n "$_a" ] && echo " $_a" || echo ", no address")";;
    "") _r="absent (no wlan0 / driver not loaded)";;
    *) _r="$_t";;
  esac
  _d=$(cat /tmp/.ndg/ssh.pid 2>/dev/null); _d2=$(cat /tmp/.ndg_dual_ssh.pid 2>/dev/null)
  {
  echo "wlan0       : $_r"
  echo "wlan1       : $( [ -d /sys/class/net/wlan1 ] && echo "$(type_of wlan1) $(ip4 wlan1)" || echo "absent (second link off)")"
  echo "Android Auto: $(_p=$(aa_owner_pid) && { aa_connected && echo "running, phone connected (pid $_p)" || echo "running, no phone (pid $_p)"; } || echo "not running")"
  echo "CarPlay     : $(_p=$(cp_pid) && echo "running (pid $_p)" || echo "not running")"
  echo "hotspot     : $( [ -f "$PJ/wpa.pid" ] && echo "up, owners: $(ap_owners)" || echo "down")"
  echo "home client : $(_p=$(home_client) && echo "NDG wpa_supplicant (pid $_p)" || echo "not running")"
  echo "SSH         : $( { alive "$_d" && echo "dropbear :22 (pid $_d)"; } || echo "dropbear not running")$(alive "$_d2" && echo "; second link dropbear (pid $_d2)")"
  echo "route       : $(ip route 2>/dev/null | sed -n 's/^default via \([0-9.]*\) dev \([^ ]*\).*/\1 via \2/p' | head -n 1)"
  echo "next        : $( [ "$_t" = AP ] && echo "Home Wi-Fi + SSH (ends wireless projection)" || echo "Android Auto hotspot")"
  } > "$TXT.tmp" 2>/dev/null; mv -f "$TXT.tmp" "$TXT" 2>/dev/null; cat "$TXT"
}

# ---------------------------------------------------------------- main
[ "${WIFI_MODE_LIB:-0}" = 1 ] && return 0   # sourced by a host test: functions only
act=${1:-status}
[ "$act" = status ] || [ "$(sv DEBUG_TOOLS)" = 1 ] || { say "REFUSED: developer tools are off (NDG Settings > Developer tools)"; exit 2; }
# Run over SSH (the hotspot's AA_AP_SSH or the home link) this pulls wlan0 from under its own session: re-run detached so it
# finishes when the shell is cut.
if [ "$act" != status ] && [ -n "${SSH_CONNECTION:-}" ] && [ "${WIFI_MODE_DETACHED:-0}" != 1 ]; then
  echo "detaching: this SSH session drops when wlan0 changes role; the result is in $TXT and on the Wi-Fi page"
  WIFI_MODE_DETACHED=1 nohup sh "$D/_wifi_mode.sh" "$act" >/tmp/.ndg_wifi_mode.log 2>&1 </dev/null &
  exit 0
fi
case "$act" in
  status) status ;;
  home)
    if [ "$(type_of $W0)" = managed ] && home_client >/dev/null && [ -n "$(ip4 $W0)" ]; then
      say "already on the home Wi-Fi ($(ip4 $W0)); nothing to do"; status >/dev/null; exit 0; fi
    printf 'home starting %s\n' "$(cut -d' ' -f1 /proc/uptime)" > "$STATEF"
    # the second link only exists next to the hotspot; wlan0 takes its job now
    [ -d /sys/class/net/wlan1 ] && sh "$D/_wifi_dual.sh" down
    if aa_owner_pid >/dev/null; then say "stopping wireless Android Auto"; sh "$M/android-auto/wireless-stop.sh"; fi
    if cp_pid >/dev/null && [ -f "$M/carplay/stop.sh" ]; then say "stopping wireless CarPlay"; sh "$M/carplay/stop.sh"; fi
    i=0; while [ -f "$PJ/wpa.pid" ] && [ $i -lt 30 ]; do sleep 1; i=$((i+1)); done
    if [ -f "$PJ/wpa.pid" ]; then
      # owners whose process is gone are dropped by release; a live owner keeps the AP (never cut a running projection here)
      for o in aa carplay; do sh "$M/android-auto/projection-ap.sh" release "$o" 2>&1 | sed 's/^/  ap: /'; done
      [ -f "$PJ/wpa.pid" ] && { say "REFUSED: the projection hotspot is still owned by: $(ap_owners)- stop that first"; status >/dev/null; exit 1; }
    fi
    say "hotspot down after ${i}s; starting the home Wi-Fi client (~20-60 s)"
    NDG_HW_LIB=0 sh "$D/_home_wifi.sh" up; rc=$?
    printf 'home %s %s\n' "$(ip4 $W0)" "$(cut -d' ' -f1 /proc/uptime)" > "$STATEF"; status >/dev/null; exit $rc ;;
  aa)
    if aa_owner_pid >/dev/null && [ -f "$PJ/wpa.pid" ]; then say "wireless Android Auto is already running; nothing to do"; status >/dev/null; exit 0; fi
    home_client >/dev/null && NDG_HW_LIB=0 sh "$D/_home_wifi.sh" down
    printf 'aa starting %s\n' "$(cut -d' ' -f1 /proc/uptime)" > "$STATEF"
    say "starting wireless Android Auto (hotspot + receiver + SPP bridge + ListenSPP, ~30-40 s); the page's status follows it"
    ( sleep 45; status >/dev/null ) </dev/null >/dev/null 2>&1 &
    # the same start as the hub's Android Auto page and payload.sh (wireless-start.sh starts the second link itself when
    # WIFI_DUAL=1); the stick's hotspot key is read by wireless.sh
    exec env PJ_WAIT="${PJ_WAIT:-0}" AA_WAIT_APP="${AA_WAIT_APP:-180}" sh "$M/android-auto/wireless-start.sh" ;;
  *) echo "usage: _wifi_mode.sh status|home|aa"; exit 2 ;;
esac
