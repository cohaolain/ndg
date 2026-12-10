#!/bin/sh
# MENU-HIDE: 1   (driven by the Android Auto page: "This destination is a charger")
# MENU-TITLE: AA: this destination is a charger
# MENU-DESC: Adds the current Android Auto destination to the charger list, so Maps -> battery preconditioning recognises it next time.
# Passive: no CAN, no AppProjection change. Writes ONE line to /tmp/.ndg_chargers.ram (RAM, read by the relay at once) and to
# <stick>/ndg-chargers.conf (the stick's own list, kept for the next plug). The name comes from the phone's record
# (/tmp/.ndg_aa_nav.json dest_name); nothing is invented. Max 80 bytes, '#' and control characters dropped, no duplicates.
NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"
REC=/tmp/.ndg_aa_nav.json; RAM=/tmp/.ndg_chargers.ram; STK="$USB_ROOT/ndg-chargers.conf"
N=$(sed -n 's/.*"dest_name":"\([^"]*\)".*/\1/p' "$REC" 2>/dev/null | head -n 1 | tr -d '#\r\t' | cut -c1-80)
if [ -z "$N" ]; then echo "### no destination name in the phone's record (guidance off?) - nothing added" >>"$L"; exit 3; fi
for f in "$RAM" "$STK"; do
  [ -f "$f" ] || : > "$f" 2>/dev/null
  if grep -qixF "$N" "$f" 2>/dev/null; then echo "already listed in $f: $N" >>"$L"
  else echo "$N" >> "$f" 2>/dev/null && echo "added to $f: $N" >>"$L" || echo "could not write $f" >>"$L"; fi
done
chmod 666 "$RAM" 2>/dev/null; sync
echo "### charger marked: $N" >>"$L"
