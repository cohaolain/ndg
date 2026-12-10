#!/bin/sh
# MENU-HIDE: 1   (driven from the hub's N Sound page; still runnable by hand: sh n-sound/start.sh)
# MENU-TITLE: N Sound: start the virtual engine
# MENU-DESC: Plays a synthesised engine that follows the car (speed, torque, accelerator, brake, regen paddles) through the media audio. Sound only. Stop = tap 88 or unplug.
# Settings (stick ndg-settings.conf, applied live): NSOUND_PROFILE, NSOUND_VOL, NSOUND_POPS, NSOUND_SHIFTS, NSOUND_PADDLE,
# NSOUND_IDLE_S, NSOUND_MAXKMH, NSOUND_DEV. At plug only with NSOUND_AUTO=1 (payload.sh). See modules/n-sound/README.md.
. "$(dirname "$0")/_nsound.sh"
ns_lock; ns_start run; rc=$?; ns_unlock; echo "N Sound: $(cat "$NS_STF" 2>/dev/null)"; exit $rc
