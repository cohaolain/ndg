#!/bin/bash
# HOST tests for bin/ndg_canrx (receive-only decoder + always-on recorder). Offline replays only: no CAN socket is opened.
# 1. all buses: the real Inster capture (can0+can1) + an interleaved synthetic can2 -> 3 buses in the explorer,
#     decode identical to the can0+can1-only replay
#  2. car detection: frames only / frames+optCanDB / conflict / synthetic 3DHigh / no markers / 0x227 regression
#  3. recording (paced --replay-live inside a private mount namespace, tmpfs on /mnt = fake USB): can_all.log has every
#     frame of every bus, rotates at NDG_RECMAX, pause/resume works, and --replay of the recording == --replay of the input
# 5. battery keys (FIELDS.md): slices of the evening drive (load, battery heating, driver-only toggles), the
# night AC-charging capture, a synthetic DC charge (charging-curve recorder), null-until-seen, source defaults
#  6. thermal + power accounting: OTHER_KW parked/heating/driving/charging, DLOSS_KW, coolant pump 0x4DE through a
#     precondition cycle, COOL_T1/T2, A/C compressor rpm/on, the 2 s cycling history "TH"
# Usage: ./test_canrx.sh [bin]   (exit 0 = all pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; B="${1:-$HERE/../../bin/ndg_canrx}"
CAP="${CAP:-$HERE/../../../../extras/test-captures/parked.can_capture.txt}"
T=$(mktemp -d /tmp/canrx_test.XXXX); trap 'rm -rf "$T"' EXIT
pass=0; fail=0; ok(){ pass=$((pass+1)); echo "  PASS  $*"; }; ko(){ fail=$((fail+1)); echo "  FAIL  $*"; }
rp(){ # rp <capture> <tag> [carconf]  -> $T/<tag>.s.json + $T/<tag>.a.json (+ $T/<tag>.chg.json if a charge was seen)
  NDG_FAST=$T/$2.f.json NDG_CHGJSON=$T/$2.chg.json NDG_CANALL=$T/$2.a.json NDG_CANDB=$T/$2.db.json NDG_SRCCONF=/nonexistent NDG_CARCONF=${3:-/nonexistent} "$B" --replay "$1" "$T/$2.s.json"; }
F(){ python3 -I -c "import json,os; f=json.load(open('$T/$1.f.json')); s=json.load(open('$T/$1.s.json')); p=f['p']; print($2)"; }   # fast feed
J(){ python3 -I -c "import json,sys; s=json.load(open('$T/$1.s.json')); a=json.load(open('$T/$1.a.json')); v=($2,); print('|'.join(str(x) for x in v))"; }

echo "== 1. all CAN buses =="
python3 -I "$HERE/gen_synth_capture.py" can2 "$CAP" "$T/c012.txt"
echo "  input: $(awk '{print $2}' "$T/c012.txt" | sort | uniq -c | tr '\n' ' ')"
rp "$CAP" base; rp "$T/c012.txt" c012
[ "$(J c012 "a['NB'][:3]")" = "[63, 50, 2]" ] && ok "explorer sees can0 63 IDs, can1 50 IDs, can2 2 IDs" || ko "NB $(J c012 "a['NB']")"
[ "$(J c012 "a['BF'][:3]")" = "$(J base "[a['BF'][0],a['BF'][1],$(grep -c ' can2 ' "$T/c012.txt")]")" ] && ok "per-bus frame counts: $(J c012 "a['BF'][:3]")" || ko "BF $(J c012 "a['BF']")"
J c012 "[r for r in a['R'] if r[0]==2][0][:7]" | grep -q "'123', 8" && ok "can2 row present: $(J c012 "[r[:7] for r in a['R'] if r[0]==2]")" || ko "no can2 row"
for k in SOC KW DTE ODO AMB SPD HEATW FAM; do
  [ "$(J base "s['$k']")" = "$(J c012 "s['$k']")" ] || { ko "decode $k changed with can2 present: $(J base "s['$k']") -> $(J c012 "s['$k']")"; continue; }; done
ok "decode unchanged by can2 (SOC $(J c012 "s['SOC']") %, ODO $(J c012 "s['ODO']"), AMB $(J c012 "s['AMB']") C, FAM $(J c012 "s['FAM']"))"

