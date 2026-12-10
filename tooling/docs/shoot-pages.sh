#!/bin/bash
# Screenshot every hub page in the dev VM, for the README / docs (docs/img/<page>.png).
#
#   tooling/docs/shoot-pages.sh OUTDIR [Page.qml ...]      (no pages = every page in the VM's /tmp/.ndg_hs/ndg_nav.json)
#   OPEN=1 tooling/docs/shoot-pages.sh OUTDIR             (first open the hub: HOME, Settings, the NDG tile)
#
# Needs the full-fat VM with the NDG build installed (see VM_Usage.md) and a VM driver command, $VM (default "vm"), with:
#   $VM run -t SECS 'shell cmd'   root shell in the guest      $VM shot FILE.png   screendump (1920x720)
#   $VM tap X Y                   touch at screen coordinates
# How it moves between pages: the hub reads /tmp/.ndg_goto ("<seq> <Page.qml>", tmpfs) and opens that page. Only this
# script writes the file (over the VM's root shell); the car never has it. Taps are only used to open the hub.
# Screenshots are of the VM (software rendering, replayed CAN data from a real drive): no personal data on screen, but
# check before publishing (Wi-Fi pages list nearby networks; set the VM's scan list to something neutral).
set -u
OUT=${1:?usage: shoot-pages.sh OUTDIR [Page.qml ...]}; shift
VM=${VM:-vm}; WAIT=${WAIT:-3}; mkdir -p "$OUT"
if [ "${OPEN:-0}" = 1 ]; then
  # HOME key (MICOM test key event), then Settings on the all-menus page and the NDG tile (top right of the Settings grid)
  $VM run -t 15 'export DBUS_SYSTEM_BUS_ADDRESS=$(cat /tmp/sysbus_addr 2>/dev/null); for st in 1 0; do dbus-send --system --print-reply --dest=com.lge.car.micom /com/lge/car/micom com.lge.car.micom.can.TestNotifyKeyFrontPannelEvent array:byte:21,$st >/dev/null 2>&1; sleep 0.2; done; echo home' >/dev/null
  sleep 6; $VM tap ${SETTINGS_X:-1418} ${SETTINGS_Y:-480} >/dev/null; sleep 6
  $VM shot "$OUT/settings-grid-with-tile.png" >/dev/null
  $VM tap ${TILE_X:-1750} ${TILE_Y:-130} >/dev/null; sleep 6
fi
if [ $# = 0 ]; then
  set -- $($VM run -t 15 'cat /tmp/.ndg_hs/ndg_nav.json' | python3 -I -c 'import json,sys
t=sys.stdin.read(); j=json.loads(t[t.index("{"):t.rindex("}")+1]); print(" ".join(p["p"] for p in j["pages"]))')
fi
seq=$(date +%s)
for p in "$@"; do
  seq=$((seq + 1))
  $VM run -t 10 "echo '$seq $p' > /tmp/.ndg_goto" >/dev/null
  sleep "$WAIT"
  n=$(basename "$p" .qml); n=${n#Ndg}; n=$(echo "$n" | tr 'A-Z_' 'a-z-')
  $VM shot "$OUT/$n.png" >/dev/null && echo "  $OUT/$n.png"
done
$VM run -t 10 'rm -f /tmp/.ndg_goto' >/dev/null
