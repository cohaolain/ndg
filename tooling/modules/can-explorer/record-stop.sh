#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: CAN recording: PAUSE
# MENU-DESC: Pauses the always-on CAN recording for THIS plug only (file closed, stays on the stick). Next plug records again.
# Creates /tmp/.ndg_canrec.pause; ndg_canrx closes the file within ~0.5 s and marks the gap. Resume = 40.
# payload.sh removes the pause flag at every plug, so a pause never carries over to the next session.
if [ -f /tmp/.ndg_canrec ]; then : > /tmp/.ndg_canrec.pause; sync 2>/dev/null; echo "paused: $(cat /tmp/.ndg_canrec) (resume with 40)"
else echo "not recording"; fi
