#!/bin/sh
# MENU-TITLE: Screen video recording: start / stop
# MENU-DESC: Toggle. Records the head-unit display as a video (default 10 fps) to recordings/screen/<time>/rec_<time>.mkv. Keeps recording during Android Auto. Includes the reversing camera (Weston composites it). RAM-only.
# How: injects bin/ndg_wrec.so into the running weston (ndg_inject, ptrace dlopen; nothing on disk changes). The helper
# hooks output->frame_signal (as weston's own recorder does), reads each frame with the renderer's read_pixels at a
# capped rate, and streams raw frames through a FIFO in /run into an out-of-process gst-launch-1.0 encoder:
#   WREC_ENC=auto (default): Intel HW H.264 (mfxh264enc) if a short self-test passes, else MJPEG (jpegenc)
#   WREC_ENC=h264 | jpeg     force one
# Settings (ndg-settings.conf -> /tmp/.ndg_settings.conf): WREC_FPS (1..30, default 10), WREC_HALF (1 = 960x360,
# about 4x less encode CPU), WREC_Q (JPEG quality, default 70), WREC_ENC (auto|h264|jpeg).
# Stops by itself when the stick is removed or has < 500 MB free. Stop = tap again (or 99-revert).
# Status: /tmp/.ndg_wrec_status (shown on the Tweaks "Screen recording" card); logs in recordings/screen/<time>/wrec_*.log.
# Non-persistent: the helper lives in weston's memory until weston restarts; the encoder writes only to the stick.
PIDF=/tmp/.ndg_wrec.pid; STF=/tmp/.ndg_wrec_status; STOP=/tmp/.ndg_wrec_stop
D=/run/ndg_wrec; CMD=$D/cmd; WLOG=$D/wrec.log
EXP_WESTON=e2e4ab38bfc5321c829781e3ebb60531cadce84b16cccdfcbe373921e5b2ea00
EXP_GLR=7c79a9f8849859526bf302225a185dbba22ed601c9d20be945858ea869c515ad
st(){ echo "$*" > "$STF"; }

# ---------------------------------------------------------------- toggle off
p=$(cat "$PIDF" 2>/dev/null)
if [ -n "$p" ] && [ -d "/proc/$p" ]; then
  touch "$STOP"; i=0; while [ $i -lt 25 ] && [ -d "/proc/$p" ]; do sleep 1; i=$((i+1)); done
  echo "screen video stopped ($(cat "$STF" 2>/dev/null))"; exit 0; fi

setv(){ sed -n "s/^$1=\([0-9A-Za-z]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
FPS=$(setv WREC_FPS); [ -n "$FPS" ] && [ "$FPS" -ge 1 ] 2>/dev/null && [ "$FPS" -le 30 ] 2>/dev/null || FPS=10
HALF=$(setv WREC_HALF); [ "$HALF" = 1 ] || HALF=0
Q=$(setv WREC_Q); [ -n "$Q" ] && [ "$Q" -ge 10 ] 2>/dev/null && [ "$Q" -le 95 ] 2>/dev/null || Q=70
ENC=${WREC_ENC:-$(setv WREC_ENC)}; case "$ENC" in h264|jpeg) ;; *) ENC=auto;; esac
RD=$(cat /tmp/.ndg_rec_dir 2>/dev/null); [ -n "$RD" ] || RD="$(cat /tmp/.ndg_stick_dir 2>/dev/null)/recordings" # recordings/screen/<plug ts>/
RT=$(cat /tmp/.ndg_session_ts 2>/dev/null); [ -n "$RT" ] || RT=$(date +%Y%m%d-%H%M%S 2>/dev/null)
SESS="$RD/screen/$RT"; [ -f /tmp/.ndg_nousb ] && { mkdir -p /tmp/.ndg_nolog; SESS=/tmp/.ndg_nolog/screen; }   # stick pulled: RAM
USB="$(cd "$(dirname "$0")/../.." && pwd)"; BIN="$USB/bin"
OUTD="$SESS"; mkdir -p "$OUTD" || { st "error: cannot create $OUTD"; exit 2; }
T0=$(date +%H%M%S 2>/dev/null || cut -d. -f1 /proc/uptime); L="$OUTD/wrec_$T0.log"
lg(){ echo "[$(date +%H:%M:%S 2>/dev/null)] $*" >>"$L"; }
fail(){ st "error: $*"; lg "FAIL: $*"; echo "screen video: $*"; exit "${2:-3}"; }
# shell watchdog (the car's busybox has no `timeout`)
T(){ _t=$1; shift; "$@" & _tp=$!; ( sleep "$_t"; kill -9 "$_tp" 2>/dev/null ) >/dev/null 2>&1 & _tw=$!; wait "$_tp" 2>/dev/null; _tr=$?; kill "$_tw" 2>/dev/null; return "$_tr"; }

