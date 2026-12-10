#!/bin/sh
# MENU-TITLE: Full recon (the heavy probes, on demand)
# MENU-DESC: Runs the recon that used to slow every plug (~90 s: USB-serial, CAN inventory, D-Bus introspection, MICOM live data, projection readiness, telemetry snapshot) into its own logs/<ts>_recon folder. Read-only; CAN recording, menu, Wi-Fi and AA keep running.
# : payload.sh sections 6-8 left the boot path (RECON_AUTO=1 in ndg-settings.conf puts them back). This tap
# re-runs payload.sh in RECON-ONLY mode (NDG_RECON_ONLY=1): no CAN listener restart, no menu/hub bind, no Wi-Fi/SSH, no AA,
# no EV/TBT hooks, own work dir /tmp/.ndg_recon. Same probes, same safety (read-only, time-bounded, no CAN TX).
# : the code runs from RAM; the recon writes a whole NET_ folder, so it runs from (and into) the stick, and needs it
D=$(cat /tmp/.ndg_stick_dir 2>/dev/null); [ -n "$D" ] || D=$(cd "$(dirname "$0")/../.." && pwd)
[ -f /tmp/.ndg_nousb ] && { echo "REFUSED: the stick has been removed (the recon writes to it)"; exit 2; }
[ -f "$D/payload.sh" ] || { echo "REFUSED: $D/payload.sh missing"; exit 2; }
cd "$D" && NDG_RT=0 NDG_RECON_ONLY=1 sh "$D/payload.sh" </dev/null   # NDG_RT=0: not the RAM stage of the plug session
echo "full recon done -> $(ls -d "$D"/logs/*_recon* 2>/dev/null | tail -n 1)"
