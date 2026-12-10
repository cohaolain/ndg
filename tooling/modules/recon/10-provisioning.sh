#!/bin/sh
# READ-ONLY. Provisioning + identity: can the car flush to Hyundai? who is it?
. "$(dirname "$0")/../_common.sh"
sec "PROVISIONING / IDENTITY (read-only)"
for f in provisionFlag.txt provisionInformation.dat provisionInformation.dat.bak provisionTable.dat provActivationCode.dat; do
  p="/rw_data/app_data/$f"; [ -f "$p" ] && { echo "--- $p ($(wc -c <"$p")B) ---" >>"$L"; od -c "$p" 2>/dev/null | head -8 >>"$L"; cp "$p" "$OUT/" 2>/dev/null; }
done
echo "-- /rw_data/app_data listing --" >>"$L"; ls -la /rw_data/app_data 2>/dev/null >>"$L"
echo "-- identity --" >>"$L"; cat /etc/version.txt /etc/version 2>/dev/null >>"$L"; cat /proc/cmdline 2>/dev/null >>"$L"
cp /etc/version.txt "$OUT/" 2>/dev/null
finish 0