echo "== 2. car detection =="
[ "$(J base "s['FAM'],s['CAR'],s['CARQ']")" = "2D|2D car|frames" ] && ok "Inster capture, no MICOM info -> $(J base "s['CAR']") ($(J base "s['CARQ']"), markers $(J base "s['FAMN']"))" || ko "$(J base "s['FAM'],s['CAR'],s['CARQ']")"
printf 'CARTYPE=AX\nOPTCANDB=Generation2\nECO=EV\nCARSRC=dmesg\n' > "$T/ax.conf"; rp "$CAP" ax "$T/ax.conf"
[ "$(J ax "s['CAR'],s['CARFAM'],s['CANDB'],s['CARQ']")" = "Inster/2D|2D|2D|frames+optCanDB" ] && ok "Inster capture + 'Car Type : AX, optCanDB : Generation2' -> Inster/2D (frames+optCanDB)" || ko "$(J ax "s['CAR'],s['CARQ']")"
printf 'CARTYPE=AX\nOPTCANDB=0\n' > "$T/ax0.conf"; rp "$CAP" ax0 "$T/ax0.conf"
[ "$(J ax0 "s['CAR']")" = "Inster/2D" ] && ok "numeric optCanDBGen=0 (sysfs) -> 2D" || ko "$(J ax0 "s['CAR'],s['CARQ']")"
printf 'CARTYPE=AX\nOPTCANDB=Generation3High\n' > "$T/bad.conf"; rp "$CAP" bad "$T/bad.conf"
[ "$(J bad "s['CAR'],s['CARFAM']")" = "unknown|?" ] && ok "frames 2D vs optCanDB 3High -> unknown ($(J bad "s['CARQ']"))" || ko "$(J bad "s['CAR'],s['CARQ']")"
python3 -I "$HERE/gen_synth_capture.py" 3dh "$T/3dh.txt" 20
printf 'CARTYPE=NE\nOPTCANDB=Generation3High\n' > "$T/ne.conf"; rp "$T/3dh.txt" ne "$T/ne.conf"; rp "$T/3dh.txt" ne0
[ "$(J ne "s['CAR'],s['FAM'],s['SOC'],s['HEATW'],s['KW'],s['ODO']")" = "Ioniq 5/3DHigh|3DH|80|1500|8|123456.7" ] \
  && ok "synthetic 3DHigh + NE -> Ioniq 5/3DHigh; SoC 80, heater 1500 W, kW 5+3, ODO 123456.7 (0x227 decoded on 3DH)" || ko "$(J ne "s['CAR'],s['FAM'],s['SOC'],s['HEATW'],s['KW'],s['ODO']")"
[ "$(J ne0 "s['CAR']")" = "3DHigh car" ] && ok "synthetic 3DHigh, no MICOM info -> '3DHigh car' (markers $(J ne0 "s['FAMN']"))" || ko "$(J ne0 "s['CAR']")"
printf '0 can0 7FF 1 00\n' > "$T/none.txt"; rp "$T/none.txt" none
[ "$(J none "s['CAR']")" = "unknown" ] && ok "no family markers, no MICOM info -> unknown ($(J none "s['CARQ']"))" || ko "$(J none "s['CAR']")"
printf 'CARTYPE=ZZ\n' > "$T/zz.conf"; rp "$CAP" zz "$T/zz.conf"
[ "$(J zz "s['CAR']")" = "car ZZ/2D" ] && ok "unmapped car-type code -> '$(J zz "s['CAR']")'" || ko "$(J zz "s['CAR']")"
python3 -I "$HERE/gen_synth_capture.py" add227 "$CAP" "$T/i227.txt"; rp "$T/i227.txt" i227
[ "$(J i227 "s['FAM'],s['ODO'],s['ODO_SRC']")" = "2D|39522.5|2D:56E" ] && [ "$(J i227 "a['NB'][0]")" = 65 ] \
  && ok "Inster + its own HU 0x227/0x558 precond frames on can0 -> still 2D, odometer not overwritten by the 3DH 0x227 decode" || ko "$(J i227 "s['FAM'],s['ODO'],s['ODO_SRC'],a['NB']")"

