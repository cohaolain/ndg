#!/usr/bin/env python3
"""gen_candb.py - build the CAN Explorer label/candidate database compiled into ndg_canrx (candb_gen.h).

Regenerate (host, from dev/tooling/modules/can-rx/):
    python3 -I gen_candb.py [--opendbc /tmp/opendbc] [--tms <rootfs>/app/bin/TmsRemoteApp] > candb_gen.h
    (or just ./build_ndg_canrx.sh, which runs this and then compiles bin/ndg_canrx)

Inputs (all read-only):
  ../../../features/power-charts/CAN-INVENTORY.md  per-bus ID tables: vendor evidence (V2D/VTMS), opendbc fit,
                                                    Fidel10 notes, our best guess + confidence
  ../../../features/power-charts/CAN-DECODE.md     vendor decoder formulas (2D/3DL/3DH) + the signal->ID appendix
  candb_ours.tsv                                     our own hand-curated decodes (can1 power, capacity, 12 V SoC...)
  opendbc (commaai/opendbc, cloned at /tmp/opendbc) every Hyundai/Kia DBC: message names (INFERRED) and, where the
                                                    inventory says the layout fits this car, the signal layouts
  TmsRemoteApp (vendor binary, strings only)        the "<msg>_0x<ID>" logging table + signal names in its format strings

Sources/tags in the output: vendor-2D | vendor-3DL | vendor-3DH (AppHomeScreen decoders; only 2D is this car's
family), TmsRemoteApp, opendbc:<file> (always INFERRED), Fidel10 (Ioniq 5 / 3D car), ours (inventory best guess +
candb_ours.tsv). Conf: H/M/L. Status per candidate: fits | MISMATCH | other-family | unchecked | "".
Privacy: 0x515-0x517 carry a VIN-like ASCII identifier; labels here never contain the decoded text.
"""
import argparse, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
FEAT = os.path.normpath(os.path.join(HERE, "../../../features/power-charts"))
DEF_TMS = os.path.normpath(os.path.join(HERE, "../../../../firmwares/ioniq5_firmwares_output/extracted/rootfs/app/bin/TmsRemoteApp"))
DBCS = [  # (relative path, short tag, decode-able for bus) - order = priority when names collide
    ("opendbc/dbc/generator/hyundai/hyundai_can.dbc", "hyundai_can", (0, 1)),
    ("opendbc/dbc/hyundai_2015_mcan.dbc", "2015_mcan", (0, 1)),
    ("opendbc/dbc/hyundai_2015_ccan.dbc", "2015_ccan", (0, 1)),
    ("opendbc/dbc/generator/hyundai/hyundai_canfd.dbc", "canfd", ()),
    ("opendbc/dbc/generator/hyundai/_hyundai_canfd_common.dbc", "canfd_common", ()),
    ("opendbc/dbc/generator/hyundai/hyundai_palisade_2023.dbc", "palisade_2023", ()),
    ("opendbc/dbc/hyundai_i30_2014.dbc", "i30_2014", ()),
    ("opendbc/dbc/hyundai_santafe_2007.dbc", "santafe_2007", ()),
]
BAD = re.compile(r"mismatch|poor fit|meaningless|wrong|ambiguous", re.I)
VIN_IDS = {0x515, 0x516, 0x517}

def clean(s):
    s = re.sub(r"\*\*|`", "", s).replace("\\", "/").replace('"', "'")
    s = s.replace("−", "-").replace("×", "x").replace("–", "-").replace("→", "->").replace("≈", "~").replace("≥", ">=")
    s = s.replace("°", "deg").replace("·", ".")
    return re.sub(r"\s+", " ", s.encode("ascii", "replace").decode().replace("?", "?")).strip()

def cstr(s):
    return '"' + clean(s).replace('"', "'") + '"'

def rows(md):
    for line in md.splitlines():
        if line.startswith("|") and not re.match(r"^\|[-\s|]+\|$", line):
            yield [c.strip() for c in line.strip().strip("|").split("|")]

# ------------------------------------------------------------------ DB containers
cands = []   # dict(bus,id,src,conf,name,status,note)
sigs = []    # dict(bus,id,cand,name,expr,sbits,factor,offset,unit,inv_eq,inv_gt,prov)
best = {}    # (bus,id) -> dict(label,conf,conflict)

