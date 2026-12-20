#!/bin/sh
# Load / I/O / stall sampler (module syslog, SYSMON=1). Sourced helper, not a menu entry: payload.sh starts it at plug,
# detached. READ-ONLY: ndg_sysmon only reads /proc; its log lives in RAM and this loop appends the new part to the stick
# every 30 s (one small append, no sync of its own), so a stalled stick never stalls the sampler.
#   sh _sysmon.sh <bin dir> <plug log dir>
# Output: <plug log dir>/sysmon.log ("sum" + "top" every 10 s, "HOT" + D-state tasks on a stall; see ndg_sysmon.c).
# Stops when the stick goes away (the plug folder vanishes) or on a replug (payload.sh kills ndg_sysmon first).
set +e
BIN=$1; OUT=$2
[ -x "$BIN/ndg_sysmon" ] && [ -d "$OUT" ] || exit 2
X=/tmp/.ndg_sysmon_bin; mkdir -p "$X" && cp "$BIN/ndg_sysmon" "$X/ndg_sysmon" && chmod 0755 "$X/ndg_sysmon" || exit 3   # stick is noexec
R=/tmp/.ndg_sysmon.log; rm -f "$R" "$R.1"
"$X/ndg_sysmon" "$R" "${SYSMON_TICK_MS:-1000}" "${SYSMON_SUM_S:-10}" </dev/null >/dev/null 2>&1 &
SP=$!; echo "$SP" > /tmp/.ndg_sysmon.pid
D="$OUT/sysmon.log"; off=0
copy(){   # append what is new since the last copy (the sampler rotates at 2 MiB: then take the rest of .1 first)
  sz=$(wc -c < "$R" 2>/dev/null); sz=${sz:-0}
  if [ "$sz" -lt "$off" ]; then [ -f "$R.1" ] && tail -c +$((off+1)) "$R.1" >> "$D" 2>/dev/null; off=0; fi
  [ "$sz" -gt "$off" ] || return 0
  tail -c +$((off+1)) "$R" 2>/dev/null | head -c $((sz-off)) >> "$D" 2>/dev/null && off=$sz; }
while kill -0 "$SP" 2>/dev/null; do
  sleep 30
  [ -d "$OUT" ] || { kill "$SP" 2>/dev/null; break; }   # stick pulled
  copy
done
[ -d "$OUT" ] && copy
rm -f /tmp/.ndg_sysmon.pid
