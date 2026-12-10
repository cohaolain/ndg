#!/bin/sh
# MENU-TITLE: Screen recording (snapshots): start / stop
# MENU-DESC: Toggle. Saves a screenshot of the head-unit display every few seconds to recordings/screen/<time>/ (incl. the reversing camera view if it is drawn by Weston). Records everything incl. Android Auto (SCREEN_SKIP_AA=1 to skip it). RAM-only.
# How: the car's own /usr/libexec/weston-screenshooter (Weston screenshooter protocol; same binary the VM harness uses)
# writes wayland-screenshot.png into $HOME; we point HOME at a tmpfs dir and move each PNG to the stick.
# Settings (ndg-settings.conf): SCREEN_INTERVAL (s, default 3, min 1), SCREEN_SKIP_AA (default 1).
# Cost: one framebuffer read-back + PNG encode per frame (~0.1-0.3 s CPU); 1920x720 UI PNGs ~0.1-0.4 MB.
# Video afterwards (server): ffmpeg -framerate 2 -pattern_type glob -i 'screen/*.png' -c:v libx264 -pix_fmt yuv420p screen.mp4
PIDF=/tmp/.ndg_screen.pid; STF=/tmp/.ndg_screen_status; STOP=/tmp/.ndg_screen_stop
p=$(cat "$PIDF" 2>/dev/null)
if [ -n "$p" ] && [ -d "/proc/$p" ]; then
  touch "$STOP"; i=0; while [ $i -lt 15 ] && [ -d "/proc/$p" ]; do sleep 1; i=$((i+1)); done
  echo "screen recording stopped ($(cat "$STF" 2>/dev/null))"; exit 0; fi
setv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
IV=$(setv SCREEN_INTERVAL); [ -n "$IV" ] && [ "$IV" -ge 1 ] 2>/dev/null || IV=3
SKIP=$(setv SCREEN_SKIP_AA); [ -n "$SKIP" ] || SKIP=0 # default: record AA too (the maintainer)
RD=$(cat /tmp/.ndg_rec_dir 2>/dev/null); [ -n "$RD" ] || RD="$(cat /tmp/.ndg_stick_dir 2>/dev/null)/recordings" # recordings/screen/<plug ts>/
RT=$(cat /tmp/.ndg_session_ts 2>/dev/null); [ -n "$RT" ] || RT=$(date +%Y%m%d-%H%M%S 2>/dev/null)
SESS="$RD/screen/$RT"; [ -f /tmp/.ndg_nousb ] && { mkdir -p /tmp/.ndg_nolog; SESS=/tmp/.ndg_nolog/screen; }   # stick pulled: RAM
OUTD="$SESS"; mkdir -p "$OUTD" || { echo "cannot create $OUTD"; exit 2; }
SHOT=/usr/libexec/weston-screenshooter; [ -x "$SHOT" ] || { echo "weston-screenshooter missing"; exit 3; }
W=/tmp/.ndg_shot; mkdir -p "$W"
RT=/var/run/user/root; [ -S "$RT/wayland-0" ] || RT=/run/user/root
rm -f "$STOP"
( echo $$ > /dev/null
  n=0; skipped=0; fail=0
  while [ ! -f "$STOP" ]; do
    [ -d "$OUTD" ] || break        # stick removed
    if [ "$SKIP" = 1 ] && grep -q "PHONE CONNECTED\|PHONE_TCP_CONNECTED" /tmp/.ndg_aa_status 2>/dev/null; then
      skipped=$((skipped+1)); echo "paused: Android Auto connected ($n saved, $skipped skipped)" > "$STF"; sleep "$IV"; continue; fi
    fk=$(df -Pk "$OUTD" 2>/dev/null | tail -n 1 | sed 's/  */ /g' | cut -d' ' -f4)
    [ "${fk:-0}" -lt 512000 ] 2>/dev/null && { echo "stopped: stick has < 500 MB free ($n saved)" > "$STF"; break; }
    rm -f "$W/wayland-screenshot.png"
    ( cd "$W" && HOME="$W" XDG_RUNTIME_DIR="$RT" WAYLAND_DISPLAY=wayland-0 "$SHOT" ) >"$W/last.log" 2>&1 &
    sp=$!; k=0; while [ $k -lt 10 ] && [ -d /proc/$sp ]; do sleep 1; k=$((k+1)); done; kill -9 $sp 2>/dev/null
    if [ -s "$W/wayland-screenshot.png" ]; then n=$((n+1)); fail=0
      mv -f "$W/wayland-screenshot.png" "$OUTD/$(printf '%05d' $n)_$(date +%H%M%S 2>/dev/null).png"
      echo "on: $n frames, every ${IV}s -> $OUTD" > "$STF"
    else fail=$((fail+1)); echo "error: no screenshot ($(tr -d '\n' < "$W/last.log" | cut -c1-120)) x$fail" > "$STF"
      [ $fail -ge 5 ] && break; fi
    sleep "$IV"
  done
  [ -f "$STOP" ] && echo "off: $n frames saved in $OUTD" > "$STF"; rm -f "$STOP" "$PIDF" ) </dev/null >/dev/null 2>&1 &
echo $! > "$PIDF"
echo "screen recording started: every ${IV}s -> $OUTD (skip while AA connected: $SKIP)"