echo "== 3. always-on recording (paced replay, private mount ns, tmpfs /mnt = fake stick) =="
head -n 4000 "$T/c012.txt" > "$T/short.txt"; SECS=$(( $(tail -1 "$T/short.txt" | cut -d' ' -f1) / 1000 + 1 ))
cat > "$T/rec.sh" <<EOS
set -u
mount -t tmpfs fakeusb /mnt || exit 9
mkdir -p /mnt/NET_test
export NDG_FAST=$T/rec.f.json NDG_CANALL=$T/rec.a.json NDG_CANDB=$T/rec.db.json NDG_SRCCONF=/nonexistent NDG_CARCONF=/nonexistent NDG_CANREC=$T/canrec NDG_CANRECPAUSE=$T/canrec.pause NDG_RECMAX=60000
echo /mnt/NET_test/can_all.log > $T/canrec
"$B" --replay-live $T/short.txt $T/rec.s.json 1 > $T/rec.out 2>&1 &
P=\$!
sleep 2; touch $T/canrec.pause; sleep 1.2; cp $T/rec.a.json $T/rec_paused.a.json; sleep 0.8; rm -f $T/canrec.pause
wait \$P
cp $T/rec.a.json $T/rec_final.a.json
ls -l /mnt/NET_test > $T/rec.ls
cat /mnt/NET_test/can_all.log \$(ls /mnt/NET_test/can_all.log.* | sort -t. -k3 -n) > $T/rec_all.txt
EOS
unshare -rm bash "$T/rec.sh"; r=$?
[ $r = 0 ] || ko "recording run rc=$r $(cat "$T/rec.out" 2>/dev/null)"
NP=$(grep -c can_all.log "$T/rec.ls"); ok "file layout: $(awk 'NR>1{printf "%s(%s B) ", $9, $5}' "$T/rec.ls")"
[ "$NP" -ge 3 ] && ok "rotated at NDG_RECMAX=60 KB: can_all.log + $((NP-1)) parts (.1 .2 ...)" || ko "parts=$NP"
python3 -I - "$T" <<'EOS' && ok "pause: JSON showed paused=1/on=0 while paused; the recording has a PAUSED..RESUMED gap and t_ms kept counting" || ko "pause"
import json,sys; T=sys.argv[1]
p=json.load(open(T+'/rec_paused.a.json'))['REC']; txt=open(T+'/rec_all.txt').read()
ok = p['paused']==1 and p['on']==0 and 'PAUSED (hub)' in txt and 'RESUMED (hub)' in txt
L=[l for l in txt.splitlines() if l and l[0]!='#']; t=[int(l.split()[0]) for l in L]
ok = ok and all(b>=a for a,b in zip(t,t[1:]))
print("    paused JSON:", {k:p[k] for k in ('on','paused','active','frames')}, " lines", len(L)); sys.exit(0 if ok else 1)
EOS
python3 -I - "$T" <<'EOS' && ok "content: every non-comment line parses (t, canN, ID, dlc, dlc bytes); per-bus counts in JSON == lines in the file" || ko "content"
import json,sys,re; T=sys.argv[1]
f=json.load(open(T+'/rec_final.a.json'))['REC']; txt=open(T+'/rec_all.txt').read().splitlines()
L=[l for l in txt if l and l[0]!='#']; bad=[l for l in L if not re.match(r'^\d+ can[0-3] ([0-9A-F]{3}|[0-9A-F]{8}) (\d)( [0-9A-F]{2})*$',l) or len(l.split())!=4+int(l.split()[3])]
per=[sum(1 for l in L if l.split()[1]=='can%d'%b) for b in range(3)]
print("    REC:", {k:f[k] for k in ('frames','bytes','part','bf','err')}, "file per-bus", per, "bad", len(bad))
sys.exit(0 if not bad and f['bf'][:3]==per and f['frames']==len(L) else 1)
EOS
# frames lost during the pause = input frames whose replay time fell in the pause; everything else must be in the file
IN=$(grep -vc '^#' "$T/short.txt"); GOT=$(grep -vc '^#' "$T/rec_all.txt")
[ "$GOT" -lt "$IN" ] && [ "$GOT" -gt $((IN/3)) ] && ok "recorded $GOT of $IN input frames (the rest fell in the ~2 s pause)" || ko "frames $GOT of $IN"
grep -v '^#' "$T/short.txt" | awk '{$1=""; print}' > "$T/in.body"; grep -v '^#' "$T/rec_all.txt" | awk '{$1=""; print}' > "$T/rec.body"
python3 -I - "$T/in.body" "$T/rec.body" <<'EOS' && ok "recorded frames are an in-order subsequence of the input (bus, ID, bytes byte-exact)" || ko "subsequence"
import sys; a=open(sys.argv[1]).read().splitlines(); b=open(sys.argv[2]).read().splitlines(); i=0
for x in b:
    while i<len(a) and a[i]!=x: i+=1
    if i==len(a): sys.exit(1)
    i+=1