# ---------------------------------------------------------------- guards
lg "== 68 screen video start: fps=$FPS half=$HALF enc=$ENC q=$Q"
P=""; for x in $(pidof weston 2>/dev/null) $(pidof weston.real 2>/dev/null); do P=$x; break; done   # weston.real = VM wrapper
[ -n "$P" ] || fail "weston not running"
# fingerprint the binary the process actually runs (+ gl-renderer.so if it is the renderer in use)
got=$(sha256sum "/proc/$P/exe" 2>/dev/null | cut -c1-64); [ "$got" = "$EXP_WESTON" ] || fail "weston differs from the validated build" 2
if grep -q "/gl-renderer.so" "/proc/$P/maps" 2>/dev/null; then
  got=$(sha256sum /usr/lib/weston/gl-renderer.so 2>/dev/null | cut -c1-64); [ "$got" = "$EXP_GLR" ] || fail "gl-renderer.so differs from the validated build" 2
fi
lg "weston pid=$P fingerprints OK TracerPid=$(sed -n 's/^TracerPid:[[:space:]]*//p' /proc/$P/status)"
command -v gst-launch-1.0 >/dev/null 2>&1 || fail "gst-launch-1.0 missing"
[ -f "$BIN/ndg_wrec.so" ] && [ -f "$BIN/ndg_inject" ] || fail "bin/ndg_wrec.so or bin/ndg_inject missing on the stick"
fk=$(df -Pk "$OUTD" 2>/dev/null | tail -n 1 | sed 's/  */ /g' | cut -d' ' -f4)
[ "${fk:-0}" -ge 512000 ] 2>/dev/null || fail "stick has < 500 MB free"

# ---------------------------------------------------------------- stage on an exec-capable tmpfs (stick is noexec)
STG=""; for c in /run /tmp; do
  fs=""; o=""; while read -r _d mp t opts _r; do [ "$mp" = "$c" ] && { fs="$t"; o="$opts"; }; done < /proc/mounts
  [ "$fs" = tmpfs ] || continue
  case ",$o," in *,noexec,*) ;; *) STG="$c/.ndg_wrec_bin"; break;; esac
done
[ -n "$STG" ] || fail "no exec-capable tmpfs"
mkdir -p "$STG" "$D"; chmod 755 "$STG"; chmod 700 "$D"
# copy + rename (new inode): NEVER overwrite a .so in place while weston has it mapped (its live code would change)
for f in ndg_inject ndg_wrec.so; do cp "$BIN/$f" "$STG/.$f.new" && mv -f "$STG/.$f.new" "$STG/$f" || fail "copy to $STG failed"; done
chmod 755 "$STG/ndg_inject"; chmod 644 "$STG/ndg_wrec.so"
command -v chsmack >/dev/null 2>&1 && chsmack -a '*' "$STG" "$STG/ndg_wrec.so" "$D" >/dev/null 2>&1

# ---------------------------------------------------------------- inject (once per weston lifetime)
if grep -q ndg_wrec.so /proc/$P/maps 2>/dev/null; then lg "helper already loaded in weston $P"
else
  st "starting: loading helper into weston"
  T 30 "$STG/ndg_inject" "$P" "$STG/ndg_wrec.so" >>"$L" 2>&1; rc=$?
  [ -d "/proc/$P" ] || fail "WESTON DIED during injection (rc=$rc)" 5
  grep -q ndg_wrec.so /proc/$P/maps 2>/dev/null || fail "inject failed (rc=$rc)" 5
fi
i=0; while [ $i -lt 10 ] && ! grep -q "worker: ready\|validation FAILED\|REFUSE" "$WLOG" 2>/dev/null; do sleep 1; i=$((i+1)); done
grep -q "armed:" "$WLOG" 2>/dev/null || { cp "$WLOG" "$OUTD/wrec_helper_$T0.log" 2>/dev/null; fail "helper refused (layout check) - see wrec_helper log" 6; }
[ -p "$CMD" ] || fail "helper command FIFO missing"

# ---------------------------------------------------------------- probe geometry/format
rm -f "$D/info"; echo probe > "$CMD"
i=0; while [ $i -lt 5 ] && [ ! -s "$D/info" ]; do sleep 1; i=$((i+1)); done
[ -s "$D/info" ] || fail "probe failed"
W=$(sed -n 's/^W=//p' "$D/info"); H=$(sed -n 's/^H=//p' "$D/info"); FMT=$(sed -n 's/^FMT=//p' "$D/info")
lg "probe: $(tr '\n' ' ' < "$D/info")"
FB=$((W * H * 4))

