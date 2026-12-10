#!/bin/bash
# Build bin/ndg_nsound (static x86-64) + AUDIT: the synth may only write to stdout / its status file / a WAV it is told to
# render; it must not open sockets, call ioctl or exec anything (no CAN, no D-Bus, no MICOM). Then run the host tests.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="$HERE/../../bin/ndg_nsound"
gcc -O2 -Wall -Wextra -Wno-misleading-indentation -static -o "$OUT" "$HERE/ndg_nsound.c" -lm
echo "built $OUT ($(stat -c %s "$OUT") bytes)"
echo "== AUDIT (no sockets / ioctl / exec) =="
T=$(mktemp -d); gcc -O2 -c -o "$T/n.o" "$HERE/ndg_nsound.c"
U=$(nm -u "$T/n.o" | awk '{print $2}' | tr '\n' ' '); echo "  external calls: $U"
BAD=$(nm -u "$T/n.o" | awk '{print $2}' | grep -E '^(socket|connect|bind|send|sendto|sendmsg|ioctl|exec.*|system|popen|fork|vfork|clone|ptrace|dlopen)$' || true)
rm -rf "$T"
[ -z "$BAD" ] && echo "  PASS: no socket/connect/send/ioctl/exec/fork/system/popen/dlopen" || { echo "  FAIL: $BAD"; exit 1; }
sha256sum "$OUT"
# the audio overlay switch (bin/AppTestAgent; the name is on micommanager's allowlist and unused on the car)
OA="$HERE/../../bin/AppTestAgent"
gcc -O2 -Wall -Wextra -Wno-misleading-indentation -static -o "$OA" "$HERE/ndg_audioch.c" && strip "$OA"
echo "built $OA ($(stat -c %s "$OA") bytes)"
echo "== AUDIT AppTestAgent (one MICOM method, AF_UNIX only, no exec) =="
T=$(mktemp -d); gcc -O2 -c -o "$T/a.o" "$HERE/ndg_audioch.c"
BAD=$(nm -u "$T/a.o" | awk '{print $2}' | grep -E '^(exec.*|system|popen|fork|vfork|clone|ptrace|dlopen|ioctl|sendto|sendmsg|bind)$' || true); rm -rf "$T"
[ -z "$BAD" ] && echo "  PASS: no exec/fork/system/popen/dlopen/ioctl/sendto/sendmsg/bind" || { echo "  FAIL: $BAD"; exit 1; }
[ "$(grep -c 'socket(' "$HERE/ndg_audioch.c")" = 1 ] && grep -q 'socket(AF_UNIX, SOCK_STREAM' "$HERE/ndg_audioch.c" && echo "  PASS: exactly one socket(): AF_UNIX (D-Bus system bus)" || { echo "  FAIL socket"; exit 1; }
M=$(grep -o 'send_call("[^"]*", "[^"]*", "[^"]*", "[^"]*"' "$HERE/ndg_audioch.c" | sort -u)
[ "$(echo "$M" | wc -l)" = 2 ] && echo "$M" | grep -q '"com.lge.car.micom", "/com/lge/car/micom", "com.lge.car.micom.audio", "SetAudioMixingCHChange"' && echo "$M" | grep -q '"Hello"' \
  && echo "  PASS: only Hello + com.lge.car.micom.audio.SetAudioMixingCHChange" || { echo "  FAIL: unexpected D-Bus call sites: $M"; exit 1; }
sha256sum "$OA"
bash "$HERE/test_nsound.sh"
