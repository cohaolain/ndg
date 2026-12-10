#!/bin/sh
# NDG launcher for SCOURGE (github.com/nickles-lee/hkg_SCOURGE). SCOURGE's failsafe loader (etc/initial_root/
# run_stuff_loader.sh) runs run_stuff.sh from the stick root as root, SYNCHRONOUSLY, once per content md5 per boot, with
# USB_DIR = the folder it found it in. Its output goes to SCOURGE's own log in /rw_data, so NDG must not stay attached.
# Two cases (checked against SCOURGE's loader source):
#   - the car's own mount (/media/usb/...): start NDG detached and return at once (the loader keeps polling).
#   - SCOURGE's temporary mount (/run/initial_root_usb, early boot before the car's automount): SCOURGE unmounts it as
#     soon as this script returns, and its md5 gate will not re-run us from the car's mount later. So a detached waiter
#     starts NDG from the car's mount of the SAME stick (same NDG_VER) once it appears (up to 6 min), and we return.
# NDG itself is payload.sh (the SINON entry point). Everything it does is RAM-only, as with SINON.
D="${USB_DIR:-$(cd "$(dirname "$0")" && pwd)}"
[ -f "$D/payload.sh" ] && [ -f "$D/ndg-build.conf" ] || { echo "NDG: payload.sh / ndg-build.conf not found next to run_stuff.sh ($D)"; exit 1; }
SS=setsid; command -v setsid >/dev/null 2>&1 || SS=""
case "$D" in
  /media/*|/run/media/*|/mnt/*)
    cd "$D" && NDG_LAUNCHER=scourge $SS sh ./payload.sh </dev/null >/dev/null 2>&1 &
    echo "NDG: started from $D (detached)"; exit 0;;
esac
V=$(sed -n 's/^NDG_VER=//p' "$D/ndg-build.conf" | head -n 1)
(
  i=0
  while [ $i -lt 180 ]; do
    for d in /media/usb/*/* /media/usb/* /run/media/*/* /run/media/*; do
      [ -f "$d/payload.sh" ] || continue
      [ "$(sed -n 's/^NDG_VER=//p' "$d/ndg-build.conf" 2>/dev/null | head -n 1)" = "$V" ] || continue
      cd "$d" && NDG_LAUNCHER=scourge exec sh ./payload.sh
    done
    sleep 2; i=$((i + 1))
  done
) </dev/null >/dev/null 2>&1 &
echo "NDG: $D is SCOURGE's temporary mount - waiting (detached) for the car to mount this stick, then starting NDG from there"
exit 0
