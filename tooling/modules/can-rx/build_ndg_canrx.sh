#!/bin/bash
# Build bin/ndg_canrx (static, x86-64) + regenerate the CAN Explorer DB + run the receive-only AUDIT.
#   ./build_ndg_canrx.sh            (needs python3, gcc; opendbc at /tmp/opendbc - cloned if missing)
# DB inputs: CAN-INVENTORY.md, CAN-DECODE.md, candb_ours.tsv, candb_labels.tsv, opendbc, TmsRemoteApp strings.
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="$HERE/../../bin/ndg_canrx"
# NO_REGEN=1 (CI / anyone without the firmware): build from the committed candb_gen.h. Regenerating it reads the vendor
# TmsRemoteApp from a local firmware copy for extra labels; without it those labels would silently drop out.
if [ "${NO_REGEN:-0}" != 1 ]; then
  [ -d /tmp/opendbc/opendbc/dbc ] || git clone --depth 1 https://github.com/commaai/opendbc /tmp/opendbc
  python3 -I "$HERE/gen_candb.py" > "$HERE/candb_gen.h.new" && mv "$HERE/candb_gen.h.new" "$HERE/candb_gen.h"
fi
head -2 "$HERE/candb_gen.h" | tail -1
gcc -O2 -Wall -Wno-misleading-indentation -static -pthread -o "$OUT" "$HERE/ndg_canrx.c"
echo "built $OUT ($(stat -c %s "$OUT") bytes)"

echo "== AUDIT (receive-only) =="
T=$(mktemp -d); gcc -O2 -c -o "$T/n.o" "$HERE/ndg_canrx.c"
U=$(nm -u "$T/n.o" | awk '{print $2}' | tr '\n' ' ')
echo "  external calls made by our code: $U"
BAD=$(nm -u "$T/n.o" | awk '{print $2}' | grep -E '^(write|send|sendto|sendmsg|writev|pwrite|sendfile|fdopen|dup|dup2|ioctl_.*)$' || true)
[ -z "$BAD" ] && echo "  PASS: no write/send/sendto/sendmsg/writev/sendfile/fdopen/dup referenced (CAN fds never reach stdio) by ndg_canrx.c" || { echo "  FAIL: $BAD"; exit 1; }
# every ioctl call site must load SIOCGIFINDEX (0x8933) as the request
NI=$(objdump -dr "$T/n.o" | grep -c 'R_X86_64_PLT32\s*ioctl' || true)
NG=$(objdump -dr "$T/n.o" | grep -B8 'R_X86_64_PLT32\s*ioctl' | grep -c '0x8933' || true)
echo "  ioctl call sites: $NI, with SIOCGIFINDEX(0x8933): $NG"
[ "$NI" = "$NG" ] && echo "  PASS: only SIOCGIFINDEX ioctls (read-only ifindex lookup; no SIOCSIFFLAGS/link changes)" || { echo "  FAIL ioctl"; exit 1; }
for s in setsockopt connect sendto; do nm -u "$T/n.o" | grep -qw "$s" && echo "  NOTE: $s referenced" || true; done
grep -n 'socket(' "$HERE/ndg_canrx.c" | grep -v '^\s*/\*' | sed 's/^/  socket site: /'
rm -rf "$T"
sha256sum "$OUT"