EOS
rp "$T/rec_all.txt" rerec
[ "$(J rerec "s['FAM'],a['NB'][:3]")" = "2D|[$(J rerec "a['NB'][0]"), $(J rerec "a['NB'][1]"), 2]" ] && ok "ndg_canrx --replay reads can_all.log (+parts): FAM $(J rerec "s['FAM']"), NB $(J rerec "a['NB'][:3]")" || ko "rereplay $(J rerec "s['FAM'],a['NB']")"
echo "== 5. battery keys =="
DRIVE="${DRIVE:-$HERE/../../../../extras/test-captures/drive1.can_all.log}"
sl(){ awk -v a="$1" -v b="$2" '$1!~/^#/ && $1>=a && $1<=b' "$DRIVE" > "$T/$3.txt"; rp "$T/$3.txt" "$3"; }   # sl <from_ms> <to_ms> <tag>
if [ -f "$DRIVE" ]; then
  sl 827000 828500 load      # 47 kW burst (167 A) on the evening drive
  J load "abs(s['BATT_KW']-s['BATT_V']*s['BATT_A']/1000)<0.01 and 300<s['BATT_V']<310 and 150<s['BATT_A']<200 and s['BATT_KW_SRC']=='can1:595' and abs(s['KW1']-s['KW'])<=2" | grep -q True \
    && ok "under load: BATT_V $(J load "s['BATT_V']") V x BATT_A $(J load "s['BATT_A']") A = BATT_KW $(J load "s['BATT_KW']") kW (motor 0x57D $(J load "s['KW']") / can1 0x524 $(J load "s['KW1']") kW); cells $(J load "s['CV_MIN'],s['CV_MAX']") V" \
    || ko "load $(J load "s['BATT_KW'],s['BATT_V'],s['BATT_A'],s['KW'],s['KW1']")"
  sl 978000 980000 regen     # regen
  [ "$(J regen "s['BATT_KW']<-3 and s['BATT_A']<0 and s['KW']<0")" = True ] && ok "regen: BATT_KW $(J regen "s['BATT_KW']") kW, BATT_A $(J regen "s['BATT_A']") A (negative = into the pack), motor $(J regen "s['KW']") kW" || ko "regen $(J regen "s['BATT_KW'],s['KW']")"
  sl 3200000 3329000 pre     # just before the battery heater starts (precond test)
  sl 3200000 3420000 heat    # heater running ~90 s
  [ "$(J pre "s['BT_HEATER'],s['BT_INLET'],s['BT_MIN'],s['BT_MAX']")" = "0|13|12|12" ] && ok "before heating: heater $(J pre "s['BT_HEATER']") W, inlet $(J pre "s['BT_INLET']") C, battery $(J pre "s['BT_MIN']")..$(J pre "s['BT_MAX']") C" || ko "pre $(J pre "s['BT_HEATER'],s['BT_INLET'],s['BT_MIN'],s['BT_MAX']")"
  [ "$(J heat "s['BT_HEATER']>=2700 and s['BT_INLET']>=19 and s['BT_OUTLET']>=17 and s['BT_MAX']>=12 and s['PCACT']==1")" = True ] \
    && ok "heating: heater $(J heat "s['BT_HEATER']") W ($(J heat "s['BT_HEATER_SRC']")), inlet 13 -> $(J heat "s['BT_INLET']") C, outlet -> $(J heat "s['BT_OUTLET']") C, battery max $(J heat "s['BT_MAX']") C" \
    || ko "heat $(J heat "s['BT_HEATER'],s['BT_INLET'],s['BT_OUTLET'],s['BT_MAX'],s['PCACT']")"
  sl 0 1915000 drv1; sl 0 1929000 drv0; sl 0 1906000 drvb
  [ "$(J drvb "s['DRV_ONLY']") $(J drv1 "s['DRV_ONLY'],s['DRV_ONLY_SRC']") $(J drv0 "s['DRV_ONLY']")" = "0 1|2D:132 0" ] && ok "driver-only: 0 -> 1 (0x132 B4 00->04 at 1908.4 s) -> 0 (1927.7 s), source 2D:132" || ko "drv $(J drvb "s['DRV_ONLY']") $(J drv1 "s['DRV_ONLY']") $(J drv0 "s['DRV_ONLY']")"
  rp "$DRIVE" drive
  [ ! -f "$T/drive.chg.json" ] && ok "whole 63-min drive (regen + stops): no charge session detected" || ko "false charge session $(cut -c1-200 "$T/drive.chg.json")"
