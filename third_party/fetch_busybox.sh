#!/bin/sh
# Fetch the BusyBox source tarball into DIR (default: a temp dir) and verify it. busybox.net first, then Debian's copy of
# the same upstream tarball (busybox_<ver>.orig.tar.bz2: byte-identical, same SHA-256), 3 tries each.
# Usage: third_party/fetch_busybox.sh DIR   -> DIR/busybox-<ver>.tar.bz2   (the GPL source the release ships)
set -eu
V=${BUSYBOX_VER:-1.35.0}; SHA=${BUSYBOX_SHA256:-faeeb244c35a348a334f4a59e44626ee870fb07b6884d68c10ae8bc19f83a694}
D=${1:?usage: fetch_busybox.sh DIR}; mkdir -p "$D"; F="$D/busybox-$V.tar.bz2"
for u in "https://busybox.net/downloads/busybox-$V.tar.bz2" "https://deb.debian.org/debian/pool/main/b/busybox/busybox_$V.orig.tar.bz2"; do
  for n in 1 2 3; do
    if curl -fsSL --connect-timeout 20 --max-time 180 -o "$F.part" "$u" && echo "$SHA  $F.part" | sha256sum -c - >/dev/null 2>&1; then
      mv -f "$F.part" "$F"; echo "busybox $V source: $u (sha256 ok)"; exit 0; fi
    echo "  try $n failed: $u" >&2; sleep $((n * 5))
  done
done
rm -f "$F.part"; echo "could not fetch a verified busybox-$V source" >&2; exit 1
