#!/bin/bash
# Build bin/ndg_sysmon (static x86-64) + AUDIT: the sampler may only read /proc and write its own log; no sockets,
# ioctl, exec or fork.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="$HERE/../../bin/ndg_sysmon"
gcc -O2 -Wall -Wextra -Wno-misleading-indentation -static -o "$OUT" "$HERE/ndg_sysmon.c" && strip "$OUT"
echo "built $OUT ($(stat -c %s "$OUT") bytes)"
T=$(mktemp -d); gcc -O2 -c -o "$T/s.o" "$HERE/ndg_sysmon.c"
BAD=$(nm -u "$T/s.o" | awk '{print $2}' | grep -E '^(socket|connect|bind|send|sendto|sendmsg|ioctl|exec.*|system|popen|fork|vfork|clone|ptrace|dlopen)$' || true)
rm -rf "$T"
[ -z "$BAD" ] && echo "  PASS: no socket/ioctl/exec/fork/system/popen/dlopen" || { echo "  FAIL: $BAD"; exit 1; }
sha256sum "$OUT"
