#!/usr/bin/env python3
"""NDG build tool (host side; never touches the car or the stick by itself).

  ndgbuild.py assemble BUILD DEST     one build, laid out like the USB stick root, into DEST (checked)
  ndgbuild.py zips [OUTDIR]           BOTH builds -> OUTDIR/<zip>-<ver>.zip (default tooling/builds/out)
  ndgbuild.py table                   print the module x build table (markdown)
  ndgbuild.py support-table           print the feature x build x car-class support table (markdown, top-level README)
  ndgbuild.py readme                  regenerate the table section of tooling/builds/README.md
  ndgbuild.py list                    build ids

Inputs: tooling/modules/MODULES.conf (modules) + tooling/builds/builds.conf (builds). Formats: see their headers.
tooling/private/ is never copied; it is read only to know which strings must not appear in any archive.
Exit status 0 = every check passed.
"""
import hashlib, json, os, re, shutil, subprocess, sys, tempfile, time, zipfile

T = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))          # tooling/
REG = os.path.join(T, "modules", "MODULES.conf")
BCONF = os.path.join(T, "builds", "builds.conf")
PRIV = os.path.join(T, "private", "ndg-private.conf")
GROUPS = ["DRIVE", "PHONE", "TWEAKS", "DATA", "TOOLS", "NDG"]
MARK = re.compile(r'^\s*(?:#|//) (>>>|<<<) mod:([a-z0-9-]+)\s*$')
TEXT_EXT = (".sh", ".qml", ".js", ".txt", ".md", ".conf", ".json")
TIERS = ("ok", "exp", "try", "theory", "no")
TIER_TXT = {"ok": "✅ tested", "exp": "🟢 expected", "try": "🟡 untested (opt-in)", "theory": "🧪 theory (2 opt-ins)", "no": "🔒 locked (3D CAN)"}


