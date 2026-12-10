#!/bin/sh
# NDG runner daemon — runs as ROOT. (1) live EV/power values for the hub, (2) on-demand script runner.
# Writes JSON to a tmpfs file that our bind-mounted QML reads via XMLHttpRequest(file://)
# (Qt 5.4.1 allows local XHR reads). NON-PERSISTENT: tmpfs only; kill + rm to revert; reboot reverts.
#
# TRIGGER (QML->daemon): $TAPDIR (our strictatime tmpfs) holds one file per payload. A tap = the menu READS
# $TAPDIR/<tap> via async XHR -> its atime moves; we poll `stat -c %X` (never reads) and run the script behind it:
# "<module>.<action>" = $MODDIR/<module>/<action>.sh (NDG's own), "u_<file>" = $PAYDIR/<file> (the user's own scripts).
# AppSetup writes NOTHING. (Old LocalStorage channel: DB under HOME=/etc/xdg/weston = RO on the car -> never fired.)
# STATUS (daemon->QML): we write $JSON; QML reads it via XHR and parses.

# SINGLE INSTANCE: two runners = every tap runs twice + the status JSON flickers (on-car).
RPID=/tmp/.ndg_runner.pid; OLDR=$(cat "$RPID" 2>/dev/null)
if [ -n "$OLDR" ] && [ "$OLDR" != $$ ] && tr '\0' ' ' <"/proc/$OLDR/cmdline" 2>/dev/null | grep -q ndg_runner; then
  echo "runner already running (pid $OLDR) - exiting"; exit 0; fi
echo $$ > "$RPID"
JSON="${JSON:-/tmp/.ndg_ui.json}"
PAYDIR="${PAYDIR:-/mnt/usb/1/*/payloads}"
MODDIR="${MODDIR:-$(cd "$(dirname "$0")" && pwd)/modules}"
INTERVAL="${INTERVAL:-1}"; HISTLEN="${HISTLEN:-60}"
for d in $PAYDIR; do [ -d "$d" ] && { PAYDIR="$d"; break; }; done

# SESSION BUS: AppHomeScreen's /PhevInterface (SoC, range) is on the app SESSION bus. /tmp/session_appmgr* can be
# stale/absent (on-car: split panel showed SoC 0 / range 0), so try candidates and keep the first that
# actually answers ListNames: file(s), then the environ of running session-bus apps (AppHomeScreen first).
sbus_ok(){ dbus-send --session --print-reply --reply-timeout=1500 --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames >/dev/null 2>&1; }
find_sbus(){
  _c=""
  [ -f /tmp/session_appmgr.env ] && _c="$_c $(. /tmp/session_appmgr.env 2>/dev/null; printf '%s' "$DBUS_SESSION_BUS_ADDRESS")"
  [ -f /tmp/session_appmgr ] && _c="$_c $(cat /tmp/session_appmgr 2>/dev/null)"
  for pn in AppHomeScreen AppSetup ApplicationManager AppProjection; do for pid in $(pidof "$pn" 2>/dev/null); do
    _c="$_c $(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p' | head -1)"; done; done
  for a in $_c; do export DBUS_SESSION_BUS_ADDRESS="$a"; sbus_ok && { SBUS="$a"; return 0; }; done
  SBUS="none"; return 1; }
