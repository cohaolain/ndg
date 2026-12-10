#!/usr/bin/env bash
# Build bin/aa_nav.so (the AA turn-by-turn receiver shim) for the Inster head unit (x86-64, glibc 2.25), then AUDIT it.
# Built in debian:jessie (glibc 2.19 < the car's 2.25) like build_ev_aa_model.sh. Pure C: libc + libdl + libpthread; the
# factory symbols are resolved at runtime (dl_iterate_phdr + dlsym) and validated, never linked.
# Usage: ./build_aa_nav.sh   (NO_DOCKER=1: host gcc, syntax check only - NOT car-safe)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; OUTDIR="$(cd "$HERE/../../bin" && pwd)"
CC_ARGS='-O2 -fPIC -shared -std=gnu99 -Wall -Wextra -Wno-format-truncation -fvisibility=hidden -fno-stack-protector -D_FORTIFY_SOURCE=0'
if [ "${NO_DOCKER:-0}" = 1 ]; then
  gcc $CC_ARGS -o "$OUTDIR/aa_nav.so" "$HERE/aa_nav_shim.c" -ldl -lpthread
else
  docker run --rm -v "$HERE":/src:ro -v "$OUTDIR":/out debian:jessie /bin/sh -c "
    set -e
    if ! command -v gcc >/dev/null 2>&1; then
      sed -i 's|deb.debian.org|archive.debian.org|g; s|security.debian.org|archive.debian.org|g; /jessie-updates/d' /etc/apt/sources.list 2>/dev/null || true
      apt-get -o Acquire::Check-Valid-Until=false update >/dev/null 2>&1 || true
      apt-get -o Acquire::Check-Valid-Until=false --allow-unauthenticated --force-yes install -y --no-install-recommends gcc libc6-dev binutils >/dev/null
    fi
    gcc $CC_ARGS -o /out/aa_nav.so /src/aa_nav_shim.c -ldl -lpthread
    strip --strip-unneeded /out/aa_nav.so
    chown $(id -u):$(id -g) /out/aa_nav.so"
fi
SO="$OUTDIR/aa_nav.so"; echo "built $SO ($(stat -c %s "$SO") bytes) sha256 $(sha256sum "$SO" | cut -c1-64)"
echo "== AUDIT =="
V=$(objdump -T "$SO" | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1); echo "  max GLIBC symbol: $V"
[ "$(printf '%s\nGLIBC_2.25\n' "$V" | sort -V | tail -1)" = GLIBC_2.25 ] && echo "  PASS: needs <= GLIBC_2.25" || { echo "  FAIL: needs $V"; exit 1; }
E=$(nm -D --defined-only "$SO" | grep -v ' [AW] ' | awk '{print $3}' | grep -vxE '__bss_start|_edata|_end|_init|_fini' | tr '\n' ' '); echo "  exported: $E"
[ "$E" = "aa_nav_state " ] && echo "  PASS: exports only aa_nav_state (nothing the factory code could bind to)" || { echo "  FAIL: unexpected exports"; exit 1; }
U=$(nm -D --undefined-only "$SO" | awk '{print $2}' | sed 's/@.*//' | tr '\n' ' '); echo "  imports: $U"
echo "$U" | grep -qwE 'socket|connect|sendto|sendmsg|ioctl|bind|popen|system|execve|execl|execvp|fork' && { echo "  FAIL: network/exec/ioctl import"; exit 1; } \
  || echo "  PASS: no socket/connect/send/ioctl/exec/fork/popen (no CAN, no D-Bus, no MICOM, no child processes)"
grep -qE 'SetCAN|com\.lge\.car\.micom|AF_CAN|PF_CAN' "$HERE/aa_nav_shim.c" "$HERE/aa_nav_parse.h" && { echo "  FAIL: CAN/MICOM reference in the shim source"; exit 1; } || echo "  PASS: no CAN/MICOM reference in the source"
