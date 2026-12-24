#!/bin/bash
# HOST tests for the model ev_aa_model.so sends (ev_aa_model_shim.c built with -DEV_AA_SELFTEST: no hooks, no thread).
#  1. without "Untested features" the frame is byte for byte the one validated on the Inster, whatever ndg_canrx reports
#  2. live values (TRY_UNTESTED=1): measured temperatures / climate state, auxiliary power (fields 6 and 7), the opt-outs
#  3. the auxiliary power is smoothed and moves in steps
#  4. IONIQ 5: the 72.6 kWh variant, capacity from the state of health, DC peak kept, cold-weather road load
# All ndg_canrx state files here are synthetic. Usage: ./test_ev_model.sh   (exit 0 = all pass)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
T=$(mktemp -d /tmp/evmodel_test.XXXX); trap 'rm -rf "$T"' EXIT
python3 -I "$HERE/gen_cars.py" "$HERE/cars.json" "$T/cars_gen.h" >/dev/null || exit 1
cmp -s "$T/cars_gen.h" "$HERE/cars_gen.h" || { echo "  FAIL  cars_gen.h is not what gen_cars.py makes from cars.json (run gen_cars.py)"; exit 1; }
gcc -O2 -std=gnu99 -Wall -Wextra -DEV_AA_SELFTEST -o "$T/st" "$HERE/ev_aa_model_shim.c" -ldl -lpthread || exit 1
pass=0; fail=0; ok(){ pass=$((pass+1)); echo "  PASS  $*"; }; ko(){ fail=$((fail+1)); echo "  FAIL  $*"; }
# js <file> <FAM> KEY=value[@age_ms] ...   a minimal ndg_canrx state file: every KEY given is OK
js(){ local f=$1 fam=$2; shift 2; python3 -I - "$f" "$fam" "$@" <<'PY'
import sys
f, fam, kv = sys.argv[1], sys.argv[2], sys.argv[3:]
o = '{"T":1,"IDS":9,"FAM":"%s"' % fam
for x in kv:
    k, v = x.split("="); v, _, age = v.partition("@")
    o += ',"%s":%s,"%s_OK":1,"%s_SRC":"t","%s_AGE":%s' % (k, v, k, k, k, age or "100")
for k in ("BT_MIN", "BT_HEATER", "SOH"):
    if not any(x.startswith(k + "=") for x in kv): o += ',"%s":null,"%s_OK":0,"%s_SRC":"","%s_AGE":-1' % (k, k, k, k)
open(f, "w").write(o + ',"F":{}}\n')
PY
}
# run <tag> <settings text> <conf text> <carconf text> <<commands   -> stdout of the tool in $T/<tag>.out
run(){ local tag=$1; printf "$2" > "$T/$tag.set"; printf "$3" > "$T/$tag.conf"; printf "$4" > "$T/$tag.car"
  env -i EV_AA_T_SETTINGS="$T/$tag.set" EV_AA_T_CONF="$T/$tag.conf" EV_AA_T_CARCONF="$T/$tag.car" EV_AA_T_CANJSON="$T/none.json" \
      EV_AA_T_LOG="$T/$tag.log" timeout 20 "$T/st" run > "$T/$tag.out" || ko "$tag: the tool failed"; }
# D <frame file> <python expression over m>   m = the decoded model: m[field] = list of values (bytes / int / float)
D(){ python3 -I - "$1" "$2" <<'PY'
import struct, sys
def dec(b):
    o = {}; i = 0
    while i < len(b):
        k = 0; sh = 0
        while True:
            c = b[i]; i += 1; k |= (c & 0x7f) << sh; sh += 7
            if c < 0x80: break
        f, w = k >> 3, k & 7
        if w == 0:
            v = 0; sh = 0
            while True:
                c = b[i]; i += 1; v |= (c & 0x7f) << sh; sh += 7
                if c < 0x80: break
        elif w == 5: v = round(struct.unpack("<f", b[i:i+4])[0], 4); i += 4
        elif w == 2:
            n = 0; sh = 0
            while True:
                c = b[i]; i += 1; n |= (c & 0x7f) << sh; sh += 7
                if c < 0x80: break
            v = b[i:i+n]; i += n
        else: raise SystemExit("wire type %d" % w)
        o.setdefault(f, []).append(v)
    return o
raw = open(sys.argv[1], "rb").read()
assert raw[:2] == b"\x80\x03", "GAL header"
m = dec(dec(raw[2:])[23][0])
vi = dec(m[1][0]); road = [dec(dec(m[2][0])[k][0])[1][0] for k in (1, 2, 3)]
q = lambda b: dec(b)[1][0]                                    # IntWithUncertainty / FloatWithUncertainty mean
drain = [(dec(x).get(1, [0])[0], q(dec(x)[3][0])) for x in m.get(6, [])]
table = [(dec(x)[1][0], q(dec(x)[4][0])) for x in m.get(7, [])]
info = {k: (q(v[0]) if k in (2, 3, 4) else v[0]) for k, v in vi.items()}
top = sorted(m)
print(eval(sys.argv[2]))
PY
}

