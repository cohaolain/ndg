#!/bin/bash
# HOST end-to-end test of CANService's raw D-Bus client against a MOCK micommanager on a PRIVATE dbus-daemon
# (temp unix socket; no system bus, no car, no VM). The mock owns com.lge.car.micom, exports /Can
# com.lge.car.micom.can.SetCANMicomRecv(ay), records every call and applies micommanager's caller check
# (basename of the canonical /proc/<pid>/exe must be in the allowlist; here: CANService).
# Needs python3-dbus + python3-gi. Writes /tmp/.ndg_can.json + /tmp/.ndg_canall.json on the HOST for the
# duration (real mode reads only those paths) and removes them afterwards. Usage: ./test_dbus_mock.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; BIN="$HERE/../../bin"
CAP="${CAP:-$HERE/../../../../extras/test-captures/parked.can_capture.txt}"
for f in /tmp/.ndg_can.json /tmp/.ndg_canall.json /tmp/.ndg_cantx.lock /tmp/.ndg_session_dir /tmp/.ndg_aa_nav.json /tmp/.ndg_settings.conf /tmp/.ndg_cantx.follow.pid /tmp/.ndg_ptimer.pid /tmp/.ndg_cantx.pc.lock; do
  [ -e "$f" ] && { echo "ABORT: $f exists on this host (another tool is using it)"; exit 1; }; done
T=$(mktemp -d /tmp/cantx_mock.XXXX); pass=0; fail=0
ok(){ pass=$((pass+1)); echo "  PASS  $*"; }; ko(){ fail=$((fail+1)); echo "  FAIL  $*"; }
cleanup(){  kill $TP $MP $DP ${NF:-} 2>/dev/null; p=$(cat /tmp/.ndg_cantx.follow.pid 2>/dev/null); [ -n "$p" ] && kill "$p" 2>/dev/null; sleep 1.5; rm -f /tmp/.ndg_aa_nav.json /tmp/.ndg_settings.conf /tmp/.ndg_cantx.follow.pid; rm -f /tmp/.ndg_can.json /tmp/.ndg_canall.json /tmp/.ndg_cantx.lock /tmp/.ndg_cantx.rate /tmp/.ndg_cantx.ring /tmp/.ndg_cantx.json /tmp/.ndg_cantx.hold.pid /tmp/.ndg_session_dir /tmp/.ndg_cantx.pc.lock /tmp/.ndg_cantx.rate.lock /tmp/.ndg_cantx.pc_want /tmp/.ndg_cantx.pc_handoff; rm -rf /tmp/.ndg_ptimer* /tmp/.ndg_cantx_bus "$T"; }
trap cleanup EXIT
cat > "$T/bus.conf" <<EOF
<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>session</type><listen>unix:path=$T/bus</listen><auth>EXTERNAL</auth>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>
EOF
dbus-daemon --config-file="$T/bus.conf" --nofork --print-address > "$T/addr" 2>"$T/dd.log" & DP=$!; sleep 0.5
cat > "$T/mock.py" <<'EOF'
import os, sys, dbus, dbus.service, dbus.mainloop.glib
from gi.repository import GLib
ALLOW = {"CANService", "AppHomeScreen", "AppEngineerMode"}
out = open(sys.argv[2], "a", buffering=1)
dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.bus.BusConnection(sys.argv[1])
class Can(dbus.service.Object):
    @dbus.service.method("com.lge.car.micom.can", in_signature="ay", out_signature="", sender_keyword="sender")
    def SetCANMicomRecv(self, ay, sender=None):
        pid = int(bus.get_object("org.freedesktop.DBus","/org/freedesktop/DBus").GetConnectionUnixProcessID(sender, dbus_interface="org.freedesktop.DBus"))
        exe = os.path.basename(os.path.realpath("/proc/%d/exe" % pid))
        verdict = "got binary_list and insert - %s" % exe if exe in ALLOW else "Dose not listed in binary_list : %s" % exe
        out.write("%s | %s\n" % (" ".join("%02X" % b for b in ay), verdict))   # rejected calls still get a normal reply
    @dbus.service.method("com.lge.car.micom.can", in_signature="ay", out_signature="", sender_keyword="sender")
    def SetCANTPMicomRecv(self, ay, sender=None):
        pid = int(bus.get_object("org.freedesktop.DBus","/org/freedesktop/DBus").GetConnectionUnixProcessID(sender, dbus_interface="org.freedesktop.DBus"))
        exe = os.path.basename(os.path.realpath("/proc/%d/exe" % pid))
        out.write("TP %s | %s\n" % (" ".join("%02X" % b for b in ay), "got binary_list and insert - %s" % exe if exe in ALLOW else "Dose not listed in binary_list : %s" % exe))
