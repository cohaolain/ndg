#!/usr/bin/env python3
"""Synthetic CAN captures for host/VM tests of ndg_canrx (capture format: "<t_ms> canN <ID> <dlc> <bytes>").
  gen_synth_capture.py 3dh  <out> [secs]   Ioniq-5-like 3DHigh frames (values below; NOT a real recording)
  gen_synth_capture.py can2 <in> <out>     copy <in> and interleave a 10 Hz can2 frame (0x123) + 1 Hz 0x7A0 (bus-3 test)
  gen_synth_capture.py add227 <in> <out>   copy <in> and add the Inster HU's own 0x227 precond frames on can0 (marker regression)
  gen_synth_capture.py charge <out> [secs] SYNTHETIC Inster DC fast charge: display SoC 20 -> 80 % over <secs> (default 1200)
                                           at the EVKX curve x0.95 (battery side), then 90 s idle (+1.5 A). can1 0x595 (V, A) 5 Hz +
                                           can0 0x55D (SoC) 1 Hz. Tests the decoder's charging-curve recorder (NOT a real charge).
3DH values: SoC 80 % (0x2FC B7=0xA0), batt-conditioning mode ON (0x25D d5>>6 = 2), heater 1500 W (0x25D d2 = 15 x100),
indicator active (0x2AD d1 = 0x15 -> bits4-5 = 1), MG1 5 kW + MG2 3 kW, DTE 300 km, odometer 123456.7 km (0x227),
plus one 29-bit alias (0x9425A03 = 0x25D)."""
import sys
def w(o, t, bus, i, d, eff=False):
    o.write("%d can%d %s %d %s\n" % (t, bus, ("%08X" % i) if eff else ("%03X" % i), len(d), " ".join("%02X" % b for b in d)))
def g3dh(out, secs):
    fr = {0x2FC: [0,0,0,0,0,0,0,0xA0], 0x25D: [0,0,0x0F,0,0,0x80,0,0], 0x2AD: [0,0x15,0,0,0,0,0,0],
          0x253: [0,0,0,0,0,5,0,0], 0x2D8: [0,0,0,0,0,3,0,0], 0x2B7: [0x2C,0x01,0,0,0,0,0,0],
          0x326: [0,0,0,0,0,0,0,0], 0x227: [0,0x87,0xD6,0x12,0,0,0,0], 0x1AB: [0]*8}
    with open(out, "w") as o:
        o.write("# SYNTHETIC 3DHigh (Ioniq 5-like) capture for gating tests - not a real car recording\n")
        for t in range(0, secs * 1000, 100):
            for k, (i, d) in enumerate(sorted(fr.items())): w(o, t + k, 0, i, d)
            if t % 1000 == 0: w(o, t + 20, 0, 0x9425A03, fr[0x25D], eff=True)
def can2(inp, out):
    nxt = 0
    with open(inp) as f, open(out, "w") as o:
        for l in f:
            if l.startswith("#") or not l.strip(): continue
            t = int(l.split()[0])
            while nxt <= t:
                w(o, nxt, 2, 0x123, [nxt // 100 & 0xFF, 0x22, 0x33, 0x44, 0, 0, 0, 0])
                if nxt % 1000 == 0: w(o, nxt, 2, 0x7A0, [0xA5])
                nxt += 100
            o.write(l)
def add227(inp, out):
    with open(inp) as f, open(out, "w") as o:
        for l in f:
            o.write(l)
            if l.split()[:1] == ["5000"] or l.split()[:1] == ["6000"]:
                w(o, int(l.split()[0]), 0, 0x227, [0xFF,0,0,0x02,0x60,0,0,0])
                w(o, int(l.split()[0]), 0, 0x558, [0xFF,0,0,0,0,0x03,0x20,0x90])
EVKX_KW = [15,68,69,70,71,71,71,72,72,72,72,73,73,73,73,73,73,74,74,74,74,74,74,74,74,75,75,75,75,75,75,75,75,76,76,76,76,76,
    76,76,76,77,77,77,77,77,78,78,78,78,79,79,79,79,79,79,80,80,80,80,80,76,76,76,76,77,68,68,68,68,68,43,42,42,41,40,33,32,32,31,30,
    25,25,24,24,24,23,23,23,23,22,22,22,21,21,19,17,16,13,11,8]   # = ev_aa_model_shim.c EVKX_KW (charger output kW per SoC %)
def charge(out, secs):
    with open(out, "w") as o:
        o.write("# SYNTHETIC Inster DC charge 20->80 %% over %d s at EVKX x0.95, then 90 s idle - not a real recording\n" % secs)
        for t in range(0, (secs + 90) * 1000, 200):
            if t < secs * 1000:
                soc = 20 + 60.0 * t / (secs * 1000); kw = -EVKX_KW[int(soc)] * 0.95
            else:
                soc = 80.0; kw = None
            v = 300 + soc * 0.4
            a = int(round((kw * 1000 / v if kw is not None else 1.5) * 10)) & 0xFFFF; vr = int(round(v * 10))
            w(o, t, 1, 0x595, [20, 0, 0xB4, 0xB5, a & 0xFF, a >> 8, vr & 0xFF, vr >> 8])
            if t % 1000 == 0: w(o, t + 1, 0, 0x55D, [0x13, 0, 0, 0, 0, 0, int(soc * 2) & 0xFF, 0])
if __name__ == "__main__":
    m = sys.argv[1]
    if m == "3dh": g3dh(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 60)
    elif m == "can2": can2(sys.argv[2], sys.argv[3])
    elif m == "add227": add227(sys.argv[2], sys.argv[3])
    elif m == "charge": charge(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 1200)
    else: sys.exit(__doc__)
