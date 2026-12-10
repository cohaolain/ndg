#!/bin/sh
# MENU-HIDE: 1   (driven from the hub's N Sound page)
# MENU-TITLE: N Sound: audio-path test tone (5 min)
# MENU-DESC: A soft two-note chime (-20 dBFS) once a second for up to 5 minutes, through the same path as the engine. Parked: try it over radio, Bluetooth and Android Auto, and with media paused. Stop = tap 88.
. "$(dirname "$0")/_nsound.sh"
ns_lock; ns_start tone 300; rc=$?; ns_unlock; echo "N Sound: $(cat "$NS_STF" 2>/dev/null)"; exit $rc
