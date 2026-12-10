#!/bin/sh
# MENU-HIDE: 1   (driven by 86 / 62 / 76 / 81; still runnable by hand: sh aa-cluster-tbt/follow.sh start|stop|status)
# MENU-TITLE: AA turn-by-turn -> cluster: follower start/stop
# MENU-DESC: Starts (or stops) CANService nav-follow: mirrors Android Auto guidance on the cluster (0x115/0x123/0x1E7/0x49B only) while AA_CLUSTER_TBT=1 and the phone is guiding; also relays Maps distance/ETA to battery preconditioning (0x227/0x558) while AA_PRECOND=1/2. Idle = no TX.
# Approval (the maintainer late, AGENTS.md CAN rule): the ONLY TX allowed while driving. All checks live in CANService
# (FOLLOW interlock: setting AA_CLUSTER_TBT=1 + fresh active AA record from bin/aa_nav.so + CARFAM 2D; nav IDs only;
# <= 2 Hz per ID; CLEAR on stop / disconnect / stale / SIGTERM). This script only starts/stops that one process.
. "$(dirname "$0")/_cantx.sh"
case "${1:-start}" in
  stop)   kill_follow; note "58: follower stopped";;
  status) p=$(follow_pid) && note "58: follower running pid $p" || note "58: follower not running";;
  start)
    stage
    if p=$(follow_pid); then note "58: follower already running (pid $p)"; exit 0; fi
    grep -q '^AA_CLUSTER_TBT=1\|^AA_PRECOND=[12]' /tmp/.ndg_settings.conf 2>/dev/null || note "58: NOTE neither AA_CLUSTER_TBT=1 nor AA_PRECOND=1/2 - the follower starts but stays idle (no TX) until one is"
    ( "$CS_BIN" --log "$LOG" nav-follow </dev/null >>"$LOG.out" 2>&1 & )
    i=0; while [ $i -lt 20 ] && ! follow_pid >/dev/null; do sleep 0.1 2>/dev/null || sleep 1; i=$((i+1)); done
    p=$(follow_pid) && note "58: follower started pid $p (idle until AA guidance is active; log $LOG)" || { note "58: follower did NOT start"; exit 5; };;
  *) echo "usage: $0 start|stop|status"; exit 2;;
esac
