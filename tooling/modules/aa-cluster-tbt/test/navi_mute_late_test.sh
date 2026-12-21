#!/usr/bin/env bash
# Host test of navi_mute.sh's wait for AppNavi (a late plug / the factory navigation not running yet): AppNavi absent past
# NAVI_MUTE_WAIT -> "watching for it", then a process named AppNavi appears -> the script picks it up and goes on to the
# inject (which fails here: the injector is a stub, nothing is loaded anywhere). Also: never appearing -> REFUSED after
# NAVI_MUTE_WATCH; AA_CLUSTER_TBT=0 + CP_CLUSTER_TBT=1 passes the guard. Writes /tmp/.ndg_settings.conf + /tmp/.ndg_car.conf
# on the host for the duration (the script reads those paths) and removes them; aborts if they exist.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"; M="$HERE/.."
for f in /tmp/.ndg_settings.conf /tmp/.ndg_car.conf /tmp/.ndg_session_dir; do
  [ -e "$f" ] && { echo "ABORT: $f exists on this host"; exit 1; }; done
pgrep -x AppNavi >/dev/null && { echo "ABORT: a process named AppNavi is running on this host"; exit 1; }
T=$(mktemp -d); AP=""; SP=""
mkdir -p "$T.keep"; for f in /tmp/navi_mute.log /tmp/navi_mute.cmd /tmp/navi_mute.fam; do [ -e "$f" ] && mv "$f" "$T.keep/"; done   # an older run's: set aside, put back after
cleanup(){ [ -n "$AP" ] && kill "$AP" 2>/dev/null; [ -n "$SP" ] && kill "$SP" 2>/dev/null; rm -rf "$T" /tmp/.ndg_settings.conf /tmp/.ndg_car.conf /tmp/navi_mute.log /tmp/navi_mute.cmd /tmp/navi_mute.fam /tmp/.ndg_navi_mute_status /run/.ndg_navimute_bin /tmp/.ndg_navimute_bin 2>/dev/null; for f in "$T.keep"/navi_mute.*; do [ -e "$f" ] && mv "$f" /tmp/; done; rmdir "$T.keep" 2>/dev/null; }
trap cleanup EXIT
mkdir -p "$T/code/modules/aa-cluster-tbt" "$T/code/bin" "$T/code/logs/plug"
cp "$M/_common.sh" "$M/_privacy.sh" "$T/code/modules/"; cp "$HERE/navi_mute.sh" "$T/code/modules/aa-cluster-tbt/"
printf '#!/bin/sh\nexit 1\n' > "$T/code/bin/ndg_inject"; chmod +x "$T/code/bin/ndg_inject"; : > "$T/code/bin/navi_mute.so"
cp "$(command -v sleep)" "$T/AppNavi"
echo "INSTER=1" > /tmp/.ndg_car.conf
PASS=0; FAIL=0; ok(){ echo "  PASS  $*"; PASS=$((PASS+1)); }; bad(){ echo "  FAIL  $*"; FAIL=$((FAIL+1)); }
nm(){ USB_ROOT="$T/code" NAVI_MUTE_WAIT=1 NAVI_MUTE_POLL=1 NAVI_MUTE_WATCH="$1" timeout 60 sh "$T/code/modules/aa-cluster-tbt/navi_mute.sh" >/dev/null 2>&1; echo $?; }
lastlog(){ ls -td "$T"/code/logs/*navi_mute*/ 2>/dev/null | head -1 | sed 's|$|log.txt|'; }

printf 'AA_NAVI_MUTE=1\nAA_CLUSTER_TBT=1\n' > /tmp/.ndg_settings.conf
( sleep 4; exec "$T/AppNavi" 120 ) & SP=$!
rc=$(nm 30); L=$(lastlog); AP=$(pgrep -x AppNavi | head -1)
grep -q 'watching for it' "$L" && grep -q 'AppNavi appeared after' "$L" && grep -q 'AppNavi pid=' "$L" \
  && ok "late AppNavi: watched, found after it started, went on to the inject (rc $rc: stub injector)" || { bad "late AppNavi rc=$rc"; cat "$L"; }
[ -n "$AP" ] && kill "$AP" 2>/dev/null; AP=""; wait "$SP" 2>/dev/null; SP=""
sleep 1.1   # a new module folder (hhmmss)
rc=$(nm 3); L=$(lastlog)
[ "$rc" = 3 ] && grep -q 'REFUSED: AppNavi did not start' "$L" && ok "AppNavi never starts: REFUSED after the watch (rc 3)" || { bad "never rc=$rc"; cat "$L"; }
sleep 1.1
printf 'AA_NAVI_MUTE=1\nAA_CLUSTER_TBT=0\nCP_CLUSTER_TBT=1\n' > /tmp/.ndg_settings.conf
rc=$(nm 2); L=$(lastlog)
! grep -q 'REFUSED: neither AA_CLUSTER_TBT' "$L" && grep -q 'watching for it' "$L" && ok "CarPlay cluster guidance only: guard passes" || { bad "CP guard rc=$rc"; cat "$L"; }
sleep 1.1
printf 'AA_NAVI_MUTE=1\nAA_CLUSTER_TBT=0\n' > /tmp/.ndg_settings.conf
rc=$(nm 2); L=$(lastlog)
[ "$rc" = 2 ] && grep -q 'REFUSED: neither AA_CLUSTER_TBT nor CP_CLUSTER_TBT' "$L" && ok "no cluster guidance: REFUSED (rc 2)" || { bad "guard rc=$rc"; cat "$L"; }
echo "== $PASS passed, $FAIL failed =="; [ "$FAIL" = 0 ]
