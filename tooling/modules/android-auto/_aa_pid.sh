# Sourced helper (not a menu entry): find a STABLE pid of a vendor process before injecting into it, and retry an
# injection whose target restarted under us. Shared by wireless AA (76/77), the vbtd bridge, the EV model and the
# AA -> cluster receiver. Read-only (/proc) apart from the injection itself, which the caller's run() logs.
# Why: on a fresh boot the app manager restarts AppProjection once, ~30-40 s after start-up. An injector that resolved
# the first pid found it gone ("ndg_inject: refuse: pid N TracerPid=-1 (missing or already traced)") and the whole
# start stopped. A slow read-only /Data search used to hide that window; with it gone the race showed.
AA_PROC=${AA_PROC:-/proc}        # (overridable for the host test only)
aa_uptime(){ cut -d. -f1 "$AA_PROC/uptime" 2>/dev/null; }
aa_pid_of(){ for _q in $(pidof "$1" 2>/dev/null); do echo "$_q"; return 0; done; return 1; }
# rc 0 while PID's /proc status is readable (the process exists and is not a zombie being reaped)
aa_proc_ok(){ [ -n "$1" ] && grep -q '^TracerPid:' "$AA_PROC/$1/status" 2>/dev/null; }
# seconds since PID started (/proc/PID/stat field 22, USER_HZ = 100); nothing if gone
aa_proc_age(){ _s=$(cat "$AA_PROC/$1/stat" 2>/dev/null) || return 1; [ -n "$_s" ] || return 1
  _s=${_s##*) }; set -- $_s; [ $# -ge 20 ] || return 1; shift 19; _u=$(aa_uptime); echo $(( ${_u:-0} - $1 / 100 )); }

# aa_stable_pid NAME [STABLE_S=8] [MAX_S=90] [LOG]  -> echoes the pid. rc 0 = stable, 1 = not stable in MAX_S
# (echoes the last live pid, if any, so the caller may still try), 2 = $AA_PID_STOPF appeared.
# Stable = the same pid with a readable status for STABLE_S s while we watch. Past early boot (uptime >= AA_BOOT_S,
# default 150 s) a process that has already run STABLE_S s counts at once, so a warm start does not wait.
# AA_FAST_START=1 (MODULES.conf android-auto, default 1; env overrides the setting): a pid this helper already confirmed
# stable in this boot (any caller: wireless AA, EV model, cluster TBT, the vbtd bridge) is trusted at once while the SAME
# process (pid + start time) still runs, instead of watching it another STABLE_S s (under uptime AA_BOOT_S the old rule
# always paid a fresh 8 s: wireless.sh S0 then S2, and again in each arm.sh). Trusted only from uptime AA_FAST_MIN_UP
# (45 s) on: the app manager's one restart of AppProjection was seen at ~37 s (inject "alive=NO"), so before that a
# fresh watch is still required. AA_FAST_START=0: nothing read or written here, the old behaviour.
# aa_cp_shim_wait [MAX_S=90] [EACH]: wait (bounded) while CarPlay's worker restarts AppProjection once for its media audio
# shim (/tmp/.ndg_cp_shim_busy, carplay/worker.sh), so an injector lands in the NEW process. Sets AA_CPW = seconds waited.
# EACH (optional) is eval'd every second (wireless.sh: chk_stop). Stale marker = ignored: the worker writes an empty marker
# and its pid file (dead pid -> stale); payload.sh pre-writes the uptime before it launches the worker at plug, so the
# EV model / nav arms launched right after cannot slip in before the worker's own marker (no pid file 20 s on -> stale).
# On-car 2026-12-20 (stick inserted late): without this the worker re-armed every AA piece after its restart; the second
# wireless start stopped the first mid bring-up (~45 s lost) and the EV model + nav receiver were armed twice.
aa_cp_shim_wait(){
  _cm=${1:-${AA_CP_SHIM_WAIT:-90}}; AA_CPW=0
  while [ -f /tmp/.ndg_cp_shim_busy ] && [ "$AA_CPW" -lt "$_cm" ]; do
    _cpw=$(cat /tmp/.ndg_carplay.pid 2>/dev/null)
    if [ -z "$_cpw" ] || [ ! -d "$AA_PROC/$_cpw" ]; then
      _ct=$(tr -cd '0-9' < /tmp/.ndg_cp_shim_busy 2>/dev/null | head -c 9); [ -n "$_ct" ] || break   # worker gone
      [ $(( $(aa_uptime) - _ct )) -gt 20 ] && break; fi                                              # pre-marker, no worker
    [ -n "${2:-}" ] && eval "$2"
    sleep 1; AA_CPW=$((AA_CPW+1)); done; }
# aa_shim_preload_wait SO [MAX_S=100] [EACH]: when CarPlay's audio shim loads SO itself (carplay/_cpaac.sh cp_stage_preload:
# SO listed in /run/.ndg_cp_fw/also.list and the shim is in AppProjection), wait until the shim reports it is done
# (/run/iap2bt/also.done names the current AppProjection pid) or SO is mapped, so a caller never injects a second copy
# while the shim is still loading it. rc 0 = SO is mapped (re-arm only), 1 = not preloaded here (inject as before).
AA_CPFW=${AA_CPFW:-/run/.ndg_cp_fw}; AA_CPRUN=${AA_CPRUN:-/run/iap2bt}   # (overridable for the host test only)
aa_shim_preload_wait(){
  _ps=$1; _pm=${2:-100}; _pw=0
  grep -q "/$_ps\$" "$AA_CPFW/also.list" 2>/dev/null || return 1
  while [ "$_pw" -lt "$_pm" ]; do
    _pp=$(aa_pid_of AppProjection)
    if [ -n "$_pp" ]; then
      grep -q "/$_ps" "$AA_PROC/$_pp/maps" 2>/dev/null && return 0
      grep -q /run/.ndg_cp_fw/libCarPlayAppFramework.real.so "$AA_PROC/$_pp/maps" 2>/dev/null || return 1   # no shim: inject
      [ "$(cut -d' ' -f1 "$AA_CPRUN/also.done" 2>/dev/null)" = "$_pp" ] && return 1                        # shim done, SO not loaded
    fi
    [ -n "${3:-}" ] && eval "$3"
    sleep 1; _pw=$((_pw+1)); done
  return 1; }
AA_STABLE_CACHE=${AA_STABLE_CACHE:-/tmp/.ndg_aa_stable}
aa_fast_on(){ _af=${AA_FAST_START:-$(sed -n 's/^AA_FAST_START=\([01]\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)}; [ "${_af:-1}" = 1 ]; }
aa_proc_start(){ _s=$(cat "$AA_PROC/$1/stat" 2>/dev/null) || return 1; _s=${_s##*) }; set -- $_s; [ $# -ge 20 ] || return 1; shift 19; echo "$1"; }
aa_stable_pid(){
  _sn=$1; _ss=${2:-8}; _sm=${3:-90}; _sl=${4:-/dev/null}; _sw=0; _sp=""; _sseen=0; _st0=$(aa_uptime)
  if aa_fast_on; then
    _p=$(aa_pid_of "$_sn"); _su=$(aa_uptime)
    if [ -n "$_p" ] && [ "${_su:-0}" -ge "${AA_FAST_MIN_UP:-45}" ] && aa_proc_ok "$_p" && \
       [ "$(cat "$AA_STABLE_CACHE.$_sn" 2>/dev/null)" = "$_p $(aa_proc_start "$_p")" ]; then
      echo "pid-wait: $_sn pid $_p already confirmed stable this boot (AA_FAST_START=1, uptime ${_su}s)" >>"$_sl"; echo "$_p"; return 0; fi
  fi
  while :; do
    _p=$(aa_pid_of "$_sn")
    if [ -n "$_p" ] && aa_proc_ok "$_p"; then
      if [ "$_p" != "$_sp" ]; then
        [ -n "$_sp" ] && echo "pid-wait: $_sn pid changed $_sp -> $_p after ${_sw}s" >>"$_sl"
        _sp=$_p; _sseen=$_sw
      fi
      _sa=$(aa_proc_age "$_p"); _su=$(aa_uptime)
      if [ $((_sw - _sseen)) -ge "$_ss" ] || { [ "${_su:-0}" -ge "${AA_BOOT_S:-150}" ] && [ "${_sa:-0}" -ge "$_ss" ]; }; then
        [ "$_sw" -gt 0 ] && echo "pid-wait: $_sn pid $_p stable (age ${_sa:-?}s, uptime ${_su:-?}s, waited ${_sw}s)" >>"$_sl"
        aa_fast_on && echo "$_p $(aa_proc_start "$_p")" > "$AA_STABLE_CACHE.$_sn" 2>/dev/null
        echo "$_p"; return 0
      fi
    else
      [ -n "$_sp" ] && echo "pid-wait: $_sn pid $_sp gone after ${_sw}s" >>"$_sl"
      _sp=""
    fi
    if [ "$_sw" -ge "$_sm" ]; then echo "pid-wait: $_sn not stable after ${_sw}s${_sp:+ (last pid $_sp)}" >>"$_sl"
      [ -n "$_sp" ] && echo "$_sp"; return 1; fi
    [ -n "${AA_PID_STOPF:-}" ] && [ -f "$AA_PID_STOPF" ] && return 2
    # seconds watched = real time, not loop turns: on the busy 2-CPU unit at boot one turn (sleep 1 + a few /proc
    # reads) took over 2 s, so the "8 s" watch cost 17-22 s on-car (2026-12-24). The turn count stays the floor.
    sleep 1; _sw=$((_sw+1)); _se=$(( $(aa_uptime) - ${_st0:-0} )) 2>/dev/null; [ "${_se:-0}" -gt "$_sw" ] 2>/dev/null && [ -n "$_st0" ] && _sw=$_se
  done; }

# aa_inject_stable NAME INJECTOR SO [MAX_S=90] [TRIES=8]
# Waits for a stable NAME pid, injects SO with run() (the caller's _common.sh: logs the command + rc to $L), and on a
# failure re-resolves the pid and tries again until MAX_S s / TRIES attempts. Every attempt is logged.
# Sets AA_IPID = the pid SO is mapped in (or the last pid tried). rc 0 = mapped, 1 = gave up, 2 = $AA_PID_STOPF.
# Already mapped -> rc 0 without injecting.
aa_inject_stable(){
  _in=$1; _ij=$2; _iso=$3; _im=${4:-90}; _imt=${5:-8}; _ia=0; _it0=$(aa_uptime); _ib=${_iso##*/}; AA_IPID=""
  while :; do
    _iel=$(( $(aa_uptime) - ${_it0:-0} )); _ileft=$((_im - _iel)); [ "$_ileft" -lt 1 ] && _ileft=1
    AA_IPID=$(aa_stable_pid "$_in" "${AA_STABLE_S:-8}" "$_ileft" "$L"); _irc=$?
    [ "$_irc" = 2 ] && return 2
    if [ -z "$AA_IPID" ]; then echo "inject: $_in not running (after ${_iel}s)" >>"$L"
    elif grep -q "$_ib" "$AA_PROC/$AA_IPID/maps" 2>/dev/null; then return 0
    else
      _ia=$((_ia+1))
      # another NDG injector may hold ptrace on it right now (TracerPid != 0): give it a few seconds
      _iw=0; while [ "$_iw" -lt 20 ] && aa_proc_ok "$AA_IPID" && \
        [ "$(sed -n 's/^TracerPid:[[:space:]]*//p' "$AA_PROC/$AA_IPID/status" 2>/dev/null)" != 0 ]; do sleep 0.5; _iw=$((_iw+1)); done
      echo "inject: attempt $_ia/$_imt: $_ib -> $_in pid $AA_IPID" >>"$L"
      run 30 "$_ij" "$AA_IPID" "$_iso"; sleep 1
      grep -q "$_ib" "$AA_PROC/$AA_IPID/maps" 2>/dev/null && return 0
      if aa_proc_ok "$AA_IPID"; then echo "inject: attempt $_ia failed, pid $AA_IPID still alive" >>"$L"
      else echo "inject: attempt $_ia: pid $AA_IPID is gone ($_in restarted?) - re-resolving the pid" >>"$L"; fi
      [ "$_ia" -ge "$_imt" ] && { echo "inject: giving up after $_ia attempts" >>"$L"; return 1; }
    fi
    [ $(( $(aa_uptime) - ${_it0:-0} )) -ge "$_im" ] && { echo "inject: giving up after ${_im}s ($_ia attempts)" >>"$L"; return 1; }
    [ -n "${AA_PID_STOPF:-}" ] && [ -f "$AA_PID_STOPF" ] && return 2
    sleep 2
  done; }
