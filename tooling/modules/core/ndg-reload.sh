#!/bin/sh
# MENU-HIDE: 1   (Tools page)
# MENU-TITLE: Reload NDG (settings + pages)
# MENU-DESC: Re-reads ndg-settings.conf from the stick and refreshes the hub pages from the stick. No restart; RAM-only.
# For "I edited something on the stick" or "a page looks stale". The home-screen tile itself needs 61.
NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"   # no D-Bus needed here
SETC="$USB_ROOT/ndg-settings.conf"; TAPDIR=/tmp/.ndg_tap; HSD=/tmp/.ndg_hs
sec "settings"
grep -E '^[A-Z][A-Z0-9_]{1,40}=[0-9]+' "$SETC" 2>/dev/null | sed 's/[^A-Z_0-9=].*//' > /tmp/.ndg_settings.conf
grep -E '^[A-Z][A-Z0-9_]{1,40}=[0-9]+' "$USB_ROOT/ndg-settings.default.conf" 2>/dev/null | sed 's/[^A-Z_0-9=].*//' | while IFS='=' read -r _k _v; do
  grep -q "^$_k=" /tmp/.ndg_settings.conf 2>/dev/null || echo "$_k=$_v" >> /tmp/.ndg_settings.conf; done   # defaults for missing keys
setv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
cat /tmp/.ndg_settings.conf >>"$L"
# >>> mod:android-auto
_d=$(setv AA_DPI); case "$_d" in ''|*[!0-9]*) _d=240;; esac
if [ "$_d" -ge 100 ] && [ "$_d" -le 400 ] && [ "$_d" != 240 ]; then echo "$_d" > /tmp/.ndg_aa_dpi; else rm -f /tmp/.ndg_aa_dpi; fi
# <<< mod:android-auto
# hub choice files: the newest-read file per key must be the current value (list = /tmp/.ndg_choices, made by payload.sh)
if [ -d "$TAPDIR/aa" ]; then while read -r k ch; do v=$(setv $k); [ -f "$TAPDIR/aa/${k}_$v" ] && cat "$TAPDIR/aa/${k}_$v" >/dev/null; done < /tmp/.ndg_choices; fi
sec "hub pages"
if [ -d "$HSD" ] && [ -d "$USB_ROOT/homescreen-pages" ]; then
  n=0; for f in "$USB_ROOT"/homescreen-pages/Ndg*.qml "$USB_ROOT"/homescreen-pages/*.js "$USB_ROOT"/homescreen-pages/*.json; do [ -f "$f" ] || continue; cmp -s "$f" "$HSD/$(basename "$f")" || { cp "$f" "$HSD/" && n=$((n+1)); }; done
  echo "$n page file(s) refreshed in $HSD (re-open the page; NdgHub itself changes need 61)" >>"$L"
else echo "hub not bound this boot (skip)" >>"$L"; fi
# >>> mod:power-widget
sec "split-screen widget"
sh "$NDG_MODS/power-widget/widget.sh" >>"$L" 2>&1
# <<< mod:power-widget
finish 0
