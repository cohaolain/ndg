#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Settings: apply (hub pages)
# MENU-DESC: Saves the choices made on the hub pages to the stick (ndg-settings.conf) and applies what can be applied now.
# Choices arrive as reads: the page READS /tmp/.ndg_tap/aa/<KEY>_<value>; the newest atime per key wins. (core: every
# build; the per-feature "apply now" parts are module blocks, deleted from builds without that module.)
NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"   # no D-Bus needed here
CONF="$USB_ROOT/ndg-settings.conf"; RAMC=/tmp/.ndg_settings.conf; PD=/tmp/.ndg_tap/aa
[ -d "$PD" ] || { echo "REFUSED: $PD missing (payload.sh creates it at plug)" >>"$L"; exit 2; }
newest(){ _b=-1; _v=""; for f in "$PD"/"$1"_*; do [ -f "$f" ] || continue; _a=$(stat -c %X "$f" 2>/dev/null || echo 0)
  [ "$_a" -gt "$_b" ] 2>/dev/null && { _b=$_a; _v=${f##*/$1_}; }; done; printf '%s' "$_v" | tr -cd '0-9'; }   # newest atime
get(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" "$RAMC" 2>/dev/null | head -n 1; }
get(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" "$RAMC" 2>/dev/null | head -n 1; }
# >>> mod:android-auto
OLD_DPI=$(get AA_DPI); OLD_NS=$(get AA_NOTICE_SKIP); OLD_AO=$(get AA_AUTO_OPEN)
# >>> mod:ev-model
OLD_EV=$(get AA_EV_MODEL)
# <<< mod:ev-model
# >>> mod:aa-cluster-tbt
OLD_TBT=$(get AA_CLUSTER_TBT); OLD_PC=$(get AA_PRECOND)
# <<< mod:aa-cluster-tbt
# <<< mod:android-auto
# >>> mod:profile
OLD_PDAW=$(get PROFILE_DAW); OLD_PSLW=$(get PROFILE_SLW)
# <<< mod:profile
# every KEY=digits already in the settings is kept (future keys too); keys with a choice file take the newest pick.
# Comments in the stick file are not preserved (it is rewritten as KEY=value lines).
KEYS=$( { sed -n 's/^\([A-Z][A-Z0-9_]*\)=[0-9]*.*/\1/p' "$RAMC" 2>/dev/null; ls "$PD" 2>/dev/null | sed -n 's/^\([A-Z][A-Z0-9_]*\)_[0-9]*$/\1/p'; } | sort -u )
{ echo "# NDG settings - written by the hub $(date '+%Y-%m-%d %H:%M' 2>/dev/null). KEY=digits only."
  for k in $KEYS; do v=$(newest $k); [ -n "$v" ] || v=$(get $k); [ -n "$v" ] && echo "$k=$v"; done; } > "$RAMC.tmp" && mv -f "$RAMC.tmp" "$RAMC"
cp "$RAMC" "$CONF" 2>>"$L" && sync; echo "saved:" >>"$L"; cat "$RAMC" >>"$L"
# TRY_UNTESTED may have changed: recompute this car's support tiers (RUN_* / EV_MODEL_OK in ndg_car.conf, the hub's json)
[ -f "$NDG_MODS/core/_support.sh" ] && sh "$NDG_MODS/core/_support.sh" >>"$L" 2>&1
# >>> mod:android-auto
DPI=$(get AA_DPI)
# A phone already connected only sees a newly armed Android Auto patch / DPI after it reconnects (exchanged at
# connection). AA_AUTO_RECONNECT=1 (default): restart the projection app, which re-arms everything that is on.
. "$NDG_MODS/android-auto/_aa_rearm.sh"
NEWAA=0; { [ -n "$OLD_DPI" ] && [ "$DPI" != "$OLD_DPI" ]; } && NEWAA=1
# >>> mod:ev-model
EV=$(get AA_EV_MODEL); { [ "$EV" = 1 ] && [ "$OLD_EV" != 1 ] && aa_ev_ok; } && NEWAA=1
# <<< mod:ev-model
# >>> mod:aa-cluster-tbt
TBT=$(get AA_CLUSTER_TBT); PC=$(get AA_PRECOND)
want(){ [ "$1" = 1 ] || [ "$2" = 1 ] || [ "$2" = 2 ]; }
W_OLD=0; want "$OLD_TBT" "$OLD_PC" && W_OLD=1; W_NEW=0; want "$TBT" "$PC" && W_NEW=1
[ "$W_NEW" = 1 ] && [ "$W_OLD" = 0 ] && NEWAA=1
# <<< mod:aa-cluster-tbt
RC=0
if [ "$NEWAA" = 1 ] && [ "$(get AA_AUTO_RECONNECT)" != 0 ] && aa_session_active; then
  RC=1; echo "phone connected ($AA_SESSION) and a new Android Auto feature/size was switched on -> restarting the projection app so it applies now (AA_AUTO_RECONNECT=1)" >>"$L"; fi
case "$DPI" in ''|*[!0-9]*) DPI=0;; esac
if [ "$DPI" -ge 100 ] && [ "$DPI" -le 400 ]; then echo "$DPI" > /tmp/.ndg_aa_dpi   # 240 = factory (sent live so a reconnect reverts)
  P=$(pidof AppProjection 2>/dev/null | cut -d' ' -f1)
  if [ "$DPI" != "$OLD_DPI" ] && [ -n "$P" ] && grep -q ndg_aa_native.so /proc/$P/maps 2>/dev/null && [ -p /run/ndg_aa/cmd ]; then
    echo "density $DPI" > /run/ndg_aa/cmd; sleep 1; grep "density:" /run/ndg_aa/native.log 2>/dev/null | tail -n 1 >>"$L"; fi; fi
# size / notice / auto-open changed: (re)apply through the helper for the USB cable (76 wired mode loads it if needed and sends
# every current choice, factory values included; a running wireless session keeps its own copy: 76 runs one instance)
if [ $RC != 1 ] && { aa_wired_wanted || aa_helper_loaded; } && \
   { [ "$DPI" != "$OLD_DPI" ] || [ "$(get AA_NOTICE_SKIP)" != "$OLD_NS" ] || [ "$(get AA_AUTO_OPEN)" != "$OLD_AO" ]; }; then aa_wired_start 30; fi
# >>> mod:ev-model
if [ "$EV" != "$OLD_EV" ]; then
  if [ "$EV" = 1 ] && [ $RC = 1 ]; then :
  elif [ "$EV" = 1 ] && ! aa_ev_ok; then echo "EV model: REFUSED - not an Inster / car type unknown (see /tmp/.ndg_car.conf); setting saved, nothing armed" >>"$L"
  elif [ "$EV" = 1 ]; then ( EV_AA_WAIT=60 sh "$NDG_MODS/ev-model/arm.sh" ) >/dev/null 2>&1 </dev/null & echo "EV model: arming now" >>"$L"
  else NDG_REVERT=1 sh "$NDG_MODS/ev-model/arm.sh" >>"$L" 2>&1; echo "EV model: disarmed" >>"$L"; fi; fi
# <<< mod:ev-model
# >>> mod:aa-cluster-tbt
# AA turn-by-turn -> cluster: the follower (CANService nav-follow) re-reads /tmp/.ndg_settings.conf every 0.5 s, so OFF
# clears the cluster at once; 86 additionally loads/disarms the receiver and starts/stops the follower process.
# Maps -> preconditioning (AA_PRECOND 0/1/2) shares the receiver + follower: "wanted" = either feature on.
[ "$PC" != "$OLD_PC" ] && echo "Maps preconditioning: AA_PRECOND=$PC (the follower re-reads it every 0.5 s; 0 = vendor cancel at once)" >>"$L"
if [ "$W_NEW" != "$W_OLD" ]; then
  if [ "$W_NEW" = 1 ] && [ $RC = 1 ]; then :
  elif [ "$W_NEW" = 1 ]; then ( AA_NAV_WAIT=60 sh "$NDG_MODS/aa-cluster-tbt/arm.sh" ) >/dev/null 2>&1 </dev/null & echo "cluster TBT: starting (86)" >>"$L"
  else NDG_REVERT=1 sh "$NDG_MODS/aa-cluster-tbt/arm.sh" >>"$L" 2>&1; echo "cluster TBT: off (86 revert: follower stopped + cluster cleared)" >>"$L"; fi; fi
# <<< mod:aa-cluster-tbt
[ $RC = 1 ] && { ( unset NDG_NO_SBUS; sh "$NDG_MODS/android-auto/restart-projection.sh" ) >/dev/null 2>&1 </dev/null & echo "restart projection started: it re-arms every enabled feature" >>"$L"; }
# <<< mod:android-auto
# >>> mod:profile
# Auto-apply profile changed in the hub: re-run apply (reads the new PROFILE_* choices; while gated it logs what it would
# send and sends nothing). Runs even when turned back to "leave" so the log reflects the current intent.
PDAW=$(get PROFILE_DAW); PSLW=$(get PROFILE_SLW)
if [ "$PDAW" != "$OLD_PDAW" ] || [ "$PSLW" != "$OLD_PSLW" ]; then
  ( sh "$NDG_MODS/profile/apply.sh" ) >/dev/null 2>&1 </dev/null & echo "profile: PROFILE_DAW=$PDAW PROFILE_SLW=$PSLW (apply queued; USM transmit gated off -> nothing sent to the car)" >>"$L"; fi
# <<< mod:profile
sync; exit 0
