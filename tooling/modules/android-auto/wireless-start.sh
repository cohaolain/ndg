#!/bin/sh
# MENU-TITLE: Wireless Android Auto (native, phone)
# MENU-DESC: Parked, phone BT-paired (for EV range in Maps tap 85 FIRST). Hotspot + factory AA server; phone connects itself. Unplug = stop.
# Thin wrapper: runs 76 in full mode (AP + firewall + native session + vbtd SPP bridge + ListenSPP).
exec env NDG_AA_MODE=full sh "$(dirname "$0")/wireless.sh" "$@"
