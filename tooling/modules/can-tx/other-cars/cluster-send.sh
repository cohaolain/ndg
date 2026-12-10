#!/bin/sh
# MENU-TITLE: CAN TX: cluster send (hub values, 5 s)
# MENU-DESC: TRANSMITS 0x4E8+0x4CC (parked only) with the value/unit/flag picked on the hub CAN TX page, 5 s, then clear.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
[ -f "$PARAMDIR/ready" ] || { mk_params; note "REFUSED: parameter files were missing (now created) - pick the values again and re-send"; exit 2; }
bg_hold cluster-params "$PARAMDIR" --hold 5
