#!/bin/sh
# READ-ONLY. Full D-Bus map: names + per-service method/signal introspection (system AND session bus).
. "$(dirname "$0")/../_common.sh"
sec "DBUS names + introspection (system + session)"
T 10 dbus-send --system --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames 2>/dev/null | tr -d '" ' | grep '\.' | sort -u > "$OUT/dbus_names.system.txt"
T 10 dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames 2>/dev/null | tr -d '" ' | grep '\.' | sort -u > "$OUT/dbus_names.session.txt"
echo "system names=$(grep -c . "$OUT/dbus_names.system.txt" 2>/dev/null) session names=$(grep -c . "$OUT/dbus_names.session.txt" 2>/dev/null)" >>"$L"
intro(){ x=$(T 6 dbus-send --system --print-reply --dest="$1" "$2" org.freedesktop.DBus.Introspectable.Introspect 2>/dev/null); [ -z "$x" ] && x=$(T 6 dbus-send --session --print-reply --dest="$1" "$2" org.freedesktop.DBus.Introspectable.Introspect 2>/dev/null); printf '%s' "$x"; }
for s in com.lge.car.micom com.lge.car.credman com.lge.car.automount com.lge.hkmc.avn.appfunc.appphev com.lge.hkmc.avn.appfunc.appInterface com.lge.hkmc.avn.locationmanager net.connman org.ofono; do
  of="$OUT/introspect.$s.txt"; echo "### $s ###" > "$of"
  for o in / /Ihu /Can /Eng /Hdr /Radio /Tmc /Tmu /Audio /PhevInterface /CryptoService /com/lge/car/credman /com/lge/car/credman/service; do
    x=$(intro "$s" "$o"); [ -n "$x" ] && printf '\n== OBJ %s ==\n%s\n' "$o" "$x" >>"$of"
  done
done
echo "introspection -> $OUT/introspect.*.txt" >>"$L"
finish 0
