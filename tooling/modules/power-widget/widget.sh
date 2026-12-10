#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Live kW graph in split-screen (real power)
# MENU-DESC: Then Settings > Theme/Layout > Split screen > Compass. Shows the car's live kW instead of the compass.
# ACTIVE + RAM-only + REBOOT-REVERSIBLE. "Roll our own" EV power SPLIT-SCREEN widget.
# Binds OUR own QML panel over a BENIGN AW plugin's gui=1 screen (CompassWidget NEW2.0) so our live
# kW/SoC graph renders in a split-screen slot — WITHOUT the vendor ElectricityUse (plugin-41) crash.
# It references ZERO ECO3/plugin context (that's what aborts plugin-41 on gui=1) and never touches
# ssSet / item16 / wt.itz, so there is no persisted state and no crash-loop. Reverts on umount/reboot.
# AFTER running: on the car, Home -> Edit Widgets -> place the "Compass" widget in a split-screen slot;
# it will render our panel. (RE: evidence/roll-our-own-splitscreen-widget.md)
. "$(dirname "$0")/../_common.sh"
PANEL="$NDG_MODS/power-widget/roll_our_own_aw_panel.qml"
TGT="/app/plugins/CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml"
sec "ROLL-OUR-OWN AW power widget (bind our panel over CompassWidget gui=1 screen; RAM-only)"
[ -f "$PANEL" ] || { echo "panel QML missing on USB: $PANEL" >>"$L"; finish 1; }
[ -f "$TGT" ]   || { echo "AW target not found (trim/theme diff?): $TGT" >>"$L"; finish 2; }
# already bound? (idempotent)
# already bound (boot or earlier run): refresh the panel IN PLACE - the bind pins /tmp/.ndg_aw_panel.qml's inode, and
# `cat >` rewrites that same inode, so the split-screen shows the new panel the next time it is (re)opened
if grep -q " $TGT " /proc/mounts 2>/dev/null; then cat "$PANEL" > /tmp/.ndg_aw_panel.qml && echo "already bound; panel refreshed in place (umount '$TGT' to revert)" >>"$L"; finish 0; fi
cp "$PANEL" /tmp/.ndg_aw_panel.qml
run 5 mount --bind /tmp/.ndg_aw_panel.qml "$TGT"
grep -q " $TGT " /proc/mounts 2>/dev/null && echo "BOUND our panel over CompassWidget NEW2.0 screen (RAM-only VFS overlay; /app untouched)" >>"$L" || { echo "bind FAILED" >>"$L"; finish 3; }
# passive MICOM telemetry daemon feeds /tmp/.ndg_ui.json (kW/SoC) that the panel reads via async XHR
# NOT `ps`: on the car /bin/ps is procps and with no args lists only this terminal's processes -> it never saw the
# real runner and started a SECOND one (on-car: menu status flickered idle/done). Scan /proc instead.
RUNNING=0; for p in /proc/[0-9]*; do case "$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null)" in *ndg_runner.sh*) RUNNING=1; break;; esac; done
if [ "$RUNNING" = 0 ]; then
  : > /tmp/.ndg_ui.json
  JSON=/tmp/.ndg_ui.json PAYDIR="$NDG_CODE/payloads" MODDIR="$NDG_MODS" setsid sh "$NDG_CODE/ndg_runner.sh" >/tmp/.ndg_runner.log 2>&1 &
  echo "started ndg telemetry daemon pid=$! (passive session-DBus /PhevInterface -> /tmp/.ndg_ui.json; NO CAN TX)" >>"$L"
else echo "ndg telemetry daemon already running" >>"$L"; fi
echo "NEXT (on car): Home -> Edit Widgets -> place the 'Compass' widget in a split-screen slot -> it renders OUR live kW/SoC graph." >>"$L"
echo "CAVEAT: async-XHR file read is proven in AppSetup; first live bind in an AW plugin engine confirms it here." >>"$L"
echo "REVERT: umount '$TGT'  (or reboot). No persistence, no wt.itz, no plugin-41." >>"$L"
sync
finish 0