find_sbus
APPPHEV=com.lge.hkmc.avn.appfunc.appphev; IF=com.lge.hkmc.avn.appfunc.appphev.phevinterface
lastnum(){ awk '{for(i=1;i<=NF;i++) if($i+0==$i) v=$i} END{print v+0}'; }
get(){ dbus-send --session --print-reply --reply-timeout=2000 --dest="$APPPHEV" /PhevInterface "$IF.$1" 2>/dev/null | lastnum; }
num(){ case "$1" in ''|*[!0-9.-]*) echo 0 ;; *) echo "$1" ;; esac; }
TAPDIR="${TAPDIR:-/tmp/.ndg_tap}"; ST=/tmp/.ndg_tapstate; mkdir -p "$ST"
at(){ stat -c %X "$1" 2>/dev/null || echo 0; }
RS=/tmp/.ndg_runs; mkdir -p "$RS"; rm -f "$RS"/*.pid "$RS"/*.rc 2>/dev/null
spath(){ case "$1" in u_*) echo "$PAYDIR/${1#u_}";; */*|..*) echo /nonexistent;; *.*) echo "$MODDIR/${1%%.*}/${1#*.}.sh";; *) echo /nonexistent;; esac; }   # tap -> script
is_running(){ _p=$(cat "$RS/$1.pid" 2>/dev/null); [ -n "$_p" ] && [ -d "/proc/$_p" ]; }
for f in "$TAPDIR"/*; do [ -f "$f" ] && at "$f" > "$ST/$(basename "$f")"; done   # baseline: taps before start don't count
RUN="idle"; RUNNING=""; CJKEYS=""; HIST=""; SPDRAW=""; UPT=0; NI=0; WJX=""
# script list for the AppHomeScreen hub (it has no folder access of its own): [{"f":tap,"t":title,"d":desc,"h":0|1,"u":0|1},...]
# from each script's "# MENU-TITLE:" / "# MENU-DESC:" header. modules/<module>/<action>.sh = NDG's own (tap "<module>.<action>";
# their pages tap them and check "is it on the stick" here). payloads/*.sh = the user's own scripts (u=1, tap "u_<file>"): the
# Payloads page lists only those. Rebuilt every 30 s so scripts dropped into payloads/ show up without a replug.
mk_menu(){
  _m=""
  for f in "$PAYDIR"/*.sh; do [ -f "$f" ] || continue
    _t=$(sed -n 's/^# MENU-TITLE: *//p' "$f" | head -1 | tr -d '"\\' | tr -d '[:cntrl:]'); _d=$(sed -n 's/^# MENU-DESC: *//p' "$f" | head -1 | tr -d '"\\' | tr -d '[:cntrl:]')
    _b=$(basename "$f" | tr -cd 'A-Za-z0-9._-'); [ -n "$_b" ] || continue
    [ -e "$TAPDIR/u_$_b" ] || echo tap > "$TAPDIR/u_$_b" 2>/dev/null; [ -f "$ST/u_$_b" ] || at "$TAPDIR/u_$_b" > "$ST/u_$_b"
    _m="${_m:+$_m,}{\"f\":\"u_$_b\",\"t\":\"${_t:-$_b}\",\"d\":\"$_d\",\"h\":0,\"u\":1}"
  done
  for f in "$MODDIR"/*/[a-z]*.sh; do [ -f "$f" ] || continue
    _id="$(basename "$(dirname "$f")").$(basename "$f" .sh)"
    _t=$(sed -n 's/^# MENU-TITLE: *//p' "$f" | head -1 | tr -d '"\\' | tr -d '[:cntrl:]'); _d=$(sed -n 's/^# MENU-DESC: *//p' "$f" | head -1 | tr -d '"\\' | tr -d '[:cntrl:]')
    _h=0; grep -q '^# MENU-HIDE: 1' "$f" 2>/dev/null && _h=1   # hub-driven tap: kept in MENU (pages check it) but flagged
    _m="${_m:+$_m,}{\"f\":\"$_id\",\"t\":\"${_t:-$_id}\",\"d\":\"$_d\",\"h\":$_h,\"u\":0}"
  done; MENU="[$_m]"; }
mk_menu
# >>> mod:ssh
# Wi-Fi scan (read-only): last cached scan results, no new scan triggered. -> [{"s":ssid,"b":bssid,"r":dBm},...]
mk_scan(){
  _w=""; _b=""; _r=""
  iw dev wlan0 scan dump 2>/dev/null | { while IFS= read -r l; do
      case "$l" in
        BSS\ *) _n=$((${_n:-0}+1)); [ "$_n" -gt 30 ] && break; [ -n "$_b" ] && _w="${_w:+$_w,}{\"s\":\"$(js "$_s")\",\"b\":\"$_b\",\"r\":\"$_r\"}"; _b=$(printf '%s' "$l" | cut -d' ' -f2 | cut -c1-17); _s=""; _r="";;
        *signal:*) _r=$(printf '%s' "$l" | sed 's/.*signal: *//; s/ dBm.*//');;
        *SSID:*) _s=$(printf '%s' "$l" | sed 's/^[[:space:]]*SSID: //');;
      esac; done
    [ -n "$_b" ] && _w="${_w:+$_w,}{\"s\":\"$(js "$_s")\",\"b\":\"$_b\",\"r\":\"$_r\"}"; printf '[%s]' "$_w"; }; }   # max 30 APs (never truncate mid-JSON)
