#!/usr/bin/env bash
# Host test of navi_mute's A/B GENERIC path (NAVI_MUTE_GENERIC=1): no per-build table, no call sites, no build-id.
# A fake libQt5DBus.so.5 + a fake PIE "AppNavi" whose SetCANMicomRecv / SetCANTPSENDMsg call the plain overload
# through a real GOT (bound before the shim loads, as in a running AppNavi). Expect: the shim finds the plain
# overload's GOT slot from its resolved address alone, hooks it, drops a muted frame (0x4CC) while the flag is
# fresh, passes an unmuted one (0x123) and the TP method, and passes everything with a stale flag. Host gcc.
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
struct qad { int ref, size; unsigned alloc; long off; unsigned char d[64]; };
static struct qad mk_s(const char *t){ struct qad a = {1,(int)strlen(t),0,24,{0}}; for (int i=0;t[i];i++){ a.d[2*i]=(unsigned char)t[i]; } return a; }
static inline __attribute__((always_inline)) long go(const char *method, const unsigned char *b, int n){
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
  if (getenv("TOUCH_FLAG") && *getenv("TOUCH_FLAG")){ usleep(20000); FILE *f = fopen(getenv("TOUCH_FLAG"), "w"); if (f) fclose(f); }
  unsigned char f4cc[11] = {0x04,0xCC,8,1,2,3,4,5,6,7,8}, f123[11] = {0x01,0x23,8,1,2,3,4,5,6,7,8};
  int s0 = sent; setcan(f4cc, 11); int a = sent - s0;
  s0 = sent; setcan(f123, 11); int b = sent - s0;
  s0 = sent; settp(f4cc, 11); int t = sent - s0;
  printf("4cc=%d 123=%d tp=%d\n", a, b, t); return 0; }
EOF
gcc $CF -shared -fPIC -o "$T/libQt5DBus.so.5" "$T/qt.c"
mkdir -p "$T/bin"; gcc $CF -fPIE -pie -rdynamic -Wl,-z,lazy -o "$T/bin/AppNavi" "$T/navi.c" -L"$T" -l:libQt5DBus.so.5 -ldl -Wl,-rpath,"$T"
gcc -O2 -fPIC -shared -std=gnu99 -fvisibility=hidden -o "$T/nm.so" "$HERE/navi_mute_shim.c" -ldl -lpthread
echo 3DH > "$T/fam"
run(){   # $1 = fresh|stale -> prints counts; log in $T/nm.log
  rm -f "$T/nm.log" "$T/flag"; _tf=""; [ "$1" = fresh ] && _tf="$T/flag"
  TOUCH_FLAG="$_tf" NAVI_MUTE_GENERIC=1 NAVI_MUTE_FAM="$T/fam" NAVI_MUTE_LOG="$T/nm.log" NAVI_MUTE_FLAG="$T/flag" "$T/bin/AppNavi" "$T/nm.so"; }
PASS=0; FAIL=0; ok(){ echo "  PASS  $*"; PASS=$((PASS+1)); }; bad(){ echo "  FAIL  $*"; FAIL=$((FAIL+1)); }
R=$(run fresh)
grep -q "GENERIC landmarks VALIDATED" "$T/nm.log" && grep -q "ARMED (generic)" "$T/nm.log" \
  && ok "generic: GOT slot found from the resolved address, armed, no table/sites/build-id" || { bad "not armed:"; cat "$T/nm.log"; }
grep -q "plain overload .* -> GOT slot" "$T/nm.log" || bad "generic: plain overload slot not logged"
grep -q "CallMode overload .* no bound GOT slot" "$T/nm.log" && ok "generic: the uncalled CallMode overload is skipped (not imported)" || bad "generic: CallMode not skipped as expected"
[ "$R" = "4cc=0 123=1 tp=1" ] && ok "generic flag fresh: 0x4CC dropped, 0x123 and the TP method passed ($R)" || bad "generic fresh: got '$R'"
R=$(run stale)
[ "$R" = "4cc=1 123=1 tp=1" ] && ok "generic no flag: everything passed ($R)" || bad "generic no flag: got '$R'"
echo "== $PASS passed, $FAIL failed =="; [ "$FAIL" = 0 ]
