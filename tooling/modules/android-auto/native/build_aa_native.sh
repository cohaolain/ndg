#!/bin/bash
# Build ndg_inject + ndg_aa_native.so (+ ndg_vbtd_bridge.so) for the Gen5W head units (x86-64, car glibc 2.25).
# Built in debian:jessie (glibc 2.19 < 2.25) so nothing needs a newer GLIBC symbol version.
# Output -> tooling/bin/{ndg_inject,ndg_aa_native.so,ndg_vbtd_bridge.so}.
# Usage: ./build_aa_native.sh [NO_DOCKER=1] [TARGET=kia] [CONTAINER=podman]
#   TARGET=260128 (default): the Inster/Ceed build (our rootfs 260128 = MurzzZ Appendix A).
#   TARGET=kia:              the Kia Sportage MY21 (QLe) fw QLE_21.EUR.S5W_L.001.001.260820
#                            (-DNDG_TARGET_KIA; offsets re-derived from that firmware 2026-12-20).
#   CONTAINER:               the container runtime for the jessie build (docker | podman; default docker).
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"; OUT="$(cd "$HERE/../../../bin" && pwd)"; mkdir -p "$OUT"
TARGET="${TARGET:-260128}"
TF=""
case "$TARGET" in
  260128|"") ;;
  kia) TF="-DNDG_TARGET_KIA" ;;
  *) echo "unknown TARGET=$TARGET (260128 | kia)"; exit 2 ;;
esac
CF="-std=gnu99 -O2 -Wall -Wextra -Wno-unused-parameter -fno-strict-aliasing -D_FORTIFY_SOURCE=0 $TF"
CMD="gcc $CF -o /out/ndg_inject /src/ndg_inject.c && \
     gcc $CF -shared -fPIC -fvisibility=hidden -o /out/ndg_aa_native.so /src/ndg_aa_native.c -ldl -lpthread && \
     gcc $CF -shared -fPIC -fvisibility=hidden -o /out/ndg_vbtd_bridge.so /src/ndg_vbtd_bridge.c -ldl -lpthread && \
     strip /out/ndg_inject /out/ndg_aa_native.so /out/ndg_vbtd_bridge.so"
if [ "${NO_DOCKER:-0}" = 1 ]; then
  mkdir -p /tmp/ndgaa; sh -c "$(echo "$CMD" | sed "s#/out#$OUT#g; s#/src#$HERE#g")"
else
  # podman + SELinux: the container needs label=disable to read the (unlabeled) source mount
  _copt=""; [ "${CONTAINER:-docker}" = podman ] && _copt="--security-opt label=disable"
  # shellcheck disable=SC2086
  "${CONTAINER:-docker}" run --rm $_copt -v "$HERE":/src:ro -v "$OUT":/out debian:jessie /bin/sh -c "
    set -e
    if ! command -v gcc >/dev/null 2>&1; then
      sed -i 's|deb.debian.org|archive.debian.org|g; s|security.debian.org|archive.debian.org|g; /jessie-updates/d' /etc/apt/sources.list 2>/dev/null || true
      apt-get -o Acquire::Check-Valid-Until=false update >/dev/null 2>&1 || true
      apt-get -o Acquire::Check-Valid-Until=false --allow-unauthenticated --force-yes install -y --no-install-recommends gcc libc6-dev >/dev/null
    fi
    $CMD && chown $(id -u):$(id -g) /out/ndg_inject /out/ndg_aa_native.so /out/ndg_vbtd_bridge.so"
fi
echo "== build target: $TARGET =="
for f in ndg_inject ndg_aa_native.so ndg_vbtd_bridge.so; do
  echo "$(sha256sum "$OUT/$f" | cut -c1-64)  bin/$f"
  objdump -T "$OUT/$f" 2>/dev/null | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1 | sed "s/^/   max glibc symbol version: /"
done
