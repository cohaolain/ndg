#!/bin/sh
# MENU-TITLE: Revert features (keep menu)
# MENU-DESC: Stops what NDG started (N Sound, wireless AA, CAN transmit, the EV range shim, the split-screen widget). Pulling the stick no longer stops anything; a reboot without the stick reverts everything.
# RAM-only undo of the menu-launched features. Leaves the menu, SSH and the runner up.
. "$(dirname "$0")/../_common.sh"
sec "REVERT menu-launched features"
TGT="/app/plugins/CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml"
while grep -q " $TGT " /proc/mounts 2>/dev/null; do umount "$TGT" 2>>"$L" || break; echo "unbound power widget (Compass back to vendor)" >>"$L"; done
_evp=$(pidof AppProjection 2>/dev/null | cut -d' ' -f1)   # v2 shim is injected (no /tmp/ev_aa_model.so any more): check the live maps
{ [ -n "$_evp" ] && grep -q ev_aa_model.so "/proc/$_evp/maps" 2>/dev/null || [ -f /tmp/ev_aa_model.so ]; } && [ -f "$NDG_MODS/ev-model/arm.sh" ] && NDG_REVERT=1 sh "$NDG_MODS/ev-model/arm.sh" >>"$L" 2>&1 && echo "AA EV-model shim disarmed in place (no restart)" >>"$L" || echo "AA EV-model shim not loaded - left AppProjection alone" >>"$L"
[ -f "$NDG_MODS/startup-confirm/arm.sh" ] && NDG_REVERT=1 NDG_LOG="$L" sh "$NDG_MODS/startup-confirm/arm.sh"   # startup notice overlay (unbind)
# CAN TX test module: end any running cluster hold (SIGTERM makes it send its CLEAR) and remove its staging
# AA turn-by-turn -> cluster: disarm the nav receiver in place (follower: stopped by the CANService SIGTERM below -> it clears)
{ [ -n "$_evp" ] && grep -q aa_nav.so "/proc/$_evp/maps" 2>/dev/null; } && [ -p /tmp/aa_nav.cmd ] && { echo disarm > /tmp/aa_nav.cmd & sleep 1; echo "AA nav receiver disarmed in place" >>"$L"; }
for p in /proc/[0-9]*; do case "$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null)" in *CANService*) kill -TERM "${p#/proc/}" 2>/dev/null && echo "stopped CANService ${p#/proc/}" >>"$L";; esac; done
sleep 1; rm -rf /tmp/.ndg_cantx_bin /run/.ndg_cantx_bin /tmp/.ndg_cantx.* 2>/dev/null
# : the stick is no longer a kill switch, so this is the manual one: N Sound and wireless Android Auto too
[ -f "$NDG_MODS/n-sound/stop.sh" ] && sh "$NDG_MODS/n-sound/stop.sh" >>"$L" 2>&1 && echo "N Sound stopped" >>"$L"
[ -f "$NDG_MODS/android-auto/wireless-stop.sh" ] && [ -f /tmp/.ndg_aa76.pid ] && sh "$NDG_MODS/android-auto/wireless-stop.sh" >>"$L" 2>&1 && echo "wireless Android Auto stopped" >>"$L"
sync; finish 0
