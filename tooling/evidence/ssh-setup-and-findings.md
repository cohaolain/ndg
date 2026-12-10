# On-car SSH (dropbear) — setup + findings

Working as of. Root SSH into the Inster over WiFi, RAM-only, non-persistent. This documents
the final setup and the full debugging saga (several wrong turns corrected by reading the actual logs).

## Final working setup
- **Our own dropbear** (`bin/dropbear`, v2026.94, static-musl static-pie x86-64), built with ONE source
  patch: `checkpubkeyperms()` → `return DROPBEAR_SUCCESS` (skip the authorized_keys parent-dir perm walk).
  The car has NO clean-parent tmpfs (`/run`, `/dev/shm`, `/var/run` are all group-writable), so stock
  dropbear's StrictModes-equivalent would reject our `-D` key dir. The patch removes that dependency.
- **Invocation** (payload.sh SSH section): `dropbear -D "$W/home/.ssh" -r "$W/hostkey" -p 0.0.0.0:22 -E -P pid`.
  NO `-t` (that's two-factor = "require BOTH pubkey AND password" — we do NOT want it).
- **Key**: ed25519, authorized_keys written to our tmpfs dir; connect with `id_ed25519_ndg`.
- **Connect**: `ssh -i id_ed25519_ndg root@<car-ip>` (<your-access-point> / ESP static) or `<car-ip>`
  (home AP static). SSH rides `wlan0`.
- **Non-persistent**: tmpfs key dir, fresh hostkey per run, `/tmp/passwd` shell edit (see below), firewall
  in custom chains, dropbear killed by the USB-unplug kill-switch; everything reverts on reboot.

## The failures and their REAL causes (each found in the server-side dropbear `-E` log on the USB)
1. **authorized_keys perm check** — `checkpubkeyperms()` rejected the key dir because its parent chain is
   group-writable. FIX: the dropbear source patch above. (Correct.)
2. **RED HERRING — "stale -t / 2FA"**: client showed `SSH_AUTH_PARTIAL`; I guessed a stale two-factor
   dropbear on :22. A LOCAL repro proved our binary + flags do single-factor pubkey fine — so this was
   wrong. (Kept a harmless hardening anyway: kill any stale dropbear + free :22 before starting.)
3. **THE REAL BLOCKER — invalid shell**: server log said `User 'root' has invalid shell, rejected`.
   - `/etc/passwd` is a symlink to **`/tmp/passwd`** (tmpfs, WRITABLE). `/bin/sh` → `/bin/bash`.
   - Root's shell was **`/usr/sbin/nologin`**. And **`/etc/shells` EXISTS** on the live car (absent in the
     firmware image — generated at runtime). When `/etc/shells` exists, dropbear accepts ONLY shells listed
     in it. (First fix attempt set root → `/bin/sh`, which ALSO failed because `/bin/sh` isn't in `/etc/shells`.)
   - FINAL FIX: read `/etc/shells`, set root's shell (in `/tmp/passwd`) to a shell **that is in `/etc/shells`**
     (e.g. `/bin/bash`). Guaranteed to pass dropbear's check. RAM-only (tmpfs), reverts on reboot.
4. **Menu never appeared** — NOT a menu bug: the payload HUNG before reaching the MENU section. Root cause:
   **the car's busybox has NO `timeout` applet**, so the payload's `T` timeout wrapper was a **no-op** —
   nothing was capped, and an un-answered `dbus-send --print-reply` (DBUS-introspection section) blocked the
   whole run forever. FIX: (a) `T` now uses a shell-watchdog fallback (bg + kill-after-N; verified capping at
   2 s under busybox); (b) every `dbus-send --print-reply` got `--reply-timeout` (dbus's own cap).

## Key environment facts (reuse these)
- `/etc/passwd` → `/tmp/passwd` (tmpfs, writable); `/etc/shells` present at runtime; `/bin/sh` → `/bin/bash`.
- busybox has **no `timeout`** → never rely on an external `timeout`; use the shell watchdog or per-tool caps.
- The car does NOT run dropbear/sshd by default — any dropbear on :22 is ours (safe to kill stale ones).
- USB mount on car: `/media/usb/1/<UUID>/` (e.g. `/media/usb/1/EBD4-FA7A/`); payload logs to `NET_*/session.log`.

See also memory: dropbear-ssh-stale-2fa (updated), inster-access-and-flash-map.
