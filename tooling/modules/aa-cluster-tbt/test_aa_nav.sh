#!/bin/bash
# HOST tests for the AA turn-by-turn receiver (bin/aa_nav.so) - no phone, no car, no CAN, no D-Bus.
#  1. parser: protobuf fixtures (test/aa_nav_fixtures.py) -> aa_nav_parse.h -> the JSON record, field by field
#  2. in-process: bin/aa_nav.so + the REAL 260128 libreceiver-lib/liblinux-head-unit under the car's ld-linux/glibc 2.25
#     (factory initOptionalServices creates the endpoint through our flag; its real vtable is driven with fixtures)
#  3. end to end: fixture -> parser -> record -> bin/CANService nav-follow --dry-run -> exact 0x115/0x123/0x1E7/0x49B bytes
# Usage: ./test_aa_nav.sh   (exit 0 = all pass). Needs docker debian:jessie (harness must link against glibc <= 2.25).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; BIN="$HERE/../../bin"
R="${ROOTFS:-$HERE/../../../../firmwares/ioniq5_firmwares_output/extracted/rootfs}"
T=$(mktemp -d /tmp/aanav_test.XXXX); fail=0; [ -n "${KEEP:-}" ] && echo "  (keeping $T)"
cleanup(){ [ -n "${KEEP:-}" ] || rm -rf "$T"; [ "${MADE_FIFO:-0}" = 1 ] && rm -f /tmp/aa_nav.cmd; }; trap cleanup EXIT

echo "== 1. parser (fixtures -> aa_nav_parse.h -> record) =="
gcc -std=gnu99 -O2 -Wall -Wno-format-truncation -o "$T/parse" "$HERE/test/test_aa_nav_parse.c" || exit 1
python3 -I "$HERE/test/aa_nav_fixtures.py" emit > "$T/fx.txt"
"$T/parse" < "$T/fx.txt" > "$T/fx.out"
python3 -I "$HERE/test/aa_nav_fixtures.py" check "$T/fx.out" || fail=1

printf '8004 0a0d53616d706c65205374726565741001180d2801305a\n8006 0a1e0a070820100218b40112050a034d30301a060a04080110011a040a020805120e0a0c494f4e495459204e6f72746812060a04486f6d65\n8007 0801 1a 03 ff ff\n' | "$T/parse" dump > "$T/dump.out"
D1="1:'Sample Street' 2:1 3:13 5:1 6:90"; D2="1{1{1:32 2:2 3:180} 2{1:'M00'} 3{1{1:1 2:1}} 3{1{1:5}}} 2{1:'IONITY North'} 2{1:'Home'}"
[ "$(sed -n 1p "$T/dump.out")" = "$D1" ] && [ "$(sed -n 2p "$T/dump.out")" = "$D2" ] && sed -n 3p "$T/dump.out" | grep -q 'malformed' \
  && echo "  PASS  discovery dump: on-car 0x8004 + a 1.6 state decode to field trees; malformed input is flagged, not trusted" \
  || { echo "  FAIL  discovery dump: $(cat "$T/dump.out")"; fail=1; }

echo "== 2. in-process: aa_nav.so in the real factory libraries (car glibc 2.25) =="
[ -f "$BIN/aa_nav.so" ] || { echo "  FAIL  bin/aa_nav.so missing (run build_aa_nav.sh)"; exit 1; }
if [ ! -x "$R/lib/ld-linux-x86-64.so.2" ] || [ ! -f "$R/app/lib/libreceiver-lib.so" ]; then
  echo "  SKIP  no head-unit rootfs at $R (ROOTFS=<extracted 260128 rootfs>, e.g. the Gen5W bench's rootfs-ro)"
elif [ -e /tmp/aa_nav.cmd ]; then echo "  SKIP  /tmp/aa_nav.cmd exists on this host (another run?)"; else
  MADE_FIFO=1
  docker run --rm -v "$HERE/test":/src:ro -v "$T":/out debian:jessie /bin/sh -c "
    command -v gcc >/dev/null 2>&1 || { sed -i 's|deb.debian.org|archive.debian.org|g; s|security.debian.org|archive.debian.org|g; /jessie-updates/d' /etc/apt/sources.list;
      apt-get -o Acquire::Check-Valid-Until=false update >/dev/null 2>&1; apt-get -o Acquire::Check-Valid-Until=false --allow-unauthenticated --force-yes install -y --no-install-recommends gcc libc6-dev >/dev/null 2>&1; }
    gcc -std=gnu99 -O1 -w -o /out/harness /src/test_aa_nav_inproc.c -ldl && chown $(id -u):$(id -g) /out/harness" || { echo "  FAIL  harness build"; exit 1; }
  for f in libreceiver-lib.so liblinux-head-unit.so; do echo "  $(sha256sum "$R/app/lib/$f" | cut -c1-16)…  $f"; done
  AA_NAV_LOG="$T/aa_nav.log" AA_NAV_JSON="$T/nav.json" AA_NAV_START=0 \
    "$R/lib/ld-linux-x86-64.so.2" --library-path "$R/app/lib:$R/usr/lib:$R/lib" "$T/harness" "$BIN/aa_nav.so" "$T" 2>"$T/stderr" || fail=1
  echo "  -- shim log excerpt --"; grep -E "VALIDATED|HOOK INSTALLED|NAV ENDPOINT CREATED|CHANNEL|destroyed|REFUSED|keeping|HOOK REMOVED" "$T/aa_nav.log" | sed 's/^/     /' | cut -c1-190