echo "== 1. Untested features off: the validated frame =="
js "$T/ax.json" 2D SOC=67 CAPWH=49000 AMB=4 BT_MIN=7 CLIMW=620 LDCW=430 BT_HEATER=2700
"$T/st" > "$T/fixed.bin"
GOLD=0757052c97711bffcbffdea7d27e350fd843fe1033d46dfa39c437dba7913cb8      # build_frame of the commit before the live values
[ "$(sha256sum < "$T/fixed.bin" | cut -c1-64)" = $GOLD ] && ok "the fixed Inster frame (67 %, 49 kWh, curve) is unchanged" || ko "fixed frame changed: $(sha256sum < "$T/fixed.bin")"
for c in "off||" "zero|TRY_UNTESTED=0\n|" "optout|TRY_UNTESTED=1\nAA_EV_LIVE=0\n|" "confout|TRY_UNTESTED=1\n|EV_AA_LIVE=0\n"; do
  tag=${c%%|*}; r=${c#*|}; run "$tag" "${r%%|*}" "${r#*|}" 'CARTYPE=AX\n' <<EOC
json $T/ax.json
sample
model 67 $T/$tag.bin
EOC
  cmp -s "$T/$tag.bin" "$T/fixed.bin" && ok "settings '${r%%|*}' conf '${r#*|}': byte for byte the validated frame ($(cat "$T/$tag.out"))" || ko "$tag differs: $(cat "$T/$tag.out")"
done
[ "$(D "$T/off.bin" "top, info[7], 5 in info, 8 in info, info[10]")" = "([1, 2, 4, 8], 15.0, False, False, 80000)" ] \
  && ok "off: fields 1 2 4 8 only, the fixed 15 C, no climate state, no battery temperature" || ko "off layout $(D "$T/off.bin" "top, info")"

echo "== 2. live values (TRY_UNTESTED=1) on the Inster's keys =="
js "$T/ax_h.json" 2D SOC=67 CAPWH=48999 AMB=5 BT_MIN=7 CLIMW=620 LDCW=430 BT_HEATER=4700
js "$T/ax_noamb.json" 2D SOC=67 CAPWH=48999 CLIMW=620 LDCW=430
js "$T/ax_clim.json" 2D SOC=67 CAPWH=48999 AMB=5 CLIMW=620
js "$T/ax_idle.json" 2D SOC=67 CAPWH=48999 AMB=21 CLIMW=40 LDCW=260
js "$T/ax5.json" 2D SOC=67 CAPWH=48999 AMB=5 BT_MIN=7 CLIMW=620 LDCW=430
js "$T/old.json" 2D SOC=67 CAPWH=48999 AMB=5 BT_MIN=7 CLIMW=620 LDCW=430; touch -d '2 minutes ago' "$T/old.json"
run live 'TRY_UNTESTED=1\n' '' 'CARTYPE=AX\n' <<EOC
json $T/ax5.json
model 67 $T/l1.bin
json $T/ax_h.json
sample
model 67 $T/l2.bin
json $T/ax_noamb.json
sample
model 67 $T/l3.bin
json $T/ax_clim.json
sample
model 67 $T/l4.bin
json $T/ax_idle.json
sample
model 67 $T/l5.bin
json $T/old.json
sample
model 67 $T/l6.bin
EOC
[ "$(D "$T/l1.bin" "top, info[5], info[7], info[8], drain, len(table), table[0], table[4]")" = "([1, 2, 4, 6, 7, 8], 2, 5.0, 7.0, [(0, 1100), (900, 925)], 7, (-20.0, 2800), (20.0, 400))" ] \
  && ok "measured: outside 5 C, battery 7 C, climate ON, aux 620 + 430 W -> 1100 W now, 925 W (the table at 5 C) in 15 min; 7 table points" \
  || ko "l1 $(D "$T/l1.bin" "top, info, drain, table")"
[ "$(D "$T/l1.bin" "info[4], info[3], info[10], info[2], road")" = "(48999, 32829, 80000, 1500, [196.0, 0.0, 0.493])" ] \
  && ok "capacity from the BMS (48999 Wh), DC peak stays 80 kW (was 79998 W scaled), road load as before" || ko "l1b $(D "$T/l1.bin" "info, road")"
[ "$(D "$T/l2.bin" "drain")" = "[(0, 5800), (900, 3275), (1800, 925)]" ] && ok "battery heater 4.7 kW on top, fading out over 30 min" || ko "l2 $(D "$T/l2.bin" "drain")"
[ "$(D "$T/l3.bin" "drain, 7 in info, 8 in info, len(table)")" = "([(0, 1100), (900, 1100)], False, False, 7)" ] \
  && ok "no outside / battery temperature from the car: both left out (not 15 C), the measured power is held" || ko "l3 $(D "$T/l3.bin" "drain, info")"
[ "$(D "$T/l4.bin" "drain, info.get(5)")" = "([], 2)" ] && ok "climate power without the 12 V power: no total, only the table; climate still ON" || ko "l4 $(D "$T/l4.bin" "drain, info")"
[ "$(D "$T/l5.bin" "drain, 5 in info, info[7]")" = "([(0, 300), (900, 455)], False, 21.0)" ] && ok "40 W climate draw: state left unknown (never OFF); aux 300 W" || ko "l5 $(D "$T/l5.bin" "drain, info")"
[ "$(D "$T/l6.bin" "top, 7 in info, 8 in info, 5 in info")" = "([1, 2, 4, 7, 8], False, False, False)" ] && ok "ndg_canrx state file 2 min old: nothing counts as measured" || ko "l6 $(D "$T/l6.bin" "top, info")"
run tset 'TRY_UNTESTED=1\n' 'EV_AA_OUTSIDE_TEMP=-3\n' 'CARTYPE=AX\n' <<EOC
json $T/ax_noamb.json
model 67 $T/t1.bin
EOC
[ "$(D "$T/t1.bin" "info[7], drain")" = "(-3.0, [(0, 1100), (900, 1410)])" ] && ok "EV_AA_OUTSIDE_TEMP set by hand is sent and used for the table" || ko "t1 $(D "$T/t1.bin" "info, drain")"

echo "== 3. auxiliary power: smoothed, in steps =="
js "$T/a1.json" 2D SOC=67 CLIMW=620 LDCW=430
js "$T/a3.json" 2D SOC=67 CLIMW=2620 LDCW=430
{ echo "json $T/a1.json"; echo "clock 0"; echo sample; echo "json $T/a3.json"
  for s in $(seq 1 10); do echo "clock $s"; echo sample; done; echo "model 67 $T/s10.bin"
  echo "json $T/a1.json"; for s in $(seq 11 20); do echo "clock $s"; echo sample; done; echo "model 67 $T/s20.bin"
  echo "json $T/a3.json"; for s in $(seq 21 320); do echo "clock $s"; echo sample; echo "model 67 $T/s.bin"; done
  echo "json $T/a1.json"; echo "clock 320.5"; echo sample; echo "model 67 $T/s321.bin"; } > "$T/smooth.cmd"
run smooth 'TRY_UNTESTED=1\n' '' 'CARTYPE=AX\n' < "$T/smooth.cmd"
[ "$(D "$T/s10.bin" "drain[0]")" = "(0, 1100)" ] && [ "$(D "$T/s20.bin" "drain[0]")" = "(0, 1100)" ] && ok "a 10 s peak of +2 kW does not get through (stays 1100 W)" || ko "peak $(D "$T/s10.bin" "drain") $(D "$T/s20.bin" "drain")"
n=$(grep -o 'aux=[0-9]*W' "$T/smooth.out" | uniq | wc -l); last=$(grep -o 'aux=[0-9]*W' "$T/smooth.out" | tail -n 1)
[ "$n" -ge 4 ] && [ "$n" -le 7 ] && [ "$(D "$T/s.bin" "2600 <= drain[0][1] <= 3100")" = True ] && [ "$(D "$T/s321.bin" "drain[0]")" = "$(D "$T/s.bin" "drain[0]")" ] \
  && ok "a lasting +2 kW arrives in $((n-1)) steps over 5 min (${last#aux=}); two samples in one second count once" || ko "steps n=$n $last $(D "$T/s.bin" "drain")"

echo "== 4. IONIQ 5 (synthetic 3D-High keys) =="
js "$T/ne.json" 3DH SOC=50 AMB=5 BT_MIN=6 SOH=94 DATCW=620 LDCW=430 BT_HEATER=0
js "$T/ne85.json" 3DH SOC=50 AMB=11.5 SOH=85 DATCW=620 LDCW=430
js "$T/neold.json" 3DH SOC=50 AMB=30 SOH=94 DATCW=620@40000 LDCW=430
run ne0 '' 'EV_AA_CAPACITY_WH=72600\n' 'CARTYPE=NE\n' <<EOC
json $T/ne.json
model 50 $T/n0.bin
EOC
[ "$(cat "$T/ne0.out")" = "cap=68000 cur=34000 car=ioniq5-lr-72600 curve=ioniq5-lr-72600" ] && [ "$(D "$T/n0.bin" "info[4], info[10], info[2], info[9], road, top")" = "(68000, 235000, 2050, 160000, [173.0, 1.75, 0.349], [1, 2, 4, 8])" ] \
  && ok "battery size 72600 (the pack's label), Untested off: the 72.6 kWh variant, 68.0 kWh usable, 235 kW, its road load; nothing live" || ko "n0 $(cat "$T/ne0.out") $(D "$T/n0.bin" "info, road, top")"
run ne1 'TRY_UNTESTED=1\n' 'EV_AA_CAPACITY_WH=72600\n' 'CARTYPE=NE\n' <<EOC
json $T/ne.json
model 50 $T/n1.bin
json $T/ne85.json
sample
model 50 $T/n2.bin
json $T/neold.json
sample
model 50 $T/n3.bin
EOC
[ "$(D "$T/n1.bin" "info[4], info[3], info[10], road, info[7], info[8], drain")" = "(68200, 34100, 235000, [210.0, 1.75, 0.452], 5.0, 6.0, [(0, 1100), (900, 925)])" ] \
  && ok "live: SoH 94 % -> 68.2 kWh of the 72.6 kWh pack, DC peak still 235 kW, cold road load at 5 C, climate total + 12 V" || ko "n1 $(D "$T/n1.bin" "info, road, drain")"
[ "$(D "$T/n2.bin" "info[4], info[10], road")" = "(61700, 235000, [191.5, 1.75, 0.4005])" ] && ok "SoH 85 % -> 61.7 kWh, peak kept; road load half way at 11.5 C" || ko "n2 $(D "$T/n2.bin" "info, road")"
[ "$(D "$T/n3.bin" "drain, road, info[4]")" = "([], [173.0, 1.75, 0.349], 68200)" ] && ok "3D-High climate power 40 s old: no measured aux; 30 C: the common road load" || ko "n3 $(D "$T/n3.bin" "drain, road, info")"
run ne2 'TRY_UNTESTED=1\n' '' 'CARTYPE=NE\n' <<EOC
json $T/ne.json
model 50 $T/n4.bin
EOC
run ne3 'TRY_UNTESTED=1\n' 'EV_AA_CAPACITY_WH=70000\n' 'CARTYPE=NE\n' <<EOC
json $T/ne.json
model 50 $T/n5.bin
EOC
run ne4 'TRY_UNTESTED=1\n' 'EV_AA_CAPACITY_WH=77400\n' 'CARTYPE=NE\n' <<EOC
json $T/ne.json
model 50 $T/n6.bin
EOC
[ "$(sed 's/ live:.*//' "$T/ne2.out")|$(D "$T/n4.bin" "info[10], road")" = "cap=72800 cur=36400 car=ioniq5-lr-77400 curve=ioniq5-lr-77400|(235000, [190.0, 0.0, 0.4])" ] \
  && ok "no size set: the 77.4 kWh default variant x SoH 94 % = 72.8 kWh, peak 235 kW, no cold road load for it" || ko "n4 $(cat "$T/ne2.out") $(D "$T/n4.bin" "info, road")"
[ "$(sed 's/ live:.*//' "$T/ne3.out")|$(D "$T/n5.bin" "info[10]")" = "cap=70000 cur=35000 car=ioniq5-lr-72600 curve=ioniq5-lr-72600|235000" ] \
  && ok "the owner's own size (70000 Wh) is not scaled by the SoH; its DC peak is not scaled either (was 241.9 kW)" || ko "n5 $(cat "$T/ne3.out") $(D "$T/n5.bin" "info")"
[ "$(sed 's/ live:.*//' "$T/ne4.out")" = "cap=72800 cur=36400 car=ioniq5-lr-77400 curve=ioniq5-lr-77400" ] && ok "size 77400 (the hub's 77.4 kWh choice = the pack's label) follows the SoH too" || ko "n6 $(cat "$T/ne4.out")"
run ne5 '' 'EV_AA_CAPACITY_WH=77400\n' 'CARTYPE=NE\n' <<EOC
json $T/ne.json
model 50 $T/n7.bin
EOC
[ "$(cat "$T/ne5.out")|$(D "$T/n7.bin" "info[4], info[7], top")" = "cap=77400 cur=38700 car=ioniq5-lr-77400 curve=ioniq5-lr-77400|(77400, 15.0, [1, 2, 4, 8])" ] \
  && ok "Untested off: 77.4 kWh stays 77400 Wh with the fixed 15 C" || ko "n7 $(cat "$T/ne5.out") $(D "$T/n7.bin" "info, top")"

echo "== $pass passed, $fail failed =="
[ $fail = 0 ]
