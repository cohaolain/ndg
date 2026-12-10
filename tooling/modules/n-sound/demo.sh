#!/bin/sh
# MENU-HIDE: 1   (driven from the hub's N Sound page)
# MENU-TITLE: N Sound: 40 s demo (parked)
# MENU-DESC: A scripted drive with the current profile: start-up, two revs, a full-throttle run through the gears, lift-off crackle, paddle + braking downshifts. Needs no driving; doubles as the audio-path test.
. "$(dirname "$0")/_nsound.sh"
ns_lock; ns_start demo 40; rc=$?; ns_unlock; echo "N Sound: $(cat "$NS_STF" 2>/dev/null)"; exit $rc
