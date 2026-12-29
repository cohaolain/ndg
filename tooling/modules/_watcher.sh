# Portable lifecycle for NDG's long-lived shell watchers. No daemon or flock
# dependency: an atomic mkdir owns the run, and its empty PID.version.start-time child is
# the ownership token. Removing that child with rmdir elects ONE stale cleaner;
# a second cleaner cannot remove a newly acquired lock using an old PID read.

# Configure one watcher in this shell. BASE retains the legacy BASE.pid file;
# SCRIPT is the trusted script path and ACTION optionally pins argv[2].
ndg_watcher_configure(){
  [ "$#" -ge 3 ] && [ -n "$1" ] && [ -n "$2" ] || return 2
  _ndgw_script=$(ndg_watcher_path "$2" "$PWD") || return 2
  [ -f "$_ndgw_script" ] || return 2
  case "$3" in ''|*[!0-9]*) return 2;; esac
  _ndgw_version=$3; _ndgw_action=${4:-}
  _ndgw_lock=$1.lock; _ndgw_pidfile=$1.pid; _ndgw_token=""
}

# Separate the /proc read from identity policy so host tests can supply command
# fixtures while still exercising real process liveness and signal handling.
ndg_watcher_command(){ tr '\0' '\n' 2>/dev/null <"/proc/$1/cmdline"; }
ndg_watcher_cwd(){ readlink "/proc/$1/cwd" 2>/dev/null; }
# /proc stat field 22, after the final ") " delimiting the command name. The
# start tick remains stable for one process and distinguishes a reused PID.
ndg_watcher_start(){
  IFS= read -r _nw_stat 2>/dev/null <"/proc/$1/stat" || return 1
  _nw_fields=${_nw_stat##*) }; [ "$_nw_fields" != "$_nw_stat" ] || return 1
  set -- $_nw_fields; [ "$#" -ge 20 ] || return 1; shift 19
  case "$1" in ''|*[!0-9]*) return 1;; esac
  printf '%s\n' "$1"
}
ndg_watcher_path(){
  case "$1" in /*) _nw_abs=$1;; *) [ -n "$2" ] || return 1; _nw_abs=$2/$1;; esac
  _nw_dir=$(CDPATH= cd -P "$(dirname "$_nw_abs")" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s\n' "$_nw_dir" "${_nw_abs##*/}"
}
ndg_watcher_pid_matches(){
  case "$1" in ''|*[!0-9]*) return 1;; esac
  kill -0 "$1" 2>/dev/null || return 1
  _nw_match_pid=$1; _nw_match_start=$(ndg_watcher_start "$1") || return 1
  [ -z "${2:-}" ] || [ "$_nw_match_start" = "$2" ] || return 1
  ndg_watcher_command "$1" 2>/dev/null | {
    IFS= read -r _nw_exe; IFS= read -r _nw_script; IFS= read -r _nw_action
    case "${_nw_exe##*/}" in sh|ash|dash|bash) ;; *) exit 1;; esac
    _nw_script=$(ndg_watcher_path "$_nw_script" "$(ndg_watcher_cwd "$_nw_match_pid")") || exit 1
    [ "$_nw_script" = "$_ndgw_script" ] &&
      { [ -z "$_ndgw_action" ] || [ "$_nw_action" = "$_ndgw_action" ]; }
  } || return 1
  [ "$(ndg_watcher_start "$1")" = "$_nw_match_start" ]
}

# Read a well-formed token, refusing empty, foreign or ambiguous lock contents.
# An empty lock may be a live claimant between mkdir and publication: never
# steal it on a timer. Callers wait a bounded five seconds, then fail safely.
ndg_watcher_owner(){
  _ndgw_owner=""; _ndgw_owner_version=""; _ndgw_owner_start=""; _ndgw_owner_token=""
  for _nw_path in "$_ndgw_lock"/*; do
    [ -d "$_nw_path" ] || continue
    _nw_name=${_nw_path##*/}; _nw_pid=${_nw_name%%.*}; _nw_rest=${_nw_name#*.}
    _nw_ver=${_nw_rest%%.*}; _nw_start=${_nw_rest#*.}
    case "$_nw_pid" in ''|*[!0-9]*) return 2;; esac
    case "$_nw_ver" in ''|*[!0-9]*) return 2;; esac
    case "$_nw_start" in ''|*[!0-9]*) return 2;; esac
    [ "$_nw_rest" != "$_nw_ver" ] && [ -z "$_ndgw_owner" ] || return 2
    _ndgw_owner=$_nw_pid; _ndgw_owner_version=$_nw_ver; _ndgw_owner_start=$_nw_start; _ndgw_owner_token=$_nw_path
  done
  [ -n "$_ndgw_owner" ]
}

# The expected start tick and optional ownership token must still match before
# TERM. A live PID whose path/start identity cannot be verified is refused.
# Callers do not send an unpinned legacy PID-only record to this function.
ndg_watcher_stop_pid(){
  _nw_stop=$1; _nw_stop_start=$2; _nw_stop_token=${3:-}
  [ "$_nw_stop" != "$$" ] || return 2
  kill -0 "$_nw_stop" 2>/dev/null || return 0
  _nw_current=$(ndg_watcher_start "$_nw_stop") || return 2
  [ "$_nw_current" = "$_nw_stop_start" ] || return 0
  ndg_watcher_pid_matches "$_nw_stop" "$_nw_stop_start" || return 2
  [ -z "$_nw_stop_token" ] || [ -d "$_nw_stop_token" ] || return 2
  [ "$(ndg_watcher_start "$_nw_stop")" = "$_nw_stop_start" ] || return 0
  kill -TERM "$_nw_stop" 2>/dev/null || return 2
  _nw_wait=0
  while kill -0 "$_nw_stop" 2>/dev/null && [ "$(ndg_watcher_start "$_nw_stop")" = "$_nw_stop_start" ]; do
    [ "$_nw_wait" -lt 5 ] || return 2
    sleep 1; _nw_wait=$((_nw_wait+1))
  done
}

