#!/bin/sh
# MENU-TITLE: Wireless Android Auto: STOP
# MENU-DESC: Ends wireless AA cleanly and closes its SPP listener. The shared hotspot stays up if CarPlay is active; otherwise Wi-Fi returns to normal.
touch /tmp/.ndg_aa_stop
# >>> mod:aa-cluster-tbt
# AA turn-by-turn follower (if running): SIGTERM -> it clears the cluster and exits (86 / the hub toggle / the next plug restart it)
[ -f "$(dirname "$0")/../aa-cluster-tbt/follow.sh" ] && sh "$(dirname "$0")/../aa-cluster-tbt/follow.sh" stop >/dev/null 2>&1
# <<< mod:aa-cluster-tbt
i=0; while [ $i -lt 20 ] && [ -f /tmp/.ndg_aa76.pid ]; do sleep 1; i=$((i+1)); done
[ -f /tmp/.ndg_aa76.pid ] && echo "Android Auto still stopping after ${i}s" || echo "wireless Android Auto stopped (${i}s; the shared AP stays up if CarPlay owns it)"
# : tell the hub page AA is off (76 writes progress to this file; a stale "PHONE CONNECTED" kept showing after Stop)
printf "%s %s\n" "$(date +%H:%M:%S 2>/dev/null)" "STOPPED by the Stop button (wireless Android Auto off)" > /tmp/.ndg_aa_status 2>/dev/null
