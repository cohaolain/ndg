#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: CAN TX: prepare + interlock check (no TX)
# MENU-DESC: Stages CANService, creates the hub page's parameter files, checks parked + last MICOM allowlist verdicts. Sends NOTHING.
. "$(dirname "$0")/../aa-cluster-tbt/_cantx.sh"; stage
mk_params && note "59: parameter files ready in $PARAMDIR ($(ls "$PARAMDIR" | wc -l) files)" || { note "59: FAILED to create the parameter files - see above"; exit 5; }
CS check; note "59: check rc=$? (0 = parked, TX would be allowed)"
# read-only: micommanager's allowlist verdicts (DLT app MMUS) from the newest DLT files (may lag: DLT buffers)
for f in $(ls -t /log_data/dltlog/* 2>/dev/null | head -3); do
  tail -c 3000000 "$f" 2>/dev/null | grep -a -o 'got binary_list and insert - [A-Za-z0-9_.-]*\|Dose not listed in binary_list : [A-Za-z0-9_.-]*' | tail -5 |
    while read -r l; do note "59: DLT $(basename "$f"): $l"; done
done