# <<< mod:ssh
# JSON for the QML (AppSetup menu + AppHomeScreen hub). Written to a temp file then mv'd so a reader never sees a
# half-written file. Strings are sanitised (no quotes/backslashes) so the JSON stays valid.
js(){ printf '%s' "$1" | tr -d '"\\' | tr -d '[:cntrl:]'; }
wj(){ printf '{"SoC":%s,"kW":%s,"HP":%s,"DTE":%s,"RUN":"%s","HIST":[%s],"SPDRAW":"%s","UPT":%s,"PAYDIR":"%s","MENU":%s%s,"CAN":%s,"CANFAM":"%s","SPD":%s,"SPDU":%s,"CLIMW":%s,"ACW":%s,"PTCW":%s,"LDCW":%s,"BATW":%s,"HEATW":%s,"AMB":%s,"ODO":%s,"GEAR":%s,"CHG":%s,"TSOC":%s,"RTIME":%s,"SRC":"%s"' \
        "${SOC:-0}" "${KW:-0}" "${HP:-0}" "${DTE:-0}" "$(js "$RUN")" "$HIST" "$(js "$SPDRAW")" "${UPT:-0}" "$(js "$PAYDIR")" "${MENU:-[]}" "$WJX" \
        "${CAN:-0}" "$(js "$CANFAM")" "${C_SPD:-null}" "${C_SPDU:-null}" "${C_CLIMW:-null}" "${C_ACW:-null}" "${C_PTCW:-null}" "${C_LDCW:-null}" "${C_BATW:-null}" "${C_HEATW:-null}" "${C_AMB:-null}" "${C_ODO:-null}" "${C_GEAR:-null}" "${C_CHG:-null}" "${C_TSOC:-null}" "${C_RTIME:-null}" "$(js "$SRCS")" > "$JSON.tmp" || return
  # additions (new keys, appended after the unchanged ones): can1/can0 extras, the active source of each
  # value (SRCA) and the configured selection (SRCSEL, from /tmp/.ndg_src.conf). Plain printf, never awk printf.
  printf ',"CAPWH":%s,"V12SOC":%s,"BMSSOC":%s,"ACW1":%s,"PTCW1":%s,"ACW0":%s,"PTCW0":%s,"TSR":%s,"EMOT":%s,"EGEN":%s,"ECLIM":%s,"ELDC":%s,"EHEAT":%s,"SPD1":%s,"DTE1":%s,"ODO1":%s,"TSOCQ":%s,"RTIMEQ":%s,"CHGQ":%s,"RUNNING":"%s","RLOG":"%s","SRCA":{"soc":"%s","dte":"%s","kw":"%s","clim":"%s","acw":"%s","ptcw":"%s","spd":"%s","odo":"%s"},"SRCSEL":{"SOC":"%s","DTE":"%s","KW":"%s","CLIM":"%s","SPD":"%s","ODO":"%s"}}\n' \
    "${C_CAPWH:-null}" "${C_V12SOC:-null}" "${C_BMSSOC:-null}" "${C_ACW1:-null}" "${C_PTCW1:-null}" "${C_ACW0:-null}" "${C_PTCW0:-null}" "${C_TSR:-null}" "${C_EMOT:-null}" "${C_EGEN:-null}" "${C_ECLIM:-null}" "${C_ELDC:-null}" "${C_EHEAT:-null}" "${C_SPD1:-null}" "${C_DTE1:-null}" "${C_ODO1:-null}" "${C_TSOCQ:-null}" "${C_RTIMEQ:-null}" "${C_CHGQ:-null}" "$(js "$RUNNING")" "$(js "${RUNLOGDIR:+$RUNLOGDIR/runner.log}")" \
    "$(js "$A_SOC")" "$(js "$A_DTE")" "$(js "$A_KW")" "$(js "$A_CLIM")" "$(js "$A_ACW")" "$(js "$A_PTCW")" "$(js "$A_SPD")" "$(js "$A_ODO")" \
    "$SOC_SRC" "$DTE_SRC" "$KW_SRC" "$CLIM_SRC" "$SPD_SRC" "$ODO_SRC" >> "$JSON.tmp" && mv -f "$JSON.tmp" "$JSON"; }
