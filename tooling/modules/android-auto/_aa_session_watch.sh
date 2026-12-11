#!/bin/sh
# android-auto/_aa_session_watch.sh [ROOT] -- writes the Android Auto session type for the hub pages.
# CONTRACT: /tmp/.ndg_aa_session = ONE line, rewritten every 3 s (only when it changes, plus a heartbeat every 30 s):
#     <type> <since_epoch> <updated_epoch>
#   type = wireless  our hotspot session: a phone TCP connection is ESTABLISHED on :5288 (factory AA server)
#          wired     AppProjection holds a /dev/bus/usb node open (the AA USB accessory link)
#          none      neither
#   since_epoch = when <type> last changed; updated_epoch = last write (stale > 60 s = watcher not running).
# /tmp/.ndg_aa_status stays the wireless module's last progress line (free text), NOT a session state.
# Read-only: /proc only. Runs until killed or a reboot (one per boot).
ROOT=${1:-$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)}
_m=$(df -P "$ROOT" 2>/dev/null | tail -n 1 | sed 's/.* //'); [ -n "$_m" ] && ROOT=$_m   # mount point, not a build sub-folder
F=/tmp/.ndg_aa_session; prev=""; since=0; last=0
# one watcher per boot (payload.sh and the wireless module may both start it)
_o=$(cat "$F.pid" 2>/dev/null); [ -n "$_o" ] && [ "$_o" != $$ ] && tr '\0' ' ' < "/proc/$_o/cmdline" 2>/dev/null | grep -q _aa_session_watch && exit 0
echo $$ > "$F.pid"
while :; do # : keeps running when the stick is pulled (a status for the hub, not a log)
  t=none
  grep -q '^ *[0-9]*: [0-9A-F]*:14A8 [0-9A-F]*:[0-9A-F]* 01 ' /proc/net/tcp 2>/dev/null && t=wireless
  _wireless_owner=0; _wp=$(cat /tmp/.ndg_aa76.pid 2>/dev/null)
  [ -n "$_wp" ] && tr '\0' ' ' < "/proc/$_wp/cmdline" 2>/dev/null | grep -q 'modules/android-auto/wireless.sh' && _wireless_owner=1
  # The TCP socket is the authoritative wireless-session signal. AppProjection's last logged
  # deviceType=1 is not enough: it can remain in the log after a phone disconnects.
  # deviceType=0 still identifies an active wired receiver session while the helper is loaded.
  if [ "$t" = none ] && [ -f /run/ndg_aa/native.log ]; then
    _dt=$(sed -n 's/.*DeviceManager deviceType=\([012]\).*/\1/p' /run/ndg_aa/native.log 2>/dev/null | tail -n 1)
    case "$_dt" in 0) [ "$_wireless_owner" = 0 ] && t=wired; _native=1;; 1|2) _native=1;; *) _native=0;; esac
  else _native=0; fi
  # Fallback for stock wired AA only. Never infer USB while NDG's wireless AP/helper is active.
  if [ "$t" = none ] && [ "$_native" != 1 ] && [ "$_wireless_owner" = 0 ] && [ ! -f /run/ndg_projection_ap/wpa.pid ]; then p=$(pidof AppProjection 2>/dev/null | cut -d' ' -f1)
    if [ -n "$p" ] && ls -l "/proc/$p/fd" 2>/dev/null | grep -q '/dev/bus/usb/' && \
       ! grep -q '^ *[0-9]*: [0-9A-F]*:14A8 [0-9A-F]*:[0-9A-F]* 0[1-9B] ' /proc/net/tcp 2>/dev/null; then wn=$((${wn:-0}+1)); else wn=0; fi
    [ "$wn" -ge 3 ] && t=wired
  else wn=0; fi
  now=$(date +%s)
  [ "$t" != "$prev" ] && { since=$now; prev=$t; last=0; }
  [ $((now - last)) -ge 30 ] && { echo "$t $since $now" > "$F.new" && mv -f "$F.new" "$F"; last=$now; }
  sleep 3
done
rm -f "$F" "$F.pid"
