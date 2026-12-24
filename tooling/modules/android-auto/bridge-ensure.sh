#!/bin/sh
# Serialize the one-time RAM injection of the shared AA/CarPlay vbtd bridge.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
STG=$1; L=${2:-/tmp/.ndg_nolog/carplay.log}
# Accepted vbtd-51 fingerprints (comma list): the caller passes projection-config's PROJ_VBT_HASHES;
# the default keeps the two validated builds (260128, 260319) in sync with wireless.sh EXP_VBT.
VBTHASH=${3:-55e21d077082e97f56fb113a1d3b216c0f2e63aa02fc4cd754a6593bc6cec9e0,e3347501b573d90e533ee915268d9cbe0a00931d8063d082e427c2af3061a387,36276845dce4d3ff0e7236d30b6e011762f57a3333e22708b37ada248b630b16}
[ -d "$STG" ] || { echo "bridge: invalid staging directory" >>"$L"; exit 2; }
INJECT="$STG/ndg_inject"; SO="$STG/ndg_vbtd_bridge.so"
[ -x "$INJECT" ] && [ -f "$SO" ] || { echo "bridge: injector/library missing in $STG" >>"$L"; exit 2; }
# a pid that stays (vbtd can be restarted early in boot, like AppProjection): 5 s watched, immediate on a warm head unit
. "$(dirname "$0")/_aa_pid.sh"
V=$(aa_stable_pid vbtd-51 5 12 "$L")
[ -n "$V" ] || V=$(for p in /proc/[0-9]*; do [ "$(readlink "$p/exe" 2>/dev/null)" = /app/bin/vbtd-51 ] && echo "${p#/proc/}"; done | head -1)
[ -n "$V" ] || { echo "bridge: vbtd-51 is not running" >>"$L"; exit 3; }
GOT=$(sha256sum /app/bin/vbtd-51 2>/dev/null | cut -c1-64)
# an unlisted vbtd-51: only with "Untested features" (TRY_UNTESTED=1). The bridge resolves its landmarks by symbol and
# byte-checks the receive handler; the "landmarks VALIDATED" wait below is the gate (exit 7 when it does not validate).
case ",$VBTHASH," in *",${GOT:-none},"*) ;; *)
  if [ -n "$GOT" ] && grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null; then echo "bridge: vbtd-51 fingerprint UNKNOWN $GOT - TRY_UNTESTED=1: tried, the bridge's landmark check decides" >>"$L"
  else echo "bridge: refused vbtd firmware fingerprint $GOT (not validated; Untested features in NDG Settings lets it be tried)" >>"$L"; exit 4; fi;; esac
LOCK=/tmp/.ndg_vbtd_bridge.lock; n=0
while ! mkdir "$LOCK" 2>/dev/null; do
  p=$(cat "$LOCK/pid" 2>/dev/null); [ -n "$p" ] && [ -d "/proc/$p" ] || { rm -rf "$LOCK"; continue; }
  n=$((n+1)); [ "$n" -lt 100 ] || { echo "bridge: shared injection lock timed out" >>"$L"; exit 5; }; sleep 0.1
done
echo $$ > "$LOCK/pid"
if ! grep -q ndg_vbtd_bridge.so "/proc/$V/maps" 2>/dev/null; then
  "$INJECT" "$V" "$SO" >>"$L" 2>&1
  n=0; while [ "$n" -lt 20 ] && ! grep -q ndg_vbtd_bridge.so "/proc/$V/maps" 2>/dev/null; do sleep 0.25; n=$((n+1)); done
fi
if ! grep -q ndg_vbtd_bridge.so "/proc/$V/maps" 2>/dev/null; then rm -rf "$LOCK"; echo "bridge: injection failed" >>"$L"; exit 6; fi
echo "bridge: injected/mapped in vbtd pid $V" >>"$L"
n=0; while [ "$n" -lt 20 ] && ! grep -q 'landmarks VALIDATED' /run/ndg_aa/vbtd.log 2>/dev/null; do sleep 0.25; n=$((n+1)); done
grep -q 'landmarks VALIDATED' /run/ndg_aa/vbtd.log 2>/dev/null || { rm -rf "$LOCK"; echo "bridge: vbtd landmarks did not validate" >>"$L"; exit 7; }
# The library creates its FIFO before logging the landmarks line and re-creates it within ~2 s if it is ever removed.
# Wait for it rather than failing on the first look (on-car: "bridge: command FIFO missing" 20 ms before the worker
# had made it -> STOP). Still missing after 6 s = an older bridge build mapped from earlier in this boot, which cannot
# re-create it: only a head-unit reboot unmaps it (vbtd is never restarted by NDG).
n=0; while [ "$n" -lt 24 ] && [ ! -p /run/ndg_aa/vbtd_cmd ]; do sleep 0.25; n=$((n+1)); done
[ "$n" -gt 0 ] && [ -p /run/ndg_aa/vbtd_cmd ] && echo "bridge: command FIFO ready after $((n*250)) ms" >>"$L"
[ -p /run/ndg_aa/vbtd_cmd ] || { rm -rf "$LOCK"; echo "bridge: command FIFO missing after 6 s (an older bridge build is mapped in vbtd pid $V and cannot re-create it - reboot the head unit once)" >>"$L"; exit 8; }
echo arm > /run/ndg_aa/vbtd_cmd
n=0; while [ "$n" -lt 20 ] && ! grep -Eq 'arm: (HOOKED|already)' /run/ndg_aa/vbtd.log 2>/dev/null; do sleep 0.25; n=$((n+1)); done
if ! grep -Eq 'arm: (HOOKED|already)' /run/ndg_aa/vbtd.log 2>/dev/null; then rm -rf "$LOCK"; echo "bridge: arm refused" >>"$L"; exit 9; fi
rm -rf "$LOCK"
echo "bridge: armed for Android Auto + CarPlay (pid $V)" >>"$L"
