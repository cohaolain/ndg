#!/bin/sh
# READ-ONLY, NO CAN TX. Passive live vehicle data: monitor MICOM + appphev signals + cache getters.
. "$(dirname "$0")/../_common.sh"
sec "MICOM live (PASSIVE monitor + cache getters; nothing transmitted on CAN)"
( T 22 dbus-monitor --system "type='signal',interface='com.lge.car.micom.ihu'" "type='signal',interface='com.lge.car.micom.can'" > "$OUT/micom_monitor.txt" 2>&1 ) & M1=$!
( T 22 dbus-monitor --session "type='signal',interface='com.lge.hkmc.avn.appfunc.appphev.phevinterface'" > "$OUT/appphev_signals.txt" 2>&1 ) & M2=$!
{ for m in AskSocLevel AskVehicleTypeAndEnergySource AskValetMode AskSecureMode AskSysVersion AskPartNumberInfo AskFactoryModeInfo AskLCDSetInfoValue; do
    echo "== [system] /Ihu .$m =="; T 5 dbus-send --system --print-reply --reply-timeout=4000 --dest=com.lge.car.micom /Ihu com.lge.car.micom.ihu.$m 2>&1; done
  for g in get_bat_state get_distance_to_empty; do
    echo "== [session] appphev $g =="; T 5 dbus-send --session --print-reply --reply-timeout=4000 --dest=com.lge.hkmc.avn.appfunc.appphev /PhevInterface com.lge.hkmc.avn.appfunc.appphev.phevinterface.$g 2>&1; done
} > "$OUT/micom_getters.txt" 2>&1
wait $M1 2>/dev/null; wait $M2 2>/dev/null
echo "monitor=$(wc -l <"$OUT/micom_monitor.txt" 2>/dev/null)L appphev=$(wc -l <"$OUT/appphev_signals.txt" 2>/dev/null)L -> $OUT" >>"$L"
# NEVER call Set*InitialRequest / SetCANFixedMicomRecv / SetDTCRequest / .tmu/.tmc (they TRANSMIT on CAN)
finish 0