def add_cand(bus, i, src, conf, name, status="", note=""):
    for k, c in enumerate(cands):
        if c["bus"] == bus and c["id"] == i and c["src"] == src and c["name"] == name:
            return k
    cands.append(dict(bus=bus, id=i, src=src, conf=conf, name=name, status=status, note=note))
    return len(cands) - 1

def add_sig(bus, i, cand, name, expr, sbits=0, factor=1.0, offset=0.0, unit="", inv="", prov=0):
    inv_eq, inv_gt = -1, -1
    m = re.match(r"\s*>\s*(0x[0-9a-fA-F]+|\d+)", inv or "")
    if m: inv_gt = int(m.group(1), 0)
    else:
        m = re.match(r"\s*=?\s*(0x[0-9a-fA-F]+|\d+)\b", inv or "")
        if m: inv_eq = int(m.group(1), 0)
    sigs.append(dict(bus=bus, id=i, cand=cand, name=name, expr=expr, sbits=sbits, factor=factor, offset=offset,
                     unit=unit, inv_eq=inv_eq, inv_gt=inv_gt, prov=prov))

# ------------------------------------------------------------------ opendbc
def parse_dbc(path):
    msgs = {}; cur = None
    for line in open(path, errors="replace"):
        m = re.match(r"BO_ (\d+) (\w+):\s*(\d+)", line)
        if m:
            i = int(m.group(1)); cur = None
            if i <= 0x7FF: cur = msgs.setdefault(i, dict(name=m.group(2), sigs=[]))
            continue
        m = re.match(r"\s+SG_ (\w+)\s*(?:[mM]\d*\s*)?:\s*(\d+)\|(\d+)@([01])([+-])\s*\(([^,]+),([^)]+)\)\s*\[[^]]*\]\s*\"([^\"]*)\"", line)
        if m and cur is not None:
            cur["sigs"].append(dict(name=m.group(1), start=int(m.group(2)), size=int(m.group(3)), le=m.group(4) == "1",
                                    signed=m.group(5) == "-", factor=float(m.group(6)), offset=float(m.group(7)),
                                    unit=m.group(8)))
    return msgs

def dbc_expr(s):
    """DBC bit layout -> expression over u / Bn (Intel = one shift+mask; Motorola = per-byte chunks)."""
    if s["le"]:
        mask = (1 << s["size"]) - 1
        return "(u>>%d)&0x%X" % (s["start"], mask) if s["start"] else "u&0x%X" % mask
    parts = []; b = s["start"]; left = s["size"]
    while left > 0:
        byte, hi = b // 8, b % 8
        n = min(left, hi + 1); lo = hi - n + 1; left -= n
        parts.append((byte, lo, n, left))
        b = (byte + 1) * 8 + 7
    return "+".join("((B%d>>%d)&0x%X)*%d" % (by, lo, (1 << n) - 1, 1 << sh) for by, lo, n, sh in parts)

# ------------------------------------------------------------------ CAN-DECODE.md (vendor decoder formulas)
def split_names(cell, n):
    parts = [p.strip() for p in re.split(r"\s*/\s*|,\s*", clean(cell)) if p.strip()]
    out = []
    for p in parts:
        p = p.split(" (")[0].strip()
        if "_" not in p and out: p = out[-1].rsplit("_", 1)[0] + "_" + p
        out.append(p)
    if len(out) != n:
        base = parts[0] if parts else "sig"
        out = [base if n == 1 else "%s#%d" % (base, k + 1) for k in range(n)]
    return out

def scale(cell):
    c = clean(cell)
    if re.search(r"raw\s*-\s*40", c): return 1.0, -40.0, "degC"
    m = re.match(r"^x\s*([\d.]+)\s*([A-Za-z%/]+)?", c)
    if m: return float(m.group(1)), 0.0, (m.group(2) or "")
    m = re.match(r"^([\d.]+)\s+([A-Za-z%/]+)", c)
    if m and not re.match(r"^\d+\s*=", c): return float(m.group(1)), 0.0, m.group(2)
    m = re.match(r"^(km|min|kW|W|%)\b", c)
    if m: return 1.0, 0.0, m.group(1)
    if c.startswith("assumed same as 0x1DF"): return 1.0, -40.0, "degC"
    return 1.0, 0.0, ""