name = dbus.service.BusName("com.lge.car.micom", bus)
Can(bus, "/Can")
GLib.MainLoop().run()
EOF
python3 -I "$T/mock.py" "unix:path=$T/bus" "$T/calls.txt" & MP=$!; sleep 1
if [ -f "$CAP" ]; then NDG_CANALL=$T/all.json NDG_CANDB=$T/db.json NDG_SRCCONF=/nonexistent "$BIN/ndg_canrx" --replay "$CAP" "$T/can.json" >/dev/null 2>&1
else   # no capture (it lives outside the repo): the same SYNTHETIC parked state as test_cantx.sh (made-up values, no car data)
  echo '{"R":[[1,"4F1",8,10,10,50,"0000000000000000"],[1,"386",8,10,50,40,"0000000000000000"],[1,"394",8,10,50,40,"0000000000802000"],[1,"490",8,10,10,40,"0000100000000000"]]}' > "$T/all.json"
  echo '{"CARFAM":"2D","CARCODE":"AX","SOC":55.0,"SOC_OK":1,"AMB":10,"AMB_OK":1,"HEATW":0,"HEATW_OK":1}' > "$T/can.json"; fi
cp "$T/all.json" /tmp/.ndg_canall.json; cp "$T/can.json" /tmp/.ndg_can.json
# the capture is the Inster's: payload.sh supplies the car type on the car (CARCODE AX); CANService now requires it
python3 -I -c "import json;p='/tmp/.ndg_can.json';j=json.load(open(p));j['CARCODE']='AX';json.dump(j,open(p,'w'),separators=(',',':'))"
# the Ioniq 5 test IDs 0x4E8/0x4CC are refused on an Inster (CARFAM 2D): their tests run with the capture relabelled 3DH
# 3D-High has no can1: its parked check reads can0 0x0A2 wheel speeds (all < 5 km/h), a live can0 row and ndg_canrx's uptime,
# so the relabel adds those (made-up values, as in test_cantx.sh's *_i5 twins)
fam(){ python3 -I -c "
import json,sys
p='/tmp/.ndg_can.json';j=json.load(open(p));f=sys.argv[1];j['CARFAM']=f;j['CARCODE']='AX' if f=='2D' else 'NE'
q='/tmp/.ndg_canall.json';a=json.load(open(q));X=[[0,'41C',8,10,1.0,200,'0000406001000000'],[0,'0A2',8,10,20,40,'0000000000000000']]
a['R']=[r for r in a['R'] if r not in X]
if f!='2D': a['R']+=X;j['UP_MS']=60000
json.dump(j,open(p,'w'),separators=(',',':'));json.dump(a,open(q,'w'),separators=(',',':'))" "$1"; }
fam 3DH
printf 'TRY_UNTESTED=1\nTRY_3D_CAN=1\n' > /tmp/.ndg_settings.conf # : Ioniq 5 (3DH) TX needs both opt-ins
( while :; do touch /tmp/.ndg_canall.json /tmp/.ndg_can.json; sleep 0.4; done ) & TP=$!
SRC_BIN="${CANSERVICE:-$BIN/CANService}"   # CANSERVICE=<file>: test a build before it goes to bin/
mkdir -p "$T/x"; cp "$SRC_BIN" "$T/x/CANService"; cp "$SRC_BIN" "$T/x/dbus-send"   # same binary, other name
export NDG_LOG_RAW=1   # CANService hides the TBT text (street / destination names) in its log unless asked; the log checks read it
export NDG_DBUS_SOCK=$T/bus
export NDG_CANTX_STAGE_TEST=$T   # host has no tmpfs /run or /tmp; real staging requires tmpfs
"$T/x/CANService" --log "$T/tx.log" send 0x0C7 00 00 00 40 03 00 00 00 > "$T/o1" 2>&1; r1=$?
"$T/x/CANService" --log "$T/tx.log" cond-start > "$T/o1b" 2>&1; r1b=$?
"$T/x/CANService" --log "$T/tx.log" cluster 42 5 1 1 --hold 1 > "$T/o2" 2>&1; r2=$?
"$T/x/CANService" --log "$T/tx.log" send 0x4A2 FF FF FF FF FF FF FF FF > "$T/o3" 2>&1; r3=$?
"$T/x/dbus-send" --log "$T/tx.log" cluster-clear > "$T/o4" 2>&1; r4=$?
sleep 0.5
echo "-- mock micommanager saw:"; sed 's/^/     /' "$T/calls.txt"
[ $r1 = 3 ] && [ $r1b = 3 ] && ! grep -q '^00 C7' "$T/calls.txt" && grep -q 'NOT IN HARD-CODED ALLOWLIST' "$T/tx.log" \
  && ok "0x0C7 (old Fidel10 START) and the old cond-start mode REFUSED locally (rc 3/3), nothing reached the bus" || ko "0x0C7 r1=$r1 r1b=$r1b $(cat "$T/o1" "$T/o1b")"
grep -q '^04 E8 08 51 00 00 00 2A 00 01 00 | got' "$T/calls.txt" && grep -q '^04 CC 08 02 00 00 00 00 00 00 00 | got' "$T/calls.txt" && grep -q '^04 E8 08 00 00 00 00 00 00 0F 00 | got' "$T/calls.txt" \
  && ok "cluster 42.5 km flag 1 + icon + clear arrived byte-exact" || ko "cluster r=$r2 $(cat "$T/o2")"
[ $r3 = 3 ] && ! grep -q '^04 A2' "$T/calls.txt" && ok "0x4A2 refused locally, never reached the bus" || ko "0x4A2 r=$r3"
grep -q 'Dose not listed in binary_list : dbus-send' "$T/calls.txt" && ok "same binary named dbus-send is rejected by the (mock) allowlist -> the CANService name is what matters" || ko "name check"
grep -q 'SENT id=0x4E8 \[51 00 00 00 2A 00 01 00\] cluster 42.5 u1 f1 #1 -> D-Bus method_return' "$T/tx.log" && ok "USB log line: $(grep -m1 'SENT id=0x4E8' "$T/tx.log" | cut -c1-170)" || ko "log $(head -3 "$T/tx.log")"
python3 -I -c "import json;j=json.load(open('/tmp/.ndg_cantx.json'));print('    status json:',j['mode'],j['state'],len(j['last']),'lines')" && ok "status JSON for the hub page written" || ko "status json"
# single sender + SIGTERM -> CLEAR (what the STOP-ALL tap does to a running hold)
: > "$T/calls.txt"
"$T/x/CANService" --log "$T/tx.log" cluster 9 0 1 2 --hold 30 > "$T/o5" 2>&1 & HP=$!; sleep 1
"$T/x/CANService" --log "$T/tx.log" cluster-clear > "$T/o6" 2>&1; r6=$?
[ $r6 = 6 ] && grep -q BUSY "$T/o6" && ok "second sender while a hold runs -> BUSY (rc 6), nothing interleaved" || ko "lock r6=$r6 $(cat "$T/o6")"
kill -TERM $HP; wait $HP; r5=$?; sleep 0.3
tail -2 "$T/calls.txt" | grep -c '^04 E8 08 00 00 00 00 00 00 0F 00' | grep -q 2 && grep -q 'interrupted by signal' "$T/o5" && [ ! -e /tmp/.ndg_cantx.hold.pid ] \
  && ok "SIGTERM on a hold -> 2x CLEAR sent, pid file removed (rc $r5)" || ko "sigterm r5=$r5 $(tail -3 "$T/o5")"
# the tap scripts themselves, on a fake stick layout (modules/<module>/ + bin/), against the same mock bus
[ -e /tmp/.ndg_tap ] && echo "  SKIP  tap-script test (/tmp/.ndg_tap exists on this host)" || {
  U=$T/stick; mkdir -p "$U/modules/can-tx" "$U/modules/aa-cluster-tbt" "$U/modules/precond" "$U/bin" "$U/logs/20000101-000000"; cp "$SRC_BIN" "$U/bin/CANService"
  cp "$HERE"/../aa-cluster-tbt/_cantx.sh "$HERE"/../aa-cluster-tbt/follow.sh "$U/modules/aa-cluster-tbt/"; cp "$HERE"/*.sh "$HERE"/other-cars/cluster-*.sh "$U/modules/can-tx/"
  echo "$U/logs/20000101-000000" > /tmp/.ndg_session_dir   # what payload.sh writes at plug time
  rm -f /tmp/.ndg_cantx.logpath; : > "$T/calls.txt"
  sh "$U/modules/can-tx/prepare.sh" > "$T/p59" 2>&1; r59=$?
  [ $r59 = 0 ] && [ -f /tmp/.ndg_tap/cantx/ready ] && [ ! -s "$T/calls.txt" ] && ok "59 prepare: staged, $(ls /tmp/.ndg_tap/cantx | wc -l) param files, check PARKED, sent nothing" || ko "59 r=$r59 $(cat "$T/p59")"
  for f in v3_0 v2_0 v1_4 v0_2 t_0 u_1 f_0; do cat /tmp/.ndg_tap/cantx/$f >/dev/null; done
  sh "$U/modules/can-tx/cluster-send.sh" > "$T/p53" 2>&1; sleep 1
  sh "$U/modules/can-tx/stop-all.sh" > "$T/p57" 2>&1; r57=$?
  grep -q '^04 E8 08 01 00 00 00 2A 00 00 00 | got' "$T/calls.txt" && ok "53 (hub values 42 km, flag 0) -> 04 E8 08 01 00 00 00 2A 00 00 00" || ko "53 $(cat "$T/p53") $(cat "$T/calls.txt")"
  [ $r57 = 0 ] && ! grep -q '^00 C7' "$T/calls.txt" && [ "$(grep -c '^04 E8 08 00 00 00 00 00 00 0F 00' "$T/calls.txt")" -ge 2 ] && [ ! -e /tmp/.ndg_cantx.hold.pid ] \
    && ok "57 STOP ALL on a non-Inster car: hold stopped (+its 0x4E8 clear) + the 0x4E8 clear; ZERO 0x0C7 frames (the Inster 0x115 stop-all clear: test_cantx)" || ko "57 r=$r57 $(cat "$T/p57")"
  fam 2D   # everything below is the Inster
  sed -i '/^TRY_UNTESTED=/d; /^TRY_3D_CAN=/d' /tmp/.ndg_settings.conf 2>/dev/null
  ls "$U"/modules/can-tx/55-* "$U"/modules/can-tx/56-* >/dev/null 2>&1 && ko "taps 55/56 still present" || ok "taps 55/56 (0x0C7 start/stop) are gone"
  L=$(cat /tmp/.ndg_cantx.logpath); case "$L" in "$U"/logs/20000101-000000/CANTX_*.log) ok "session log is inside the plug's session folder: logs/20000101-000000/$(basename "$L") ($(grep -c . "$L") lines)";; *) ko "log path $L";; esac
  rm -f /tmp/.ndg_session_dir /tmp/.ndg_cantx.logpath; sh "$U/modules/can-tx/prepare.sh" >/dev/null 2>&1
  L=$(cat /tmp/.ndg_cantx.logpath); case "$L" in "$U"/CANTX_*.log) ok "no payload.sh session -> fallback log on the stick root: $(basename "$L")";; *) ko "fallback log path $L";; esac
  # ---- preconditioning START -> live UPDATE (START again) -> STOP through the real taps 53/54 (night)
  P=/tmp/.ndg_tap/cantx; pk(){ for f in "$@"; do cat "$P/$f" >/dev/null; sleep 0.02; done; }
  pk pp_1; : > "$T/calls.txt"; sh "$U/modules/can-tx/precond-start.sh" > "$T/pc1" 2>&1; sleep 2.5; h1=$(cat /tmp/.ndg_cantx.hold.pid 2>/dev/null)
  pk pk1_0 pk0_8 pt1_0 pc_3; sh "$U/modules/can-tx/precond-start.sh" > "$T/pc2" 2>&1; sleep 2; h2=$(cat /tmp/.ndg_cantx.hold.pid 2>/dev/null)
  sh "$U/modules/can-tx/precond-stop.sh" > "$T/pc3" 2>&1; sleep 0.5
  seq=$(grep -o '^02 27 08 FF 00 00 0. .0' "$T/calls.txt" | cut -c19- | tr '\n' ',')
  [ -n "$h1" ] && [ "$h1" = "$h2" ] && grep -q 'acknowledged by pid' "$T/pc2" && ok "53 tapped again while running = live UPDATE: same CANService pid $h1, acknowledged, no restart" || ko "53 update h1=$h1 h2=$h2 $(cat "$T/pc2")"
  case "$seq" in "02 40,02 60,00 00,"*) ok "mock micommanager: 0x227 DC -> ONE ultra 0x227 on the connector change -> cancel only at STOP ($seq)";; *) ko "53/54 0x227 sequence $seq";; esac
  grep -q '^05 58 08 FF 00 00 00 00 03 20 90' "$T/calls.txt" && grep -q '^05 58 08 FF 00 00 00 00 01 00 40' "$T/calls.txt" && grep -q 'got binary_list and insert - CANService' "$T/calls.txt" \
    && ok "0x558 25 km/18 min, then 8 km/8 min after the picks (no cancel in between); all calls from CANService" || ko "53 0x558 $(grep '^05 58' "$T/calls.txt" | sort | uniq -c)"
  [ ! -s /tmp/.ndg_cantx.hold.pid ] && [ -n "$h1" ] && [ ! -d /proc/$h1 ] && ok "54 STOP ends the run (no CANService precond process left)" || ko "54 stop left a run"
  # ---- AA turn-by-turn follower (nav-follow, the maintainer late) through the real tap script 58, on the mock bus
  nrec(){ python3 -I -c "
import json,sys,time,os
r={'seq':3,'T':0,'M':int(time.clock_gettime(time.CLOCK_MONOTONIC)*1000),'src':'aa','gen':1,'link':1,'active':1,'mv':8,'maneuver':'right','turn_side':'R',
   'distance_m':350,'step_s':-1,'road':'Ringstraße','dest_m':-1,'eta_s':-1,'eta_hhmm':'','dest_name':'','fmt':1,'ev':4,'rich':-1,'msg_age_ms':0,'n':[1,1,1,0,0],'bad':0,'end':3}
r.update(json.loads(open(sys.argv[1]).read() or '{}'))
open('/tmp/.ndg_aa_nav.json.tmp','w').write(json.dumps(r,ensure_ascii=False,separators=(',',':'))+'\n'); os.replace('/tmp/.ndg_aa_nav.json.tmp','/tmp/.ndg_aa_nav.json')" "$T/ov"; }
  echo '{}' > "$T/ov"; echo "AA_CLUSTER_TBT=0" > /tmp/.ndg_settings.conf
  ( while :; do nrec; sleep 0.4; done ) >/dev/null 2>&1 & NF=$!; sleep 0.6
  : > "$T/calls.txt"; sh "$U/modules/aa-cluster-tbt/follow.sh" start > "$T/p58" 2>&1; sleep 2
  FPID=$(cat /tmp/.ndg_cantx.follow.pid 2>/dev/null)
  [ -n "$FPID" ] && [ -d /proc/$FPID ] && [ ! -s "$T/calls.txt" ] && ok "58 start with AA_CLUSTER_TBT=0: follower pid $FPID idle, nothing reached the bus" || ko "58 idle $(cat "$T/p58") $(cat "$T/calls.txt")"
  echo "AA_CLUSTER_TBT=1" > /tmp/.ndg_settings.conf; sleep 2.5
  grep -q '^01 15 08 0D 00 00 0C 01 5E 00 60 | got binary_list and insert - CANService' "$T/calls.txt" && grep -q '^01 23 08 FF FF FF 00 FF FF FF 3C | got' "$T/calls.txt" \
    && grep -q '^TP 04 9B 17 F0 52 00 69 00 6E 00 67 00 73 00 74 00 72 00 61 00 DF 00 65 00 00 00 | got' "$T/calls.txt" \
    && ok "hub toggle ON -> right 350 m (0x115, AppNavi layout: bar level 6 in byte 7), bar level 6/9 (0x123), street 'Ringstraße' (TP 0x49B) reach micommanager byte-exact as CANService" || ko "follow on $(cat "$T/calls.txt")"
  "$T/x/CANService" --log "$T/tx.log" cluster-clear > "$T/o7" 2>&1; r7=$?
  [ $r7 = 6 ] && ok "a CAN TX page test while guidance is shown -> BUSY (rc 6), never interleaved" || ko "busy r7=$r7 $(cat "$T/o7")"
  [ -z "$(grep -v '^01 15 \|^01 23 \|^01 E7 \|^05 07 \|^03 CA \|^TP 04 9B ' "$T/calls.txt")" ] && ok "follower traffic = 0x115/0x123/0x1E7/0x507/0x3CA/TP 0x49B only ($(grep -c . "$T/calls.txt") calls)" || ko "foreign: $(grep -v '^01 15 \|^01 23 \|^01 E7 \|^05 07 \|^03 CA \|^TP 04 9B ' "$T/calls.txt")"
  wc -l < "$T/calls.txt" > "$T/n0"; echo '{"active":0}' > "$T/ov"; sleep 3
  # the AppNavi route-end order: 0x115 type 09, destination cleared (0x1E7 invalid + empty name), 0x507/0x3CA, names, then 0x115 08 + bar 0
  E=$(tail -n +$(( $(cat "$T/n0") + 1 )) "$T/calls.txt" | grep -v '^TP 04 9B [0-9A-F][0-9A-F] F0 [^0]' | cut -d'|' -f1 | sed 's/ *$//' | tr '\n' ';')
  [ "$E" = "01 15 08 09 FF FF 00 FF FF FF FF;01 E7 08 FF FF FF 00 FF FF FF 00;TP 04 9B 04 F4 00 00 00;05 07 08 FF FF FF FF FF FF FF FF;03 CA 08 FF FF FF FF FF FF FF FF;TP 04 9B 03 F2 00 00;TP 04 9B 03 F0 00 00;01 15 08 08 00 00 00 00 00 00 F0;01 23 08 FF FF FF 00 FF FF FF 00;" ] \
    && ok "phone ends guidance -> 0x115 route end (09, then 08) + bar 0, the destination cleared like AppNavi (0x1E7 invalid + empty name, 0x507/0x3CA, names), then idle" || ko "clear on stop $E"
  "$T/x/CANService" --log "$T/tx.log" nav-clear > "$T/o8" 2>&1; r8=$?
  [ $r8 = 0 ] && ok "idle follower holds no lock: the CAN TX page works again (rc 0)" || ko "idle lock r8=$r8 $(cat "$T/o8")"
  echo '{}' > "$T/ov"; sleep 2; : > "$T/calls.txt"
  sh "$U/modules/can-tx/stop-all.sh" > "$T/p57b" 2>&1; sleep 0.5
  [ ! -e /tmp/.ndg_cantx.follow.pid ] && [ ! -d /proc/$FPID ] && [ "$(grep -c '^01 15 08 08 00 00 00 00 00 00 F0' "$T/calls.txt")" -ge 2 ] && ok "57 STOP ALL stops the follower: it clears (SIGTERM path) and exits" || ko "57 follower $(cat "$T/p57b") $(cat "$T/calls.txt")"
  sh "$U/modules/aa-cluster-tbt/follow.sh" start > "$T/p58" 2>&1; sleep 2; : > "$T/calls.txt"
  sh "$U/modules/aa-cluster-tbt/follow.sh" stop > "$T/p58s" 2>&1; sleep 0.3
  [ ! -e /tmp/.ndg_cantx.follow.pid ] && grep -q '^01 15 08 09 FF FF 00 FF FF FF FF' "$T/calls.txt" && [ "$(grep -c '^01 15 08 08 00 00 00 00 00 00 F0' "$T/calls.txt")" = 1 ] && tail -1 "$T/calls.txt" | grep -q '^01 23 08 FF FF FF 00 FF FF FF 00' && ok "58 stop (what 81 / the toggle use) -> route end 09 + 08 CLEAR + bar 0, follower gone" || ko "58 stop $(cat "$T/p58s") $(cat "$T/calls.txt")"
  grep -q 'SENT id=0x115 \[0D 00 00 0C 01 5E 00 60\] nav-follow right 350 m, shows 350 m ([^)]*; near, bar 6/9; AA type 8) -> D-Bus method_return (acceptance: see DLT MMUS) | follow: setting AA_CLUSTER_TBT=1; nav record fresh; guidance ACTIVE; car Inster (AX, 2D)' "$(cat /tmp/.ndg_cantx.logpath)" \
    && ok "every follower frame is in the USB CANTX log with its interlock: $(grep -m1 'SENT id=0x115 \[0D' "$(cat /tmp/.ndg_cantx.logpath)" | cut -c1-120)…" || ko "follow log $(grep -m1 "SENT id=0x115 .0D" "$(cat /tmp/.ndg_cantx.logpath)")"
  # ---- turn-by-turn + Maps preconditioning + the MANUAL timer at the same time (the maintainer: both channels run
  #      together; manual overrides Maps; when manual ends, Maps takes preconditioning back without a cancel)
  cp "$HERE"/../precond/*.sh "$U/modules/precond/"; mkdir -p "$T/pcstg"; export NDG_PC_STAGE_TEST=$T/pcstg
  PCAN='^02 27 08 FF 00 00 00 00 00 00 00'        # the vendor cancel (0x227 status 0 / connector 0)
  echo '{"dest_m":12000,"eta_s":900,"dest_name":"IONITY Testplatz","dests":"IONITY Testplatz","ndest":1,"dchg":"180/30000/-1"}' > "$T/ov"
  printf 'AA_CLUSTER_TBT=1\nAA_PRECOND=1\nPRECOND_MIN=1\nPRECOND_KM=5\nPRECOND_CONN=3\n' > /tmp/.ndg_settings.conf
  : > "$T/calls.txt"; sh "$U/modules/aa-cluster-tbt/follow.sh" start > "$T/q58" 2>&1; sleep 3; FL=$(cat /tmp/.ndg_cantx.logpath)
  grep -q '^01 15 ' "$T/calls.txt" && grep -q '^02 27 08 FF 00 00 02 60' "$T/calls.txt" && grep -q '^05 58 ' "$T/calls.txt" \
    && ok "follower: cluster guidance (0x115) AND Maps preconditioning (0x227 ultra + 0x558) from one process" || ko "relay+nav $(cat "$T/calls.txt")"
  : > "$T/calls.txt"; sh "$U/modules/precond/start.sh" > "$T/q45" 2>&1; sleep 2; PL=$(cat /tmp/.ndg_ptimer.logpath)
  grep -q 'on: 5 km / 1 min' /tmp/.ndg_ptimer_status && grep -q 'manual preconditioning timer is running - it overrides Maps; relay paused (no cancel' "$FL" \
    && grep -q 'precond-timer 0x227 status 2 conn 3' "$PL" && ! grep -q "$PCAN" "$T/calls.txt" \
    && ok "manual START while Maps relays: NOT busy, relay stands down without a cancel, the timer's own 0x227 goes out" || ko "manual start $(cat /tmp/.ndg_ptimer_status) $(cat "$T/q45") $(grep -c . "$T/calls.txt")"
  n1=$(grep -c '^01 15 ' "$T/calls.txt"); echo '{"dest_m":12000,"eta_s":900,"dest_name":"IONITY Testplatz","dests":"IONITY Testplatz","ndest":1,"dchg":"180/30000/-1","distance_m":150}' > "$T/ov"; sleep 1.5
  [ "$(grep -c '^01 15 ' "$T/calls.txt")" -gt "$n1" ] && ok "turn-by-turn keeps updating the cluster while the manual timer runs" || ko "nav during timer $(cat "$T/calls.txt")"
  sleep 4; grep -q 'precond-relay 0x558' "$FL" && [ -z "$(sed -n '/manual preconditioning timer is running/,$p' "$FL" | grep 'SENT id=0x558.*precond-relay')" ] \
    && ok "while manual runs, every 0x558 is the timer's (no relay 0x558: one precond sender at a time)" || ko "relay 0x558 during timer"
  : > "$T/calls.txt"; sh "$U/modules/precond/stop.sh" > "$T/q46" 2>&1; sleep 1.5
  grep -q 'handed back to the Maps relay' "$PL" && grep -q 'HANDOFF from the manual timer' "$FL" && ! grep -q "$PCAN" "$T/calls.txt" \
    && grep -q '^02 27 08 FF 00 00 02 60' "$T/calls.txt" && grep -q 'Maps preconditioning (Android Auto) carries on' /tmp/.ndg_ptimer_status \
    && ok "manual STOP while Maps wants it: no cancel, Maps sends its own 0x227 + 0x558 at once ('$(cut -d' ' -f2- /tmp/.ndg_ptimer_status)')" || ko "handback $(cat "$T/q46") $(cat "$T/calls.txt") $(tail -5 "$PL")"
  : > "$T/calls.txt"; sed -i 's/^AA_PRECOND=1/AA_PRECOND=0/' /tmp/.ndg_settings.conf; sleep 1.5
  grep -q "$PCAN" "$T/calls.txt" && ok "Maps switched off after the handback -> the relay owes and sends the vendor cancel" || ko "relay cancel after handback $(cat "$T/calls.txt")"
  : > "$T/calls.txt"; sh "$U/modules/precond/start.sh" > "$T/q45b" 2>&1; sleep 2; sh "$U/modules/precond/stop.sh" > "$T/q46b" 2>&1; sleep 0.5
  grep -q '^02 27 08 FF 00 00 02 60' "$T/calls.txt" && grep -q "$PCAN" "$T/calls.txt" && grep -q 'off: stopped$' /tmp/.ndg_ptimer_status \
    && ok "manual START/STOP with Maps preconditioning off: the timer sends the vendor cancel itself" || ko "manual alone $(cat "$T/calls.txt") $(cat /tmp/.ndg_ptimer_status)"
  # unplug: payload.sh SIGTERMs every CANService at once -> no handoff to a dying follower; the cancel goes out
  sed -i 's/^AA_PRECOND=0/AA_PRECOND=1/' /tmp/.ndg_settings.conf; sleep 1.5; sh "$U/modules/precond/start.sh" > /dev/null 2>&1; sleep 2
  hb0=$(grep -c HANDOFF "$FL"); : > "$T/calls.txt"; for p in /proc/[0-9]*; do case "$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null)" in *CANService*precond-timer*|*CANService*nav-follow*) kill -TERM "${p#/proc/}";; esac; done; sleep 4
  [ "$(grep -c "$PCAN" "$T/calls.txt")" -ge 1 ] && [ -z "$(sed -n "/$PCAN/,\$p" "$T/calls.txt" | grep '^02 27 08 FF 00 00 02')" ] && [ "$(grep -c HANDOFF "$FL")" = "$hb0" ] \
    && ok "unplug (SIGTERM to both at once): the vendor cancel goes out, nothing re-arms afterwards" || ko "unplug $(cat "$T/calls.txt") $(tail -6 "$PL")"
  sh "$U/modules/aa-cluster-tbt/follow.sh" stop > /dev/null 2>&1; unset NDG_PC_STAGE_TEST
  rm -f /tmp/.ndg_ptimer* /tmp/.ndg_cantx.pc_want /tmp/.ndg_cantx.pc_handoff
  kill $NF 2>/dev/null; NF=""; rm -f /tmp/.ndg_aa_nav.json /tmp/.ndg_settings.conf
  sed -i 's/^EXP_CANSERVICE=.*/EXP_CANSERVICE=0000/' "$U/modules/aa-cluster-tbt/_cantx.sh"; rm -rf /run/.ndg_cantx_bin /tmp/.ndg_cantx_bin "$T/.ndg_cantx_bin" 2>/dev/null
  sh "$U/modules/can-tx/cluster-clear.sh" > "$T/p52" 2>&1; r52=$?
  [ $r52 = 4 ] && grep -q 'sha256' "$T/p52" && ok "tampered/unknown binary hash -> tap refuses to run it" || ko "hash r=$r52 $(cat "$T/p52")"
  rm -rf /tmp/.ndg_tap /tmp/.ndg_cantx.logpath /tmp/.ndg_session_dir /tmp/.ndg_cantx.watch.pid /tmp/.ndg_cantx_bin /run/.ndg_cantx_bin 2>/dev/null; }
echo "== mock D-Bus: $pass passed, $fail failed =="
[ $fail = 0 ]
