#!/usr/bin/env bash
# Build bin/navi_mute.so (silences AppNavi's cluster frames while the phone guides; 2D + 3D-High; Oldcustard e9a83a9) for the head unit
# (x86-64, glibc 2.25), then AUDIT it. Built in debian:jessie like build_aa_nav.sh. Pure C: libc + libdl + libpthread;
# AppNavi / Qt symbols are resolved at runtime and validated, never linked.
# Usage: ./build_navi_mute.sh   (NO_DOCKER=1: host gcc, syntax check only - NOT car-safe)
# Host test on the car's own Qt 5.4.1: test/navi_mute_test.c (NAVI_MUTE_QT=<car rootfs> runs it after the build)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OUTDIR="$(cd "$HERE/../../bin" && pwd)"
CC_ARGS='-O2 -fPIC -shared -std=gnu99 -Wall -Wextra -Wno-format-truncation -fvisibility=hidden -fno-stack-protector -D_FORTIFY_SOURCE=0'
if [ "${NO_DOCKER:-0}" = 1 ]; then
  gcc $CC_ARGS -o "$OUTDIR/navi_mute.so" "$HERE/navi_mute_shim.c" -ldl -lpthread
else
  docker run --rm -v "$HERE":/src:ro -v "$OUTDIR":/out debian:jessie /bin/sh -c "
    set -e
    if ! command -v gcc >/dev/null 2>&1; then
      sed -i 's|deb.debian.org|archive.debian.org|g; s|security.debian.org|archive.debian.org|g; /jessie-updates/d' /etc/apt/sources.list 2>/dev/null || true
      apt-get -o Acquire::Check-Valid-Until=false update >/dev/null 2>&1 || true
      apt-get -o Acquire::Check-Valid-Until=false --allow-unauthenticated --force-yes install -y --no-install-recommends gcc libc6-dev binutils >/dev/null
    fi
    gcc $CC_ARGS -o /out/navi_mute.so /src/navi_mute_shim.c -ldl -lpthread
    strip --strip-unneeded /out/navi_mute.so
    chown $(id -u):$(id -g) /out/navi_mute.so"
fi
SO="$OUTDIR/navi_mute.so"; echo "built $SO ($(stat -c %s "$SO") bytes) sha256 $(sha256sum "$SO" | cut -c1-64)"
echo "== AUDIT =="
V=$(objdump -T "$SO" | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1); echo "  max GLIBC symbol: $V"
[ "$(printf '%s\nGLIBC_2.25\n' "$V" | sort -V | tail -1)" = GLIBC_2.25 ] && echo "  PASS: needs <= GLIBC_2.25" || { echo "  FAIL: needs $V"; exit 1; }
E=$(nm -D --defined-only "$SO" | grep -v ' [AW] ' | awk '{print $3}' | grep -vxE '__bss_start|_edata|_end|_init|_fini' | tr '\n' ' '); echo "  exported: $E"
[ "$E" = "navi_mute_probe " ] && echo "  PASS: exports only navi_mute_probe (the decision function, for host tests)" || { echo "  FAIL: unexpected exports"; exit 1; }
U=$(nm -D --undefined-only "$SO" | awk '{print $2}' | sed 's/@.*//' | tr '\n' ' '); echo "  imports: $U"
echo "$U" | grep -qwE 'socket|connect|sendto|sendmsg|ioctl|bind|popen|system|execve|execl|execvp|fork' && { echo "  FAIL: network/exec/ioctl import"; exit 1; } \
  || echo "  PASS: no socket/connect/send/ioctl/exec/fork/popen (sends nothing itself)"
# the only Qt symbols it may resolve: the call it wraps and QDBusMessage's default constructor (the empty reply)
Q=$(grep -oE '"_Z[A-Za-z0-9_]+"' "$HERE/navi_mute_shim.c" | sort -u | tr '\n' ' '); echo "  resolved at runtime: $Q"
[ "$(echo "$Q" | wc -w)" = 5 ] && echo "$Q" | grep -q '"_ZN12QDBusMessageC1Ev"' && echo "$Q" | grep -q '"_ZN22QDBusAbstractInterface4callEN5QDBus8CallMode' \
  && echo "$Q" | grep -q '"_ZN22QDBusAbstractInterface4callERK7QStringRK8QVariantS5_S5_S5_S5_S5_S5_S5_"' \
  && echo "  PASS: runtime symbols = QDBusAbstractInterface::call (CallMode / plain overload, wrapped), QDBusMessage() (empty reply), 2 AppNavi landmarks" || { echo "  FAIL: runtime symbol set"; exit 1; }
grep -q 'static const uint16_t MUTE3\[\]  = { 0x4CC, 0x640, 0x4E8, 0x63E, 0x642, 0x0C7, 0x680, 0x681, 0x6E7 };' "$HERE/navi_mute_shim.c" \
  && echo "  PASS: muted IDs 3D-High = 0x4CC 0x640 0x4E8 0x63E 0x642 0x0C7(no route only) TP 0x680 0x681 0x6E7" || { echo "  FAIL: 3D-High mute ID list"; exit 1; }
grep -q 'static const uint16_t MUTE2\[\]  = { 0x115, 0x123, 0x1E7, 0x507, 0x3CA, 0x227, 0x49B, 0x4E1, 0x4CF };' "$HERE/navi_mute_shim.c" \
  && echo "  PASS: muted IDs 2D = 0x115 0x123 0x1E7 0x507 0x3CA 0x227(no route only) TP 0x49B 0x4E1 0x4CF" || { echo "  FAIL: 2D mute ID list"; exit 1; }
if [ -n "${NAVI_MUTE_QT:-}" ]; then
  echo "== host test on the car's Qt ($NAVI_MUTE_QT) =="
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  docker run --rm -v "$HERE":/src:ro -v "$T":/out debian:jessie /bin/sh -c "
    command -v gcc >/dev/null 2>&1 || { sed -i 's|deb.debian.org|archive.debian.org|g; s|security.debian.org|archive.debian.org|g; /jessie-updates/d' /etc/apt/sources.list; apt-get -o Acquire::Check-Valid-Until=false update >/dev/null 2>&1; apt-get -o Acquire::Check-Valid-Until=false --allow-unauthenticated --force-yes install -y --no-install-recommends gcc libc6-dev >/dev/null; }
    gcc -std=gnu99 -Wall -o /out/nmt /src/test/navi_mute_test.c -ldl && chown $(id -u):$(id -g) /out/nmt"
  for fam in 3DH 2D; do
    "$NAVI_MUTE_QT/lib/ld-linux-x86-64.so.2" --library-path "$NAVI_MUTE_QT/lib:$NAVI_MUTE_QT/usr/lib" "$T/nmt" "$SO" "$fam" || { echo "  FAIL: host test ($fam)"; exit 1; }
  done
fi
