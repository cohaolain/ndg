#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Inster nav -> cluster: send
# MENU-DESC: TRANSMITS 0x115/0x123 (+ 0x1E7 / 0x49B text if picked) with the hub values, parked only, then clears. Cluster: select its navigation page first.
# Inster nav-to-cluster frames (MurzzZ PLAN s8, same firmware). Approved evening. Parameters = the CAN TX page.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
[ -f "$PARAMDIR/ready" ] || { mk_params; note "REFUSED: parameter files were missing (now created) - pick the values again"; exit 2; }
bg_hold nav-params "$PARAMDIR"