# ---------------------------------------------------------------- encoder (registry cache in RAM, not in $HOME)
export GST_REGISTRY=/tmp/.ndg_gst_registry.bin GST_REGISTRY_FORK=no
SCALE=""; [ "$HALF" = 1 ] && SCALE="videoscale ! video/x-raw,width=$((W / 2)),height=$((H / 2)) !"
if [ "$ENC" != jpeg ]; then
  if T 20 gst-launch-1.0 -q --gst-disable-segtrap videotestsrc num-buffers=10 ! video/x-raw,width=$W,height=$H,format=NV12,framerate=$FPS/1 \
       ! mfxh264enc ! h264parse ! fakesink >>"$L" 2>&1; then ENC=h264
  else [ "$ENC" = h264 ] && fail "mfxh264enc self-test failed"; ENC=jpeg; fi
fi
OUTF="$OUTD/rec_$T0.mkv"
if [ "$ENC" = h264 ]; then
  PIPE="videoconvert ! $SCALE video/x-raw,format=NV12 ! mfxh264enc ! h264parse ! matroskamux ! filesink location=$OUTF"
else
  PIPE="$SCALE videoconvert ! video/x-raw,format=I420 ! jpegenc quality=$Q ! matroskamux ! filesink location=$OUTF"
fi
lg "encoder=$ENC pipeline: fdsrc ! videoparse format=$FMT width=$W height=$H framerate=$FPS/1 ! $PIPE"
FIFO=$D/frames; rm -f "$FIFO"; mkfifo -m 600 "$FIFO" || fail "mkfifo failed"
NICE=""; command -v nice >/dev/null 2>&1 && NICE="nice -n 10"
sh -c "exec $NICE gst-launch-1.0 -q fdsrc fd=0 blocksize=$FB ! videoparse format=$FMT width=$W height=$H framerate=$FPS/1 ! $PIPE" \
   < "$FIFO" >>"$L" 2>&1 &
GP=$!
echo "start $FIFO $FPS" > "$CMD"
i=0; while [ $i -lt 8 ] && ! grep -q "^on:\|^error:" "$D/status" 2>/dev/null; do sleep 1; i=$((i+1)); done
if ! grep -q "^on:" "$D/status" 2>/dev/null; then
  kill "$GP" 2>/dev/null; e=$(cat "$D/status" 2>/dev/null); cp "$WLOG" "$OUTD/wrec_helper_$T0.log" 2>/dev/null
  fail "helper did not start (${e:-no status})" 7
fi
lg "recording -> $OUTF (gst pid $GP)"

# ---------------------------------------------------------------- background monitor (returns the tap at once)
rm -f "$STOP"
( why=stopped
  while :; do
    [ -f "$STOP" ] && break
    [ -d "/proc/$GP" ] || { why="encoder exited"; break; }
    [ -d "$OUTD" ] || { why="stick removed"; break; }
    fk=$(df -Pk "$OUTD" 2>/dev/null | tail -n 1 | sed 's/  */ /g' | cut -d' ' -f4)
    [ "${fk:-0}" -lt 512000 ] 2>/dev/null && { why="stick has < 500 MB free"; break; }
    s=$(cat "$D/status" 2>/dev/null)
    case "$s" in on:*) sz=$(ls -l "$OUTF" 2>/dev/null | sed 's/  */ /g' | cut -d' ' -f5); st "on: $ENC $(echo "$s" | cut -d' ' -f2-4) $((${sz:-0} / 1048576)) MB -> $(basename "$OUTF")";;
                 off:*|error:*) why="helper: $s"; break;; esac
    sleep 2
  done
  echo stop > "$CMD"            # unlinks the listener on weston's main thread + closes the FIFO = EOS for gst
  i=0; while [ $i -lt 20 ] && [ -d "/proc/$GP" ]; do sleep 1; i=$((i+1)); done
  [ -d "/proc/$GP" ] && { kill "$GP" 2>/dev/null; lg "gst did not finish in 20 s - killed (mkv still playable)"; }
  sleep 1; fin=$(cat "$D/status" 2>/dev/null)
  lg "stop ($why): $fin"; cp "$WLOG" "$OUTD/wrec_helper_$T0.log" 2>/dev/null; sync
  st "off: $why - $(basename "$OUTF") (${fin#off: })"
  rm -f "$STOP" "$PIDF" "$FIFO" ) </dev/null >/dev/null 2>&1 &
echo $! > "$PIDF"
st "on: $ENC starting -> $(basename "$OUTF")"
echo "screen video started: $ENC ${W}x${H}@${FPS} -> $OUTF"