def parse_blocks(path, kind):
    out, cur = [], None
    for ln, raw in enumerate(open(path, encoding="utf-8"), 1):
        line = raw.rstrip("\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        m = re.match(r'^\[%s ([a-z0-9-]+)\]$' % kind, line.strip())
        if m:
            cur = {"id": m.group(1), "_multi": {}}
            out.append(cur)
            continue
        m = re.match(r'^([a-z_]+)\s*=\s*(.*)$', line)
        if not m or cur is None:
            sys.exit("%s:%d: cannot parse: %s" % (path, ln, line))
        k, v = m.group(1), m.group(2).strip()
        cur["_multi"].setdefault(k, []).append(v)
        cur[k] = v
    return out


def load():
    builds = parse_blocks(BCONF, "build")
    mods = parse_blocks(REG, "module")
    for m in mods:
        m["name"] = m["id"]
        mm = m["_multi"]
        m["builds_l"] = [] if m.get("builds", "-") == "-" else m["builds"].split()
        m["needs_l"] = [] if m.get("needs", "-") == "-" else m["needs"].split()
        m["files_l"] = []
        for v in mm.get("files", []):
            for tok in v.split():
                if tok == "-":
                    continue
                src, dst = tok.split("@")
                m["files_l"].append((src, dst))
        m["pages_l"] = []
        for v in mm.get("page", []):
            f = [x.strip() for x in v.split("|")]
            g, o, t, p = f[:4]
            e = {"g": g, "o": int(o), "t": t, "p": p, "m": m["name"]}
            if len(f) > 4 and f[4] == "tech":
                e["x"] = 1          # technical page: CAN ids / sources always shown (UI_SHOW_CAN_IDS does not apply)
            m["pages_l"].append(e)
        m["cards_l"] = []
        for v in mm.get("card", []):
            s, o, p = [x.strip() for x in v.split("|")]
            m["cards_l"].append({"s": s, "o": int(o), "p": p, "m": m["name"]})
        m["keys_l"] = []
        for v in mm.get("key", []):
            n, d, ch, c = [x.strip() for x in v.split("|", 3)]
            m["keys_l"].append({"k": n, "d": d, "ch": ch, "c": c})
        m["forbid_l"] = [x.strip() for x in m.get("forbid", "").split(";") if x.strip()]
        m["debug"] = m.get("debug", "0").strip() == "1"
        m["untested"] = m.get("untested", "0").strip() == "1"
        sp = [x.strip() for x in m.get("support", "try | try | try | not rated yet").split("|", 3)]
        if len(sp) != 4 or any(t not in TIERS for t in sp[:3]):
            sys.exit("MODULES.conf [module %s]: support = INSTER | NEWGUI | ECO3 | note, tiers %s" % (m["name"], "/".join(TIERS)))
        m["support_l"] = sp
    return builds, mods


def keydefault(key, b):
    d = key["d"]
    if "=" not in d:
        return d
    for part in d.split():
        bb, v = part.split("=")
        if bb == b:
            return v
    sys.exit("key %s has no default for build %s" % (key["k"], b))


def strip_modules(text, keep, fname):
    """Delete '>>> mod:X' blocks of modules not in keep; drop all marker lines. Nested blocks are fine."""
    out, stack = [], []
    for i, line in enumerate(text.split("\n"), 1):
        m = MARK.match(line)
        if m:
            if m.group(1) == ">>>":
                stack.append(m.group(2))
            else:
                if not stack or stack[-1] != m.group(2):
                    raise SystemExit("%s:%d: unbalanced '<<< mod:%s'" % (fname, i, m.group(2)))
                stack.pop()
            continue
        if all(s in keep for s in stack):
            out.append(line)
    if stack:
        raise SystemExit("%s: unclosed '>>> mod:%s'" % (fname, stack[-1]))
    return "\n".join(out)



GITVER_FILE = os.path.join(T, "builds", "git-version.txt")   # export-subst (.gitattributes): `git archive` fills it in


def git_version():
    """Release string: the newest v* tag + commits since + short hash, -dirty when tooling/ has uncommitted changes.
    e.g. v2026.12.18 (tagged) / v2026.12.18-3-gabc1234 / v2026.12.18-3-gabc1234-dirty. No tag yet: g<hash>.
    Outside a checkout (`git archive`, e.g. a CI or container builder) git-version.txt carries the same string; else ""."""
    top = os.path.dirname(T)
    def g(*a):
        try:
            r = subprocess.run(["git", "-C", top] + list(a), capture_output=True, text=True, timeout=20)
            return r.stdout.strip() if r.returncode == 0 else ""
        except (OSError, subprocess.SubprocessError):
            return ""
    if g("rev-parse", "--is-inside-work-tree") == "true" and os.path.isdir(os.path.join(top, ".git")):
        d = g("describe", "--tags", "--match", "v[0-9]*", "--abbrev=7") or ("g" + g("rev-parse", "--short=7", "HEAD"))
        if d == "g":
            return ""
        if g("status", "--porcelain", "--untracked-files=normal", "--", "tooling"):
            d += "-dirty"
        return d
    try:
        v = open(GITVER_FILE).read().split()
    except OSError:
        return ""
    if not v or "$Format" in v[0]:
        return os.environ.get("NDG_GIT_VERSION", "")
    return v[0] if v[0] else ("g" + v[1] if len(v) > 1 else "")


def md5(b):
    return hashlib.md5(b).hexdigest()


def private_strings():
    pats, bpats = [], []
    if not os.path.exists(PRIV):
        return pats, bpats
    for line in open(PRIV, encoding="utf-8"):
        m = re.match(r'^([A-Z][A-Z0-9_]*)=(.*)$', line.rstrip("\n"))
        if not m:
            continue
        v = m.group(2).replace('"', "").strip()
        if not re.match(r'^(WIFI\d_(SSID|PSK|IP|GW)|HOME_PEERS|STATIC_IP|STATIC_GW|SSH_PUBKEY)$', m.group(1)):
            continue
        if m.group(1) == "HOME_PEERS":
            pats += v.split()
            continue
        if m.group(1) == "SSH_PUBKEY":
            parts = v.split()
            if len(parts) > 1 and len(parts[1]) > 20:
                pats.append(parts[1])
            continue
        if len(v) >= 6:
            pats.append(v)
    bpats = list(pats)                       # binaries: private values only (busybox has a generic 192.168.0.x default)
    return pats, bpats


def readme_text(b, bc, mods, inc, ver):
    name = bc["name"]
    L = []
    L.append("%s  (build %s, version %s)" % (name, b["name"], ver))
    L.append("=" * len(L[0]))
    L.append(bc.get("about", ""))
    L.append("")
    L.append("WHAT YOU NEED")
    L.append("  A Gen5W head unit on software 260128 and a way to run payload.sh at start-up (tested: a Hyundai Inster with SINON).")
    L.append("  Tested on the Inster only. On another car, untested features are shown behind a warning and run only after")
    L.append("  \"Try it anyway\"; CAN-transmit features are the Inster's and refused elsewhere (ndg-support.conf has the list).")
    L.append("")
    L.append("INSTALL")
    L.append("  Copy everything in this folder to the root of an EMPTY FAT32 USB stick. Plug it in with the car on (best: before")
    L.append("  starting the car). Open Settings and tap the green \"NDG\" tile (top right).")
    L.append("")
    L.append("WHAT RUNS WHEN THE STICK IS PLUGGED IN")
    for m in mods:
        if m["name"] in inc and m.get("auto", "-") != "-":
            L.append("  - %s: %s" % (m["desc"], m["auto"]))
    L.append("")
    pages = sorted([p for m in mods if m["name"] in inc for p in m["pages_l"]], key=lambda p: (GROUPS.index(p["g"]), p["o"]))
    L.append("HUB PAGES: " + ", ".join(p["t"] for p in pages))
    L.append("")
    L.append("SETTINGS")
    L.append("  Saved on this stick in ndg-settings.conf (created from ndg-settings.default.conf on first plug); the hub edits it.")
    L.append("")
    L.append("HOW TO REMOVE")
    L.append("  Unplug the stick, or switch the car off and on: everything lives in the head unit's RAM, nothing is written to")
    L.append("  the car. Start the car without the stick = factory behaviour.")
    if "sinon-entry" in inc:
        L.append("  One exception, only if you use it: Tweaks > System \"hide the SINON row\" edits the car's Software")
        L.append("  Information screen and stays after a restart (the original is saved on this stick); \"restore\" puts it back.")
    L.append("")
    L.append("WHAT THE STICK WRITES")
    L.append("  logs/<time>/  one folder per start (session.log = what it did, runner.log = hub buttons, one sub-folder per")
    L.append("  button run); recordings/can/<time>/ and recordings/screen/<time>/ (developer tools); ndg-settings.conf;")
    L.append("  .ndg_aa_psk = the wireless Android Auto hotspot password (random, made on first use; the phone gets it over")
    L.append("  Bluetooth).")
    L.append("")
    L.append("Use at your own risk: you are modifying your own car's infotainment unit.")
    return "\n".join(L) + "\n"


def assemble(bid, dest, quiet=False):
    builds, mods = load()
    bc = next((x for x in builds if x["id"] == bid), None)
    if not bc:
        sys.exit("unknown build %s (builds.conf: %s)" % (bid, ", ".join(x["id"] for x in builds)))
    say = (lambda *a: None) if quiet else (lambda *a: print(*a))
    fail = []
    inc = [m["name"] for m in mods if bid in m["builds_l"]]
    incs = set(inc)
    for m in mods:
        if m["name"] in incs:
            for n in m["needs_l"]:
                if n not in incs:
                    fail.append("module %s needs %s, which is not in build %s" % (m["name"], n, bid))
    os.makedirs(dest, exist_ok=True)
    # ---- 1. clean: every file any module (or an older deploy) puts on the stick; results/settings/private stay ----
    # modules/ is NDG's own: replaced whole. payloads/ is the USER's: only what older NDG builds put there goes
    # (numbered scripts, _helpers, the widget panel), and an older layout's payloads/user/* moves up into payloads/.
    for own in ("modules", "launchers"):
        if os.path.isdir(os.path.join(dest, own)):
            shutil.rmtree(os.path.join(dest, own))
    pd = os.path.join(dest, "payloads")
    if os.path.isdir(pd):
        for f in os.listdir(pd):
            p = os.path.join(pd, f)
            if os.path.isfile(p) and (re.match(r"^[0-9]{2}-.+\.sh$", f) or re.match(r"^_.+\.sh$", f) or f == "roll_our_own_aw_panel.qml"):
                os.remove(p)
        ud = os.path.join(pd, "user")
        if os.path.isdir(ud):
            for f in os.listdir(ud):
                if not os.path.exists(os.path.join(pd, f)):
                    shutil.move(os.path.join(ud, f), os.path.join(pd, f))
            if not os.listdir(ud):
                os.rmdir(ud)
    for sub in ("homescreen-pages", "bin"):
        d = os.path.join(dest, sub)
        if os.path.isdir(d):
            for f in os.listdir(d):
                p = os.path.join(d, f)
                if os.path.isfile(p) and (sub != "bin" or any(os.path.basename(s) == f for mm in mods for s, _ in mm["files_l"])):
                    os.remove(p)
    for f in ("payload.sh", "run_stuff.sh", "ndg_runner.sh", "ndg-build.conf", "ndg-settings.default.conf", "ndg-support.conf", "README.txt",
              "ndg_runner_menu.qml", "ndg_power_panel.qml", "aa_wireless.sh", "USAGE.md", "MANIFEST.md", "DEV-GUIDE.md"):
        p = os.path.join(dest, f)
        if os.path.isfile(p):
            os.remove(p)
    # ---- 2. copy (text files: module blocks of other modules stripped) ----
    written = {}
    for m in mods:
        if m["name"] not in incs:
            continue
        for src, dst in m["files_l"]:
            sp = os.path.join(T, src)
            if not os.path.isfile(sp):
                fail.append("%s: missing %s" % (m["name"], src))
                continue
            dd = os.path.join(dest, dst)
            os.makedirs(dd, exist_ok=True)
            out = os.path.join(dd, os.path.basename(src))
            data = open(sp, "rb").read()
            if src.endswith(TEXT_EXT) and not src.startswith("bin/"):
                data = strip_modules(data.decode("utf-8"), incs, src).encode("utf-8")
            if src == "payload.sh":
                data = data.replace(b"\nNDG_BUILD_DEFAULT=full\n", ("\nNDG_BUILD_DEFAULT=%s\n" % bid).encode())
            open(out, "wb").write(data)
            if os.access(sp, os.X_OK):
                os.chmod(out, 0o755)
            written[os.path.relpath(out, dest)] = md5(data)
    # ---- 3. generated files ----
    built = time.strftime("%Y%m%d-%H%M")
    gv = git_version()
    ver = gv or built          # the release string: tag / commits / hash / -dirty (date only when git can't tell)
    feats = " ".join(inc)
    gen = {}
    gen["ndg-build.conf"] = ("# written by tooling/builds/ndgbuild.py - which build this stick carries (payload.sh parses it, never executes it)\n"
                             "NDG_BUILD=%s\nNDG_NAME=%s\nNDG_VER=%s\nNDG_BUILT=%s\nNDG_DEBUG=%s\nNDG_FEATURES=%s\nNDG_DEBUG_MODULES=%s\nNDG_UNTESTED_MODULES=%s\n" % (bid, bc["name"], ver, built, bc.get("debug_labels", "0"), feats,
                             " ".join(m["name"] for m in mods if m["name"] in incs and m["debug"]),
                             " ".join(m["name"] for m in mods if m["name"] in incs and m["untested"])))
    sl = ["# NDG settings (on the USB stick; read at every plug; the hub edits them). Effects are RAM-only.",
          "# KEY=digits per line, never executed. [choices] = values the hub offers. Generated from MODULES.conf for this build."]
    for m in mods:
        if m["name"] in incs:
            for k in m["keys_l"]:
                v = keydefault(k, bid)
                ch = (" [%s]" % k["ch"]) if k["ch"] != "-" else ""
                sl.append("%-20s #%s %s" % ("%s=%s" % (k["k"], v), ch, k["c"]))
    gen["ndg-settings.default.conf"] = "\n".join(sl) + "\n"
    su = ["# NDG support tiers per car class (generated from MODULES.conf; read by modules/core/_support.sh, never executed).",
          "# MODULE|INSTER|NEWGUI|ECO3|note   tiers: ok tested, exp expected, try untested (opt-in), no locked (Inster only)"]
    for m in mods:
        if m["name"] in incs:
            su.append("|".join([m["name"]] + m["support_l"][:3] + [m["support_l"][3].replace("|", "/")]))
    gen["ndg-support.conf"] = "\n".join(su) + "\n"
    pages = sorted([p for m in mods if m["name"] in incs for p in m["pages_l"]], key=lambda p: (GROUPS.index(p["g"]), p["o"]))
    cards = sorted([c for m in mods if m["name"] in incs for c in m["cards_l"]], key=lambda c: (c["s"], c["o"]))
    gen["homescreen-pages/ndg_nav.json"] = json.dumps({"pages": pages, "cards": cards}, separators=(",", ":")) + "\n"
    gen["README.txt"] = readme_text({"name": bid}, bc, mods, incs, ver)
    gen["payloads/README.txt"] = ("Your own scripts go here: payloads/<name>.sh (plain /bin/sh, run as root from a RAM copy).\n"
                                 "They appear on the hub's Payloads page; \"# MENU-TITLE: ...\" and \"# MENU-DESC: ...\" lines name them.\n"
                                 "NDG's own scripts live in modules/<module>/; a deploy never touches anything else in this folder.\n")
    # ndg-files.lst below: every non-empty file of this build, for payload.sh's check that the stick holds a complete copy
    for rel, txt in gen.items():
        p = os.path.join(dest, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, "w", encoding="utf-8").write(txt)
        written[rel] = md5(txt.encode("utf-8"))
    lst = "".join(r + "\n" for r in sorted(written) if os.path.getsize(os.path.join(dest, r)) > 0 and r == r.strip() and " " not in r)
    open(os.path.join(dest, "ndg-files.lst"), "w", encoding="utf-8").write(lst)
    written["ndg-files.lst"] = md5(lst.encode("utf-8"))
    for p in pages + cards:
        if "homescreen-pages/" + p["p"] not in written:
            fail.append("page/card %s (module %s) is not in that module's files" % (p["p"], p["m"]))
    # ---- 4. verify ----
    for rel, h in written.items():
        if md5(open(os.path.join(dest, rel), "rb").read()) != h:
            fail.append("md5 mismatch " + rel)
    for rel in written:
        if rel.endswith(".sh"):
            for sh in ("sh", "busybox sh"):
                r = subprocess.run(sh.split() + ["-n", os.path.join(dest, rel)], capture_output=True)
                if r.returncode:
                    fail.append("%s -n %s: %s" % (sh, rel, r.stderr.decode()[:200]))
    # awk lint: the car's busybox awk (1.23.2) reads NAME ( as a call to function NAME (tooling/builds/check_awk.py)
    shs = [os.path.join(dest, r) for r in written if r.endswith(".sh")]
    if shs:
        r = subprocess.run([sys.executable, "-I", os.path.join(T, "builds", "check_awk.py")] + shs, capture_output=True, text=True)
        for ln in r.stdout.splitlines():
            fail.append(ln.replace(dest + os.sep, ""))
    # QML lint (Qt 5.4 rejects these at load time: the page then fails to load on the car)
    for rel in written:
        if rel.endswith(".qml"):
            for i, ln in enumerate(open(os.path.join(dest, rel), encoding="utf-8").read().split("\n"), 1):
                code = ln.split("//")[0]
                if re.search(r'\bfunction\s+[A-Z]\w*\s*\(', code):
                    fail.append("%s:%d: function name starts with an upper-case letter (Qt: 'Method names cannot begin with an upper case letter')" % (rel, i))
                if re.search(r'\bproperty\s+[\w<>.]+\s+[A-Z]\w*\s*[:\n]', code + "\n"):
                    fail.append("%s:%d: property name starts with an upper-case letter" % (rel, i))
                if re.search(r'\bproperty\s+[\w<>.]+\s+top\b', code):
                    fail.append("%s:%d: declares 'top' (Item.top is FINAL on Qt 5.4)" % (rel, i))
                if re.search(r'\bsignal\s+[A-Z]', code):
                    fail.append("%s:%d: signal name starts with an upper-case letter" % (rel, i))
    if "android-auto" in incs:
        if not re.search(r'^IP=10\.10\.0\.1; W0=wlan0$', open(os.path.join(dest, "modules/android-auto/wireless.sh")).read(), re.M):
            fail.append("wireless AA script lost its IP/W0 line")
    if "can-rx" in incs:
        r = subprocess.run([os.path.join(T, "bin/ndg_canrx"), "--dump-db"], capture_output=True)
        if not r.stdout[:40].count(b"NCANDS"):
            fail.append("bin/ndg_canrx has no CAN DB (modules/can-rx/build_ndg_canrx.sh)")
    if "can-tx" in incs:
        h = hashlib.sha256(open(os.path.join(T, "bin/CANService"), "rb").read()).hexdigest()
        if ("EXP_CANSERVICE=" + h) not in open(os.path.join(dest, "modules/aa-cluster-tbt/_cantx.sh")).read():
            fail.append("aa-cluster-tbt/_cantx.sh EXP_CANSERVICE != bin/CANService (modules/can-tx/build_cantx.sh)")
    if "precond" in incs:
        h = hashlib.sha256(open(os.path.join(T, "bin/CANService"), "rb").read()).hexdigest()
        if ("EXP_CANSERVICE=" + h) not in open(os.path.join(dest, "modules/precond/_precond.sh")).read():
            fail.append("precond/_precond.sh EXP_CANSERVICE != bin/CANService (modules/can-tx/build_cantx.sh)")
    # ---- 5. scans: traces of every module NOT in this build, and personal data in any build ----
    excl = [m for m in mods if m["name"] not in incs]
    forb = {}
    for m in excl:
        for s, _ in m["files_l"]:
            b = os.path.basename(s)
            forb[os.path.splitext(b)[0] if b.endswith((".sh", ".qml")) else b] = m["name"]
        for k in m["keys_l"]:
            forb[k["k"]] = m["name"]
        for s in m["forbid_l"]:
            forb[s] = m["name"]
    for x in [x.strip() for x in bc.get("forbid", "").split(";") if x.strip()]:
        forb[x] = "build " + bid
    privt, privb = private_strings()
    # (one build) the private values are always checked; generic hotspot subnets (192.168.43.x) are allowed
    docs = set(os.path.basename(s) for m in mods if m["name"] == "devdocs" for s, _ in m["files_l"])
    hits = []
    for root, dirs, files in os.walk(dest):
        rr = os.path.relpath(root, dest)
        if rr.split(os.sep)[0].startswith(("NET_", "RESULT_", "logs", "recordings")) or rr.split(os.sep)[0] == "NDG-release":
            continue
        for f in files:
            rel = os.path.normpath(os.path.join(rr, f))
            if rel in ("ndg-settings.conf", "ndg-private.conf", ".ndg_aa_psk"):
                continue
            # : the real stick also carries the multi-GB SINON/firmware update files (S5W_*.zip/.enc) in its root;
            # reading them made deploy-to-stick OOM-kill (rc 137). NDG ships nothing near this size (largest binary ~1.2 MB).
            if os.path.getsize(os.path.join(root, f)) > 32 * 1024 * 1024:
                continue
            data = open(os.path.join(root, f), "rb").read()
            isbin = rel.startswith("bin" + os.sep)
            if not isbin and f not in docs:      # developer docs (full only) may describe other/retired modules
                txt = data.decode("utf-8", "replace")
                for s, mn in forb.items():
                    if s in txt:
                        ln = txt[:txt.index(s)].count("\n") + 1
                        hits.append("trace of %-14s %-28s %s:%d" % (mn, repr(s), rel, ln))
            for s in (privb if isbin else privt):
                if s.encode() in data:
                    hits.append("PERSONAL %r in %s" % (s if not isbin else s[:4] + "…", rel))
    # ndg-private.conf may sit on the owner's own stick (never in a zip: zips are assembled into an empty temp dir)
    # builds.conf `traces = warn`: a minimal build keeps names of excluded modules in shared comments/labels; report them,
    # don't fail. Personal data always fails. (gschuurman 72da4af)
    warn = [h for h in hits if h.startswith("trace of")] if bc.get("traces", "fail") == "warn" else []
    fail += [h for h in hits if h not in warn]
    if warn:
        say("  WARN %d trace(s) of excluded modules (traces = warn for this build; first 5):" % len(warn))
        for w in warn[:5]:
            say("       " + w)
    # ---- 6. registry coverage ----
    known = set(s for m in mods for s, _ in m["files_l"])
    for d, pat in (("modules", re.compile(r'^modules/[^/]+/([0-9]+-.*\.sh|_.*\.sh|Ndg.*\.(qml|js)|hs_tile_inject\.qml|.*\.qml)$')), ("bin", None)):
        base = os.path.join(T, d)
        for root, dirs, files in os.walk(base):
            dirs[:] = [x for x in dirs if x not in ("attic", "img", "native", "other-cars", "test", "__pycache__")]
            for f in files:
                rel = os.path.relpath(os.path.join(root, f), T)
                if (pat is None or pat.match(rel)) and rel not in known:
                    say("  note: not in MODULES.conf (never shipped): " + rel)
    nsh = sum(1 for r in written if r.startswith("modules/") and r.endswith(".sh"))
    nq = sum(1 for r in written if r.endswith(".qml"))
    nb = sum(1 for r in written if r.startswith("bin/"))
    say("  build=%s name=%r ver=%s built=%s debug_labels=%s" % (bid, bc["name"], ver, built, bc.get("debug_labels", "0")))
    say("  modules: " + feats)
    say("  files: %d scripts, %d QML, %d binaries, %d total; scanned for %d trace strings of %d excluded modules + %d private strings"
        % (nsh, nq, nb, len(written), len(forb), len(excl), len(privt)))
    for f in fail:
        say("  FAIL " + f)
    if not fail:
        say("  OK   all checks (syntax, md5, needs, %s, personal data)" % ("traces as warnings" if warn else "traces"))
    return not fail, ver, bc


def zips(outdir):
    builds, mods = load()
    os.makedirs(outdir, exist_ok=True)
    ok = True
    for b in builds:
        tmp = tempfile.mkdtemp(prefix="ndgzip.")
        print("== %s ==" % b["id"])
        good, ver, bc = assemble(b["id"], tmp)
        if not good:
            ok = False
            print("  NOT zipped (checks failed)")
            shutil.rmtree(tmp)
            continue
        zp = os.path.join(outdir, "%s-%s.zip" % (bc["zip"], ver))
        with zipfile.ZipFile(zp, "w", zipfile.ZIP_DEFLATED) as z:
            for root, dirs, files in os.walk(tmp):
                for f in sorted(files):
                    p = os.path.join(root, f)
                    z.write(p, os.path.relpath(p, tmp))
        shutil.rmtree(tmp)
        old = sorted(x for x in os.listdir(outdir) if re.match(re.escape(bc["zip"]) + r'-\d{8}-\d{4}\.zip$', x))
        for x in old[:-2]:
            os.remove(os.path.join(outdir, x))          # keep the two newest of each build
        print("  zip: %s (%.1f MB)" % (zp, os.path.getsize(zp) / 1e6))
    return ok


def table():
    builds, mods = load()
    bids = [b["id"] for b in builds]
    L = ["| Module | What | " + " | ".join("%s (`%s`)" % (b["name"], b["id"]) for b in builds) + " | Needs | Auto-run at plug | Settings (default per build · hub choices) | Pages / cards |",
         "|---|---|" + "|".join(":-:" for _ in builds) + "|---|---|---|---|"]
    for m in mods:
        if not m["builds_l"] and m["name"] != "carplay":
            continue
        keys = "<br>".join("`%s`=%s%s" % (k["k"], k["d"].replace(" ", ", "), (" · " + k["ch"]) if k["ch"] != "-" else "") for k in m["keys_l"]) or "–"
        pc = ", ".join("%s › %s" % (p["g"].title(), p["t"]) for p in m["pages_l"]) + (", " if m["pages_l"] and m["cards_l"] else "") + \
             ", ".join("card %s in %s" % (c["p"][:-4], c["s"]) for c in m["cards_l"])
        L.append("| `%s` | %s | %s | %s | %s | %s | %s |" % (m["name"], m["desc"], " | ".join("✓" if b in m["builds_l"] else "–" for b in bids),
                 ", ".join(m["needs_l"]) or "–", m.get("auto", "-") if m.get("auto", "-") != "-" else "–", keys, pc or "–"))
    return "\n".join(L)


def support_table(bid=None):
    """Markdown: what each module does, which build has it, and how it is rated per car class."""
    builds, mods = load()
    bids = [b["id"] for b in builds]
    L = ["| Feature | What it does | Status on the Inster | Developer tool | Inster | Kona / Niro / Soul / Ioniq Electric (NEW GUI) | Ioniq 5 / Ioniq 6 / EV6 (ECO 3.0) | On an untested car |",
         "|---|---|---|:-:|:-:|:-:|:-:|---|"]
    for m in mods:
        if not m["builds_l"]:
            continue
        sp = m["support_l"]
        L.append("| `%s` | %s | %s | %s | %s | %s |" % (m["name"], m["desc"], m.get("status", "–"), "🔧 Debug" if m["debug"] else ("🧪 Untested" if m["untested"] else ""),
                 " | ".join(TIER_TXT[t] for t in sp[:3]), sp[3]))
    return "\n".join(L)


def readme():
    rp = os.path.join(os.path.dirname(T), "README.md")          # the repository's front page: the support table
    if os.path.exists(rp):
        s = open(rp, encoding="utf-8").read()
        a, b = "<!-- SUPPORT_TABLE:BEGIN -->", "<!-- SUPPORT_TABLE:END -->"
        if a in s and b in s:
            i, j = s.index(a), s.index(b)
            open(rp, "w", encoding="utf-8").write(s[:i + len(a)] + "\n" + support_table() + "\n" + s[j:])
            print("support table regenerated in " + rp)
    p = os.path.join(T, "builds", "README.md")
    s = open(p, encoding="utf-8").read()
    a, b = "<!-- TABLE:BEGIN (generated by builds/ndgbuild.py readme; do not edit) -->", "<!-- TABLE:END -->"
    i, j = s.index(a), s.index(b)
    s = s[:i + len(a)] + "\n" + table() + "\n" + s[j:]
    open(p, "w", encoding="utf-8").write(s)
    print("table regenerated in " + p)


if __name__ == "__main__":
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__)
    if a[0] == "assemble" and len(a) == 3:
        sys.exit(0 if assemble(a[1], a[2])[0] else 1)
    if a[0] == "zips":
        sys.exit(0 if zips(a[1] if len(a) > 1 else os.path.join(T, "builds", "out")) else 1)
    if a[0] == "support-table":
        print(support_table()); sys.exit(0)
    if a[0] == "table":
        print(table()); sys.exit(0)
    if a[0] == "readme":
        readme(); sys.exit(0)
    if a[0] == "list":
        print(" ".join(b["id"] for b in load()[0])); sys.exit(0)
    sys.exit(__doc__)
