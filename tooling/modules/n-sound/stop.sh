#!/bin/sh
# MENU-HIDE: 1   (driven from the hub's N Sound page)
# MENU-TITLE: N Sound: stop
# MENU-DESC: Fades the virtual engine (or the demo / test tone) out and stops it.
. "$(dirname "$0")/_nsound.sh"
ns_log_open; ns_lg "stop (tap 88)"; ns_lock; ns_stop; ns_unlock; echo "N Sound: $(cat "$NS_STF" 2>/dev/null)"; exit 0
