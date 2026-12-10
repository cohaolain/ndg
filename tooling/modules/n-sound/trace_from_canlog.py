#!/usr/bin/env python3
"""CAN recording (ndg_canrx can_all.log, plain or .gz) -> N Sound input trace (TSV, 20 Hz, sample-and-hold).

Columns = the fields ndg_nsound reads from /tmp/.ndg_fast.json, decoded exactly as ndg_canrx does:
  t_ms  spd(km/h, can1 0x4F1)  tq(Nm, can1 0x201 B3B4 s16 x0.1)  mkw(kW, can1 0x524 B6B7 s16 /64)
  rgl(can1 0x202 B2>>4)  ap(raw, can1 0x200 B4)  brk(0/1, can1 0x394 B6 bit 7)  lon(m/s2, can1 0x220 ESP12)
  prnd(can1 0x490 B2>>4: 1 P, 2 R, 0 D, 3 N; theory)
Usage: trace_from_canlog.py <can_all.log[.gz]> [t0_s] [t1_s] > trace.tsv     (t = seconds since the recording start)
Feed it to: ndg_nsound render trace.tsv out.wav [profile]
"""
import gzip, sys

def s16(v): return v - 0x10000 if v & 0x8000 else v

def main():
    path = sys.argv[1]
    t0 = float(sys.argv[2]) * 1000 if len(sys.argv) > 2 else 0
    t1 = float(sys.argv[3]) * 1000 if len(sys.argv) > 3 else 1e18
    op = gzip.open if path.endswith(".gz") else open
    st = {"spd": 0.0, "tq": 0.0, "mkw": 0.0, "rgl": -1, "ap": 0, "brk": 0, "lon": 0.0, "prnd": -1}
    nxt = None
    out = sys.stdout
    out.write("# t_ms\tspd\ttq\tmkw\trgl\tap\tbrk\tlon\tprnd\n")
    with op(path, "rt", errors="replace") as f:
        for line in f:
            if not line or line[0] == "#": continue
            p = line.split()
            if len(p) < 4 or p[1] != "can1": continue
            try:
                t = int(p[0]); cid = int(p[2], 16); b = [int(x, 16) for x in p[4:]]
            except ValueError:
                continue
            if t > t1: break
            u = 0
            for k, x in enumerate(b[:8]): u |= x << (8 * k)
            if cid == 0x4F1: st["spd"] = ((u >> 8) & 0x1ff) * 0.5
            elif cid == 0x201 and len(b) >= 5: st["tq"] = s16(b[3] | (b[4] << 8)) * 0.1
            elif cid == 0x524 and len(b) >= 8: st["mkw"] = s16(b[6] | (b[7] << 8)) / 64.0
            elif cid == 0x202 and len(b) >= 3: st["rgl"] = b[2] >> 4
            elif cid == 0x200 and len(b) >= 5: st["ap"] = b[4]
            elif cid == 0x394 and len(b) >= 7: st["brk"] = (b[6] >> 7) & 1
            elif cid == 0x490 and len(b) >= 3: st["prnd"] = b[2] >> 4
            elif cid == 0x220: st["lon"] = ((u >> 13) & 0x7ff) * 0.01 - 10.23
            if t < t0: continue
            if nxt is None: nxt = t
            while t >= nxt:
                out.write("%d\t%.1f\t%.1f\t%.2f\t%d\t%d\t%d\t%.2f\t%d\n" % (nxt - t0, st["spd"], st["tq"], st["mkw"], st["rgl"], st["ap"], st["brk"], st["lon"], st["prnd"]))
                nxt += 50

if __name__ == "__main__":
    main()
