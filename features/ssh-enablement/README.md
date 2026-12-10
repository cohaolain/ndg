# SSH enablement — dev shell on the car

**Status: ✅ WORKING ON CAR**. RAM-only, reboot-reversible.

## What
Root dev shell over WiFi via our own patched `dropbear`, brought up by `payload.sh` on each plug.
`ssh -i id_ed25519_ndg root@<car-ip>` (ESP AP) or `…0.251` (home AP).

## How it works (validated by on-car server logs)
1. **Patched dropbear** (`bin/dropbear`, v2026.94 static-musl): `checkpubkeyperms()`→`SUCCESS`, so `-D <keydir>`
   accepts our key despite the car's group-writable parent dirs.
2. **Root shell fix** — the real blocker: dropbear rejected root for "invalid shell". `/etc/passwd`→`/tmp/passwd`
   (tmpfs); root's shell was `/usr/sbin/nologin`; `/etc/shells` exists so dropbear accepts ONLY shells listed in
   it. FIX: set root's shell (in `/tmp/passwd`) to a shell **that is in `/etc/shells`** (e.g. `/bin/bash`). RAM-only.
3. **Hardening**: kill stale dropbear + free :22; NO `-t`; recon logs the state each run.

## Code / refs
`dev/tooling/payload.sh` (SSH section) · `bin/dropbear` ·
`dev/tooling/evidence/ssh-setup-and-findings.md` · memory `dropbear-ssh-stale-2fa`.

## Notes
USB is `noexec` → run `sh file`, not `./file`. (Also surfaced the busybox-no-`timeout` payload hang — fixed, see payload-menu.)
