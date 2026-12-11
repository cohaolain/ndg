#!/bin/sh
# Build LIVI's iAP2 accessory worker as a static x86-64 binary for the head unit.
set -eu
ROOT=$(cd "$(dirname "$0")/../../.." && pwd)
SRC="$ROOT/tooling/modules/carplay/iap2bt"
OUT="$ROOT/tooling/bin/iap2bt"
command -v cargo >/dev/null 2>&1 || { echo "cargo is required (stable Rust + x86_64-unknown-linux-musl)" >&2; exit 1; }
cargo build --locked --release --target x86_64-unknown-linux-musl --manifest-path "$SRC/Cargo.toml"
mkdir -p "$(dirname "$OUT")"
cp "$SRC/target/x86_64-unknown-linux-musl/release/iap2bt" "$OUT"
strip "$OUT" 2>/dev/null || true
file "$OUT"
# musl links as "static-pie linked" (not the literal "statically linked"); accept either, and
# reject anything with a dynamic interpreter, since the car's runtime has no musl loader.
file "$OUT" | grep -Eq 'static-pie linked|statically linked' || { echo "iap2bt must be static for the car's runtime" >&2; exit 1; }
if command -v readelf >/dev/null 2>&1; then
  readelf -l "$OUT" 2>/dev/null | grep -q 'INTERP' && { echo "iap2bt has a dynamic interpreter; it must be fully static" >&2; exit 1; }
fi
sha256sum "$OUT"
