#!/bin/sh
# dropbear (MIT licence) from upstream source, static (musl), with ONE patch: checkpubkeyperms() returns success, so the
# key directory may live on the car's tmpfs / FAT stick whose permissions dropbear's StrictModes-style walk rejects.
# Output: tooling/bin/dropbear + tooling/bin/dropbearkey.   Usage: third_party/build_dropbear.sh   (needs docker)
set -eu
V=${DROPBEAR_VER:-2026.94}
OUT=$(cd "$(dirname "$0")/../tooling/bin" && pwd)
docker run --rm -v "$OUT":/out alpine:3.20 /bin/sh -euc "
  apk add --no-cache build-base curl bzip2 zlib-dev zlib-static >/dev/null
  cd /tmp && curl -fsSL https://matt.ucc.asn.au/dropbear/releases/dropbear-$V.tar.bz2 | tar xj && cd dropbear-$V
  # the patch (svr-authpubkey.c): first statement of checkpubkeyperms() = return success
  sed -i '/^static int checkpubkeyperms() {/a\\	return DROPBEAR_SUCCESS; /* NDG: key dir on tmpfs/FAT, see features/ssh-enablement */' src/svr-authpubkey.c 2>/dev/null \
    || sed -i '/^static int checkpubkeyperms() {/a\\	return DROPBEAR_SUCCESS;' svr-authpubkey.c
  grep -n -A1 '^static int checkpubkeyperms() {' src/svr-authpubkey.c svr-authpubkey.c 2>/dev/null | grep -q 'return DROPBEAR_SUCCESS' || { echo 'patch did not apply'; exit 1; }
  ./configure --enable-static --disable-wtmp --disable-lastlog >/dev/null
  make -j4 PROGRAMS='dropbear dropbearkey' STATIC=1 >/dev/null
  strip dropbear dropbearkey && cp dropbear dropbearkey /out/ && chown $(id -u):$(id -g) /out/dropbear /out/dropbearkey"
echo "built $OUT/dropbear $OUT/dropbearkey (dropbear $V + checkpubkeyperms patch)"