def load_decode(md):
    fam_src = {"2D": "vendor-2D", "3DL": "vendor-3DL", "3DH": "vendor-3DH"}
    for r in rows(md):
        if len(r) < 7 or not re.match(r"^(2D|3DL|3DH)", r[1].replace(" ", "")): continue
        fams = [f.strip() for f in r[1].split("/")]
        frames = [int(x, 16) for x in re.findall(r"0x[0-9A-Fa-f]+", r[2]) if int(x, 16) <= 0x7FF]
        exprs = re.findall(r"`([^`]+)`", r[3])
        if not exprs or not frames: continue
        sbits = 10 if "signed 10-bit" in r[3] else 0
        f, off, unit = scale(r[4])
        conf_cell = clean(r[-1]); prov = 1 if ("I" in re.split(r"[,\s;()]+", conf_cell) or "(I)" in r[4] or "suspect" in conf_cell) else 0
        names = split_names(r[0], len(exprs))
        inv = clean(r[5])
        if len(fams) > 1 and len(fams) == len(exprs) == len(frames):          # "2D / 3DH" row: pair by position
            plan = [(fams[k], frames[k], names[k], exprs[k]) for k in range(len(exprs))]
        elif len(frames) == len(exprs) and len(frames) > 1:
            plan = [(fams[0], frames[k], names[k], exprs[k]) for k in range(len(exprs))]
        else:
            plan = [(fm, fr, names[k], exprs[k]) for fm in fams for fr in frames for k in range(len(exprs))]
        for fm, fr, nm, ex in plan:
            fm = fm.replace(" ", "")
            src = fam_src.get(fm, "vendor-" + fm)
            bus = 0                                             # AppHomeScreen only binds can0 (CAN-INVENTORY s0)
            if fm == "2D":
                conf = "H" if re.search(r"\bC\b", conf_cell) else "M"; status = ""
            else:
                conf = "L"; status = "other-family"
            ex2 = ex.split(";")[0].strip()
            if not re.fullmatch(r"[uB0-9xa-fA-F()&|<>+\-* ]+", ex2): continue
            k = add_cand(bus, fr, src, conf, nm, status, "AppHomeScreen %s decoder (CAN-DECODE.md)" % fm)
            add_sig(bus, fr, k, nm, ex2, sbits, f, off, unit, inv, prov if fm == "2D" else 1)
    # appendix: signal -> decoder site -> frame id (2D only gives ids), names only
    for m in re.finditer(r"^(signal\w+)\s+sig#\s*\d+.*?fn_00a2fe60\.c:\d+ id=(0x[0-9a-f]+)", md, re.M):
        nm = re.sub(r"^signal_?", "", m.group(1)); i = int(m.group(2), 16)
        if not any(c["bus"] == 0 and c["id"] == i and c["name"] == nm for c in cands):
            add_cand(0, i, "vendor-2D", "M", nm, "", "decoder site in onCAN_data_received2D (name only)")

