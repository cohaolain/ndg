#!/bin/sh
# MENU-HIDE: 1   (driven by the hub's Android Auto page toggles via 62, and by payload.sh at plug when AA_CLUSTER_TBT=1 or AA_PRECOND=1/2)
# MENU-TITLE: AA turn-by-turn -> cluster: start
# MENU-DESC: Loads the AA navigation receiver into Android Auto (no restart) and starts the cluster follower. Phone guidance then shows on the cluster's navigation page. Before the phone connects.
# ACTIVE + RAM-only + reboot-reversible. Approval: the maintainer late (AGENTS.md CAN rule, "AA -> cluster turn-by-turn
# WHILE DRIVING"): only 0x115/0x123/0x1E7 + TP 0x49B, only while AA navigation is active AND AA_CLUSTER_TBT=1, values from
# the phone, <= 2 Hz, clear on stop/disconnect, every frame logged (logs/<ts>/CANTX_*.log).
#   1. bin/aa_nav.so -> the RUNNING AppProjection via ndg_inject (as 85 does). It lets the FACTORY code create its own
#      NavigationStatus endpoint at the next AA connection and writes what the phone sends to /tmp/.ndg_aa_nav.json.
#      No CAN, no MICOM, no D-Bus inside AppProjection. Landmarks validated vs libreceiver-lib 124796e1.. / liblinux-head-unit 11048155..
#   2. 58 start -> CANService nav-follow (the only transmitter; idle = no TX).
# TIMING: like the EV model, the service is advertised once per connection -> run BEFORE the phone connects (payload.sh does
#   it at plug). A phone already projecting needs one replug / AA toggle.
# Revert: NDG_REVERT=1 -> follower stopped (clears the cluster) + shim disarmed in place (its routeMessage hook stays while the
#   endpoint lives, swallowing nav messages: the factory handlers lead to an unset app callback). Reboot reverts everything.
# Tunables: AA_NAV_WAIT (s to wait for AppProjection, default 60; plug: 240)  AA_NAV_START (1: send NavigationStatusStart 0x8001)
#   AA_NAV_RAWLOG (200: hex-log the first N raw nav messages)  AA_NAV_WATCH (s to copy the shim log to the stick, default 7200)
#   AA_NAV_DUMP (4000: decoded field dumps of the rich nav messages, discovery)
#   Stick setting AA_NAV_MODE (default 2): the AA protocol version the receiver asks the phone for (one byte in the AA
#   library, RAM-only, wired and wireless). 0 = stock (factory 1.5). 1 = 1.6 (rich 0x8006/0x8007: destination distance /
#   ETA, lanes, waypoints -> Google Maps charger preconditioning). 2 = latest (6.2: everything 1.6 has plus parked video
#   apps; message types the car's 1.5 receiver has no handler for are logged (UNHANDLED) and discarded instead of the
#   factory "unexpected message" reply that makes the phone end the session). This is written to the receiver's config as
#   AA_NAV_AAP16 / AA_NAV_RICH / AA_NAV_LATEST, the keys the binary reads. AA_TBT_VER16=1 (old: via the wireless helper)
#   is no longer needed. AA_NAV_VER=M.m (environment, developer): with mode 2, ask for a specific version above 1.7 to
#   find which step a phone breaks on.
. "$(dirname "$0")/../_common.sh"
BIN="$NDG_CODE/bin"; SO=aa_nav.so
# 260128, 260319, 240710 (community: an Ioniq 5 AU owner's binaries; every landmark validated, 7/7 hooks armed)
EXP_RCV=124796e1c62220f62471d4ea8fb0372fdf90049aca698cd2284c594d26541718,0d71cefcd2b091c00cf6bc027c71b03552151ffa652bfef6d484534b94e5c563,4b676f817032513515967ed2dd308e811b737858b9ad180990fec70336e838dd,70e12aed5a5b5c450ad8498dd5fcf75b2946f5f82f0d52df0a1a9f1e2d6c5561
EXP_LHU=11048155923138422fa3028017172761d6b40810d344d697e87669336ec95267,59c31ae0359a8720e75afc3ee3037c3c18f15ffba71347fb46dd5d9691726865,791a6321ad200be2019906a19170869a676e7067c9402cb7a14b7cca6f1b02aa,8ede4130ca78f39002bb9ef2819f2bda34e6e6778ddf77213b1c408785a93348
SLOG=/tmp/aa_nav.log; FIFO=/tmp/aa_nav.cmd; REC=/tmp/.ndg_aa_nav.json; CONF=/tmp/aa_nav.conf
pidof1(){ for p in $(pidof "$1" 2>/dev/null); do echo "$p"; return; done; }
mark(){ echo "### $*" >>"$L"; printf '%s %s\n' "$(ts)" "$*" > /tmp/.ndg_aa_tbt_status 2>/dev/null; }
loaded(){ [ -n "$1" ] && grep -q "$SO" "/proc/$1/maps" 2>/dev/null; }
fifo_send(){ [ -p "$FIFO" ] || return 1; T 3 sh -c "echo '$1' > $FIFO"; }
S0=0; wait_log(){ i=0; while [ $i -lt "$2" ]; do tail -n +$((S0+1)) "$SLOG" 2>/dev/null | grep -qE "$1" && return 0; sleep 1; i=$((i+1)); done; return 1; }
# copy to a temp name and replace only when the copy is non-empty: a failed or empty read never wipes the stick copy
# (the stick got a 0-byte aa_nav.log after the receiver's old rename-rotation)
# PRIVACY: street / destination text and raw AA payloads are hidden in the stick copies (ndg_scrub nav); LOG_RAW=1 keeps them
cpk(){ ndg_scrub nav < "$1" > "$2.new" 2>/dev/null && [ -s "$2.new" ] && mv -f "$2.new" "$2" || rm -f "$2.new" 2>/dev/null; }
# the logs (up to 2 x 4 MiB, grabbed every 10 s): only the COMPLETE lines added since the last grab go through the filter
# and are appended (a half-written line is never filtered, so a split quote cannot leak). Fewer lines than last time = the
# receiver switched / restarted that file: start the copy again. Line offsets live in RAM.
cpl(){ _n=$(wc -l < "$1" 2>/dev/null); _n=${_n:-0}; _of="/tmp/.ndg_aanav_off.${2##*/}"; _o=$(cat "$_of" 2>/dev/null); _o=${_o:-0}
  [ -f "$2" ] || _o=0; [ "$_n" -lt "$_o" ] && { _o=0; : > "$2"; }; [ "$_n" -gt "$_o" ] || return 0
  tail -n +$((_o+1)) "$1" 2>/dev/null | head -n $((_n-_o)) | ndg_scrub nav >> "$2" && echo "$_n" > "$_of"; }
