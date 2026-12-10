#!/bin/sh
# MENU-TITLE: CAN TX: cluster countdown demo
# MENU-DESC: TRANSMITS 0x4E8+0x4CC (parked only): counts 10 to 0 (m, blue flag 1) at 4 Hz, then clear. Log: logs/*/CANTX_*.log
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
note "51: countdown 10 -> 0, unit m, flag 1"
bg_hold countdown 10 0 1
