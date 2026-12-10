#!/bin/sh
# MENU-TITLE: CAN TX: cluster clear
# MENU-DESC: TRANSMITS 0x4E8 neutral (flag F, value 0) x2 (parked only). Stops a running hold first. Log: logs/*/CANTX_*.log
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
kill_hold
CS cluster-clear; note "52: cluster-clear rc=$?"
