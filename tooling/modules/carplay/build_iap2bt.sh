#!/bin/sh
# Build iap2bt (the wireless CarPlay iAP2 accessory worker, iap2bt/: LIVI-based, GPL-3.0-or-later) as a static
# x86-64 musl binary into tooling/bin/iap2bt.
#
# Host cargo (stable + x86_64-unknown-linux-musl) is used when present; otherwise the build runs in docker
# (IAP2BT_IMAGE, default rust:1-bookworm, which adds the musl target itself). Crates are fetched from
# crates.io / the LIVI git rev pinned in Cargo.toml, versions locked by Cargo.lock (--locked).
# Reproducible-ish: --remap-path-prefix hides the cargo home and the source path, so no build-host path
# (home folder, server data root) is embedded; the build refuses to finish if one is.
# Env: IAP2BT_JOBS (default 4), IAP2BT_TIMEOUT (seconds, default 1800), IAP2BT_TEST=1 also runs the host tests.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SRC="$ROOT/tooling/modules/carplay/iap2bt"
OUT="$ROOT/tooling/bin/iap2bt"
JOBS=${IAP2BT_JOBS:-4}
TMO=${IAP2BT_TIMEOUT:-1800}
TARGET=x86_64-unknown-linux-musl
mkdir -p "$(dirname "$OUT")"
# the car table (src/cars_gen.rs) comes from ev-model/cars.json; refresh it when python3 is here (it is checked in)
[ "${IAP2BT_IN_DOCKER:-0}" = 1 ] || ! command -v python3 >/dev/null 2>&1 || python3 -I "$ROOT/tooling/modules/ev-model/gen_cars.py" >/dev/null || exit 1

if [ "${IAP2BT_IN_DOCKER:-0}" != 1 ] && ! command -v cargo >/dev/null 2>&1; then
  command -v docker >/dev/null 2>&1 || { echo "iap2bt: needs cargo (stable + $TARGET) or docker" >&2; exit 1; }
  IMG=${IAP2BT_IMAGE:-rust:1-bookworm}
  CH=${IAP2BT_CARGO_HOME:-$ROOT/tooling/builds/out/cargo-home}
  mkdir -p "$CH"
  echo "iap2bt: no host cargo - building in docker ($IMG)"
  exec timeout "$TMO" docker run --rm --name "ndg-iap2bt-$$" -u "$(id -u):$(id -g)" \
    -e HOME=/tmp -e CARGO_HOME=/cargo -e IAP2BT_IN_DOCKER=1 -e IAP2BT_JOBS="$JOBS" -e IAP2BT_TEST="${IAP2BT_TEST:-0}" \
    -v "$CH:/cargo" -v "$ROOT:/ndg" -w /ndg "$IMG" \
    sh -c 'rustup target list --installed 2>/dev/null | grep -q x86_64-unknown-linux-musl || rustup target add x86_64-unknown-linux-musl >/dev/null; sh tooling/modules/carplay/build_iap2bt.sh'
fi

# host cargo (e.g. the CI runner) may lack the musl target: add it when rustup is there
if command -v rustup >/dev/null 2>&1 && ! rustup target list --installed 2>/dev/null | grep -q "^$TARGET\$"; then
  rustup target add "$TARGET" >/dev/null || { echo "iap2bt: rustup target add $TARGET failed" >&2; exit 1; }
fi

CH=${CARGO_HOME:-$HOME/.cargo}
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$SRC/target}"
# no build-host path in the binary: the cargo home and the source map to fixed names
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$CH=/cargo --remap-path-prefix=$SRC=/iap2bt --remap-path-prefix=$ROOT=/ndg"
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-0}
if [ "${IAP2BT_TEST:-0}" = 1 ]; then
  # host tests (no hardware: everything that needs vbtd / the MFi chip / Wi-Fi is not a unit test)
  timeout "$TMO" cargo test --locked -j "$JOBS" --release --target "$TARGET" --manifest-path "$SRC/Cargo.toml"
fi
timeout "$TMO" cargo build --locked -j "$JOBS" --release --target "$TARGET" --manifest-path "$SRC/Cargo.toml"
cp "$CARGO_TARGET_DIR/$TARGET/release/iap2bt" "$OUT.new"
strip "$OUT.new" 2>/dev/null || true
# musl links as "static-pie linked"; reject anything with a dynamic interpreter (the car has no musl loader)
if command -v readelf >/dev/null 2>&1 && readelf -l "$OUT.new" 2>/dev/null | grep -q INTERP; then
  rm -f "$OUT.new"; echo "iap2bt has a dynamic interpreter; it must be fully static" >&2; exit 1
fi
if grep -a -q -e '/home/' -e '/server/data' -e '/root/' "$OUT.new"; then
  rm -f "$OUT.new"; echo "iap2bt embeds a build-host path (remap failed)" >&2; exit 1
fi
if grep -a -q -e '/dev/ttyS' "$OUT.new"; then
  rm -f "$OUT.new"; echo "iap2bt names a UART: the NDG build must not" >&2; exit 1
fi
mv -f "$OUT.new" "$OUT"
chmod 755 "$OUT"
sha256sum "$OUT"
