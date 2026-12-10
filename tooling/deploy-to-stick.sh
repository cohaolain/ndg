#!/bin/bash
# Host-side: put one NDG build on the USB stick (or into a directory), verify it, and refresh BOTH archives.
#   ./deploy-to-stick.sh                      full build -> the stick (mounted via the passwordless `stick` wrapper)
#   BUILD=release ./deploy-to-stick.sh        release build -> the stick
#   ./deploy-to-stick.sh --to DIR             dry run: assemble into DIR, no mount, no sudo (also MNT=DIR)
#   ./deploy-to-stick.sh --both [ACTIVE=release]   full in the root + release in NDG-release/ (switch in the hub:
#                                             NDG Settings › Build; ACTIVE= sets <stick>/ndg-switch.conf now)
#   NOZIP=1 ...                               skip refreshing builds/out/*.zip
# What goes where: tooling/modules/MODULES.conf; build names/flags: tooling/builds/builds.conf; the work is done by
# tooling/builds/ndgbuild.py. Stick results (logs/, recordings/, older NET_*, RESULT_*), ndg-settings.conf, .ndg_aa_psk, payloads/ (your own scripts) and
# ndg-private.conf on the stick are never touched. tooling/private/ is never copied (put ndg-private.conf on the maintainer's
# stick by hand).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BUILD="${BUILD:-ndg}"; TO="${MNT:-}"; USE_STICK=1; BOTH=0
while [ $# -gt 0 ]; do case "$1" in
  --to) TO="$2"; shift 2;; --build) BUILD="$2"; shift 2;; --both) BOTH=1; shift;; -h|--help) sed -n '2,13p' "$0"; exit 0;;
  *) echo "unknown option $1"; exit 2;; esac; done
[ -n "$TO" ] && [ "$TO" != /mnt/stick ] && USE_STICK=0
if [ "$USE_STICK" = 1 ]; then
  TO=/mnt/stick
  echo "== mounting stick =="; sudo /usr/local/sbin/stick mount 2>&1 | tail -1
  grep -q " $TO " /proc/mounts || { echo "ERROR: stick not mounted at $TO - plug the INSTER USB into the server first."; exit 1; }
else mkdir -p "$TO" || exit 1; echo "== dry run into $TO (no stick) =="; fi

echo "== assembling build '$BUILD' =="
python3 "$HERE/builds/ndgbuild.py" assemble "$BUILD" "$TO" | grep -v '^  note:'; rc=${PIPESTATUS[0]}
mkdir -p "$TO/payloads"
# single-build deploy: the build just put in the root must be the one that runs. A leftover ndg-switch.conf would hand the
# next plug to an older NDG-<id>/ folder (on-car: the stale NDG-release/ ran instead). Kept, renamed, not deleted.
if [ "$BOTH" != 1 ] && [ -f "$TO/ndg-switch.conf" ]; then
  mv -f "$TO/ndg-switch.conf" "$TO/ndg-switch.conf.off" && echo "  ndg-switch.conf set aside (-> ndg-switch.conf.off): the root build '$BUILD' runs at the next plug"
fi
if [ "$BOTH" = 1 ]; then
  echo "== assembling build 'release' into NDG-release/ =="
  python3 "$HERE/builds/ndgbuild.py" assemble release "$TO/NDG-release" | grep -v '^  note:'; r2=${PIPESTATUS[0]}; [ $r2 = 0 ] || rc=$r2
  mkdir -p "$TO/NDG-release/payloads"
  if [ -n "${ACTIVE:-}" ]; then printf '# NDG: which build on this stick runs at the next plug (root = %s; others in NDG-<id>/). Written by the hub.\nBUILD=%s\n' "$BUILD" "$ACTIVE" > "$TO/ndg-switch.conf"; fi
  echo "  next plug runs: $(sed -n 's/^BUILD=//p' "$TO/ndg-switch.conf" 2>/dev/null || echo "$BUILD (no ndg-switch.conf)")"
fi
sync
{ [ -f "$TO/ndg-private.conf" ] && echo "  OK   ndg-private.conf present on the target (home Wi-Fi + SSH)" || echo "  NOTE no ndg-private.conf on the target: home Wi-Fi + SSH are skipped (copy tooling/private/ndg-private.conf by hand)"; }   # SSH also needs DEBUG_TOOLS=1 + SSH_AUTO=1
echo "  settings on target: $([ -f "$TO/ndg-settings.conf" ] && echo "ndg-settings.conf kept (user choices)" || echo "none yet (created from the defaults at first plug)")"
if [ "$USE_STICK" = 1 ]; then echo "== unmounting =="; sudo /usr/local/sbin/stick umount 2>&1 | grep -viE 'not mounted'; fi
if [ "${NOZIP:-0}" != 1 ]; then echo "== archives (both builds) =="; python3 "$HERE/builds/ndgbuild.py" zips | grep -E 'zip:|NOT zipped|FAIL|^=='; fi
[ $rc = 0 ] && echo "DEPLOY OK ($BUILD) - $([ "$USE_STICK" = 1 ] && echo "safe to pull" || echo "in $TO")" || echo "DEPLOY had FAILURES"
exit $rc
