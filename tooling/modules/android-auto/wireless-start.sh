#!/bin/sh
# MENU-TITLE: Wireless Android Auto (native, phone)
# MENU-DESC: Parked, phone BT-paired (for EV range in Maps tap 85 FIRST). Hotspot + factory AA server; phone connects itself. Tapped again while it waits without a phone = restart.
# Thin wrapper: runs 76 in full mode (AP + firewall + native session + vbtd SPP bridge + ListenSPP).
# Already running (one instance, /tmp/.ndg_aa76.pid, see _aa_state.sh):
#   a phone is connected        -> left alone (Stop first to restart a working session)
#   no phone (waiting / stuck)  -> RESTART: Stop (81) is requested, we wait for the old instance's teardown, then start.
#                                  On-car a Start tapped while a stuck instance waited only said "already running".
#   AA_IF_RUNNING=keep          -> only report it (the old behaviour)
# The same rule covers a new plug in the same boot: the plug's early start restarts the previous session's instance unless
# a phone is connected on it (that one keeps running and keeps logging into the previous session's folder).
D="$(dirname "$0")"
# Start-up priority (UNTESTED: only with TRY_UNTESTED=1; AA_START_PRIO=0 keeps it off): the head unit's two cores are
# fully busy for minutes after boot, so this start runs at nice -10 until it listens for the phone (wireless.sh S9 puts
# it back to 0). /tmp/.ndg_aa_prio tells wireless.sh, which keeps this pid across the exec below.
_wn=""; rm -f /tmp/.ndg_aa_prio
if grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null && ! grep -q '^AA_START_PRIO=0' /tmp/.ndg_settings.conf 2>/dev/null && \
   command -v renice >/dev/null 2>&1 && renice -n -10 -p $$ >/dev/null 2>&1; then
  echo $$ > /tmp/.ndg_aa_prio; command -v nice >/dev/null 2>&1 && _wn="nice -n 10"
fi
. "$D/_aa_state.sh"
op=$(aa_owner_pid)
if [ -n "$op" ]; then
  if aa_connected; then echo "wireless Android Auto is running with a phone connected (pid $op) - left alone. Stop it first (81) to restart."; exit 0; fi
  if [ "${AA_IF_RUNNING:-restart}" = keep ]; then echo "wireless AA is already running (pid $op) - not starting a second copy. Stop it first (81)."; exit 0; fi
  echo "wireless AA instance pid $op has no phone connected - restarting it (stop requested)"
  printf '%s %s\n' "$(date +%H:%M:%S 2>/dev/null)" "S0 restarting wireless Android Auto (stopping the previous start)" > /tmp/.ndg_aa_status 2>/dev/null
  touch "$AA_STOPF"
  if ! aa_wait_gone 45; then
    # its teardown did not finish in time (a stuck call): end it; the new start rebuilds every piece itself
    op=$(aa_owner_pid); [ -n "$op" ] && { echo "previous instance $op still running after 45 s - TERM"; kill "$op" 2>/dev/null; }
    aa_wait_gone 3 || { op=$(aa_owner_pid); [ -n "$op" ] && kill -9 "$op" 2>/dev/null; sleep 1; }
    rm -f "$AA_LOCKP"
  fi
  echo "previous instance gone - starting"
fi
# addioCable (persistent wireless CarPlay) running: its own "off" first, once per boot, before our hotspot (_addio.sh)
[ -f "$D/_addio.sh" ] && { . "$D/_addio.sh"; addio_off_before_ndg; }
# >>> mod:ssh
# WIFI_DUAL=1 (+ DEBUG_TOOLS=1; off by default): keep the home network on a second interface (wlan1) next to the hotspot,
# so SSH over home Wi-Fi works while Android Auto runs (Oldcustard 5f1edfd / e541f6a). The supervisor waits for the
# hotspot and exits with it. Off by default: on a drive the client's channel switches dropped Android Auto.
if [ "$(sed -n 's/^WIFI_DUAL=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)" = 1 ] && \
   [ "$(sed -n 's/^DEBUG_TOOLS=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)" = 1 ] && [ -f "$D/../ssh/_wifi_dual.sh" ]; then
  ( $_wn sh "$D/../ssh/_wifi_dual.sh" watch ) </dev/null >/dev/null 2>&1 &
fi
# <<< mod:ssh
exec env NDG_AA_MODE=full sh "$D/wireless.sh" "$@"
