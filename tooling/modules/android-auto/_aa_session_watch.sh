#!/bin/sh
# android-auto/_aa_session_watch.sh [ROOT] -- writes the Android Auto session state for the hub pages.
# CONTRACT: /tmp/.ndg_aa_session = ONE line, rewritten every 3 s (only when it changes, plus a heartbeat every 30 s):
#     <type> <since_epoch> <updated_epoch> <wl> <wl_since_epoch>
#   type = wireless  our hotspot session: a phone TCP connection is ESTABLISHED on :5288 (factory AA server), or our live
#                    instance holds a session whose LAST device type is wireless (keepalive gaps on the socket)
#          wired     a phone is on the USB bus in Android accessory (AOA) mode AND the helper's last device type is USB
#                    (or, no helper / no type yet, AppProjection holds a /dev/bus/usb node open); _aa_state.sh aa_session_kind
#          none      neither
#   wl   = the wireless start, from the LIVE instance (_aa_state.sh) + its progress line /tmp/.ndg_aa_status:
#          off | starting | waiting (hotspot up, no phone) | connected | stopping (Stop requested, tearing down) | failed
#          A dead instance is never "starting"/"connected" (the page used to guess from the free-text line alone, which
#          stayed "Starting..."/"Waiting" after a crash and read a wired helper run as wireless).
#   since_epoch = when <type> last changed; wl_since = when <wl> last changed; updated_epoch = last write (> 60 s = stale).
# Old 3-field readers keep working (fields 4-5 are appended).
# Read-only: /proc, /tmp, /run. Runs until killed or a reboot (one per boot; a newer version replaces an older one).
VER=4   # 4: atomic lifetime ownership; refuse unverified legacy replacement
. "$(dirname "$0")/_aa_state.sh"
. "$(dirname "$0")/../_watcher.sh"
F=/tmp/.ndg_aa_session; prev=""; since=0; last=0; wprev=""; wsince=0
# one watcher per boot (payload.sh and the wireless module may both start it). Same version running -> exit; an older one
# (a previous plug's build) is replaced only with a verified start record.
# Unpinned legacy records need a clean reboot or separately verified stop.
ndg_watcher_configure "$F" "$0" "$VER" || exit 1
trap 'ndg_watcher_release' EXIT
trap 'exit 0' HUP INT TERM
ndg_watcher_claim; _rc=$?
case "$_rc" in 0) ;; 1) exit 0;; *) echo "AA session watcher: cannot safely claim ownership" >&2; exit 1;; esac
STAT=/tmp/.ndg_aa_status
# This is a pure status poll (grep over /proc/net/tcp + /proc/<pid>/maps every 3 s) feeding the hub page, not a log and
# not in any time-critical path: drop it below the UI / audio / AppProjection so it never competes for a core while a
# drive runs (sysmon 2026-12-22 had our greps among the top CPU users). Scheduling only; cadence and logic unchanged.
command -v renice >/dev/null 2>&1 && renice -n 15 -p $$ >/dev/null 2>&1
command -v ionice >/dev/null 2>&1 && ionice -c 3 -p $$ >/dev/null 2>&1
while :; do # : keeps running when the stick is pulled (a status for the hub, not a log)
  _sock=0; aa_sock_up && _sock=1
  _wp=$(aa_owner_pid); _devw=0; _hl=0; aa_helper_in_app && _hl=1
  _dt=""; [ "$_hl" = 1 ] && _dt=$(sed -n 's/.*DeviceManager deviceType=\([012]\).*/\1/p' "$AA_NLOG" 2>/dev/null | tail -n 1)
  # Fallback evidence for stock wired AA (helper not loaded / no device type yet): AppProjection holds a /dev/bus/usb node
  # open on 3 checks in a row. Never counted while NDG's wireless AP/instance is active.
  _aoa=0; aa_aoa_present && _aoa=1; _ufd=0
  if [ "$_sock" = 0 ] && [ -z "$_wp" ] && [ "$_aoa" = 1 ] && [ ! -f /run/ndg_projection_ap/wpa.pid ]; then p=$(pidof AppProjection 2>/dev/null | cut -d' ' -f1)
    if [ -n "$p" ] && ls -l "/proc/$p/fd" 2>/dev/null | grep -q '/dev/bus/usb/'; then wn=$((${wn:-0}+1)); else wn=0; fi
    [ "$wn" -ge 3 ] && _ufd=1
  else wn=0; fi
  [ -n "$_wp" ] && [ "$_dt" = 1 ] && _devw=1
  t=$(aa_session_kind "$_sock" "$_wp" "$_dt" "$_aoa" "$_ufd")
  # wireless start state
  _st=$(sed 's/^[^ ]* //' "$STAT" 2>/dev/null | head -n 1)
  if [ -n "$_wp" ]; then
    if [ -f "$AA_STOPF" ]; then wl=stopping
    elif [ "$t" = wireless ]; then wl=connected
    else case "$_st" in
        S[4-9]\ *|*AP-ENABLED*|*"PHONE CONNECTED"*) wl=waiting;;   # hotspot up (a phone that left: waiting for it again)
        *) wl=starting;; esac
    fi
  else case "$_st" in STOP:*|REFUSED*) wl=failed;; *) wl=off;; esac
  fi
  now=$(date +%s)
  # Diagnostic (only on change): why this state was chosen -> /tmp + this plug's folder, so a report pins any wrong status.
  if [ "$t $wl" != "$prev $wprev" ]; then
    _dl="$(date '+%H:%M:%S' 2>/dev/null) session=$t wl=$wl (socket01=$_sock devw=$_devw owner76=${_wp:-none} helper=$_hl dt=${_dt:-none} aoa=$_aoa usbfd=$_ufd status=$(printf '%s' "$_st" | cut -c1-60))"
    echo "$_dl" >> /tmp/.ndg_aa_session.log 2>/dev/null
    _sd=$(cat /tmp/.ndg_session_dir 2>/dev/null); [ -n "$_sd" ] && [ -d "$_sd" ] && echo "$_dl" >> "$_sd/aa_session.log" 2>/dev/null
  fi
  [ "$t" != "$prev" ] && { since=$now; prev=$t; last=0; }
  [ "$wl" != "$wprev" ] && { wsince=$now; wprev=$wl; last=0; }
  [ $((now - last)) -ge 30 ] && { echo "$t $since $now $wl $wsince" > "$F.new" && mv -f "$F.new" "$F"; last=$now; }
  sleep 3
done
