#!/bin/sh
# READ-ONLY. Crash cores, ramoops, MICOM boot-reason, recent dmesg (diagnose resets / key dropouts).
. "$(dirname "$0")/../_common.sh"
sec "CRASH + MICOM FORENSICS (read-only)"
for d in /rw_data/var/core /var/core; do echo "--- $d ---" >>"$L"; ls -la "$d" 2>/dev/null >>"$L"; cp "$d"/context.*.txt "$OUT/" 2>/dev/null; done
echo "--- ramoops / pstore (kernel panic evidence) ---" >>"$L"; ls -la /log_data/ramoops /sys/fs/pstore 2>/dev/null >>"$L"
cp /log_data/ramoops/* /sys/fs/pstore/* "$OUT/" 2>/dev/null
echo "--- dmesg tail ---" >>"$L"; T 8 dmesg 2>/dev/null | tail -400 > "$OUT/dmesg.tail"
grep -iE 'micom|spi|panic|oops|reset|BUG|segfault|watchdog' "$OUT/dmesg.tail" 2>/dev/null | tail -40 >>"$L"
finish 0
