#!/bin/sh
# MENU-HIDE: 1   (driven from NDG Settings › Build; still runnable by hand)
# MENU-TITLE: Switch build (next plug)
# MENU-DESC: Runs the other NDG build on this stick from the next plug / start. Nothing changes until then.
# A stick can carry several builds: one in the root, others in <root>/NDG-<id>/ (tooling/deploy-to-stick.sh --both).
# <root>/ndg-switch.conf (BUILD=<id>) picks the one payload.sh runs; this script toggles it and keeps
# /tmp/.ndg_builds.json up to date for the hub:  {"here":id,"next":id,"builds":[{"id","name","ver"}]}.
#   core/switch-build.sh            switch to the next build in the list (two builds = the other one)
#   core/switch-build.sh status     only (re)write /tmp/.ndg_builds.json (payload.sh, at every plug)
# Writes only <root>/ndg-switch.conf on the stick and /tmp. Never touches the car.
if [ "${1:-}" = status ]; then        # at every plug: no per-run log folder, output goes to the caller (session.log)
  NDG_DIR=$(cd "$(dirname "$0")" && pwd); USB_ROOT=$(cat /tmp/.ndg_stick_dir 2>/dev/null); [ -n "$USB_ROOT" ] || USB_ROOT=$(cd "$NDG_DIR/../.." && pwd); L=/dev/stdout
else NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"; fi
HERE_B="$USB_ROOT"                                            # the build folder this script belongs to
ROOT="${NDG_STICK_ROOT:-}"
if [ -z "$ROOT" ]; then
  case "$(basename "$HERE_B")" in NDG-*) [ -f "$HERE_B/../payload.sh" ] && ROOT=$(cd "$HERE_B/.." && pwd);; esac
  [ -z "$ROOT" ] && ROOT="$HERE_B"
fi
bv(){ sed -n "s/^$2=//p" "$1/ndg-build.conf" 2>/dev/null | head -n 1 | tr -d '"\\' | tr -d '[:cntrl:]'; }
IDS=""; J=""
for d in "$ROOT" "$ROOT"/NDG-*; do
  [ -f "$d/ndg-build.conf" ] && [ -f "$d/payload.sh" ] || continue
  i=$(bv "$d" NDG_BUILD); [ -n "$i" ] || continue
  [ "$d" != "$ROOT" ] && [ "$(basename "$d")" != "NDG-$i" ] && continue   # a sub-build must sit in NDG-<its id>
  case " $IDS " in *" $i "*) continue;; esac
  IDS="$IDS $i"; J="${J:+$J,}{\"id\":\"$i\",\"name\":\"$(bv "$d" NDG_NAME)\",\"ver\":\"$(bv "$d" NDG_VER)\"}"
done
ME=$(bv "$HERE_B" NDG_BUILD); ROOTB=$(bv "$ROOT" NDG_BUILD)
NEXT=$(sed -n 's/^BUILD=\([a-z0-9-]*\).*$/\1/p' "$ROOT/ndg-switch.conf" 2>/dev/null | head -n 1)
case " $IDS " in *" $NEXT "*) ;; *) NEXT=$ROOTB;; esac          # no / unknown switch file = the root build
if [ "${1:-}" != status ]; then
  set -- $IDS; [ $# -ge 2 ] || { echo "REFUSED: only one build on this stick ($IDS) - deploy another with deploy-to-stick.sh --both" >>"$L"; exit 3; }
  NEW=$1; f=0; for i in $IDS; do [ $f = 1 ] && { NEW=$i; break; }; [ "$i" = "$NEXT" ] && f=1; done
  printf '# NDG: which build on this stick runs at the next plug (root = %s; others in NDG-<id>/). Written by the hub.\nBUILD=%s\n' "$ROOTB" "$NEW" > "$ROOT/ndg-switch.conf.tmp" \
    && mv -f "$ROOT/ndg-switch.conf.tmp" "$ROOT/ndg-switch.conf" && sync
  echo "build switch: next plug runs '$NEW' (was '$NEXT'; this session '$ME')" >>"$L"; NEXT=$NEW
fi
printf '{"here":"%s","next":"%s","builds":[%s]}\n' "$ME" "$NEXT" "$J" > /tmp/.ndg_builds.json.tmp && mv -f /tmp/.ndg_builds.json.tmp /tmp/.ndg_builds.json
echo "builds on this stick:$IDS · this session: $ME · next plug: $NEXT" >>"$L"
exit 0
