#!/usr/bin/env python3
"""Protobuf fixtures for the AA navigation-status channel + the expected parser state after each one.
Field numbers: libreceiver-lib 260128 k*FieldNumber constants (0x8003-0x8005) and MurzzZ Appendix C / public AAP proto (0x8006/7).
Usage: aa_nav_fixtures.py emit > fixtures.txt ; aa_nav_fixtures.py check fixtures.out  (exit 0 = all match)"""
import sys, json
def varint(v):
    if v < 0: v += 1 << 64
    o = bytearray()
    while True:
        b = v & 0x7F; v >>= 7
        o.append(b | (0x80 if v else 0))
        if not v: return bytes(o)
def key(f, w): return varint((f << 3) | w)
def vi(f, v): return key(f, 0) + varint(v)
def ld(f, b): b = b.encode() if isinstance(b, str) else b; return key(f, 2) + varint(len(b)) + b
def f32(f): return key(f, 5) + b"\x01\x02\x03\x04"
def f64(f): return key(f, 1) + b"\x01\x02\x03\x04\x05\x06\x07\x08"
ROAD = "Hauptstraße"
CASES = [  # (name, type, body, rc, expected subset of the JSON record)
 ("status ACTIVE",               0x8003, vi(1, 1), 0, dict(active=1, mv=-1, distance_m=-1)),
 ("old turn RIGHT TURN + road",  0x8004, ld(1, ROAD) + vi(2, 2) + vi(3, 4) + vi(5, 0), 0, dict(active=1, mv=8, maneuver="right", turn_side="R", road=ROAD, fmt=1, ev=4, distance_m=-1)),
 ("old distance 350 m / 25 s",   0x8005, vi(1, 350) + vi(2, 25) + vi(3, 350000) + vi(4, 1), 0, dict(mv=8, distance_m=350, step_s=25)),
 ("distance with time -1 kept",  0x8005, vi(1, 1500) + vi(2, -1) + vi(4, 3), 0, dict(distance_m=1500, step_s=-1)),
 ("same maneuver keeps dist",    0x8004, ld(1, ROAD) + vi(2, 2) + vi(3, 4), 0, dict(mv=8, distance_m=1500)),
 ("side UNSPECIFIED = unknown",  0x8004, ld(1, "B 1") + vi(2, 3) + vi(3, 4), 0, dict(mv=-1, maneuver="none", distance_m=-1, road="B 1")),
 ("truncated body dropped",      0x8005, key(1, 0) + b"\xff\xff", -1, dict(mv=-1, road="B 1", bad=1)),
 ("old STRAIGHT, no side",       0x8004, vi(2, 3) + vi(3, 14), 0, dict(mv=36, maneuver="straight", road="")),
 ("unknown fields skipped",      0x8004, f64(15) + f32(9) + ld(20, b"\x00\x01") + ld(4, b"\x89PNG") + vi(2, 1) + vi(3, 3) + vi(6, 30), 0, dict(mv=5, maneuver="slight left", turn_side="L")),
 ("group wire type dropped",     0x8004, key(3, 3) + key(3, 4), -1, dict(mv=5, bad=2)),
 ("bad utf8 + control chars",    0x8004, ld(1, b"Ma\x01in\xff St\xc3") + vi(2, 1) + vi(3, 9), 0, dict(mv=25, road="Main St", maneuver="fork left")),
 ("rich state: fork L, A1, dest",0x8006, ld(1, ld(1, vi(1, 25)) + ld(2, ld(1, "A1"))) + ld(1, ld(1, vi(1, 8))) + ld(2, ld(1, "Home")) + ld(2, ld(1, "Fast charger Wien")), 0,
                                  dict(mv=25, rich=25, road="A1", dest_name="Fast charger Wien", fmt=2, distance_m=-1)),
 ("rich position 820 m, 12.3 km",0x8007, ld(1, ld(1, vi(1, 820) + ld(2, "800 m") + vi(3, 1)) + vi(2, -1)) + ld(2, ld(1, vi(1, 12300)) + ld(2, "12:34") + vi(3, 1500)), 0,
                                  dict(distance_m=820, step_s=-1, dest_m=12300, eta_hhmm="12:34", eta_s=1500, dest_name="Home", dest_kind="next stop")),   # 1 entry = the NEXT of 2 destinations
 ("rich cue when no road",       0x8006, ld(1, ld(1, vi(1, 7)) + ld(4, ld(1, "Turn left onto Ring"))), 0, dict(mv=7, road="Turn left onto Ring", dest_name="", distance_m=-1)),
 ("12 h ETA converted",          0x8007, ld(1, ld(1, vi(1, 90))) + ld(2, ld(1, vi(1, 1200)) + ld(2, "2:34 PM")), 0, dict(distance_m=90, eta_hhmm="14:34", eta_s=-1, dest_m=1200)),
 ("bad ETA string not invented", 0x8007, ld(1, ld(1, vi(1, 80))) + ld(2, ld(1, vi(1, 1100)) + ld(2, "soon")), 0, dict(eta_hhmm="", eta_s=-1, dest_m=1100)),
 ("rich unknown type 200",       0x8006, ld(1, ld(1, vi(1, 200))), 0, dict(mv=-1, rich=101)),
 ("rich roundabout exit cw (44) kept", 0x8006, ld(1, ld(1, vi(1, 44))), 0, dict(mv=44, maneuver="roundabout exit cw", turn_side="L")),
 ("rich right U-turn kept as 12",0x8006, ld(1, ld(1, vi(1, 12))), 0, dict(mv=12, maneuver="U-turn right")),
 ("length past end dropped",     0x8006, key(1, 2) + varint(50) + b"\x08\x01", -1, dict(mv=12)),
 # real on-car bytes, city drive (RESULT_86-*/aa_nav.log RAW #152/#153, #27): Irish roundabout = side LEFT = clockwise
 ("on-car roundabout 1st exit",  0x8004, bytes.fromhex("0a0d53616d706c65205374726565741001180d2801305a"), 0,
                                  dict(mv=32, maneuver="roundabout cw", turn_side="L", angle=90, exit=1, ev=13, road="Sample Street", distance_m=-1, disp_e3=-1)),
 ("on-car 50 m, Maps shows 50 m",0x8005, bytes.fromhex("0832101718d0860320 01".replace(" ","")), 0, dict(mv=32, distance_m=50, step_s=23, disp_e3=50000, disp_unit=1, angle=90)),
 ("on-car 44 m, Maps shows 40 m",0x8005, bytes.fromhex("082c101518c0b80220 01".replace(" ","")), 0, dict(distance_m=44, disp_e3=40000, disp_unit=1)),
 ("on-car Turn right: angle 0",  0x8004, bytes.fromhex("0a0a5475726e207269676874100218042800 3000".replace(" ","")), 0,
                                  dict(mv=8, angle=0, exit=0, distance_m=-1, disp_e3=-1, disp_unit=-1)),
 ("display unit 0 = not used",   0x8005, vi(1, 1327) + vi(3, 1300) + vi(4, 0), 0, dict(distance_m=1327, disp_e3=-1, disp_unit=-1)),
 # AAP 1.6 (AA_NAV_AAP16): rich state with a roundabout exit angle, lanes and a charging stop as a waypoint
 ("1.6 state: roundabout, lanes, 2 stops", 0x8006, ld(1, ld(1, vi(1,32)+vi(2,2)+vi(3,180)) + ld(2, ld(1,'M00')) + ld(3, ld(1, vi(1,1)+vi(2,1))) + ld(3, ld(1, vi(1,5))))
                                  + ld(2, ld(1,'IONITY North')) + ld(2, ld(1,'Home')), 0,
                                  dict(mv=32, angle=180, exit=2, road="M00", lanes="1*|5", ndest=2, dests="IONITY North | Home", dest_name="IONITY North", dest_kind="next stop", distance_m=-1)),
 ("1.6 position: 1.3 km, 2 stops",0x8007, ld(1, ld(1, vi(1,1327)+ld(2,'1.3')+vi(3,3)) + vi(2,60))
                                  + ld(2, ld(1, vi(1,12000)) + ld(2,'12:00') + vi(3,900)) + ld(2, ld(1, vi(1,42000)) + ld(2,'12:30') + vi(3,2700)), 0,
                                  dict(distance_m=1327, disp_e3=1300, disp_unit=3, step_s=60, dest_m=42000, eta_hhmm="12:30", eta_s=2700, next_m=12000, ndest=2,
                                       wps="12000/12:00/900;42000/12:30/2700", angle=180, dest_name="Home", dest_kind="final")),
 ("1.6 lane shape list, cue",     0x8006, ld(1, ld(1, vi(1,8)) + ld(3, ld(1, vi(1,4)) + ld(1, vi(1,1)+vi(2,1))) + ld(4, ld(1,'Turn right onto R100'))), 0,
                                  dict(mv=8, lanes="4+1*", cue="Turn right onto R100", road="Turn right onto R100", angle=-1)),
 # AA 1.6+ destination field 2 = charging station {1 departure Wh, 2 rated W, 3 planned s} (egmp-aa-ev-feat measurements)
 ("chargers: AC stop, DC stop, home", 0x8006, ld(1, ld(1, vi(1,36))) + ld(2, ld(1,'Tesco Town') + ld(2, vi(1,34999)+vi(2,7000)+vi(3,-1)))
                                  + ld(2, ld(1,'IONITY Testvale') + ld(2, vi(1,33744)+vi(2,180000)+vi(3,-1))) + ld(2, ld(1,'Home')), 0,
                                  dict(ndest=3, dests="Tesco Town | IONITY Testvale | Home", dchg="7/34999/-1|180/33744/-1|-", next_charger=0)),
 ("3 stops, 0x8007 only the next",0x8007, ld(1, ld(1, vi(1,500))) + ld(2, ld(1, vi(1,21000)) + ld(2,'12:10') + vi(3,1200)), 0,
                                  dict(dest_m=21000, dest_name="Tesco Town", dest_kind="next stop", eta_hhmm="12:10", next_m=21000)),
 ("status INACTIVE clears",      0x8003, vi(1, 2), 0, dict(active=0, mv=-1, road="", dest_m=-1, dest_name="", distance_m=-1, eta_hhmm="", angle=-1, disp_e3=-1)),
 ("status value 9 dropped",      0x8003, vi(1, 9), -1, dict(active=0)),
 ("not a nav message",           0x8001, b"", 1, dict(active=0)),
]
if sys.argv[1] == "emit":
    for n, t, b, rc, exp in CASES: print("%04x %s" % (t, b.hex()))
elif sys.argv[1] == "check":
    out = open(sys.argv[2]).read().splitlines(); fails = 0
    for (n, t, b, rc, exp), line in zip(CASES, out):
        r, js = line.split(" ", 1); j = json.loads(js); bad = []
        if int(r[3:]) != rc: bad.append("rc %s != %d" % (r[3:], rc))
        for k, v in exp.items():
            if j.get(k) != v: bad.append("%s=%r != %r" % (k, j.get(k), v))
        if j["seq"] != j["end"]: bad.append("seq/end differ")
        print(("  PASS  " if not bad else "  FAIL  ") + "parser: %-30s %s" % (n, "; ".join(bad) if bad else "0x%04x %d B" % (t, len(b))))
        fails += bool(bad)
    if len(out) != len(CASES): print("  FAIL  parser: %d outputs for %d cases" % (len(out), len(CASES))); fails += 1
    sys.exit(1 if fails else 0)
