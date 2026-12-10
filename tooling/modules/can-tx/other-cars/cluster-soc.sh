#!/bin/sh
# MENU-TITLE: CAN TX: cluster shows SoC (20 s)
# MENU-DESC: TRANSMITS 0x4E8+0x4CC (parked only): SoC as km on the cluster for 20 s at 4 Hz, then clear. Log: logs/*/CANTX_*.log
# Approved TX (the maintainer). All checks are inside bin/CANService (ID allowlist, parked interlock, rate limit).
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
SOC=$(sed -n 's/.*"SOC":\([0-9.]*\),"SOC_OK":1.*/\1/p' /tmp/.ndg_can.json 2>/dev/null | head -1)
[ -n "$SOC" ] || { note "REFUSED: SoC unknown (ndg_canrx not running or SOC_OK=0)"; exit 5; }
V=${SOC%%.*}; T=0; case "$SOC" in *.*) T=$(printf '%s' "${SOC#*.}" | cut -c1);; esac
note "50: SoC $SOC -> cluster $V.$T km, flag 1, hold 20 s"
bg_hold cluster "$V" "${T:-0}" 1 1 --hold 20
