#!/bin/sh
# MENU-TITLE: CAN TX: STOP ALL
# MENU-DESC: Stops whatever CANService is doing (a running precond START ends with its vendor cancel; the AA turn-by-turn follower clears and stops until the next plug / toggle), then clears the cluster nav display (Inster 0x115; 0x4E8 on other cars). Parked only.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
kill_hold
kill_follow
CS stop-all; note "57: stop-all rc=$?"