grab(){ cpl "$SLOG" "$OUT/aa_nav.log"; [ -s "$SLOG.1" ] && cpl "$SLOG.1" "$OUT/aa_nav.log.1"; cpk "$REC" "$OUT/aa_nav_record.json"; ndg_sync_bg; }   # never a blocking sync: every 10 s for the drive
session_active(){
  for d in /sys/bus/usb/devices/*; do
    [ "$(cat "$d/idVendor" 2>/dev/null)" = 18d1 ] && case "$(cat "$d/idProduct" 2>/dev/null)" in 2d0[0-5]) echo "wired(AOA $(basename "$d"))"; return 0;; esac
  done
  awk 'NR>1 && $2 ~ /:14A8$/ && $4=="01"{f=1} END{exit !f}' /proc/net/tcp /proc/net/tcp6 2>/dev/null && { echo "wireless(:5288)"; return 0; }
  return 1; }
P=$(pidof1 AppProjection)

if [ "${NDG_REVERT:-0}" = 1 ]; then
  sec "REVERT aa-cluster-tbt (follower stop + shim disarm, no restart)"
  sh "$NDG_MODS/aa-cluster-tbt/follow.sh" stop >>"$L" 2>&1
  if loaded "$P"; then : >>"$SLOG"; S0=$(wc -l <"$SLOG"); fifo_send disarm || mark "WARN: $FIFO missing"; wait_log "disarm \(" 5
       tail -n +$((S0+1)) "$SLOG" | ndg_scrub nav >>"$L"; mark "REVERTED: follower stopped (cluster cleared), receiver disarmed in AppProjection pid $P"
  else mark "follower stopped; receiver not loaded (pid ${P:-none})"; fi
  grab; finish 0
fi

sec "S0 guards"
# the receiver + follower serve THREE AA features: cluster turn-by-turn (AA_CLUSTER_TBT=1), Maps -> preconditioning
# (AA_PRECOND=1/2), and the AA connection version (AA_NAV_MODE=1/2, default 2 = latest -> parked video). A non-stock
# version needs the receiver armed to patch the version byte; the follower stays idle unless cluster TBT / precond is on.
# CANService re-checks each setting per frame. (AA_NAV_MODE unset = the default latest, so arm; only mode 0 = stock skips.)
# Arm unless the user explicitly chose stock (AA_NAV_MODE=0) AND neither cluster TBT nor preconditioning is on. An absent
# AA_NAV_MODE is the shipped default (latest), so it arms.
if ! grep -q '^AA_CLUSTER_TBT=1' /tmp/.ndg_settings.conf 2>/dev/null \
   && ! grep -q '^AA_PRECOND=[12]' /tmp/.ndg_settings.conf 2>/dev/null \
   && grep -q '^AA_NAV_MODE=0' /tmp/.ndg_settings.conf 2>/dev/null; then
  mark "REFUSED: AA connection = Stock (AA_NAV_MODE=0), and neither AA_CLUSTER_TBT=1 nor AA_PRECOND=1/2 (hub > Android Auto)"; finish 2
fi
for pair in "libreceiver-lib.so $EXP_RCV" "liblinux-head-unit.so $EXP_LHU"; do set -- $pair
  got=$(sha256sum "/app/lib/$1" 2>/dev/null | cut -c1-64)
  case ",$2," in *",${got:-none},"*) true;; *) false;; esac && echo "  fingerprint OK  /app/lib/$1" >>"$L" || { mark "REFUSED: $1 is a NEW firmware build - not one of the validated 260128/260319/240710 ones (sha $got). aa_nav stays off until this sha is added; report it."; finish 2; }; done
for f in ndg_inject "$SO" CANService; do [ -f "$BIN/$f" ] || { mark "REFUSED: missing $BIN/$f"; finish 3; }; done
W=${AA_NAV_WAIT:-60}; i=0
# 0.5 s polls: a wired phone can connect seconds after AppProjection starts; arm before that
while [ -z "$P" ] && [ $i -lt $((W*2)) ]; do sleep 0.5 2>/dev/null || { sleep 1; i=$((i+1)); }; i=$((i+1)); P=$(pidof1 AppProjection); done; i=$((i/2))
[ -n "$P" ] || { mark "REFUSED: AppProjection not running (waited ${W}s)"; finish 3; }
# fresh boot: AppProjection is restarted once ~30-40 s after start-up -> wait for a pid that stays (android-auto/_aa_pid.sh;
# 8 s watched, immediate on a warm head unit). On-car the injectors used the first pid and STOPped "alive=NO".
. "$NDG_MODS/android-auto/_aa_pid.sh"
# CarPlay restarting AppProjection for its audio shim (plug): wait, then use the new pid (_aa_pid.sh aa_cp_shim_wait)
aa_cp_shim_wait; [ "$AA_CPW" -gt 0 ] && { echo "  waited ${AA_CPW}s for CarPlay's AppProjection restart" >>"$L"; P=$(pidof1 AppProjection); }
_sp=$(aa_stable_pid AppProjection "${AA_STABLE_S:-8}" 60 "$L"); [ -n "$_sp" ] && P=$_sp
echo "  AppProjection pid=$P smack=$(cat /proc/$P/attr/current 2>/dev/null)" >>"$L"

sec "S1 RAM files (tmpfs only)"
# made by the receiver itself when CarPlay's audio shim loaded it (AppProjection's Smack label): relabel before writing
command -v chsmack >/dev/null 2>&1 && for _f in "$CONF" "$SLOG" "$SLOG.1" "$REC" "$FIFO"; do [ -e "$_f" ] && chsmack -a '*' "$_f" 2>/dev/null; done
setv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
# AA_NAV_MODE: 0 stock (1.5), 1 = 1.6 (rich nav), 2 = latest (6.2 + discard unknown messages). Default 2.
MODE=$(setv AA_NAV_MODE)
if [ -z "$MODE" ]; then   # configs from before AA_NAV_MODE: derive from the old AA_NAV_AAP16/_LATEST keys, else the new default (latest)
  _l=$(setv AA_NAV_LATEST); _a=$(setv AA_NAV_AAP16)
  if [ "$_l" = 1 ]; then MODE=2; elif [ "$_a" = 0 ]; then MODE=0; else MODE=2; fi
  echo "  AA_NAV_MODE not set; derived $MODE from the old AA_NAV_AAP16/_LATEST keys (default latest)" >>"$L"
fi
case "$MODE" in 0) AAP16=0; LATEST=0;; 1) AAP16=1; LATEST=0;; *) MODE=2; AAP16=1; LATEST=1;; esac
RICH=0   # 1.7 is no longer a user choice; AA_NAV_VER (developer, mode 2 only) still asks for a specific version
case "${AA_NAV_VER:-}" in [1-9].[0-9]|[1-9].[0-9][0-9]) VERX=$AA_NAV_VER;; *) VERX="";; esac
RAWN=${AA_NAV_RAWLOG:-600}
{ echo "AA_NAV_START=${AA_NAV_START:-1}"; echo "AA_NAV_RAWLOG=$RAWN"; echo "AA_NAV_AUTOARM=1"; echo "AA_NAV_CREATE=1"
  echo "AA_NAV_AAP16=$AAP16"; echo "AA_NAV_RICH=$RICH"; echo "AA_NAV_DUMP=${AA_NAV_DUMP:-4000}"
  echo "AA_NAV_LATEST=$LATEST"; [ -n "$VERX" ] && echo "AA_NAV_VER=$VERX"; } > "$CONF"
: >>"$SLOG"; : >>"$SLOG.1"; [ -f "$REC" ] || : > "$REC"; [ -p "$FIFO" ] || { rm -f "$FIFO"; mkfifo "$FIFO"; }
chmod 666 "$CONF" "$SLOG" "$SLOG.1" "$REC" "$FIFO" 2>/dev/null     # the receiver alternates between the two log files
command -v chsmack >/dev/null 2>&1 && chsmack -a '*' "$CONF" "$SLOG" "$SLOG.1" "$REC" "$FIFO" >>"$L" 2>&1
cat "$CONF" >>"$L"

: >>"$SLOG"; S0=$(wc -l <"$SLOG")
# shared shim (carplay/_cpaac.sh cp_stage_preload): CarPlay's audio shim may load it at AppProjection start - wait for that
aa_shim_preload_wait aa_nav.so && { P=$(pidof1 AppProjection); echo "  loaded by CarPlay's audio shim at AppProjection start (no inject)" >>"$L"; }
if loaded "$P"; then
  sec "S2 receiver already loaded in pid $P -> re-arm"
  fifo_send reload   # it may have loaded before S1 wrote $CONF (preloaded by the CarPlay shim)
  fifo_send arm || { mark "STOP: receiver mapped but $FIFO missing"; finish 5; }
  wait_log "already|ARMED:|arm: REFUSED" 5
else
  sec "S2 stage + inject the receiver into AppProjection (no restart)"
  STG=""; for c in /run /tmp; do
    fs=""; o=""; while read -r _d mp t opts _r; do [ "$mp" = "$c" ] && { fs="$t"; o="$opts"; }; done < /proc/mounts
    [ "$fs" = tmpfs ] || continue; case ",$o," in *,noexec,*) ;; *) STG="$c/.ndg_aanav_bin"; break;; esac; done
  [ -n "$STG" ] || { mark "REFUSED: no exec-capable tmpfs"; finish 4; }
  mkdir -p "$STG"; chmod 755 "$STG"
  stage_cp(){ cp "$1" "$2.ndgnew" && mv -f "$2.ndgnew" "$2"; }   # never overwrite a possibly-mapped .so in place
  stage_cp "$BIN/ndg_inject" "$STG/ndg_inject" && stage_cp "$BIN/$SO" "$STG/$SO" || { mark "REFUSED: copy failed"; finish 4; }
  chmod 755 "$STG/ndg_inject"; chmod 644 "$STG/$SO"
  command -v chsmack >/dev/null 2>&1 && chsmack -a '*' "$STG" "$STG/$SO" >>"$L" 2>&1
  sha256sum "$STG/ndg_inject" "$STG/$SO" >>"$L" 2>&1
  # 85 (EV model) / 76 (wireless) inject into the same process at plug: ndg_inject refuses a traced target -> wait our turn.
  # aa_inject_stable waits for that, and re-resolves the pid if AppProjection restarted (on-car the old loop waited 60 s on
  # a dead pid's empty TracerPid, then failed twice on it).
  aa_inject_stable AppProjection "$STG/ndg_inject" "$STG/$SO" "${AA_INJECT_WAIT:-90}"; [ -n "$AA_IPID" ] && P=$AA_IPID
  loaded "$P" || { mark "STOP: inject failed (AppProjection pid ${P:-none} alive=$([ -n "$P" ] && [ -d /proc/$P ] && echo yes || echo NO))"; grab; finish 5; }
  mark "LOADED: $SO in AppProjection pid $P"
  wait_log "ARMED:|NOT validated|arm: REFUSED|arm: FAILED" 6
fi
NEW=$(tail -n +$((S0+1)) "$SLOG" 2>/dev/null); echo "$NEW" | ndg_scrub nav >>"$L"
if echo "$NEW" | grep -q "ARMED:\|already"; then mark "RECEIVER ARMED (7 slots, landmarks validated; $(echo "$NEW" | grep -o 'AAP16: [^-]*' | tail -n 1))"
elif [ -z "$NEW" ]; then mark "WARN: the receiver wrote nothing to $SLOG (SMACK? see /run/ndg_aanav/aa_nav.log)"; tail -20 /run/ndg_aanav/aa_nav.log 2>/dev/null | ndg_scrub nav >>"$L"
else mark "STOP: receiver loaded but NOT armed (landmark/slot validation refused - nothing hooked; no follower started)"; grab; finish 6; fi

sec "S3 cluster follower (CANService nav-follow)"
sh "$NDG_MODS/aa-cluster-tbt/follow.sh" start >>"$L" 2>&1 && mark "FOLLOWER RUNNING (idle until the phone guides)" || mark "WARN: follower did not start (see above)"
if [ "${AA_TBT_VER16:-0}" = 1 ]; then
  if grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null && [ -p /run/ndg_aa/cmd ]; then echo "ver16 on" > /run/ndg_aa/cmd; sleep 1; grep "ver16:" /run/ndg_aa/native.log 2>/dev/null | tail -n 1 >>"$L"
  else mark "AA_TBT_VER16=1 ignored: the wireless helper (76/77) is not loaded"; fi; fi

A=$(session_active)
if [ -n "$A" ]; then mark "NOTE: a phone is ALREADY projecting ($A) - its session has no navigation service -> replug the cable / toggle AA once"
else mark "READY: connect the phone, start guidance in Maps, select the cluster's NAVIGATION page"; fi
echo "Markers in $SLOG: 'NAV ENDPOINT CREATED' -> 'NAV CHANNEL OPENED' -> 'sent NavigationStatusStart' -> 'NAV 0x8004/0x8005' (or 0x8006/0x8007)" >>"$L"
echo "CAN side: logs/<ts>/CANTX_*.log 'nav-follow: GO' -> 'SENT id=0x115 ... | follow: ...'" >>"$L"
grab

WATCH=${AA_NAV_WATCH:-7200}
# one watcher only: a re-arm (settings save, CarPlay restart, replug) replaces the previous one instead of adding a second
# copier + sync every 10 s for the rest of the drive (on-car 2026-12-20: two nav watchers ran side by side)
_wp=$(cat /tmp/.ndg_aanav_watch.pid 2>/dev/null); [ -n "$_wp" ] && tr '\000' ' ' < "/proc/$_wp/cmdline" 2>/dev/null | grep -q 'aa-cluster-tbt/arm.sh' && kill "$_wp" 2>/dev/null
if [ "$WATCH" -gt 0 ] 2>/dev/null; then
  ( s=0; seen=""
    while [ $s -lt "$WATCH" ] && grep -q " $USB_MNT " /proc/mounts 2>/dev/null; do
      for m in "NAV ENDPOINT CREATED" "AA VERSION" "NAV CHANNEL OPENED" "sent NavigationStatusStart" "NAV 0x8003" "NAV 0x8004" "NAV 0x8005" "NAV 0x8006" "NAV 0x8007" "DROPPED" "CHANNEL CLOSED"; do
        case "$seen" in *"[$m]"*) continue;; esac
        grep -q "$m" "$SLOG" 2>/dev/null && { seen="$seen[$m]"; echo "### WATCH +${s}s: $m" >>"$L"; }
      done
      grab; sleep 10; s=$((s+10))
    done; grab; echo "### WATCH ended after ${s}s (milestones: ${seen:-none})" >>"$L"; sync ) >/dev/null 2>&1 </dev/null &
  echo $! > /tmp/.ndg_aanav_watch.pid 2>/dev/null
  echo "watcher: copying the receiver log + record to the stick for up to ${WATCH}s (unplug stops it)" >>"$L"
fi
finish 0