# CAN (receive-only bin/ndg_canrx -> /tmp/.ndg_can.json, one line). cj KEY prints KEY's value only if "KEY_OK":1 in
# the current snapshot $CJ, else nothing. The snapshot is dropped if the file is >5 s old (listener died/killed),
# so a dead listener can never pin stale values. New keys are JSON null when CAN has no fresh value.
CANJ=/tmp/.ndg_can.json
can_snap(){
  CJ=""; CAN=0; CANFAM=""
  [ -f "$CANJ" ] || return
  _m=$(stat -c %Y "$CANJ" 2>/dev/null); _n=$(date +%s 2>/dev/null)
  [ -n "$_m" ] && [ -n "$_n" ] && [ $((_n - _m)) -le 5 ] 2>/dev/null || return
  CJ=$(sed 's/,"F":.*//' "$CANJ" 2>/dev/null)
  CANFAM=$(printf '%s' "$CJ" | sed -n 's/.*"FAM":"\([^"]*\)".*/\1/p')
  case "$CJ" in *'_OK":1'*) CAN=1;; esac; }
# b: ONE sed pass per loop turns the flat ndg_canrx JSON into J_<K>=value / O_<K>=0|1 / S_<K>=src shell
# assignments (keys [A-Z0-9], values [-0-9.e+] / [A-Za-z0-9:+]: nothing else can reach eval); cj/cjs then need no forks
# beyond their own $( ). Previously each of ~45 cj calls ran printf|sed|head (~150 processes a loop on the car).
can_vars(){
  for _k in $CJKEYS; do eval "O_$_k=0; J_$_k=; S_$_k="; done; CJKEYS=""
  [ -n "$CJ" ] || return 0
  _a=$(printf '%s' "$CJ" | tr ',{}' '\n\n\n' | sed -n 's/^"\([A-Z0-9]*\)":\([-0-9.e+]*\)$/J_\1=\2/p; s/^"\([A-Z0-9]*\)_OK":\([01]\)$/O_\1=\2/p; s/^"\([A-Z0-9]*\)_SRC":"\([A-Za-z0-9:+]*\)"$/S_\1=\2/p')
  eval "$_a"; CJKEYS=$(printf '%s\n' "$_a" | sed -n 's/^O_\([A-Z0-9]*\)=.*/\1/p' | tr '\n' ' '); }
cj(){ eval "_o=\${O_$1:-0} _v=\${J_$1:-}"; [ "$_o" = 1 ] && num "$_v"; }
cjs(){ eval "_o=\${O_$1:-0} _v=\${S_$1:-}"; [ "$_o" = 1 ] && printf '%s' "$_v"; }   # source tag, e.g. can1:5F5
# RAW (pre-selection) per-bus values: ndg_canrx publishes the can1 alternates as their own keys (ACW1, PTCW1, ...);
# the can0 originals are only visible through the selected key, so ACW0/PTCW0 are taken when the selection says can0.
# SOURCE SWITCH: /tmp/.ndg_src.conf (written by payload.sh with defaults if absent; tap scripts 42/43 rewrite it).
#   CLIM_SRC=can1|can0|dbus|off  SPD_SRC=can0|can1  DTE_SRC=can0|can1|dbus  ODO_SRC=can0|can1  SOC_SRC=can0|dbus  KW_SRC=can0|dbus
# ndg_canrx applies the can0/can1 choice (with fallback to can0 when the can1 value is >3 s old); the runner applies dbus.
SRCCONF=/tmp/.ndg_src.conf
read_src(){
  SOC_SRC=can0; DTE_SRC=can0; KW_SRC=can0; CLIM_SRC=can1; SPD_SRC=can1; ODO_SRC=can0
  [ -f "$SRCCONF" ] || return 0
  while IFS='=' read -r _k _v; do
    _v=$(printf '%s' "$_v" | tr -cd 'a-z0-9')
    case "$_v" in can0|can1|dbus|off) ;; *) continue;; esac
    case "$_k" in SOC_SRC) SOC_SRC=$_v;; DTE_SRC) DTE_SRC=$_v;; KW_SRC) KW_SRC=$_v;; CLIM_SRC) CLIM_SRC=$_v;; SPD_SRC) SPD_SRC=$_v;; ODO_SRC) ODO_SRC=$_v;; esac
  done < "$SRCCONF"; }
