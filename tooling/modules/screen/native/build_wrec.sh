#!/bin/bash
# Build ndg_wrec.so (in-weston screen-video helper) for the Inster head unit (x86-64, car glibc 2.25).
# Built in debian:jessie (glibc 2.19 < 2.25) so nothing needs a newer GLIBC symbol version (same as build_aa_native.sh).
# The injector is the shared ndg_inject (built by modules/android-auto/native/build_aa_native.sh).
# Output -> dev/tooling/bin/ndg_wrec.so.   Usage: ./build_wrec.sh [NO_DOCKER=1]
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="$(cd "$HERE/../../../bin" && pwd)"
CF="-std=gnu99 -O2 -Wall -Wextra -Wno-unused-parameter -fno-strict-aliasing -D_FORTIFY_SOURCE=0"
CMD="gcc $CF -shared -fPIC -fvisibility=hidden -o /out/ndg_wrec.so /src/ndg_wrec.c -ldl -lpthread && strip /out/ndg_wrec.so"
if [ "${NO_DOCKER:-0}" = 1 ]; then
  sh -c "$(echo "$CMD" | sed "s#/out#$OUT#g; s#/src#$HERE#g")"
else
  docker run --rm -v "$HERE":/src:ro -v "$OUT":/out debian:jessie /bin/sh -c "
    set -e
    if ! command -v gcc >/dev/null 2>&1; then
      sed -i 's|deb.debian.org|archive.debian.org|g; s|security.debian.org|archive.debian.org|g; /jessie-updates/d' /etc/apt/sources.list 2>/dev/null || true
      apt-get -o Acquire::Check-Valid-Until=false update >/dev/null 2>&1 || true
      apt-get -o Acquire::Check-Valid-Until=false --allow-unauthenticated --force-yes install -y --no-install-recommends gcc libc6-dev >/dev/null
    fi
    $CMD && chown $(id -u):$(id -g) /out/ndg_wrec.so"
fi
echo "$(sha256sum "$OUT/ndg_wrec.so" | cut -c1-64)  bin/ndg_wrec.so"
objdump -T "$OUT/ndg_wrec.so" 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1 | sed "s/^/   max glibc symbol version: /"
