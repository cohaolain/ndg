#!/bin/sh
# MENU-TITLE: CAN TX: cluster hold (hub values, 20 s)
# MENU-DESC: TRANSMITS 0x4E8+0x4CC (parked only) with the hub page values for 20 s at 4 Hz, then clear.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
[ -f "$PARAMDIR/ready" ] || { mk_params; note "REFUSED: parameter files were missing (now created) - pick the values again and re-send"; exit 2; }
bg_hold cluster-params "$PARAMDIR" --hold 20