# Read the compatible PID record. An older record without a start tick can be
# recognized/reused at the trusted path, but cannot authorize a destructive stop.
ndg_watcher_legacy(){
  _nw_old=""; _nw_oldver=""; _nw_oldstart=""; _nw_unpinned=0
  IFS=' ' read -r _nw_old _nw_oldver _nw_oldstart _nw_rest 2>/dev/null <"$_ndgw_pidfile"
  case "$_nw_old" in ''|*[!0-9]*) return 1;; esac
  kill -0 "$_nw_old" 2>/dev/null || return 1
  _nw_current=$(ndg_watcher_start "$_nw_old") || return 2
  if [ -z "$_nw_oldstart" ]; then _nw_unpinned=1
  else [ "$_nw_oldstart" = "$_nw_current" ] || return 1; fi
  _nw_oldstart=$_nw_current
  ndg_watcher_pid_matches "$_nw_old" "$_nw_oldstart" || return 2
}

# Remove only this shell's token and compatibility PID file. Release the token
# last so a new claimant cannot publish its PID while the old one cleans up.
ndg_watcher_release(){
  [ -n "$_ndgw_token" ] && [ -d "$_ndgw_token" ] || return 0
  _nw_p=""; IFS=' ' read -r _nw_p _nw_rest 2>/dev/null <"$_ndgw_pidfile"
  [ "$_nw_p" = "$$" ] && rm -f "$_ndgw_pidfile"
  rmdir "$_ndgw_token" 2>/dev/null && rmdir "$_ndgw_lock" 2>/dev/null
  _ndgw_token=""
}

# Claim: 0 owns the run; 1 same-version watcher already runs; 2 cannot safely
# proceed. A legacy PID-only watcher may be reused, but replacement needs its
# recorded start tick so a recycled PID cannot authorize killing a new process.
ndg_watcher_claim(){
  _nw_claim_wait=0
  while ! mkdir "$_ndgw_lock" 2>/dev/null; do
    if ndg_watcher_owner; then
      if kill -0 "$_ndgw_owner" 2>/dev/null; then
        _nw_current=$(ndg_watcher_start "$_ndgw_owner") || return 2
        if [ "$_nw_current" = "$_ndgw_owner_start" ]; then
          ndg_watcher_pid_matches "$_ndgw_owner" "$_ndgw_owner_start" || return 2
          [ "$_ndgw_owner_version" = "$_ndgw_version" ] && return 1
          ndg_watcher_stop_pid "$_ndgw_owner" "$_ndgw_owner_start" "$_ndgw_owner_token" || return 2
        fi
      fi
      # Only the winner of this atomic rmdir may remove the containing lock.
      rmdir "$_ndgw_owner_token" 2>/dev/null && rmdir "$_ndgw_lock" 2>/dev/null
    fi
    [ "$_nw_claim_wait" -lt 5 ] || return 2
    sleep 1; _nw_claim_wait=$((_nw_claim_wait+1))
  done
  _nw_self_start=$(ndg_watcher_start "$$") || { rmdir "$_ndgw_lock" 2>/dev/null; return 2; }
  _ndgw_token=$_ndgw_lock/$$.$_ndgw_version.$_nw_self_start
  mkdir "$_ndgw_token" 2>/dev/null || { _ndgw_token=""; rmdir "$_ndgw_lock" 2>/dev/null; return 2; }
  ndg_watcher_legacy; _nw_legacy_rc=$?
  if [ "$_nw_legacy_rc" = 0 ] && [ "$_nw_old" != "$$" ]; then
    if [ "$_nw_oldver" = "$_ndgw_version" ]; then ndg_watcher_release; return 1; fi
    [ "$_nw_unpinned" = 0 ] || { ndg_watcher_release; return 2; }
    ndg_watcher_stop_pid "$_nw_old" "$_nw_oldstart" || { ndg_watcher_release; return 2; }
  elif [ "$_nw_legacy_rc" = 2 ]; then ndg_watcher_release; return 2
  fi
  printf '%s %s %s\n' "$$" "$_ndgw_version" "$_nw_self_start" >"$_ndgw_pidfile" || { ndg_watcher_release; return 2; }
}

# Explicit operator stop. An in-flight claimant gets time to publish its token;
# an unknown lock makes the request fail rather than racing a possible worker.
ndg_watcher_stop(){
  _nw_join_wait=0
  while [ -d "$_ndgw_lock" ]; do
    if ndg_watcher_owner; then
      ndg_watcher_stop_pid "$_ndgw_owner" "$_ndgw_owner_start" "$_ndgw_owner_token" || return 2
      rmdir "$_ndgw_owner_token" 2>/dev/null && rmdir "$_ndgw_lock" 2>/dev/null
    fi
    [ -d "$_ndgw_lock" ] || break
    [ "$_nw_join_wait" -lt 5 ] || return 2
    sleep 1; _nw_join_wait=$((_nw_join_wait+1))
  done
  ndg_watcher_legacy; _nw_legacy_rc=$?
  [ "$_nw_legacy_rc" != 1 ] || return 0
  [ "$_nw_legacy_rc" = 0 ] || return 2
  [ "$_nw_unpinned" = 0 ] || return 2
  ndg_watcher_stop_pid "$_nw_old" "$_nw_oldstart"
}
