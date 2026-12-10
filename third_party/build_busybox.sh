#!/bin/sh
# BusyBox (GPL-2.0) from upstream source, static (musl), defconfig. NDG uses its udhcpd (DHCP server for the wireless
# Android Auto hotspot; the car has none) under the name ndg_busybox. The GPL source = the upstream tarball named here;
# the release workflow attaches it next to the binaries. Output: tooling/bin/ndg_busybox.   Needs docker.
set -eu
V=${BUSYBOX_VER:-1.35.0}
OUT=$(cd "$(dirname "$0")/../tooling/bin" && pwd)
SRC=$(mktemp -d); trap 'rm -rf "$SRC"' EXIT
sh "$(dirname "$0")/fetch_busybox.sh" "$SRC"          # busybox.net, else Debian's identical copy; SHA-256 checked
docker run --rm -v "$OUT":/out -v "$SRC":/src:ro alpine:3.20 /bin/sh -euc "
  apk add --no-cache build-base bzip2 linux-headers perl >/dev/null
  cd /tmp && tar xjf /src/busybox-$V.tar.bz2 && cd busybox-$V
  make defconfig >/dev/null
  sed -i 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/; s/^CONFIG_TC=y/# CONFIG_TC is not set/' .config
  make -j4 >/dev/null 2>&1 || make >/dev/null
  strip busybox && cp busybox /out/ndg_busybox && chown $(id -u):$(id -g) /out/ndg_busybox"
echo "built $OUT/ndg_busybox (BusyBox $V, defconfig, static)"
