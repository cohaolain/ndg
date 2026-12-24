#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source_file="$here/wireless.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM

# Use the real default assignment and the real patched S9 decision block.
grep -E '^PJ_WAIT=|^case "\$PJ_WAIT" in' "$source_file" >"$tmp/default.sh"
[ -s "$tmp/default.sh" ] || { echo "could not extract PJ_WAIT default" >&2; exit 1; }
sed -n '/^if \[ "\$PJ_WAIT" -eq 0 \]; then$/,/^esac$/p' \
  "$source_file" >"$tmp/s9.sh"
[ -s "$tmp/s9.sh" ] || { echo "could not extract S9 block" >&2; exit 1; }

cat >"$tmp/mocks.sh" <<'EOF'
D=$TEST_TMP/run
mkdir -p "$D"
OUT=$TEST_TMP/out
mkdir -p "$OUT"
NLOG=$TEST_TMP/native.log
VLOG=$TEST_TMP/vbtd.log
: >"$NLOG"
: >"$VLOG"
STOPF=$TEST_TMP/stop
L=$TEST_TMP/session.log
: >"$L"
FAST=0
PJ_HOLD=86400
sec() { printf 'sec:%s\n' "$*" >>"$TEST_EVENTS"; }
mark() { printf 'mark:%s\n' "$*" >>"$TEST_EVENTS"; }
newlines() { :; }
helper_check() { :; }
spp_keepalive() { :; }
aa_timings() { :; }
ndg_scrub_cp() { :; }
T() { :; }
iw() { :; }
ndg_scrub() { cat; }
teardown() { printf 'teardown:%s\n' "$1" >>"$TEST_EVENTS"; }
finish() { printf 'finish:%s\n' "$1" >>"$TEST_EVENTS"; exit "$1"; }
NDG_MODS=$TEST_TMP/modules
mkdir -p "$NDG_MODS/android-auto"
cat >"$NDG_MODS/android-auto/projection-ap.sh" <<'INNER'
#!/bin/sh
exit 0
INNER
chmod +x "$NDG_MODS/android-auto/projection-ap.sh"
sleep() {
  printf 'sleep:%s\n' "$1" >>"$TEST_EVENTS"
  case "$TEST_SCENARIO" in
    stop)
      if [ "$i" -ge 301 ]; then : >"$STOPF"; else i=$((i + 301)); fi ;;
  esac
}
EOF

cat >"$tmp/harness.sh" <<'EOF'
. "$TEST_MOCKS"
unset PJ_WAIT
if [ "${TEST_WAIT_SET:-0}" = 1 ]; then PJ_WAIT=$TEST_WAIT_OVERRIDE; fi
. "$TEST_DEFAULT"
printf 'wait:%s\n' "$PJ_WAIT" >>"$TEST_EVENTS"
. "$TEST_S9"
EOF

run_s9() {
  scenario=$1 override=$2 expected_rc=$3 wait_set=$4
  : >"$tmp/events"
  rm -f "$tmp/stop"
  set +e
  TEST_SCENARIO="$scenario" TEST_WAIT_SET="$wait_set" TEST_WAIT_OVERRIDE="$override" \
    TEST_EVENTS="$tmp/events" TEST_TMP="$tmp" TEST_MOCKS="$tmp/mocks.sh" \
    TEST_DEFAULT="$tmp/default.sh" TEST_S9="$tmp/s9.sh" \
    dash "$tmp/harness.sh"
  rc=$?
  set -e
  [ "$rc" -eq "$expected_rc" ] || { echo "$scenario: rc $rc, expected $expected_rc" >&2; exit 1; }
}

# Unset PJ_WAIT defaults to zero (indefinite), survives simulated >300 s,
# backs off to five-second polling, and treats STOPF as a clean exit.
run_s9 stop '' 0 0
grep -qx 'wait:0' "$tmp/events" || { echo "default wait is not infinite" >&2; exit 1; }
grep -q '^sleep:1$' "$tmp/events" || { echo "initial one-second wait missing" >&2; exit 1; }
grep -q '^sleep:5$' "$tmp/events" || { echo "five-second idle backoff missing" >&2; exit 1; }
grep -q '^mark:STOP requested (81)$' "$tmp/events" ||
  { echo "STOPF was not observed after simulated long wait" >&2; exit 1; }
grep -q '^teardown:stopped before phone$' "$tmp/events" ||
  { echo "clean teardown missing" >&2; exit 1; }
grep -q '^finish:0$' "$tmp/events" || { echo "clean exit status missing" >&2; exit 1; }
! grep -q 'not connected within' "$tmp/events" ||
  { echo "Stop was misreported as timeout" >&2; exit 1; }

# An explicit positive value remains a finite, one-second-polled override.
run_s9 timeout 300 1 1
grep -qx 'wait:300' "$tmp/events" || { echo "finite override was not applied" >&2; exit 1; }
grep -q '^mark:VERDICT: not connected within 300s' "$tmp/events" ||
  { echo "finite wait contract changed" >&2; exit 1; }
! grep -q '^sleep:5$' "$tmp/events" ||
  { echo "finite wait unexpectedly backed off" >&2; exit 1; }

# Malformed input is normalized to the same indefinite sentinel.
run_s9 stop abc 0 1
grep -qx 'wait:0' "$tmp/events" ||
  { echo "invalid PJ_WAIT did not normalize to indefinite" >&2; exit 1; }

# Every wireless auto-start launch defaults to indefinite but preserves an
# explicit finite opt-in. The wired launch path must not acquire a wait value.
tooling_dir=$(CDPATH= cd -- "$here/../.." && pwd)
for launch in \
  "$tooling_dir/payload.sh" \
  "$here/_aa_rearm.sh" \
  "$tooling_dir/modules/ssh/_wifi_mode.sh"; do
  grep -q 'PJ_WAIT="${PJ_WAIT:-0}"' "$launch" ||
    { echo "$launch: wireless launch does not default PJ_WAIT to 0" >&2; exit 1; }
  ! grep -q 'PJ_WAIT=86400' "$launch" ||
    { echo "$launch: legacy finite PJ_WAIT remains" >&2; exit 1; }
done
[ "$(grep -c 'PJ_WAIT="${PJ_WAIT:-0}"' "$tooling_dir/payload.sh")" -eq 2 ] ||
  { echo "payload.sh: both wireless auto-start launches must default PJ_WAIT to 0" >&2; exit 1; }
! grep -E 'NDG_AA_MODE=wired.*PJ_WAIT|PJ_WAIT.*NDG_AA_MODE=wired' \
  "$tooling_dir/payload.sh" "$here/_aa_rearm.sh" >/dev/null ||
  { echo "wired launch unexpectedly sets PJ_WAIT" >&2; exit 1; }

printf 'PASS NDG S9 indefinite wait, idle backoff, clean Stop, and finite override\n'
