#!/bin/sh
# READ-ONLY. Wireless CarPlay/AA preconditions: vbtd variant, 5GHz/ch149, connman, AppSetup nop byte.
. "$(dirname "$0")/_common.sh"
sec "PROJECTION readiness (read-only; nothing enabled)"
echo "pcb_version = $(cat /sys/module/micom/parameters/pcb_version 2>/dev/null) (11/12 => vbtd-63, else vbtd-51)" >>"$L"
echo "active vbtd = $(readlink -f /tmp/vbtd 2>/dev/null)" >>"$L"
T 4 iw reg get 2>/dev/null | grep -iE 'country|57[0-9]{2}|53[0-9]{2}|DFS|5[0-9]{3} MHz' | head >>"$L"
T 5 connmanctl technologies 2>/dev/null | grep -iE 'wifi|tether|power' >>"$L"
AP=$(pidof AppSetup 2>/dev/null | tr ' ' '\n' | head -1)
if [ -n "$AP" ]; then base=$(grep -m1 '/app/bin/AppSetup' /proc/$AP/maps 2>/dev/null | cut -d- -f1)
  echo "AppSetup pid=$AP base=0x${base:-?}" >>"$L"
  [ -n "$base" ] && { va=$((0x$base + 0x3B021B)); echo -n "  nop-site bytes (expect e850c04800): " >>"$L"; dd if=/proc/$AP/mem bs=1 skip=$va count=5 2>/dev/null | od -An -tx1 >>"$L"; }
else echo "AppSetup not running" >>"$L"; fi
for f in /app/bin/AppProjection /app/bin/iAP2Service-2.0 /app/bin/mdnsd /app/lib/liblinux-head-unit.so /app/lib/libCarPlayAppFramework.so; do echo "  $f: $([ -e "$f" ] && echo present || echo MISSING)" >>"$L"; done
echo "qml plugins: folderlistmodel=$([ -e /usr/lib/qt5/qml/Qt/labs/folderlistmodel/qmldir ] && echo y || echo n) localstorage=$([ -e /usr/lib/qt5/qml/QtQuick/LocalStorage/qmldir ] && echo y || echo n)" >>"$L"
finish 0
