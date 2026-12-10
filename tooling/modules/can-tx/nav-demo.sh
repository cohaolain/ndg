#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Inster nav -> cluster: approach demo
# MENU-DESC: TRANSMITS 0x115/0x123: the picked turn, distance counting down at 10 m/s to 0 with the approach bar filling, then clears. Parked only.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
[ -f "$PARAMDIR/ready" ] || { mk_params; note "REFUSED: parameter files were missing (now created) - pick the values again"; exit 2; }
bg_hold nav-demo-params "$PARAMDIR"