else echo "  SKIP  drive slices ($DRIVE not present)"; fi
[ "$(J base "s['BATT_KW']<-4 and s['BATT_A']<-10 and s['CHG']==1 and 295<s['BATT_V']<310")" = True ] \
  && ok "AC charging (night capture, parked): BATT_KW $(J base "s['BATT_KW']") kW, BATT_A $(J base "s['BATT_A']") A, CHG=1, DRV_ONLY $(J base "s['DRV_ONLY']"), battery $(J base "s['BT_MIN']")..$(J base "s['BT_MAX']") C" || ko "charging $(J base "s['BATT_KW'],s['CHG']")"
python3 -I - "$T/base.chg.json" <<'EOS' && ok "charge recorder on the real AC charge: $(cut -c1-120 "$T/base.chg.json")" || ko "base chg"
import json,sys; c=json.load(open(sys.argv[1])); sys.exit(0 if c['ON']==1 and c['N']>=1 and c['P'][0][0]==23.5 and 3.5<c['P'][0][1]<5.5 else 1)
EOS
python3 -I "$HERE/gen_synth_capture.py" charge "$T/dc.txt" 1200; rp "$T/dc.txt" dc
python3 -I - "$T/dc.chg.json" <<'EOS' && ok "synthetic DC charge 20->80 %: curve recorded per 0.5 % SoC, peak 76 kW at 56-60 %, ON=0 after the 90 s idle" || ko "synthetic curve $(cut -c1-200 "$T/dc.chg.json")"
import json,sys; c=json.load(open(sys.argv[1])); P=dict((a,b) for a,b in c['P'])
print("    N %d bins, SoC %.1f -> %.1f, %.1f kWh, peak %.1f kW, P[30]=%s P[58]=%s P[75]=%s" % (c['N'],c['SOC0'],c['SOC'],c['KWH'],c['PK'],P.get(30.0),P.get(58.0),P.get(75.0)))
ok = c['ON']==0 and c['N']>=110 and abs(c['PK']-76.0)<0.2 and abs(P[58.0]-76.0)<0.3 and abs(P[75.0]-38.0)<0.3 and abs(P[30.0]-71.25)<0.3 and 18<c['KWH']<25
sys.exit(0 if ok else 1)
EOS
if [ -f "$DRIVE" ]; then
  [ "$(F load "p['ok']==1 and abs(p['kw']-s['BATT_KW'])<0.01 and abs(p['v']-s['BATT_V'])<0.05 and abs(p['a']-s['BATT_A'])<0.05 and abs(p['mkw']-s['KW1'])<0.05 and p['ct']==0 and p['ckw']==0 and os.path.getsize('$T/load.f.json')<600")" = True ] \
    && ok "fast feed under load: p = $(F load "json.dumps(p)") ($(stat -c %s "$T/load.f.json") B total)" || ko "fast load $(F load "p")"
  [ "$(F regen "p['rkw']>0 and p['mkw']<0 and p['ckw']==0")" = True ] && ok "fast feed regen: rkw $(F regen "p['rkw']") kW, ckw 0 (regen is not charging)" || ko "fast regen $(F regen "p")"
  [ "$(F heat "p['hw']>=2700")" = True ] && ok "fast feed heater: hw $(F heat "p['hw']") W" || ko "fast heat $(F heat "p")"
