#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Inster nav -> cluster: clear
# MENU-DESC: Stops a running nav send/demo and TRANSMITS the 0x115 clear (type 08, F0) + bar 0. Parked only.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
kill_hold
CS nav-clear; note "52: nav-clear rc=$?"
