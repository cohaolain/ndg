#!/usr/bin/env python3
"""Check what git would publish from this working folder (the NDG repository).

  python3 -I tooling/public/check_public.py            every tracked + not-ignored file
  python3 -I tooling/public/check_public.py --staged   only the staged files (the pre-commit hook)
  OCR=1 ...                                            also read text in images (slow; off by default)

The text checks always run. Reading text inside images (tesseract) is slow, so it is OPT-IN: pass OCR=1 to enable it.
Fails (exit 1) on: an ELF / archive / compiled file, an unexpected binary type, any file > 5 MB, any value from
tooling/private/ndg-private.conf, any VIN-shaped value, any FORBIDDEN string, and (with OCR=1 and tesseract
installed) any of them readable in an image.
It never changes a file, never touches the network.
"""
import os, re, shutil, subprocess, sys

ROOT = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True).stdout.strip() or "."
PRIV = os.path.join(ROOT, "tooling", "private", "ndg-private.conf")
OK_BIN = (".png", ".jpg", ".jpeg", ".gif", ".ogg")
# personal / unannounced / identifying strings that must never be published (case-sensitive)
FORBIDDEN = ["TARA", "CAMI", "Tóg Amach", "blackdragon", "cohaolain", "@gmail", "InsterNet", "Dublin", "Northwood",
             "Ciarán", "Ciaran", "/home/ciaran", "BEGIN OPENSSH PRIVATE", "BEGIN RSA PRIVATE", "BEGIN EC PRIVATE",
             "ghp_", "github_pat_"]
ALLOW = {"tooling/public/check_public.py"}          # this file lists the strings
# Exact self-links requested for the download instructions. The owner name remains forbidden everywhere else.
SAFE_PUBLIC_LINKS = {
    "README.md": (
        "https://github.com/cohaolain/ndg/actions/workflows/build.yml?query=branch%3Amain",
        "https://github.com/cohaolain/ndg/releases",
    ),
}
# hardware addresses (phones, the car's Wi-Fi/Bluetooth) identify a device: only obvious placeholders may appear
MAC = re.compile(r"\b(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b")
MAC_OK = {
    "02:00:00:00:00:01", "02:00:00:00:00:7F", "02:00:00:00:00:80",
    "AA:BB:CC:DD:EE:FF", "00:00:00:00:00:00", "FF:FF:FF:FF:FF:FF",
    "BE:EF:BE:EF:00:01",
}
# ISO 3779 VIN alphabet excludes I, O and Q. Requiring five digits filters most accidental
# matches in identifiers while catching real VINs in text or OCR-readable screenshots.
VIN = re.compile(r"(?<![A-Z0-9])[A-HJ-NPR-Z0-9]{17}(?![A-Z0-9])", re.I)


def vin_matches(text):
    return [m for m in VIN.finditer(text)
            if sum(c.isdigit() for c in m.group(0)) >= 5 and any(c.isalpha() for c in m.group(0))]


def private_values():
    vals = []
    if os.path.exists(PRIV):
        for line in open(PRIV, encoding="utf-8"):
            m = re.match(r"^([A-Z][A-Z0-9_]*)=(.*)$", line.strip())
            if not m:
                continue
            k, v = m.group(1), m.group(2).strip().strip('"')
            if k == "SSH_PUBKEY":
                vals += [x for x in v.split()[1:2] if len(x) > 20]
            elif k == "HOME_PEERS":
                vals += v.split()
            elif k == "TELEMETRY_MARKERS":
                vals += [x.split(":")[0] for x in v.split() if len(x.split(":")[0]) >= 4]
            elif len(v) >= 6 and re.match(r"^(WIFI\d_(SSID|PSK|IP|GW)|STATIC_IP|STATIC_GW)$", k):
                vals.append(v)
    return vals


def files(staged):
    if staged:
        out = subprocess.run(["git", "diff", "--cached", "--name-only", "--diff-filter=ACMR"], capture_output=True, text=True, cwd=ROOT).stdout
    else:
        out = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard"], capture_output=True, text=True, cwd=ROOT).stdout
    return [f for f in out.split("\n") if f and os.path.isfile(os.path.join(ROOT, f))]


def main():
    staged = "--staged" in sys.argv
    priv = private_values()
    bad, imgs = [], []
    fl = files(staged)
    for rel in fl:
        p = os.path.join(ROOT, rel)
        b = open(p, "rb").read()
        if len(b) > 5 * 1024 * 1024:
            bad.append("too big (%d MB): %s" % (len(b) >> 20, rel))
        if b[:4] == b"\x7fELF" or b[:2] == b"PK" or b[:4] == b"\x1f\x8b\x08\x00":
            bad.append("binary/archive: " + rel); continue
        if b"\0" in b[:8192]:
            if not rel.lower().endswith(OK_BIN):
                bad.append("unexpected binary file: " + rel)
            if rel.lower().endswith((".png", ".jpg", ".jpeg")):
                imgs.append(rel)
            for v in priv:
                if v.encode() in b:
                    bad.append("PRIVATE value in " + rel)
            continue
        if rel in ALLOW:
            continue
        t = b.decode("utf-8", "replace")
        if rel not in ALLOW and vin_matches(t):
            bad.append("VIN-shaped value in " + rel)
        for link in SAFE_PUBLIC_LINKS.get(rel, ()):
            t = t.replace(link, "")
        for m in MAC.finditer(t):
            if m.group(0).upper() not in MAC_OK:
                bad.append("hardware address %s in %s:%d" % (m.group(0)[:8] + "…", rel, t[:m.start()].count("\n") + 1))
        for s in FORBIDDEN + priv:
            if s in t:
                ln = t[:t.index(s)].count("\n") + 1
                bad.append("%r in %s:%d" % (s if s not in priv else s[:3] + "…", rel, ln))
    if imgs and shutil.which("tesseract") and os.environ.get("OCR") == "1" and os.environ.get("NO_OCR") != "1":
        words = [w for w in FORBIDDEN if len(w) >= 4 and w.isprintable()] + [v for v in priv if len(v) >= 4]
        for rel in imgs:
            r = subprocess.run(["tesseract", os.path.join(ROOT, rel), "-", "--psm", "11"], capture_output=True, text=True)
            if vin_matches(r.stdout):
                bad.append("OCR: VIN-shaped value in " + rel)
            for w in words:
                if re.search(r"\b%s\b" % re.escape(w.lower()), r.stdout.lower()):
                    bad.append("OCR: %r readable in %s" % (w if w not in priv else w[:3] + "…", rel))
        print("  OCR checked %d images" % len(imgs))
    print("  checked %d files%s" % (len(fl), " (staged)" if staged else ""))
    for x in bad:
        print("  FAIL " + x)
    if bad:
        print("  NOT clean")
        return 1
    print("  OK   no binaries, no private values, no forbidden strings")
    return 0


if __name__ == "__main__":
    sys.exit(main())