fi
[ "$(F base "p['ct']==1 and 4<p['ckw']<5.5 and p['ok']==1")" = True ] && ok "fast feed AC charge: ct 1 (AC), ckw $(F base "p['ckw']") kW, clw $(F base "p['clw']") W, ldw $(F base "p['ldw']") W" || ko "fast AC $(F base "p")"
head -n 4000 "$T/dc.txt" > "$T/dcmid.txt"; rp "$T/dcmid.txt" dcmid
[ "$(F dcmid "p['ct']==2 and p['ckw']>60")" = True ] && ok "fast feed DC charge (synthetic, mid-session): ct 2 (DC), ckw $(F dcmid "p['ckw']") kW" || ko "fast DC $(F dcmid "p")"
[ "$(J none "s['BATT_KW'],s['BATT_KW_OK'],s['BT_MIN'],s['DRV_ONLY']")" = "None|0|None|None" ] && ok "battery keys are null (not 0) until decoded" || ko "nulls $(J none "s['BATT_KW'],s['BATT_KW_OK']")"
[ "$(J base "s['SRCSEL']['CLIM'],s['SRCSEL']['SPD'],s['SRCSEL']['DTE'],s['SRCSEL']['ODO'],s['ACW_SRC'],s['SPD_SRC']")" = "can1|can1|can0|can0|can1:5F5|can1:4F1" ] \
  && ok "no /tmp/.ndg_src.conf -> the can1 sources are the default (climate can1 0x5F5/0x5F6, speed can1 0x4F1)" || ko "src default $(J base "s['SRCSEL'],s['ACW_SRC'],s['SPD_SRC']")"

echo "== 6. thermal + power accounting (e) =="
if [ -f "$DRIVE" ]; then
  sl 2400000 2600000 idle    # parked, ignition on, A/C at minimum speed
  [ "$(J idle "abs(s['OTHER_KW'])<=0.15 and s['DLOSS_KW']==0 and s['OTHER_KW_SRC']=='pack-minus-known'")" = True ] \
    && ok "parked idle: pack $(J idle "s['BATT_KW']") kW - (A/C $(J idle "s['ACW']") + PTC $(J idle "s['PTCW']") + LDC $(J idle "s['LDCW']") W) -> OTHER_KW $(J idle "s['OTHER_KW']") kW (nothing missing)" \
    || ko "idle OTHER $(J idle "s['OTHER_KW'],s['DLOSS_KW'],s['BATT_KW']")"
  [ "$(J heat "abs(s['OTHER_KW'])<=0.2 and s['BT_HEATER']>=2700")" = True ] && ok "battery heating 2.7 kW: OTHER_KW $(J heat "s['OTHER_KW']") kW (heater fully accounted)" || ko "heat OTHER $(J heat "s['OTHER_KW']")"
  sl 880000 930000 cruise    # ~113 km/h on the evening drive
  [ "$(J cruise "0.5<s['OTHER_KW']<4.5 and 0.5<s['DLOSS_KW']<4.5 and s['SPD']>30")" = True ] \
    && ok "driving $(J cruise "s['SPD']") km/h, motor $(J cruise "s['KW1']") kW: OTHER_KW $(J cruise "s['OTHER_KW']") kW vs drivetrain-loss model DLOSS_KW $(J cruise "s['DLOSS_KW']") kW" \
    || ko "cruise $(J cruise "s['OTHER_KW'],s['DLOSS_KW'],s['SPD'],s['KW1']")"
  [ "$(F cruise "p['ook']==1 and p['okw']==s['OTHER_KW'] and p['dlk']==s['DLOSS_KW']")" = True ] && ok "fast feed carries okw $(F cruise "p['okw']") / dlk $(F cruise "p['dlk']")" || ko "fast okw $(F cruise "p")"
  sl 3200000 3269000 arm0; sl 3200000 3300000 arm1; sl 3200000 3335000 arm2; sl 3226000 3466000 arm3
  [ "$(J arm0 "s['COOL_ACT']") $(J arm1 "s['COOL_ACT']") $(J arm2 "s['COOL_ACT']") $(J arm3 "s['COOL_ACT']")" = "0 145 104 0" ] \
    && ok "coolant pump 0x4DE B0: idle 0 -> armed 145 -> heating 104 -> 0 after the cancel (src $(J arm1 "s['COOL_ACT_SRC']"))" \
    || ko "pump $(J arm0 "s['COOL_ACT']") $(J arm1 "s['COOL_ACT']") $(J arm2 "s['COOL_ACT']") $(J arm3 "s['COOL_ACT']")"
  [ "$(J heat "s['COOL_T1']==s['BT_INLET'] and s['COOL_T2']==s['BT_OUTLET'] and s['COOL_T1']>=19")" = True ] \
    && ok "COOL_T1/T2 (0x4DE B1/B2) == BT_INLET/BT_OUTLET while heating: $(J heat "s['COOL_T1']") / $(J heat "s['COOL_T2']") C" || ko "coolT $(J heat "s['COOL_T1'],s['BT_INLET'],s['COOL_T2'],s['BT_OUTLET']")"
  python3 -I - "$T/arm3.s.json" <<'EOS' && ok "TH history (2 s slots): pump lane 0 -> 5 (145) -> 4 (104) -> 0, heater lane on, A/C lane cycles" || ko "TH $(python3 -I -c "import json;print(json.load(open('$T/arm3.s.json'))['TH'])")"
