#!/bin/sh
# After either wireless worker releases its resources, leave the shared vbtd hook armed only
# while the other worker still owns a session. Called detached so the exiting worker is not waited on.
sleep 2
for f in /tmp/.ndg_aa76.pid /tmp/.ndg_carplay.pid; do
  p=$(cat "$f" 2>/dev/null)
  [ -n "$p" ] && [ -d "/proc/$p" ] && exit 0
done
[ -p /run/ndg_aa/vbtd_cmd ] && echo disarm > /run/ndg_aa/vbtd_cmd
