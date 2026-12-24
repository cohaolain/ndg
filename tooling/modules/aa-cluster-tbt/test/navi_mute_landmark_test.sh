#!/usr/bin/env bash
# Host test of navi_mute's landmark-keyed path (an AppNavi whose build-id is not in the table, plain QDBusAbstractInterface::call
# overload, as on firmware 240710): a fake libQt5DBus.so.5 + a fake PIE "AppNavi" whose SetCANMicomRecv / SetCANTPSENDMsg call
# the plain overload through a real PLT / GOT. The shim is built with the fake's two call sites. Expect: landmarks found from the
# sites alone, armed, a muted 3D-High frame (0x4CC) dropped while the flag is fresh, an unmuted one (0x123) and everything with a
# stale flag passed; and a build the table path cannot key (wrong / outside sites, other build-id) falls back to the
# firmware-agnostic A/B path, no crash. Host gcc (x86-64); not a car build.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
CF="-O1 -fcf-protection=none -fno-stack-protector"
cat > "$T/qt.c" <<'EOF'
int sent;
void *callp(void *r, void *s, const void *m, const void *a1, const void *a2, const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8)
  __asm__("_ZN22QDBusAbstractInterface4callERK7QStringRK8QVariantS5_S5_S5_S5_S5_S5_S5_");
void *callp(void *r, void *s, const void *m, const void *a1, const void *a2, const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8)
  { (void)s;(void)m;(void)a1;(void)a2;(void)a3;(void)a4;(void)a5;(void)a6;(void)a7;(void)a8; sent++; *(long*)r = 1; return r; }
void *callm(void *r, void *s, int mode, const void *m, const void *a1, const void *a2, const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8)
  __asm__("_ZN22QDBusAbstractInterface4callEN5QDBus8CallModeERK7QStringRK8QVariantS7_S7_S7_S7_S7_S7_S7_");
void *callm(void *r, void *s, int mode, const void *m, const void *a1, const void *a2, const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8)
  { (void)s;(void)mode;(void)m;(void)a1;(void)a2;(void)a3;(void)a4;(void)a5;(void)a6;(void)a7;(void)a8; *(long*)r = 1; return r; }
void ctor(void *m) __asm__("_ZN12QDBusMessageC1Ev");
void ctor(void *m){ *(long*)m = 0; }
EOF
cat > "$T/navi.c" <<'EOF'
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <stdint.h>
extern int sent;
void *callp(void *r, void *s, const void *m, const void *a1, const void *a2, const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8)
  __asm__("_ZN22QDBusAbstractInterface4callERK7QStringRK8QVariantS5_S5_S5_S5_S5_S5_S5_");
/* Qt 5.4.1 shapes: QArrayData {int ref,size; uint alloc; long offset=24} + data; QString = UTF-16; QVariant {d; uint type 12} */
struct qad { int ref, size; unsigned alloc; long off; unsigned char d[64]; };
static struct qad mk_s(const char *t){ struct qad a = {1,(int)strlen(t),0,24,{0}}; for (int i=0;t[i];i++){ a.d[2*i]=(unsigned char)t[i]; } return a; }
static long go(const char *method, const unsigned char *b, int n){
  struct qad s = mk_s(method), y = {1,n,0,24,{0}}; memcpy(y.d,b,n);
  void *qs = &s; struct { void *d; uint32_t f; } qv = { &y, 12 }; long ret = 7;
  callp(&ret, 0, &qs, &qv, 0,0,0,0,0,0,0); return ret; }
__attribute__((noinline)) long setcan(const unsigned char *b, int n) __asm__("_ZN12CNaviCanComm15SetCANMicomRecvE10QByteArray");
__attribute__((noinline)) long setcan(const unsigned char *b, int n){ return go("SetCANMicomRecv", b, n); }
__attribute__((noinline)) long settp(const unsigned char *b, int n) __asm__("_ZN12CNaviCanComm15SetCANTPSENDMsgE10QByteArray");
__attribute__((noinline)) long settp(const unsigned char *b, int n){ return go("SetCANTPMicomRecv", b, n); }
int main(int c, char **v){
  if (c < 2) return 2;
  { unsigned char w[11] = {0x01,0x23,8,0,0,0,0,0,0,0,0}; setcan(w, 11); settp(w, 11); }   /* GOT resolved, as in a running AppNavi */
  if (!dlopen(v[1], RTLD_NOW)){ printf("dlopen: %s\n", dlerror()); return 2; }
  if (getenv("TOUCH_FLAG") && *getenv("TOUCH_FLAG")){ usleep(20000); FILE *f = fopen(getenv("TOUCH_FLAG"), "w"); if (f) fclose(f); }   /* nav-follow after the arm */
  unsigned char f4cc[11] = {0x04,0xCC,8,1,2,3,4,5,6,7,8}, f123[11] = {0x01,0x23,8,1,2,3,4,5,6,7,8};
  int s0 = sent; setcan(f4cc, 11); int a = sent - s0;      /* flag fresh: dropped if armed */
  s0 = sent; setcan(f123, 11); int b = sent - s0;          /* not a muted ID: passes */
  s0 = sent; settp(f4cc, 11); int t = sent - s0;           /* 0x4CC through the TP method: passes */
  printf("4cc=%d 123=%d tp=%d\n", a, b, t); return 0; }