# SPEED (passive, listen-only): MICOM broadcasts com.lge.car.micom.ihu.NotifySpeedValueEvent (3 raw bytes, ~2/s,
# seen on-car). Keep the latest byte line in /tmp/.ndg_speed. Decode is unknown -> the hub shows raw.
# The subshell keeps this script's cmdline, so the usual `*ndg_runner*` kill also stops it; dbus-monitor then
# dies on its next write (SIGPIPE). Its pid is also recorded for an explicit kill.
SPDF=/tmp/.ndg_speed
( dbus-monitor --system "type='signal',interface='com.lge.car.micom.ihu',member='NotifySpeedValueEvent'" 2>/dev/null |
  while read -r l; do case "$l" in *"array of bytes"*) read -r b; printf '%s\n' "$b" > "$SPDF.tmp" && mv -f "$SPDF.tmp" "$SPDF";; esac; done ) &
echo $! > /tmp/.ndg_spdmon.pid
lg(){ echo "[$(date +%H:%M:%S 2>/dev/null)] $*"; }   # stdout -> runner.log on the stick (set by payload.sh)
lg "runner start pid=$$ sessionbus=$SBUS MODDIR=$MODDIR PAYDIR=$PAYDIR TAPDIR=$TAPDIR ($(ls "$TAPDIR" 2>/dev/null | wc -l) taps) JSON=$JSON"
NOUSB=0
while :; do
  # STICK PULLED (no longer a kill switch): the runner and every tap keep working from RAM; only the logs move to
  # /tmp/.ndg_nolog (a 4 MB tmpfs). A tap whose log redirect pointed at the gone stick would never run at all.
  if [ "$NOUSB" = 0 ] && [ -f /tmp/.ndg_nousb ]; then NOUSB=1; mkdir -p /tmp/.ndg_nolog; RUNLOGDIR=/tmp/.ndg_nolog
    exec >>/tmp/.ndg_nolog/runner.log 2>&1; lg "stick removed: still running; logs now in RAM (/tmp/.ndg_nolog)"; fi
  # VALIDATED against the firmware's /PhevInterface introspect XML: real methods are
  # get_bat_state, get_distance_to_empty, get_CurrentChargeLocation, ask_power_status. There is NO
  # get_motor_power_kw (earlier assumption was wrong -> it read 0). SoC/DTE are real; live kW has no
  # simple passive getter (instantaneous power is CAN/widget-fed, see memory micom-hmi-data-map) — we
  # best-effort ask_power_status and otherwise report kW=0. Override any of these with /tmp/.ndg_feed
  # (SoC=;kW=;DTE= kv) for bench/dev. Confirm get_bat_state's unit (SoC% vs state) live on the car.
  # CAN first (receive-only ndg_canrx: 2D 0x57D/0x55D/0x56A..., 3DHigh 0x253+0x2D8/0x2FC/0x2B7...), D-Bus fallback.
  # SRC says where each headline value came from (can|dbus) for the on-car session.log.
  can_snap; can_vars; read_src
  # b: the D-Bus getters (2 s timeout each) run only when CAN can't supply the value or the user selected
  # dbus, and then at most every 5th loop; otherwise the loop is CAN + file work only.
  if { [ -z "$(cj SOC)" ] || [ "$SOC_SRC" = dbus ] || [ "$DTE_SRC" = dbus ] || [ "$KW_SRC" = dbus ]; } && [ $((NI % 5)) -eq 0 ]; then
    SOC=$(num "$(get get_bat_state)"); DTE=$(num "$(get get_distance_to_empty)")
    KW=$(num "$(get ask_power_status)")   # best-effort; not real kW
  fi
  A_SOC=dbus; A_DTE=dbus; A_KW=dbus
  _v=""; [ "$SOC_SRC" != dbus ] && _v=$(cj SOC)
  [ -n "$_v" ] && { SOC=$_v; SRCS="soc:can"; A_SOC=$(cjs SOC); } || SRCS="soc:dbus"
  _v=""; [ "$DTE_SRC" != dbus ] && { _v=$(cj DTE); A_DTE=$(cjs DTE); [ -z "$_v" ] && { _v=$(cj DTEC); A_DTE=$(cjs DTEC); }; }  # VCU/CLU13 range first, cluster display second
  [ -n "$_v" ] && { DTE=$_v; SRCS="$SRCS,dte:can"; } || { SRCS="$SRCS,dte:dbus"; A_DTE=dbus; }
  _v=""; [ "$KW_SRC" != dbus ] && _v=$(cj KW)
  [ -n "$_v" ] && { KW=$_v; SRCS="$SRCS,kw:can"; A_KW=$(cjs KW); } || SRCS="$SRCS,kw:dbus"
  A_CLIM=$(cjs CLIMW); A_ACW=$(cjs ACW); A_PTCW=$(cjs PTCW); A_SPD=$(cjs SPD); A_ODO=$(cjs ODO)
  SRCS="$SRCS,clim:${A_CLIM:-none}"
  C_CAPWH=$(cj CAPWH); C_V12SOC=$(cj V12SOC); C_BMSSOC=$(cj BMSSOC); C_ACW1=$(cj ACW1); C_PTCW1=$(cj PTCW1)
  C_TSR=$(cj TSR); C_EMOT=$(cj EMOT); C_EGEN=$(cj EGEN); C_ECLIM=$(cj ECLIM); C_ELDC=$(cj ELDC); C_EHEAT=$(cj EHEAT); C_SPD1=$(cj SPD1); C_DTE1=$(cj DTE1); C_ODO1=$(cj ODO1)
  C_TSOCQ=$(cj TSOCQ); C_RTIMEQ=$(cj RTIMEQ); C_CHGQ=$(cj CHGQ)
  C_ACW0=""; C_PTCW0=""; case "$A_ACW" in 2D:*|3D*) C_ACW0=$(cj ACW);; esac; case "$A_PTCW" in 2D:*|3D*) C_PTCW0=$(cj PTCW);; esac
  C_SPD=$(cj SPD); C_SPDU=$(cj SPDU); C_CLIMW=$(cj CLIMW); C_ACW=$(cj ACW); C_PTCW=$(cj PTCW)
  C_LDCW=$(cj LDCW); C_BATW=$(cj BATW); C_HEATW=$(cj HEATW); C_AMB=$(cj AMB); C_ODO=$(cj ODO)
  C_GEAR=$(cj GEAR); C_CHG=$(cj CHG); C_TSOC=$(cj TSOC); C_RTIME=$(cj RTIME)
  [ -z "$C_CLIMW" ] && C_CLIMW=$(cj DATCW)          # 3DHigh DATC total if the A/C+PTC parts are missing
  [ -f /tmp/.ndg_feed ] && { . /tmp/.ndg_feed 2>/dev/null; SOC=$(num "${SoC:-$SOC}"); KW=$(num "${kW:-$KW}"); DTE=$(num "${DTE:-$DTE}"); }
  HP=$(awk "BEGIN{print int(${KW}*1.341)}" 2>/dev/null); [ -z "$HP" ] && HP=0  # print int() - busybox awk crashes on printf %d of a float
  HIST="${HIST:+$HIST,}$KW"; HIST=$(printf '%s\n' "$HIST" | tr ',' '\n' | tail -n "$HISTLEN" | tr '\n' ',' | sed 's/,$//') # NOT awk: busybox awk printf "%s%s" crashes (free(): invalid pointer),

  # speed (latest raw bytes) every loop; uptime (and module extras) every 5th loop (cheap read-only probes)
  SPDRAW=$(head -c 64 "$SPDF" 2>/dev/null | tr -cd '0-9a-fA-F ')
  if [ $((NI % 5)) -eq 0 ]; then
    UPT=$(cut -d. -f1 /proc/uptime 2>/dev/null)