fi

echo "== 3. end to end: fixture -> parser record -> CANService nav-follow --dry-run =="
S="$BIN/CANService"; [ -x "$S" ] || { echo "  FAIL  bin/CANService missing"; exit 1; }
CAP="${CAP:-$HERE/../../../../extras/test-captures/parked.can_capture.txt}"
if [ -f "$CAP" ]; then
  NDG_CANALL=$T/all.json NDG_CANDB=$T/db.json NDG_SRCCONF=/nonexistent "$BIN/ndg_canrx" --replay "$CAP" "$T/can.json" >/dev/null 2>&1 || { echo "  FAIL  ndg_canrx replay"; exit 1; }
else   # no capture (it lives outside the repo): the same SYNTHETIC parked state as can-tx/test_cantx.sh (made-up values)
  echo "  (no capture at $CAP: synthetic parked state)"
  echo '{"R":[[1,"4F1",8,10,10,50,"0000000000000000"],[1,"386",8,10,50,40,"0000000000000000"],[1,"394",8,10,50,40,"0000000000802000"],[1,"490",8,10,10,40,"0000100000000000"]]}' > "$T/all.json"
  echo '{"CARFAM":"2D","CARCODE":"AX","SOC":55.0,"SOC_OK":1}' > "$T/can.json"
fi
# the expected bytes below are the first-drive layout (AA_TBT_APPNAVI=0); the default AppNavi layout is covered in test_cantx.sh
printf 'AA_CLUSTER_TBT=1\nAA_TBT_APPNAVI=0\n' > "$T/settings.conf"
# feed: ACTIVE, right turn 'Hauptstraße', 350 m, then rich position (820 m to step, 12.3 km / 12:34 to the destination)
python3 -I -c "
import sys; sys.argv=['x','none']
exec(open('$HERE/test/aa_nav_fixtures.py').read().split('CASES = [')[0])
L=[(0x8003,vi(1,1)),(0x8004,ld(1,'Hauptstraße')+vi(2,2)+vi(3,4)),(0x8005,vi(1,350)+vi(2,25)),
   (0x8006,ld(1,ld(1,vi(1,8))+ld(2,ld(1,'Hauptstraße')))+ld(2,ld(1,'Home'))),
   (0x8007,ld(1,ld(1,vi(1,350)))+ld(2,ld(1,vi(1,12300))+ld(2,'12:34')+vi(3,1500)))]
for t,b in L: print('%04x %s'%(t,b.hex()))" > "$T/e2e.txt"
"$T/parse" < "$T/e2e.txt" | tail -n 1 | sed 's/^rc=0 //' > "$T/rec.json"
python3 -I - "$T/rec.json" <<'PY'
import json, sys, time
j = json.loads(open(sys.argv[1]).read())
j["M"] = int(time.clock_gettime(time.CLOCK_MONOTONIC) * 1000)   # the driver writes M=0; make it fresh like the shim would
open(sys.argv[1], "w").write(json.dumps(j, ensure_ascii=False, separators=(",", ":")) + "\n")
PY
# the capture is the Inster's: on the car payload.sh supplies the car type (CANService needs CARCODE AX since)
python3 -I -c "import json,sys;p=sys.argv[1];j=json.load(open(p));j['CARCODE']='AX';json.dump(j,open(p,'w'),separators=(',',':'))" "$T/can.json"
touch "$T/can.json" "$T/all.json"
NDG_LOG_RAW=1 NDG_CANALL=$T/all.json NDG_CANJSON=$T/can.json NDG_AANAV=$T/rec.json NDG_SETTINGS=$T/settings.conf "$S" --dry-run nav-follow --for 2 > "$T/e2e.out" 2>&1
chk(){ grep -q "$1" "$T/e2e.out" && echo "  PASS  e2e: $2" || { echo "  FAIL  e2e: $2"; fail=1; }; }
chk 'SetCANMicomRecv ay=\[01 15 08 0D 00 00 0C 01 5E 00 00\]' "right turn 350 m (near) -> 0x115 0D 00 00 0C 01 5E 00 00"
chk 'SetCANMicomRecv ay=\[01 23 08 FF FF FF 00 FF FF 00 3C\]' "approach bar level ceil(350*9/600) = 6 -> 0x123 .. 3C"
chk 'SetCANMicomRecv ay=\[01 E7 08 13 00 19 00 00 0C 0A 00\]' "destination 12.3 km, 25 min to go (phone 1500 s) -> 0x1E7 13 00 19 00 00 0C 0A 00 (remaining-time mode, as AppNavi on this car)"
chk 'SetCANTPMicomRecv ay=\[04 9B 19 F0 48 00 61 00 75 00 70 00 74 00 73 00 74 00 72 00 61 00 DF 00 65 00 00 00 \]' "street 'Hauptstraße' (UTF-8 -> UTF-16LE, ß = DF 00) via TP 0x49B F0"
chk 'SetCANTPMicomRecv ay=\[04 9B 0C F4 00 48 00 6F 00 6D 00 65 00 00 00 \]' "destination name 'Home' via TP 0x49B F4 00"
chk 'SetCANMicomRecv ay=\[01 15 08 08 00 00 00 00 00 00 F0\]' "SIGTERM/end -> 0x115 CLEAR"
[ $fail = 0 ] && echo "== aa_nav: ALL PASS ==" || echo "== aa_nav: FAILURES (see above) =="
exit $fail
