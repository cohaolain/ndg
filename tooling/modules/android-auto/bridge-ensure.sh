#!/bin/sh
# Serialize the one-time RAM injection of the shared AA/CarPlay vbtd bridge.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
STG=$1; L=${2:-/tmp/.ndg_nolog/carplay.log}
# Accepted vbtd-51 fingerprints (comma list): the caller passes projection-config's PROJ_VBT_HASHES;
# the default keeps the two validated builds (260128, 260319) in sync with wireless.sh EXP_VBT.
VBTHASH=${3:-55e21d077082e97f56fb113a1d3b216c0f2e63aa02fc4cd754a6593bc6cec9e0,e3347501b573d90e533ee915268d9cbe0a00931d8063d082e427c2af3061a387}
[ -d "$STG" ] || { echo "bridge: invalid staging directory" >>"$L"; exit 2; }
INJECT="$STG/ndg_inject"; SO="$STG/ndg_vbtd_bridge.so"
[ -x "$INJECT" ] && [ -f "$SO" ] || { echo "bridge: injector/library missing in $STG" >>"$L"; exit 2; }
V=$(pidof vbtd-51 2>/dev/null | cut -d' ' -f1)
[ -n "$V" ] || V=$(for p in /proc/[0-9]*; do [ "$(readlink "$p/exe" 2>/dev/null)" = /app/bin/vbtd-51 ] && echo "${p#/proc/}"; done | head -1)
[ -n "$V" ] || { echo "bridge: vbtd-51 is not running" >>"$L"; exit 3; }
GOT=$(sha256sum /app/bin/vbtd-51 2>/dev/null | cut -c1-64)
case ",$VBTHASH," in *",${GOT:-none},"*) ;; *) echo "bridge: refused vbtd firmware fingerprint $GOT" >>"$L"; exit 4;; esac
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
[ -p /run/ndg_aa/vbtd_cmd ] || { rm -rf "$LOCK"; echo "bridge: command FIFO missing" >>"$L"; exit 8; }
echo arm > /run/ndg_aa/vbtd_cmd
n=0; while [ "$n" -lt 20 ] && ! grep -Eq 'arm: (HOOKED|already)' /run/ndg_aa/vbtd.log 2>/dev/null; do sleep 0.25; n=$((n+1)); done
if ! grep -Eq 'arm: (HOOKED|already)' /run/ndg_aa/vbtd.log 2>/dev/null; then rm -rf "$LOCK"; echo "bridge: arm refused" >>"$L"; exit 9; fi
rm -rf "$LOCK"
echo "bridge: armed for Android Auto + CarPlay (pid $V)" >>"$L"
