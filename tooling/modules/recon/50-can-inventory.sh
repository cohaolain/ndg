#!/bin/sh
# READ-ONLY. socketcan interface state (unconfigured; real buses are MICOM-bridged). NOT brought up.
. "$(dirname "$0")/../_common.sh"
sec "CAN inventory (read-only; smart-key/CAN NOT touched)"
ip -br link 2>/dev/null | grep -i can >>"$L"; T 5 ip -d link show type can 2>/dev/null >>"$L"
for i in /sys/class/net/can*; do [ -e "$i" ] || continue; n=$(basename "$i"); echo "  $n: oper=$(cat $i/operstate 2>/dev/null) bitrate=$(cat $i/can_bittiming/bitrate 2>/dev/null || echo UNSET) clock=$(cat $i/can_clock/freq 2>/dev/null || echo 0)" >>"$L"; done
cat /proc/net/can/* 2>/dev/null >>"$L"
for t in candump cansend procan; do echo "  $t: $(command -v $t 2>/dev/null || echo absent)" >>"$L"; done
grep -iE '^(can|vcan|can_raw|can_bcm|can_dev|slcan)' /proc/modules >>"$L" 2>&1
finish 0