# ------------------------------------------------------------------ CAN-INVENTORY.md
def load_inventory(md, dbc):
    sec = None
    for line in md.splitlines():
        if line.startswith("## 1."): sec = 0
        elif line.startswith("## 2."): sec = 1
        elif line.startswith("## 3."): sec = None
        if sec is None or not line.startswith("| 0x"): continue
        r = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(r) < 9: continue
        i = int(r[0], 16); vend, odbc, f10, guess, conf = r[4], r[5], r[6], r[7], clean(r[8])[:1]
        for seg in vend.split(";"):
            s = seg.strip()
            tag = "vendor-2D" if re.match(r"\**V2D", s) else "TmsRemoteApp" if re.match(r"\**VTMS", s) else None
            if not tag: continue
            for tok in re.findall(r"`([^`]+)`", s):
                nm = clean(tok.split("=")[0]).strip()
                k = add_cand(sec, i, tag, "H" if tag == "vendor-2D" else "M", nm, "", "CAN-INVENTORY.md")
                if i == 0x136 and "BAT_01" in nm: cands[k]["status"] = "ambiguous"   # inventory: AVM more likely
        # opendbc: the inventory's verdict for this bus
        bad = bool(BAD.search(odbc))
        for d_tag, msgs, decodable in dbc:
            if i not in msgs: continue
            nm = msgs[i]["name"]
            mentioned = re.search(r"\b%s\b" % re.escape(nm), clean(odbc)) is not None
            if odbc.strip() in ("—", "-", ""): status = "unchecked"
            elif mentioned: status = "MISMATCH" if bad else "fits"
            else: status = "unchecked" if not bad else "MISMATCH"
            if d_tag != "hyundai_can" and not mentioned and status == "unchecked": pass
            dup = next((c for c in cands if c["bus"] == sec and c["id"] == i and c["src"].startswith("opendbc:") and c["name"] == nm), None)
            if dup:
                dup["src"] += "+" + d_tag; continue
            k = add_cand(sec, i, "opendbc:" + d_tag, "L" if status != "fits" else "M", nm, status,
                         "INFERRED (Inster not in opendbc)" + ("; inventory: " + clean(odbc)[:90] if odbc.strip() not in ("—", "") else ""))
            if status == "fits" and sec in decodable and not any(c2["status"] == "fits" and c2["name"] == nm and c2["bus"] == sec and c2["id"] == i and c2 is not cands[k] for c2 in cands):
                if any(s["bus"] == sec and s["id"] == i and s["cand"] != k and cands[s["cand"]]["name"] == nm for s in sigs): continue
                for s in msgs[i]["sigs"]:
                    if s["size"] > 32: continue
                    add_sig(sec, i, k, s["name"], dbc_expr(s), s["size"] if s["signed"] else 0, s["factor"], s["offset"], s["unit"], "", 1)
        if f10.strip() not in ("—", "-", ""):
            add_cand(sec, i, "Fidel10", "L", re.sub(r"^F10\s*", "", clean(f10))[:60], "", "Fidel10 docs mention; their Ioniq 5 is a 3D / CAN-FD car, so IDs may differ")
        g = clean(guess)
        if i in VIN_IDS: g = "ASCII identifier part %d (VIN-like; not decoded)" % (i - 0x514)
        add_cand(sec, i, "ours", conf or "L", g[:160], "", "CAN-INVENTORY.md best guess")
        short = re.split(r"(?<=[a-z0-9)])\.\s|: |\. \*|;", g)[0].strip().rstrip(".")
        best[(sec, i)] = dict(label=short[:44], conf=conf or "L")

# ------------------------------------------------------------------ TmsRemoteApp strings
def load_tms(path):
    if not path or not os.path.exists(path): return 0
    data = open(path, "rb").read(); n = 0
    for m in re.finditer(rb"[\x20-\x7e]{6,}", data):
        s = m.group().decode()
        for mm in re.finditer(r"([A-Za-z][A-Za-z0-9_ ]*?)_0x([0-9A-Fa-f]{2,4})\b\]?\s*(.*)", s):
            i = int(mm.group(2), 16)
            if i > 0x7FF: continue
            msg = mm.group(1).strip()
            sn = ", ".join([x for x in re.findall(r"([A-Za-z]\w+)\s*(?:\([^)]*\))?\[[^\]]*%", mm.group(3)) if x not in ("ACC", "IGN", "IGN3")])[:120]
            mm_l = msg.lower()
            bus = 0 if (mm_l.startswith("mcan") or mm_l.startswith("gw_")) else 1 if (mm_l.startswith("ican") or mm_l.startswith("can ")) else -1
            prev = next((c for c in cands if c["id"] == i and c["src"] == "TmsRemoteApp" and c["bus"] in (bus, -1, 0, 1)
                         and (msg.lower().endswith(c["name"].lower()) or c["name"].lower().startswith(msg.lower()))), None)
            if prev:
                if sn and "signals:" not in prev["note"]: prev["note"] = "signals: " + sn
                n += 1; continue
            k = add_cand(bus, i, "TmsRemoteApp", "M", msg + ("_0x%X" % i), "", ("signals: " + sn) if sn else "vendor logging table")
            n += 1
    return n

# ------------------------------------------------------------------ ours
def load_ours(path):
    for line in open(path):
        if not line.strip() or line.startswith("#"): continue
        p = line.rstrip("\n").split("\t")
        if len(p) < 12: continue
        bus, i = int(p[0]), int(p[1], 16)
        k = add_cand(bus, i, "ours", p[9], p[2], "", clean(p[11]))
        add_sig(bus, i, k, p[2], p[3], int(p[4]), float(p[5]), float(p[6]), p[7], "" if p[8] == "-" else p[8], int(p[10]))

