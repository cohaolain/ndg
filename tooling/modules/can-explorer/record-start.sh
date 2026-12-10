#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: CAN recording: RESUME
# MENU-DESC: Starts / resumes the CAN recording (every can bus -> recordings/can/<time>/can_all.log on this stick). Receive-only. Developer tool.
# Recording starts by itself at every plug (payload.sh CANREC=1). This only undoes a Pause (41) for THIS plug: it removes
# /tmp/.ndg_canrec.pause; ndg_canrx reopens the same file (append) within ~0.5 s. If recording is off (CANREC=0, or no
# payload.sh session), it starts one in the current session folder (/tmp/.ndg_session_dir) or the stick root.
# Deliberately NOT sourcing _common.sh: it probes the session bus (seconds) and makes a RESULT dir; this must be instant.
USB_ROOT="$(cat /tmp/.ndg_stick_dir 2>/dev/null)"; [ -n "$USB_ROOT" ] || USB_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"   # the stick, not the RAM copy
[ -f /tmp/.ndg_nousb ] && { echo "refusing: the stick has been removed (recording writes to the stick)"; exit 1; }
case "$USB_ROOT" in /media/*|/mnt/*|/run/media/*) ;; *) echo "refusing: $USB_ROOT is not a USB mount"; exit 1;; esac
R=0; for p in /proc/[0-9]*; do c=$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null); case "$c" in *bin/ndg_canrx*|*/ndg_canrx\ *) R=1;; esac; done
[ "$R" = 1 ] || echo "WARNING: ndg_canrx not running - nothing will be recorded until it is"
rm -f /tmp/.ndg_canrec.pause
if [ -f /tmp/.ndg_canrec ]; then echo "recording (resumed) -> $(cat /tmp/.ndg_canrec)"; exit 0; fi
# a developer tool: recording only with Developer tools on
grep -q '^DEBUG_TOOLS=1' /tmp/.ndg_settings.conf 2>/dev/null || { echo "refusing: CAN recording is a developer tool (NDG Settings › Developer tools)"; exit 3; }
# recordings/can/<plug ts>/can_all.log (payload.sh writes the folder + ts at plug); no session -> recordings/can/<now>/
RD=$(cat /tmp/.ndg_rec_dir 2>/dev/null); case "$RD" in "$USB_ROOT"/*) ;; *) RD="$USB_ROOT/recordings";; esac
RT=$(cat /tmp/.ndg_session_ts 2>/dev/null); [ -n "$RT" ] || RT=$(date +%Y%m%d-%H%M%S 2>/dev/null)
F="$RD/can/$RT/can_all.log"; mkdir -p "${F%/*}" || { echo "cannot create ${F%/*}"; exit 2; }
printf '%s\n' "$F" > /tmp/.ndg_canrec.tmp && mv -f /tmp/.ndg_canrec.tmp /tmp/.ndg_canrec
echo "recording -> $F (pause with 41)"
