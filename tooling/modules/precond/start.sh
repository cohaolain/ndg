#!/bin/sh
# MENU-HIDE: 1   (driven from the hub's Preconditioning page; still runnable by hand)
# MENU-TITLE: Battery preconditioning: start / update
# MENU-DESC: Tells the car an ultra-fast charger is ahead (default 15 km in 15 min) the way the factory navigation does, counting down, so the battery warms for fast charging. Inster only. Tapped again while running = new time/distance, no restart.
# Settings / hub picks: PRECOND_MIN (5,10,15,20,30), PRECOND_KM (0 = same number as the minutes, else 5-100), PRECOND_CONN
# (1 AC, 2 DC, 3 ultra). The car's own "battery conditioning" (EV settings) must be on.
. "$(dirname "$0")/_precond.sh"
MN=$(pc_pick PRECOND_MIN 15); KM=$(pc_pick PRECOND_KM 0); CN=$(pc_pick PRECOND_CONN 3)
case "$MN" in ''|*[!0-9]*) MN=15;; esac; [ "$MN" -ge 1 ] && [ "$MN" -le 60 ] || MN=15
case "$KM" in ''|*[!0-9]*) KM=0;; esac; [ "$KM" = 0 ] && KM=$MN; [ "$KM" -ge 1 ] && [ "$KM" -le 300 ] || KM=$MN
case "$CN" in 1|2|3) ;; *) CN=3;; esac
# another car: untested; runs only after "Try it anyway" (RUN_precond=1 from core/_support.sh; CANService still requires 2D CAN)
if ! grep -q '^RUN_precond=1' /tmp/.ndg_car.conf 2>/dev/null && { grep -q '^RUN_precond=0' /tmp/.ndg_car.conf 2>/dev/null || grep -q '^INSTER=0' /tmp/.ndg_car.conf 2>/dev/null; }; then
  pst "error: not an Inster (the frames are the Inster's; untested here - NDG Settings › Untested features)"; pnote "REFUSED: not an Inster, untested features off"; exit 3; fi
TOK="t$(cut -d. -f1 /proc/uptime)-$$"
echo "$CN $MN $KM $TOK" > "$PT_REQ.tmp" && mv -f "$PT_REQ.tmp" "$PT_REQ"
if p=$(pt_running); then pnote "running (pid $p): re-target to connector $CN, $KM km in $MN min ($TOK) - no cancel"; pst "on: updated to $KM km / $MN min"; exit 0; fi
pc_stage || exit 4
pnote "START: connector $CN, $KM km in $MN min ($TOK)"
DRY=""; [ "${NDG_PC_DRY:-}" = 1 ] && DRY=--dry-run     # host tests only: frames are printed, D-Bus is never opened
( "$CS_BIN" $DRY --log "$PC_LOG" --status "$PT_JSON" precond-timer "$PT_REQ" </dev/null >>"$PC_LOG.out" 2>&1; rc=$?
  case $rc in 0) if tail -n 4 "$PC_LOG" 2>/dev/null | grep -q 'handed back to the Maps relay'; then pst "off: finished - Maps preconditioning (Android Auto) carries on"; else pst "off: finished"; fi;; 4) pst "error: refused or stopped by the safety check (no fresh CAN data, or not an Inster) - see the log";;
    6) pst "error: busy - a CAN send test is running (turn-by-turn does not block this)";; *) pst "error: sender stopped (rc $rc) - see the log";; esac ) &
sleep 1; if pt_running >/dev/null; then pst "on: $KM km / $MN min"; else sleep 1; fi
echo "Preconditioning: $(cat "$PT_STF")"; exit 0
