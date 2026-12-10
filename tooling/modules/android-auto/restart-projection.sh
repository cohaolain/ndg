#!/bin/sh
# MENU-HIDE: 1   (Tools page)
# MENU-TITLE: Restart phone projection (Android Auto / CarPlay)
# MENU-DESC: If AA/CarPlay misbehaves: restarts the projection app through the car's own launcher (ends any session). Wireless AA is stopped first; every Android Auto feature that is on is re-armed. RAM-only.
# Restarts ONLY AppProjection via the vendor ApplicationLauncher D-Bus API (com.lge.avn.applauncher /Request:
# terminate(i appid) + launch(i, s name, s path)), same path as 61. The app id is read from the launcher log line
# "AppID : <id>, PID : <pid>, State : <s>, Name : AppProjection" (no match -> refuse; never guessed).
# Our injected Android Auto helpers live in AppProjection: a restart unloads them (re-armed below).
# Writes nothing to the car. Worst case (it does not come back): an ignition cycle restores everything.
. "$(dirname "$0")/../_common.sh"
LOGF=/log_data/AppLauncher.log
APP=AppProjection
ifc=com.lge.avn.applauncher.request
fin(){ sync; exit "$1"; }

sec "S0 checks"
P=$(pidof $APP 2>/dev/null | cut -d' ' -f1)
[ -n "$P" ] || { echo "REFUSED: $APP is not running" >>"$L"; fin 2; }
echo "$APP pid=$P" >>"$L"
# wireless AA lives inside AppProjection (+ the hotspot): stop it cleanly first
. "$(dirname "$0")/_aa_rearm.sh"
WASW=0; { [ -f /tmp/.ndg_ap_wpa.pid ] || [ -f /tmp/.ndg_aa76.pid ]; } && WASW=1
[ "$WASW" = 1 ] && { echo "stopping wireless AA first (81); it is restarted after the projection app is back" >>"$L"; sh "$(dirname "$0")/wireless-stop.sh" >>"$L" 2>&1; }
[ -n "$DBUS_SESSION_BUS_ADDRESS" ] || { echo "REFUSED: no working session bus" >>"$L"; fin 4; }
# on-car: /log_data/AppLauncher.log does NOT exist on the car (AppLauncher logs to DLT there; the VM harness
# writes the file). The launcher starts every app with APPID=<id> in its environment -> read that first (exact, per pid).
ID=$(tr '\0' '\n' < "/proc/$P/environ" 2>/dev/null | sed -n 's/^APPID=\([0-9]*\)$/\1/p' | head -n 1)
[ -n "$ID" ] && echo "app id $ID (from the running process's APPID environment)" >>"$L"
[ -z "$ID" ] && for f in "$LOGF" "$LOGF".1 /log_data/AppLauncher*.log; do
  [ -f "$f" ] || continue
  ID=$(grep "PID : $P," "$f" 2>/dev/null | grep "Name : $APP" | tail -n 1 | sed -n 's/.*AppID : \([0-9]*\),.*/\1/p')
  [ -n "$ID" ] && { echo "app id $ID (from $f: PID $P = $APP)" >>"$L"; break; }
done
if [ -z "$ID" ]; then   # second chance: any $APP line (ids are fixed per build); still never a blind guess
  for f in "$LOGF" "$LOGF".1 /log_data/AppLauncher*.log; do
    [ -f "$f" ] || continue
    ID=$(grep "Name : $APP" "$f" 2>/dev/null | tail -n 1 | sed -n 's/.*AppID : \([0-9]*\),.*/\1/p')
    [ -n "$ID" ] && { echo "app id $ID (from $f: latest $APP line, PID not matched)" >>"$L"; break; }
  done
fi
case "$ID" in ''|*[!0-9]*) echo "REFUSED: could not read $APP's app id from $LOGF - not guessing (a wrong id would close another app)" >>"$L"
  ls -la /log_data/AppLauncher* >>"$L" 2>&1; fin 5;; esac

sec "S1 terminate $APP (id $ID) via the vendor launcher"
run 6 dbus-send --session --print-reply --reply-timeout=4000 --dest=com.lge.avn.applauncher /Request $ifc.terminate int32:$ID
i=0; while [ $i -lt 10 ] && [ -d "/proc/$P" ]; do sleep 1; i=$((i+1)); done
[ -d "/proc/$P" ] && echo "old pid $P still alive after ${i}s (launcher may restart it itself)" >>"$L" || echo "old pid $P gone after ${i}s" >>"$L"

sec "S2 launch $APP"
NP=""
for try in 1 2 3; do
  NP=$(pidof $APP 2>/dev/null | cut -d' ' -f1)
  { [ -n "$NP" ] && [ "$NP" != "$P" ]; } && { echo "already back (pid $NP) - launcher restarted it" >>"$L"; break; }
  run 6 dbus-send --session --print-reply --reply-timeout=4000 --dest=com.lge.avn.applauncher /Request $ifc.launch int32:$ID string:$APP string:/app/bin/$APP
  j=0; while [ $j -lt 8 ]; do sleep 1; NP=$(pidof $APP 2>/dev/null | cut -d' ' -f1); { [ -n "$NP" ] && [ "$NP" != "$P" ]; } && break; j=$((j+1)); done
  { [ -n "$NP" ] && [ "$NP" != "$P" ]; } && break
done
if [ -n "$NP" ] && [ "$NP" != "$P" ]; then
  echo "RESULT: $APP back as pid $NP" >>"$L"
  aa_rearm_all "$WASW"   # every Android Auto patch that is on, wireless AA last (if it was on / auto)
  fin 0
else
  echo "RESULT: $APP did NOT come back - switch the car off and on again (everything restores)" >>"$L"; fin 1
fi
