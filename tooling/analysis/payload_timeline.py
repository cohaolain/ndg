#!/usr/bin/env python3
"""payload.sh timeline from a session.log (logs/<ts>/session.log on the stick).

Reads the section headers  "===== <title>  [HH:MM:SS up=<uptime>] ====="  (older logs: "[HH:MM:SS]" only) and the
"@ <uptime> <label>" stamps (night onwards). Prints offset from payload start, uptime (= time since the
head unit booted, when known), duration until the next event, and the label.

usage: payload_timeline.py NET_x/session.log [--md]
"""
import re
import sys


def hms(s):
    h, m, x = (int(v) for v in s.split(":"))
    return h * 3600 + m * 60 + x


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    md = "--md" in sys.argv
    lines = open(sys.argv[1], errors="replace").read().splitlines()
    head = lines[0] if lines else ""
    m = re.search(r"start=(\d+:\d+:\d+)", head)
    t0 = hms(m.group(1)) if m else None
    mu = re.search(r"uptime=([\d.]+)s", head)
    up0 = float(mu.group(1)) if mu else None
    ev = []   # (offset s, uptime or None, label)
    for l in lines[1:]:
        s = re.match(r"@ ([\d.]+) (.*)", l)
        if s:
            up = float(s.group(1))
            off = up - up0 if up0 is not None else None
            ev.append((off, up, s.group(2)))
            continue
        s = re.match(r"===== (.*?)\s+\[(\d+:\d+:\d+)(?: up=([\d.]+))?\] =====", l)
        if s:
            title = re.sub(r"\s*\(.*", "", s.group(1)).strip()[:60]
            up = float(s.group(3)) if s.group(3) else None
            off = (up - up0) if (up is not None and up0 is not None) else (hms(s.group(2)) - t0 if t0 is not None else None)
            ev.append((off, up, "§ " + title))
    if up0 is None:
        print("(old log: no uptime; offsets from wall clock, 1 s resolution; boot offset unknown)")
    else:
        print(f"payload started {up0:.1f} s after the head unit booted")
    ev = [e for e in ev if e[0] is not None]
    ev.sort(key=lambda e: e[0])
    row = "| {:>7} | {:>8} | {:>6} | {} |" if md else "{:>7}  {:>8}  {:>6}  {}"
    print(row.format("t+ s", "uptime", "dur s", "step"))
    if md:
        print("|---:|---:|---:|---|")
    for i, (off, up, lab) in enumerate(ev):
        dur = ev[i + 1][0] - off if i + 1 < len(ev) else 0
        print(row.format(f"{off:.1f}", f"{up:.1f}" if up is not None else "-", f"{dur:.1f}", lab))
    return 0


if __name__ == "__main__":
    sys.exit(main())
