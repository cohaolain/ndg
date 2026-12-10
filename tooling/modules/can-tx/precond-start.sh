#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Inster preconditioning: START / UPDATE (as nav does)
# MENU-DESC: TRANSMITS the vendor AppNavi frames: ONE 0x227 'charger on route' + 0x558 km/min every N s, for the picked time, then the vendor cancel. Parked only. Tapped again while running = live update (no cancel).
# On-car (real nav + two of our STARTs): armed 7.6 s after the 0x227 (can1 0x4E2 d7 0x19), heater on 60.1 s later
# (2.7-3.1 kW), cancel -> off in <= 0.1 s. features/power-charts/PRECOND-TEST.md
# LIVE (night): the running START re-reads the page's picks every 1 s (km/min -> the next 0x558, connector/status ->
# ONE new 0x227, never a cancel). Tapping START while it runs does NOT kill it: it hands over an UPDATE token, the run re-reads
# everything (incl. period/duration) and restarts its timer. Only if the run does not acknowledge within ~3 s is a fresh START made.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
[ -f "$PARAMDIR/ready" ] || { mk_params; note "REFUSED: parameter files were missing (now created) - pick the values again"; exit 2; }
if p=$(precond_pid); then
  tok="u$(cut -d. -f1 /proc/uptime)-$$"; echo "$tok" > "$PCUPD"
  note "precond START while run pid $p is active -> live UPDATE $tok (no cancel, no new 0x227 unless the connector/status changed)"
  i=0; while [ $i -lt 30 ]; do grep -q "precond live: UPDATE $tok" "$LOG" 2>/dev/null && { note "UPDATE $tok acknowledged by pid $p"; exit 0; }
    [ -d /proc/$p ] || break; if sleep 0.1 2>/dev/null; then i=$((i+1)); else sleep 1; i=$((i+10)); fi; done
  rm -f "$PCUPD"; note "UPDATE $tok not acknowledged (run ended?) -> fresh START"
fi
bg_hold precond-params "$PARAMDIR"