import json,sys; s=json.load(open(sys.argv[1])); h=s['TH']
print("    TH n=%d dt=%d\n    ac   %s\n    ptc  %s\n    bh   %s\n    pump %s" % (h['n'],h['dt'],h['ac'],h['ptc'],h['bh'],h['pump']))
ok = 110<=h['n']<=120 and h['dt']==2 and all(len(h[k])==h['n'] for k in ('ac','ptc','bh','pump'))
p=h['pump'].rstrip('0'); ok = ok and '5' in h['pump'] and '4' in h['pump'] and h['pump'].endswith('0') and h['pump'].index('5') < h['pump'].index('4')
ok = ok and '4' in h['bh'] and '0' in h['ac'] and '1' in h['ac'] and set(h['ptc'])=={'0'}
sys.exit(0 if ok else 1)
EOS
  sl 0 30000 dm0; sl 0 430000 rg4; sl 0 800000 rgf
  [ "$(J dm0 "s['DRIVE_MODE']") $(J rg4 "s['DRIVE_MODE'],s['REGEN_LVL']") $(J rgf "s['REGEN_LVL']")" = "0 1|4 15" ] \
    && ok "drive controls: mode Normal -> Sport ($(J rg4 "s['DRIVE_MODE_SRC']")), regen level -> 4 (i-PEDAL, left paddle held at 427.8 s) -> 15 (Smart Cruise at 718.6 s); torque $(J rg4 "s['MOTOR_NM']") Nm, fast rgl $(F rg4 "p['rgl']")" \
    || ko "drive $(J dm0 "s['DRIVE_MODE']") $(J rg4 "s['DRIVE_MODE'],s['REGEN_LVL']") $(J rgf "s['REGEN_LVL']")"
  R9="$HERE/../../../../extras/test-captures/precond-drive.can_all.log"
  if [ -f "$R9" ]; then awk '$1!~/^#/ && $1<=1300000' "$R9" > "$T/r0.txt"; rp "$T/r0.txt" r0
    [ "$(J r0 "s['REGEN_LVL'],s['REGEN_LVL_SRC']")" = "0|can1:202" ] && ok "regen level 0 (parked paddle test, 0x202 B2 0x00; Auto reads the same)" || ko "regen0 $(J r0 "s['REGEN_LVL']")"; fi
  [ "$(J arm1 "s['AC_ON']==(1 if s['AC_RPM']>0 else 0) and s['AC_ON_SRC']=='can1:5F6' and s['PTC_ON']==0")" = True ] && ok "A/C compressor $(J arm1 "s['AC_RPM']") rpm -> AC_ON $(J arm1 "s['AC_ON']"); PTC_ON $(J arm1 "s['PTC_ON']") (the precond-test 'heater clicking' is the compressor)" || ko "acon $(J arm1 "s['AC_RPM'],s['AC_ON'],s['PTC_ON']")"
fi
[ "$(J base "s['OTHER_KW']<-4")" = True ] && ok "AC charging: OTHER_KW $(J base "s['OTHER_KW']") kW = the charger's power into the HV bus (pack $(J base "s['BATT_KW']") kW minus the loads)" || ko "chg OTHER $(J base "s['OTHER_KW']")"
[ "$(J none "s['OTHER_KW'],s['COOL_ACT'],s['AC_RPM'],s['DLOSS_KW']")" = "None|None|None|None" ] && ok "thermal/power keys null until decoded" || ko "nulls2 $(J none "s['OTHER_KW'],s['COOL_ACT']")"

echo "== 4. rate estimate from the real capture =="
python3 -I - "$CAP" <<'EOS'
import sys,os; f=sys.argv[1]; n=os.path.getsize(f); L=open(f).read().splitlines(); t=int(L[-1].split()[0])/1000
bps=n/t; print("    %d frames, %d B in %.1f s = %.1f KB/s = %.1f MB/h (%.2f GB/day of driving); 50 GB free -> ~%.0f h" % (len(L),n,t,bps/1024,bps*3600/1e6,bps*86400/1e9,50e9/(bps*3600)))
EOS
echo "== $pass passed, $fail failed =="
[ $fail = 0 ]
