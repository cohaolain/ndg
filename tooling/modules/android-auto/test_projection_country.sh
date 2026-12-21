#!/bin/sh
# Host regression for the shared Android Auto / CarPlay AP country resolver.
# The production script writes two /tmp files; preserve any pre-existing files.
set -eu
unset AA_AP_COUNTRY
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
T=$(mktemp -d)
for name in .ndg_ap_country .ndg_aa_ssid; do
  if [ -e "/tmp/$name" ]; then cp "/tmp/$name" "$T/$name.saved"; fi
done
cleanup() {
  for name in .ndg_ap_country .ndg_aa_ssid; do
    if [ -e "$T/$name.saved" ]; then cp "$T/$name.saved" "/tmp/$name"; else rm -f "/tmp/$name"; fi
  done
  rm -rf "$T"
}
trap cleanup EXIT HUP INT TERM
mkdir "$T/stick"
check() {
  expected=$1
  actual=$(cat /tmp/.ndg_ap_country)
  [ "$actual" = "$expected" ] || { echo "country: expected $expected, got $actual" >&2; exit 1; }
}
printf 'COUNTRY=au\n' > "$T/stick/ndg-projection.conf"
USB_ROOT="$T/stick" sh -c '. "$1"; [ "$PROJ_COUNTRY" = AU ]' sh "$SCRIPT_DIR/projection-config.sh"
check AU
AA_AP_COUNTRY=GB USB_ROOT="$T/stick" sh -c '. "$1"; [ "$PROJ_COUNTRY" = GB ]' sh "$SCRIPT_DIR/projection-config.sh"
check GB
printf 'COUNTRY=INVALID\n' > "$T/stick/ndg-projection.conf"
USB_ROOT="$T/stick" sh -c '. "$1"; [ "$PROJ_COUNTRY" = PT ]' sh "$SCRIPT_DIR/projection-config.sh"
check PT
rm "$T/stick/ndg-projection.conf"
USB_ROOT="$T/stick" sh -c '. "$1"; [ "$PROJ_COUNTRY" = PT ]' sh "$SCRIPT_DIR/projection-config.sh"
check PT
echo 'projection AP country: PASS'
