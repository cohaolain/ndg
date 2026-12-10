#!/bin/sh
# MENU-HIDE: 1   (Tools page)
# MENU-TITLE: Reload home screen (brings back the NDG tile)
# MENU-DESC: Use if Settings has no NDG tile (Settings was opened before the payload ran). Restarts the home-screen app through the car's own launcher: screen blinks ~5-10 s. RAM-only.
# Why: AppHomeScreen builds the Settings grid once, the first time it is opened, and keeps it until it restarts.
# If that happened before payload.sh bound our tile (stick plugged late / Settings opened early), the tile is
# invisible until AppHomeScreen restarts. This restarts ONLY AppHomeScreen, via the vendor ApplicationLauncher
# D-Bus API (session bus com.lge.avn.applauncher /Request, iface com.lge.avn.applauncher.request:
# terminate(i appid) + launch(i appid, s appname, s applocation) - from AppLauncher's own introspection XML,
# same calls Fidel10 uses). The app id is NOT guessed: it is read from the launcher's log line
# "AppID : <id>, PID : <pid>, State : <s>, Name : AppHomeScreen" matching the running PID; no match -> refuse.
# Writes nothing to the car (no cache deletion, no /app or /rw_data writes); our binds stay in place in RAM.
# Worst case (it does not come back): an ignition cycle restores everything.
. "$(dirname "$0")/../_common.sh"
LOGF=/log_data/AppLauncher.log
HSQ="/app/share/AppHomeScreen/qml_[a-z0-9.]*/HomeScreen/Screen_HomeScreen_Submenu_Setup.qml"   # any GUI tree (new2.0 / eco3.0 / genesis)
ifc=com.lge.avn.applauncher.request
fin(){ sync; exit "$1"; }

sec "S0 checks"
P=$(pidof AppHomeScreen 2>/dev/null | cut -d' ' -f1)
[ -n "$P" ] || { echo "REFUSED: AppHomeScreen is not running" >>"$L"; fin 2; }
grep -q " $HSQ " /proc/mounts 2>/dev/null || { echo "REFUSED: the NDG tile is not bound (payload.sh hub section did not run) - a reload would not help. See logs/<time>/session.log" >>"$L"; fin 3; }
echo "AppHomeScreen pid=$P; tile bind present" >>"$L"
[ -n "$DBUS_SESSION_BUS_ADDRESS" ] || { echo "REFUSED: no working session bus" >>"$L"; fin 4; }
# on-car: /log_data/AppLauncher.log does NOT exist on the car (AppLauncher logs to DLT there; the VM harness
# writes the file). The launcher starts every app with APPID=<id> in its environment -> read that first (exact, per pid).
ID=$(tr '\0' '\n' < "/proc/$P/environ" 2>/dev/null | sed -n 's/^APPID=\([0-9]*\)$/\1/p' | head -n 1)
[ -n "$ID" ] && echo "app id $ID (from the running process's APPID environment)" >>"$L"
[ -z "$ID" ] && for f in "$LOGF" "$LOGF".1 /log_data/AppLauncher*.log; do
  [ -f "$f" ] || continue
  ID=$(grep "PID : $P," "$f" 2>/dev/null | grep "Name : AppHomeScreen" | tail -n 1 | sed -n 's/.*AppID : \([0-9]*\),.*/\1/p')
  [ -n "$ID" ] && { echo "app id $ID (from $f: PID $P = AppHomeScreen)" >>"$L"; break; }
done
if [ -z "$ID" ]; then   # second chance: any AppHomeScreen line (ids are fixed per build); still never a blind guess
  for f in "$LOGF" "$LOGF".1 /log_data/AppLauncher*.log; do
    [ -f "$f" ] || continue
    ID=$(grep "Name : AppHomeScreen" "$f" 2>/dev/null | tail -n 1 | sed -n 's/.*AppID : \([0-9]*\),.*/\1/p')
    [ -n "$ID" ] && { echo "app id $ID (from $f: latest AppHomeScreen line, PID not matched)" >>"$L"; break; }
  done
fi
case "$ID" in ''|*[!0-9]*) echo "REFUSED: could not read AppHomeScreen's app id from $LOGF - not guessing (a wrong id would close another app)" >>"$L"
  ls -la /log_data/AppLauncher* >>"$L" 2>&1; fin 5;; esac

sec "S1 terminate AppHomeScreen (id $ID) via the vendor launcher"
run 6 dbus-send --session --print-reply --reply-timeout=4000 --dest=com.lge.avn.applauncher /Request $ifc.terminate int32:$ID
i=0; while [ $i -lt 10 ] && [ -d "/proc/$P" ]; do sleep 1; i=$((i+1)); done
[ -d "/proc/$P" ] && echo "old pid $P still alive after ${i}s (launcher may restart it itself)" >>"$L" || echo "old pid $P gone after ${i}s" >>"$L"

sec "S2 launch AppHomeScreen"
NP=""
for try in 1 2 3; do
  NP=$(pidof AppHomeScreen 2>/dev/null | cut -d' ' -f1)
  { [ -n "$NP" ] && [ "$NP" != "$P" ]; } && { echo "already back (pid $NP) - launcher restarted it" >>"$L"; break; }
  run 6 dbus-send --session --print-reply --reply-timeout=4000 --dest=com.lge.avn.applauncher /Request $ifc.launch int32:$ID string:AppHomeScreen string:/app/bin/AppHomeScreen
  j=0; while [ $j -lt 8 ]; do sleep 1; NP=$(pidof AppHomeScreen 2>/dev/null | cut -d' ' -f1); { [ -n "$NP" ] && [ "$NP" != "$P" ]; } && break; j=$((j+1)); done
  { [ -n "$NP" ] && [ "$NP" != "$P" ]; } && break
done
if [ -n "$NP" ] && [ "$NP" != "$P" ]; then
  echo "RESULT: AppHomeScreen back as pid $NP - open Settings: the NDG tile should be there" >>"$L"; fin 0
else
  echo "RESULT: AppHomeScreen did NOT come back - switch the car off and on again (everything restores)" >>"$L"; fin 1
fi