def load_labels(path):
    for line in open(path):
        if not line.strip() or line.startswith("#"): continue
        p = line.rstrip("\n").split("\t")
        if len(p) >= 3:
            key = (int(p[0]), int(p[1], 16))
            best.setdefault(key, dict(conf="L"))["label"] = p[2]

def finish():
    keys = sorted({(c["bus"], c["id"]) for c in cands})
    for key in keys:
        cs = [c for c in cands if (c["bus"], c["id"]) == key]
        conflict = any(c["status"] in ("MISMATCH", "ambiguous") for c in cs)
        fams = {c["src"] for c in cs if c["src"].startswith("vendor-")}
        if "vendor-2D" in fams and len(fams) > 1: conflict = True
        if key not in best:
            pick = None
            for want in ("ours", "vendor-2D", "TmsRemoteApp"):
                pick = next((c for c in cs if c["src"] == want), None)
                if pick: break
            if not pick: pick = next((c for c in cs if c["src"].startswith("opendbc") ), cs[0])
            lab = pick["name"] + (" (INFERRED)" if pick["src"].startswith("opendbc") else "")
            best[key] = dict(label=lab[:44], conf="L" if pick["src"] != "ours" else pick["conf"])
        best[key]["conflict"] = 1 if conflict else 0

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--opendbc", default="/tmp/opendbc")
    ap.add_argument("--tms", default=DEF_TMS)
    a = ap.parse_args()
    dbc = []
    for rel, tag, dec in DBCS:
        p = os.path.join(a.opendbc, rel)
        if os.path.exists(p): dbc.append((tag, parse_dbc(p), dec))
        else: print("WARN missing " + p, file=sys.stderr)
    if not dbc: sys.exit("opendbc not found at %s (git clone https://github.com/commaai/opendbc %s)" % (a.opendbc, a.opendbc))
    load_ours(os.path.join(HERE, "candb_ours.tsv"))
    load_decode(open(os.path.join(FEAT, "CAN-DECODE.md")).read())
    load_inventory(open(os.path.join(FEAT, "CAN-INVENTORY.md")).read(), dbc)
    ntms = load_tms(a.tms)
    load_labels(os.path.join(HERE, "candb_labels.tsv"))
    # opendbc names for every other 11-bit ID (any bus), so an ID that is new on the car still gets candidates
    for tag, msgs, _ in dbc:
        for i, m in msgs.items():
            if not any(c["id"] == i and c["src"] == "opendbc:" + tag for c in cands):
                add_cand(-1, i, "opendbc:" + tag, "L", m["name"], "unchecked", "INFERRED (Inster not in opendbc)")
    finish()
    o = sys.stdout
    o.write("/* GENERATED by gen_candb.py - do not edit. Regenerate: python3 -I gen_candb.py > candb_gen.h */\n")
    o.write("/* %d candidates, %d signals, %d best labels, %d TmsRemoteApp strings */\n" % (len(cands), len(sigs), len(best), ntms))
    o.write("static const cand_t CANDS[] = {\n")
    for c in cands:
        o.write("{%d,0x%03X,%s,%s,%s,%s,%s},\n" % (c["bus"], c["id"], cstr(c["src"]), cstr(c["conf"]), cstr(c["name"][:120]), cstr(c["status"]), cstr(c["note"][:140])))
    o.write("};\nstatic const sig_t SIGS[] = {\n")
    for s in sigs:
        o.write("{%d,0x%03X,%d,%s,%s,%d,%.10g,%.10g,%s,%d,%d,%d},\n" % (s["bus"], s["id"], s["cand"], cstr(s["name"][:48]), cstr(s["expr"]), s["sbits"], s["factor"], s["offset"], cstr(s["unit"][:12]), s["inv_eq"], s["inv_gt"], s["prov"]))
    o.write("};\nstatic const best_t BEST[] = {\n")
    for (bus, i), b in sorted(best.items()):
        o.write("{%d,0x%03X,%s,%s,%d},\n" % (bus, i, cstr(b["label"]), cstr(b["conf"]), b["conflict"]))
    o.write("};\n#define NCANDS %d\n#define NSIGS %d\n#define NBEST %d\n" % (len(cands), len(sigs), len(best)))

if __name__ == "__main__":
    main()
