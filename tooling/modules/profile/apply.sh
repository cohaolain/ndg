#!/bin/sh
# MENU-HIDE: 1
# MENU-TITLE: Profile: apply vehicle-settings profile
# MENU-DESC: Applies the user's "profile" of vehicle settings (e.g. Driver Attention Warning off, Speed-limit warning
#   off) at plug and from the hub. Each setting is tri-state: LEAVE (do not change - the default), force OFF, force ON.
#
# SAFETY GATE (read features/profile/README.md + USM-DAW-SPEEDLIMIT-RE.md): turning DAW / speed-limit warning off means
# sending a vendor USM frame via MICOM SetCANMicomRecv (new CAN IDs 0x065/0x06B, a SAFETY-relevant write OUTSIDE the
# dev/AGENTS.md CAN-TX allowlist). It is NOT approved and NOT captured-confirmed yet, so the actual transmit is HARD-OFF
# here (PROFILE_USM_SEND=0, not a setting). This module currently only: reads the profile, reads the CURRENT state off
# the bus (receive-only, allowed), logs exactly what it WOULD send, and records that it did NOT send it. When the
# maintainer approves and a vendor-toggle capture pins the real frame, the sender is wired in modules/can-tx (allowlist)
# and PROFILE_USM_SEND is flipped on under that approval - never from a user setting.
NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"
RAMC=/tmp/.ndg_settings.conf; CARC=/tmp/.ndg_car.conf
getv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" "$RAMC" 2>/dev/null | head -n 1; }
carv(){ sed -n "s/^$1=\([A-Za-z0-9_]*\).*/\1/p" "$CARC" 2>/dev/null | head -n 1; }
state(){ case "$1" in 0) echo "leave as the car set it";; 1) echo "force OFF";; 2) echo "force ON";; *) echo "leave";; esac; }

# ---- the hard safety gate: this is NOT a user setting and must stay 0 until the maintainer approves + a capture confirms
PROFILE_USM_SEND=0

mkdir -p "$OUT" 2>/dev/null
LOG="$OUT/profile.log"; : > "$LOG"
log(){ echo "$(ts) $*" | tee -a "$LOG" >> "$L"; }

log "profile apply: start (USM transmit is ${PROFILE_USM_SEND:-0} - $( [ "$PROFILE_USM_SEND" = 1 ] && echo 'ENABLED by approval' || echo 'GATED OFF: nothing is sent to the vehicle' ))"

CARFAM=$(carv CARFAM); INSTER=$(carv INSTER)
DAW=$(getv PROFILE_DAW); SLW=$(getv PROFILE_SLW)
[ -n "$DAW" ] || DAW=0; [ -n "$SLW" ] || SLW=0
log "profile: DAW=$DAW ($(state "$DAW")) · Speed-limit warning=$SLW ($(state "$SLW")) · car CARFAM=$CARFAM INSTER=$INSTER"

# ---- read the CURRENT state off the bus (receive-only, from the CAN decoder's json; always allowed) ----
CANJ=/tmp/.ndg_can.json
daw_now="?"; if [ -f "$CANJ" ]; then
  # CF_Lkas_Daw_USM is the 3-bit DAW setting echoed on 0x53E; the decoder exposes it if present
  daw_now=$(sed -n 's/.*"CF_Lkas_Daw_USM":\([0-9-]*\).*/\1/p' "$CANJ" 2>/dev/null | head -n1)
  [ -n "$daw_now" ] || daw_now="?"
fi
log "profile: current DAW setting on the bus (0x53E CF_Lkas_Daw_USM) = $daw_now (receive-only read)"

# ---- the frames we WOULD send (documented, never transmitted while gated) ----
# From features/profile/USM-DAW-SPEEDLIMIT-RE.md: DAW OFF  = ID 0x065 [.. d5=0C d6=30], Speed-limit OFF = ID 0x06B [d0=80 d1=20 d2=08 .. d7=20]
want_send=0
case "$DAW" in 1) log "profile: DAW -> OFF would send SetCANMicomRecv ID 0x065 [00 00 00 00 00 0C 30 00] (d6=0x30 = OFF)"; want_send=1;;
               2) log "profile: DAW -> ON  would send the ON frame (ID 0x065, d6 = 0x10/0x20 per level) - value TBD from a capture"; want_send=1;; esac
case "$SLW" in 1) log "profile: Speed-limit warning -> OFF would send SetCANMicomRecv ID 0x06B [80 20 08 00 00 00 00 20] (d7=0x20 = OFF)"; want_send=1;;
               2) log "profile: Speed-limit warning -> ON would send the ON frame (ID 0x06B, d7 per mode) - value TBD from a capture"; want_send=1;; esac

if [ "$want_send" = 0 ]; then
  log "profile: nothing to change (both left as the car set them). Done."
  echo "profile applied: no vehicle-setting changes requested" >> "$L"; exit 0
fi

if [ "$PROFILE_USM_SEND" != 1 ]; then
  log "profile: NOT SENT - the USM write is gated off (needs maintainer approval + a vendor-toggle capture; see features/profile/USM-DAW-SPEEDLIMIT-RE.md). The car's settings are unchanged."
  echo "profile: change requested but USM transmit is gated off - nothing sent" >> "$L"; exit 0
fi

# ---- (future) the approved path: parked-only, Inster/2D, via the can-tx sender under its own allowlist entry ----
# This block only runs once PROFILE_USM_SEND=1 is set under an explicit maintainer approval. It is intentionally not
# wired to a transmitter yet: the sender must live in modules/can-tx with the new IDs added to the hard allowlist.
log "profile: ERROR - PROFILE_USM_SEND=1 but no approved sender is wired. Refusing to improvise a MICOM write."
echo "profile: refused - no approved USM sender" >> "$L"; exit 3