# >>> mod:ssh
    WIP=$(ip -4 -o addr show wlan0 2>/dev/null | awk '{print $4}' | head -1)
    WSSID=$(iw dev wlan0 link 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p' | head -1)
    WBSSID=$(iw dev wlan0 link 2>/dev/null | sed -n 's/^Connected to \([0-9a-fA-F:]*\).*/\1/p' | head -1)
    SSH=0; _sp=$(cat /tmp/.ndg/ssh.pid 2>/dev/null); [ -n "$_sp" ] && [ -d "/proc/$_sp" ] && SSH=1
    [ $((NI % 15)) -eq 0 ] && WSCAN=$(mk_scan)
    WJX=$(printf ',"WIP":"%s","WSSID":"%s","WBSSID":"%s","SSH":%s,"WSCAN":%s' "$(js "$WIP")" "$(js "$WSSID")" "$(js "$WBSSID")" "${SSH:-0}" "${WSCAN:-[]}")
# <<< mod:ssh
  fi
  [ $((NI % 30)) -eq 0 ] && mk_menu
  { [ "$SBUS" = none ] || [ "$SOC" = 0 ]; } && [ $((NI % 30)) -eq 0 ] && find_sbus
  NI=$((NI + 1))

  # TAPS (b): each tapped script runs in the BACKGROUND so the data loop keeps going (on-car a
  # long 77 run froze the hub for a whole drive). Different scripts may run side by side; a tap on a script that is
  # still running is logged and ignored. $RS/<script>.pid while running, <script>.rc when it ends.
  for f in "$TAPDIR"/*; do
    [ -f "$f" ] || continue; scr=$(basename "$f"); now=$(at "$f"); last=$(cat "$ST/$scr" 2>/dev/null || echo 0)
    [ "$now" -gt "$last" ] 2>/dev/null || continue
    lg "tap: $scr (atime $last -> $now)"
    sp=$(spath "$scr")
    if [ ! -f "$sp" ]; then RUN="error:$scr:notfound"; lg "$RUN"
    elif is_running "$scr"; then RUN="queued:$scr"; : > "$RS/$scr.again"; lg "queued: $scr is still running (pid $(cat "$RS/$scr.pid")) - runs once more when it ends"
    else
      rm -f "$RS/$scr.rc"
      ( sh "$sp" >"${RUNLOGDIR:-$PAYDIR}/$scr.log" 2>&1; echo "done:$scr:rc=$?" > "$RS/$scr.rc" ) &
      echo $! > "$RS/$scr.pid"; RUN="running:$scr"; lg "start: $scr (pid $!)"
    fi
    touch -m "$f" 2>/dev/null          # re-arm (matters only if strictatime mount failed -> relatime)
    at "$f" > "$ST/$scr"
  done
  RUNNING=""
  for p in "$RS"/*.pid; do [ -f "$p" ] || continue; scr=$(basename "$p" .pid)
    if [ -f "$RS/$scr.rc" ] || ! is_running "$scr"; then
      RUN=$(cat "$RS/$scr.rc" 2>/dev/null); [ -n "$RUN" ] || RUN="done:$scr:rc=?"; lg "$RUN"; rm -f "$p" "$RS/$scr.rc"
      # a tap that arrived while it ran (quick picks on the AA page were lost): run it ONCE more now, with the
      # newest choices. Several taps during one run coalesce into this single re-run.
      if [ -f "$RS/$scr.again" ] && [ -f "$(spath "$scr")" ]; then rm -f "$RS/$scr.again"
        ( sh "$(spath "$scr")" >>"${RUNLOGDIR:-$PAYDIR}/$scr.log" 2>&1; echo "done:$scr:rc=$?" > "$RS/$scr.rc" ) &
        echo $! > "$RS/$scr.pid"; RUN="running:$scr"; lg "re-run: $scr (pid $!, queued tap)"; RUNNING="${RUNNING:+$RUNNING,}$scr"; fi
    else RUNNING="${RUNNING:+$RUNNING,}$scr"; fi
  done
  case "$RUN" in running:*) [ -n "$RUNNING" ] && RUN="running:${RUNNING%%,*}";; esac

  wj
  sleep "$INTERVAL"
done
