#!/bin/sh
# MENU-TITLE: CarPlay: switch phone
# MENU-DESC: Moves wireless CarPlay to another paired iPhone (picked on the CarPlay page). The current CarPlay session ends first.
# MENU-HIDE: 1
# The CarPlay page READS /tmp/.ndg_tap/cpsw/<row> (the row of /run/iap2bt/phones.ui it shows), then taps this script: the
# newest atime is the pick. The row is mapped to its address in /run/iap2bt/phones (root only) and handed to the running
# bridge's trigger (iap2bt switch -> 127.0.0.1:7099), which closes the current iAP2 session and opens iAP2 to that phone.
# No address or phone name is written to any log.
. "$(dirname "$0")/../_common.sh"
P=/tmp/.ndg_tap/cpsw; LST=/run/iap2bt/phones; ST=/tmp/.ndg_carplay_status
say(){ echo "carplay switch: $*" >>"$L"; printf '%s %s\n' "$(ts)" "$*" > "$ST"; }
_b=-1; _row=""
for f in "$P"/[1-8]; do [ -f "$f" ] || continue; _a=$(stat -c %X "$f" 2>/dev/null || echo 0); [ "$_a" -gt "$_b" ] && { _b=$_a; _row=${f##*/}; }; done
[ -n "$_row" ] || { say "no phone picked"; exit 1; }
_p=$(cat /tmp/.ndg_carplay.pid 2>/dev/null); { [ -n "$_p" ] && [ -d "/proc/$_p" ]; } || { say "CarPlay is not running - start it first"; exit 1; }
[ -r "$LST" ] || { say "no paired-phone list yet (phone switcher off, or the bridge has not seen the phones)"; exit 1; }
_mac=$(sed -n "${_row}p" "$LST" | cut -f1)
case "$_mac" in [0-9A-Fa-f][0-9A-Fa-f]:??:??:??:??:??) ;; *) say "row $_row is not in the paired-phone list"; exit 1;; esac
_r=$(T 8 "$NDG_CODE/bin/iap2bt" switch "$_mac" 7099 2>&1 | tail -n 1)
case "$_r" in
  *"-> OK"*) say "switching CarPlay to phone $_row of the paired list";;
  *"refused"*|*"timed out"*) echo "carplay switch: $_r" >>"$L"; say "switch failed: the CarPlay bridge is not answering"; exit 1;;
  *) echo "carplay switch: $_r" >>"$L"; say "switch to phone $_row failed"; exit 1;;
esac
