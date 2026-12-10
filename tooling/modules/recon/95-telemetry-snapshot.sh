#!/bin/sh
# READ-ONLY. Telemetry snapshot: did anything we did leave a trace? Run LAST.
. "$(dirname "$0")/../_common.sh"
sec "POST-SESSION TELEMETRY SNAPSHOT"
find /log_data -type f -mmin -10 2>/dev/null > "$OUT/recently_modified.txt"
echo "recently-modified /log_data files (last 10 min): $(wc -l <"$OUT/recently_modified.txt" 2>/dev/null)" >>"$L"
tail -c 300000 /log_data/audit/audit.log 2>/dev/null > "$OUT/audit.log.tail"
T 10 dmesg 2>/dev/null | tail -500 > "$OUT/dmesg.tail"
echo "WLAN phone-home blocked attempts: $(grep -c WLANDIAG "$OUT/dmesg.tail" 2>/dev/null)" >>"$L"
ls -la /log_data/dlt 2>/dev/null | tail -20 >>"$L"
finish 0