EOF
gcc $CF -shared -fPIC -o "$T/libQt5DBus.so.5" "$T/qt.c"
mkdir -p "$T/bin"; gcc $CF -fPIE -pie -rdynamic -Wl,-z,lazy -o "$T/bin/AppNavi" "$T/navi.c" -L"$T" -l:libQt5DBus.so.5 -ldl -Wl,-rpath,"$T"
# the two `call <plain call@plt>` sites, one per sender
SITES=$(objdump -d --no-show-raw-insn "$T/bin/AppNavi" | awk '/<go>:|<go\..*>:/{f=1} /^$/{f=0} f && /call.*S5_S5_S5_S5_S5_S5_S5_@plt/{sub(":","",$1); print "0x"$1}')
N=$(echo "$SITES" | wc -w)
if [ "$N" != 1 ]; then echo "  FAIL: expected one call site in go(), got: $SITES"; exit 1; fi
# go() is inlined in neither sender -> one site; make each sender call it directly by inlining: rebuild with go always_inline
sed -i 's/^static long go(/static inline __attribute__((always_inline)) long go(/' "$T/navi.c"
gcc $CF -fPIE -pie -rdynamic -Wl,-z,lazy -o "$T/bin/AppNavi" "$T/navi.c" -L"$T" -l:libQt5DBus.so.5 -ldl -Wl,-rpath,"$T"
SITES=$(objdump -d --no-show-raw-insn "$T/bin/AppNavi" | awk '/>:$/{fn=$2} /call.*S5_S5_S5_S5_S5_S5_S5_@plt/ && fn ~ /CNaviCanComm/ {sub(":","",$1); print "0x"$1}')
set -- $SITES; [ $# = 2 ] || { echo "  FAIL: expected 2 sites in the senders, got: $SITES"; exit 1; }
# the entry is gated on the build-id too: the fake's own (readelf -n), or BID=<40 hex> for a wrong one
FAKE_BID=$(readelf -n "$T/bin/AppNavi" | sed -n 's/.*Build ID: *\([0-9a-f]*\).*/\1/p'); [ ${#FAKE_BID} = 40 ] || { echo "  FAIL: fake AppNavi has no 20-byte build-id"; exit 1; }
bidc(){ echo "$1" | sed 's/../0x&,/g; s/,$//'; }
run(){   # $1 site A, $2 site B, $3 flag age (fresh|stale) -> prints the fake's counts; log in $T/nm.log
  gcc -O2 -fPIC -shared -std=gnu99 -fvisibility=hidden -DNM_240710_SITE_A=$1UL -DNM_240710_SITE_B=$2UL "-DNM_240710_BUILD_ID=$(bidc "${BID:-$FAKE_BID}")" -o "$T/nm.so" "$HERE/navi_mute_shim.c" -ldl -lpthread
  echo 3DH > "$T/fam"; rm -f "$T/nm.log"
  _tf=""; [ "$3" = fresh ] && _tf="$T/flag"
  TOUCH_FLAG="$_tf" NAVI_MUTE_FAM="$T/fam" NAVI_MUTE_LOG="$T/nm.log" NAVI_MUTE_FLAG="$T/flag" "$T/bin/AppNavi" "$T/nm.so"; }
PASS=0; FAIL=0; ok(){ echo "  PASS  $*"; PASS=$((PASS+1)); }; bad(){ echo "  FAIL  $*"; FAIL=$((FAIL+1)); }
rm -f "$T/flag"; R=$(run "$1" "$2" fresh)
grep -q "landmark-keyed" "$T/nm.log" && grep -q "VALIDATED.*plain overload" "$T/nm.log" && grep -q "ARMED:" "$T/nm.log" \
  && ok "240710-style entry (build-id + sites): landmarks derived from the two sites, plain overload, armed" || { bad "not armed:"; cat "$T/nm.log"; }
[ "$R" = "4cc=0 123=1 tp=1" ] && ok "flag fresh: 0x4CC dropped, 0x123 and the TP method passed ($R)" || bad "flag fresh: got '$R'"
rm -f "$T/flag"; R=$(run "$1" "$2" stale)
[ "$R" = "4cc=1 123=1 tp=1" ] && ok "no flag: everything passed ($R)" || bad "no flag: got '$R'"
# A build the table path cannot key (wrong / outside sites, or a different build-id) is no longer a dead end:
# navi_mute falls back to the firmware-agnostic A/B path, which resolves QDBusAbstractInterface::call itself and
# drops 0x4CC by method name + CAN ID (strictly fewer frames than the table path - it only helps). 0x123 (not a
# muted ID in a SetCANMicomRecv here) and the raw TP method still pass.
fb(){ grep -q "firmware-agnostic A/B fallback" "$T/nm.log" && grep -q "GENERIC landmarks VALIDATED" "$T/nm.log"; }
rm -f "$T/flag"; R=$(run "$(printf '0x%x' $(( $1 + 1 )))" "$2" fresh)
fb && [ "$R" = "4cc=0 123=1 tp=1" ] && ok "a wrong site: table path cannot key it -> generic fallback drops 0x4CC, no crash" || { bad "wrong site: '$R'"; cat "$T/nm.log"; }
rm -f "$T/flag"; R=$(run 0x7fffffff0 "$2" fresh)
fb && [ "$R" = "4cc=0 123=1 tp=1" ] && ok "a site outside the image: table path refuses it before reading -> generic fallback, no crash" || { bad "outside: '$R'"; cat "$T/nm.log"; }
rm -f "$T/flag"; R=$(BID=a0b7a1dc77a3f7cb613bc9cb2bfa388445f49d32 run "$1" "$2" fresh)
grep -q "build-id differs - skipped" "$T/nm.log" && fb && [ "$R" = "4cc=0 123=1 tp=1" ] && ok "right sites, other build-id: table entry skipped -> generic fallback drops 0x4CC" || { bad "other build-id: '$R'"; cat "$T/nm.log"; }
echo "== $PASS passed, $FAIL failed =="; [ "$FAIL" = 0 ]
