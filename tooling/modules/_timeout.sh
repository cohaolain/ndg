# Shared timeout API for payload.sh and module scripts.
# Revision is reported by their existing startup log lines.
ndg_timeout_revision(){ echo 20261230.1; }

# car busybox has NO `timeout` applet -> shell-watchdog fallback so T actually caps (a no-op would let a
# blocking call hang the whole module/payload). See payload.sh for the rationale.
if command -v timeout >/dev/null 2>&1; then T(){ _t=$1; shift; timeout "$_t" "$@"; }
else
  # Isolate only this invocation. Retained EU260128 vendor-userspace evidence
  # confirms /usr/bin/setsid; still verify the group/session before running the
  # target. Without the primitive or /proc proof, return 125 without side effects.
  # A subshell keeps job-control and temporary variables out of the caller.
  T(){ (
    [ "$#" -ge 2 ] || exit 125
    case "$1" in ''|.|*[!0-9.]*|*.*.*) echo "timeout fallback: invalid duration" >&2; exit 125;; esac
    command -v setsid >/dev/null 2>&1 || { echo "timeout fallback: setsid unavailable" >&2; exit 125; }
    set +m   # the background setsid child must not already be a group leader
    setsid sh -c '
      ndg_timeout_isolated(){
        row=$(cat "/proc/$$/stat" 2>/dev/null) || return 1
        fields=${row##*) }; [ "$fields" != "$row" ] || return 1
        set -- $fields
        [ "$#" -ge 4 ] && [ "$3" = "$$" ] && [ "$4" = "$$" ]
      }
      ndg_timeout_isolated || { echo "timeout fallback: isolated group not verified" >&2; exit 125; }
      seconds=$1; shift
      "$@" & child=$!
      (
        cancelled=0; sleeper=
        ndg_timeout_cancel(){ cancelled=1; [ -z "$sleeper" ] || kill -TERM "$sleeper" 2>/dev/null; }
        trap ndg_timeout_cancel HUP INT TERM
        sleep "$seconds" & sleeper=$!
        # TERM can arrive before the sleeper PID is published. The flag covers
        # that window; a second wait reaps it if the first wait was interrupted.
        [ "$cancelled" = 0 ] || kill -TERM "$sleeper" 2>/dev/null
        wait "$sleeper" 2>/dev/null
        if [ "$cancelled" != 0 ]; then wait "$sleeper" 2>/dev/null; exit 0; fi
        # $$ is the verified, still-live supervisor. Its group contains only
        # this command and descendants that have not deliberately detached.
        kill -KILL "-$$"
      ) </dev/null >/dev/null 2>&1 & timer=$!
      wait "$child" 2>/dev/null; rc=$?
      kill -TERM "$timer" 2>/dev/null
      wait "$timer" 2>/dev/null
      exit "$rc"
    ' ndg-timeout "$@" & supervisor=$!
    wait "$supervisor" 2>/dev/null
  ); }
fi
