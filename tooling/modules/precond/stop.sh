#!/bin/sh
# MENU-HIDE: 1   (driven from the hub's Preconditioning page)
# MENU-TITLE: Battery preconditioning: stop
# MENU-DESC: Stops the preconditioning timer; the car gets the factory cancel (as when navigation guidance ends), unless Android Auto Maps preconditioning (AA_PRECOND) wants it: then Maps takes it back without a cancel.
. "$(dirname "$0")/_precond.sh"
if p=$(pt_running); then kill -TERM "$p" 2>/dev/null; i=0; while [ $i -lt 60 ] && [ -d /proc/$p ]; do if sleep 0.1 2>/dev/null; then i=$((i+1)); else sleep 1; i=$((i+10)); fi; done
  [ -d /proc/$p ] && kill -9 "$p" 2>/dev/null; if tail -n 4 "$PC_LOG" 2>/dev/null | grep -q 'handed back to the Maps relay'; then pnote "STOP: pid $p (handed back to Maps preconditioning, no cancel)"; pst "off: stopped - Maps preconditioning (Android Auto) carries on"
  else pnote "STOP: pid $p (it sent the vendor cancel)"; pst "off: stopped"; fi
else pst "off: was not running"; fi
echo "Preconditioning: $(cat "$PT_STF")"; exit 0
