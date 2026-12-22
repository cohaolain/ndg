# NDG launcher for usb2root (github.com/CloudPapi/gen5w-s5w_l-usb2root).
# usb2root runs YOUR script (its poc.sh, encrypted into VarUpgrade with its encrypt_ter.py) as root when the stick is plugged
# in. To start NDG from it, paste the body of ndg_start() below into poc.sh's payload() function, build VarUpgrade with
# usb2root's own tools, and put VarUpgrade on the NDG stick next to payload.sh. It finds the NDG stick (payload.sh +
# ndg-build.conf) and starts NDG detached, exactly as SINON would. NDG itself writes nothing persistent; usb2root's own
# bootstrap (copying poc.sh to /rw_data/om) is usb2root's design, not NDG's.
ndg_start(){
  for d in /media/usb/*/* /media/usb/* /run/media/*/* /mnt/*; do
    [ -f "$d/payload.sh" ] && [ -f "$d/ndg-build.conf" ] || continue
    cd "$d" && NDG_LAUNCHER=usb2root setsid sh ./payload.sh </dev/null >/dev/null 2>&1 &
    # usb2root fires at plug-in, when AppHomeScreen is already up and Settings may have been opened. AppHomeScreen
    # builds and caches the Settings grid on first open; on the eco3.0 QML tree (Ioniq 5/6, EV6) a grid cached
    # before the bind is never re-read, so the bound NDG tile stays invisible until AppHomeScreen restarts. Once
    # the bind is live, run NDG's own reload-homescreen.sh (terminate + relaunch via AppLauncher; RAM-only) - ONLY
    # WHILE PARKED (gear P, speed < 1 km/h, two fresh samples of NDG's can-rx feed /tmp/.ndg_fast.json), so the
    # 5-10 s screen restart can never happen while driving. Not parked / no CAN feed: skipped for this boot.
    # Lock: at most one reload per boot (usb2root's ~60 s VarUpgrade re-fires cannot retry it).
    # ERIS is the preferred launcher for these cars from now on (it starts NDG at boot, before Settings can be opened), so
    # this is for usb2root installs only and may change: the likely next step is to reload only when the tile is really
    # missing, instead of once on every boot.
    setsid sh -c '
      mkdir /tmp/.ndg_reload.lock 2>/dev/null || exit 0
      H=0; i=0
      while [ $i -lt 45 ]; do
        sleep 2; i=$((i+1))
        grep -qF "qml_eco3.0/HomeScreen/Screen_HomeScreen_Submenu_Setup.qml" /proc/mounts 2>/dev/null && { H=1; break; }
      done
      [ "$H" = 1 ] || { rmdir /tmp/.ndg_reload.lock 2>/dev/null; exit 0; }
      # parked: fresh /tmp/.ndg_fast.json, p.prnd 1 = P (3D-High 0x036 / 2D 0x490 mapping), top-level spd (km/h) < 1
      parked(){
        F=/tmp/.ndg_fast.json; [ -f "$F" ] || return 1
        mt=$(stat -c %Y "$F" 2>/dev/null); nt=$(date +%s 2>/dev/null)
        [ -n "$mt" ] && [ -n "$nt" ] && [ $((nt - mt)) -le 3 ] || return 1
        J=$(cat "$F" 2>/dev/null)
        SP=$(printf "%s" "$J" | sed -n "s/.*\"spd\":\([0-9][0-9.]*\).*/\1/p" | head -n 1)
        PR=$(printf "%s" "$J" | sed -n "s/.*\"prnd\":\([-0-9][0-9]*\).*/\1/p" | head -n 1)
        [ "$PR" = "1" ] || return 1
        case "$SP" in 0|0.*) return 0;; *) return 1;; esac   # under 1 km/h, without awk (awk -v is unreliable on the head unit busybox; jorfermo, PR #10)
      }
      P=0; j=0
      while [ $j -lt 30 ]; do
        sleep 2; j=$((j+1))
        if parked; then P=$((P+1)); [ $P -ge 2 ] && break; else P=0; fi
      done
      [ $P -ge 2 ] || exit 0
      sleep 1
      parked || exit 0
      R=/tmp/.ndg_rt/modules/core/reload-homescreen.sh
      [ -f "$R" ] && { sh "$R" >/dev/null 2>&1 || rmdir /tmp/.ndg_reload.lock 2>/dev/null; }
    ' </dev/null >/dev/null 2>&1 &
    return 0
  done
  return 1
}
ndg_start
