#!/bin/bash
# Section 6 of test_nsound.sh: the shell scripts with a fake aplay, a fake stick and the mock D-Bus. Runs inside a private mount
# namespace with its own empty /tmp (test_nsound.sh starts it via unshare), so it never touches other agents' /tmp/.ndg_* files.
HERE="$1"; T="$2"; B="$HERE/../../bin/ndg_nsound"; P=0; F=0
ok(){ echo "  PASS  $*"; P=$((P+1)); }; ko(){ echo "  FAIL  $*"; F=$((F+1)); }
U="$T/usb"; mkdir -p "$U/modules/n-sound" "$U/bin" "$T/pbin"; cp "$HERE"/_nsound.sh "$HERE"/start.sh "$HERE"/stop.sh "$HERE"/demo.sh "$HERE"/tone.sh "$U/modules/n-sound/"; cp "$B" "$U/bin/"
printf '#!/bin/sh\ncat > %s/aplay.out\n' "$T" > "$T/pbin/aplay"; chmod +x "$T/pbin/aplay"
  printf 'NSOUND_VOL=50\n' > /tmp/.ndg_settings.conf
  PATH="$T/pbin:$PATH" sh "$U/modules/n-sound/demo.sh" > "$T/s89.out"; sleep 1.5
  grep -q "on: demo" /tmp/.ndg_nsound_status && [ -n "$(pidof ndg_nsound)" ] && ok "89 demo: started ($(cat /tmp/.ndg_nsound_status))" || ko "89: $(cat /tmp/.ndg_nsound_status) $(cat "$T/s89.out")"
  PATH="$T/pbin:$PATH" sh "$U/modules/n-sound/tone.sh" > /dev/null; sleep 1.5
  [ "$(pidof ndg_nsound | wc -w)" = 1 ] && grep -q '"st":"tone"' /tmp/.ndg_nsound.json && ok "84 tone replaces the demo (one instance)" || ko "instances: $(pidof ndg_nsound)"
  t0=$(date +%s%N); ( PATH="$T/pbin:$PATH" sh "$U/modules/n-sound/demo.sh" > /dev/null & PATH="$T/pbin:$PATH" sh "$U/modules/n-sound/tone.sh" > /dev/null & wait ); t1=$(date +%s%N); sleep 1.5
  [ "$(pidof ndg_nsound | wc -w)" = 1 ] && ok "demo + tone tapped together -> ONE engine (lock); both done in $(( (t1-t0)/1000000 )) ms" || ko "concurrent taps: $(pidof ndg_nsound)"
  [ $(( (t1-t0)/1000000 )) -lt 6000 ] || ko "replace too slow: $(( (t1-t0)/1000000 )) ms"
  sh "$U/modules/n-sound/stop.sh" > /dev/null; sleep 0.5
  [ -z "$(pidof ndg_nsound)" ] && grep -q "^off:" /tmp/.ndg_nsound_status && ok "88 stop: nothing left running ($(cat /tmp/.ndg_nsound_status))" || ko "after stop: $(pidof ndg_nsound) $(cat /tmp/.ndg_nsound_status)"
  sz=$(stat -c %s "$T/aplay.out" 2>/dev/null || echo 0); [ "$sz" -gt 100000 ] && ok "audio reached aplay ($sz bytes)" || ko "aplay got $sz bytes"
  ls "$U"/nsound/nsound_*.log >/dev/null 2>&1 && ok "log on the stick: $(ls "$U"/nsound/ | head -1)" || ko "no log in $U/nsound"
  cp "$HERE/../../bin/AppTestAgent" "$U/bin/"; ML2="$T/mb2.log"; python3 -I "$HERE/test/mockbus.py" "$T/mb2.sock" "$ML2" & MP2=$!; sleep 0.5
  printf 'NSOUND_VOL=50\nNSOUND_MIX=1\n' > /tmp/.ndg_settings.conf
  NDG_DBUS_SOCK="$T/mb2.sock" PATH="$T/pbin:$PATH" sh "$U/modules/n-sound/demo.sh" > /dev/null; sleep 1.5
  grep -q "SetAudioMixingCHChange 0101" "$ML2" && grep -q "output navi_mixer" "$U"/nsound/*.log && ok "NSOUND_MIX=1: demo opens the nav overlay [01 01] and plays into navi_mixer" || ko "mix on: $(cat "$ML2") $(grep overlay "$U"/nsound/*.log)"
  sh "$U/modules/n-sound/stop.sh" > /dev/null; sleep 0.5
  [ "$(grep SetAudioMixingCHChange "$ML2" | tail -1)" = "SetAudioMixingCHChange 0100" ] && [ -z "$(pidof AppTestAgent)" ] && ok "Stop closes the overlay [01 00] after the wind-down; AppTestAgent gone" || ko "mix off: $(tail -2 "$ML2") $(pidof AppTestAgent)"
  kill $MP2 2>/dev/null; wait $MP2 2>/dev/null; printf 'NSOUND_VOL=50\n' > /tmp/.ndg_settings.conf
  printf 'INSTER=0\n' > /tmp/.ndg_car.conf; PATH="$T/pbin:$PATH" sh "$U/modules/n-sound/start.sh" > /dev/null
  grep -q "not an Inster" /tmp/.ndg_nsound_status && [ -z "$(pidof ndg_nsound)" ] && ok "87 refuses to follow a non-Inster car" || ko "87 on INSTER=0: $(cat /tmp/.ndg_nsound_status)"
  rm -rf /tmp/.ndg_car.conf /tmp/.ndg_settings.conf /tmp/.ndg_nsound* /tmp/.ndg_nsound_bin

echo "SCRIPTS $P $F"
