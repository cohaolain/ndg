#!/bin/sh
# MENU-TITLE: Wireless CarPlay: STOP
# MENU-DESC: Stops the CarPlay iAP2 worker and its SPP advertisements. The shared hotspot stays up if Android Auto owns it.
. "$(dirname "$0")/../_common.sh"
touch /tmp/.ndg_carplay_stop
p=$(cat /tmp/.ndg_carplay.pid 2>/dev/null)
if [ -n "$p" ] && [ -d "/proc/$p" ]; then
  echo "CarPlay stop requested (worker pid $p)" >>"$L"
  i=0; while [ $i -lt 15 ] && [ -d "/proc/$p" ]; do sleep 1; i=$((i+1)); done
  if [ -d "/proc/$p" ]; then kill -TERM "$p" 2>/dev/null; echo "sent TERM after ${i}s" >>"$L"; fi
else echo "CarPlay worker was not running" >>"$L"; fi
exit 0
