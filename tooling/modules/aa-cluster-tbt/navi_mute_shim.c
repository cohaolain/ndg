/*
 * navi_mute_shim.c -> bin/navi_mute.so : silence the factory navigation's cluster frames WHILE the phone guides
 * ------------------------------------------------------------------------------------------------------------
 * Written by Oldcustard (e9a83a9, 3D-High IONIQ 6, firmware 260319); extended here to the 2D family (Inster) and to the
 * AppNavi of navigation package 260127 (head-unit firmware 260128), and to CarPlay guidance (nav-follow drives both).
 * Loaded into the RUNNING AppNavi (/navi/Bin/AppNavi) by ndg_inject, like aa_nav.so into AppProjection. RAM-only: a reboot
 * or an AppNavi restart removes it.
 *
 * WHY: with no route of its own, AppNavi keeps sending its free-drive cluster frames (compass 0x4CC type 08, invalid
 *   destination 0x4E8, the lane-point distance 0x640 and lane pictures 0x680/0x681 from its map matching, "no route"
 *   0x0C7) over the frames nav-follow sends for Android Auto. The cluster shows whichever came last: flicker. nav-follow
 *   re-sends ours when it sees theirs, but only after the capture lag, so theirs is still drawn for a moment.
 *
 * HOW: every CAN frame AppNavi sends goes through CNaviCanComm::SetCANMicomRecv / SetCANTPSENDMsg -> ONE import,
 *   QDBusAbstractInterface::call(CallMode, method, 8 x QVariant) (GOT 0x76d1cb8, PLT 0x144dfc0; call sites 0x2ba59a0 /
 *   0x2b955dc on 260319). We swap that GOT slot. The hook reads the method name and the QByteArray argument (Qt 5.4.1
 *   layouts, read-only) and, ONLY while nav-follow says it is showing phone guidance, returns an empty QDBusMessage instead
 *   of calling D-Bus for the car family's cluster-guidance frames (the family comes from /tmp/navi_mute.fam, written by
 *   navi_mute.sh before it arms the hook; missing or unknown = not armed):
 *     3DH  SetCANMicomRecv   0x4CC 0x640 0x4E8 0x63E 0x642, and 0x0C7 exactly ff 00 00 00 00 00 00 00 ("no route")
 *          SetCANTPMicomRecv 0x680 0x681 0x6E7
 *     2D   SetCANMicomRecv   0x115 0x123 0x1E7 0x507 0x3CA, and 0x227 exactly ff 00 00 00 00 00 00 00 ("no route")
 *          SetCANTPMicomRecv 0x49B 0x4E1 0x4CF
 *   Every other call (all other IDs: speed cameras, ISLA/ISLW, ADAS map data, battery conditioning, any other method)
 *   goes to the original unchanged. Both call sites ignore the returned message (they only destroy it).
 * "SHOWING" = /tmp/.ndg_navi_mute (touched by CANService nav-follow, see below; navi_mute.sh only removes a stale one) has an mtime newer than 3 s and newer than this shim's arm
 *   time. CANService nav-follow touches it every cycle while it shows guidance with AA_NAVI_MUTE=1. CANService stops,
 *   crashes or the setting goes off -> AppNavi's frames flow again within 3 s.
 * This .so sends nothing itself: no CAN, no D-Bus call, no socket.
 *
 * VALIDATION (all before the swap, else inert): the main program is AppNavi with a known build-id (table FW below:
 *   260319 f872477e.. from Oldcustard; 260127 1e0ebcda.., landmarks read from that AppNavi binary; 240710 a0b7a1dc..,
 *   from its two call sites, cheesedasher); dlsym of
 *   SetCANMicomRecv / SetCANTPSENDMsg = base + that firmware's offsets; both call sites are `call <PLT>`; the PLT is
 *   `jmp *<GOT slot>`; the slot holds libQt5DBus's QDBusAbstractInterface::call; QDBusMessage() resolves. An AppNavi
 *   with any other build-id, or one landmark off, is left untouched.
 * CONTROL (RAM): FIFO /tmp/navi_mute.cmd  status | arm | disarm      LOG /tmp/navi_mute.log (fallback /run/ndg_navimute/)
 */
#define _GNU_SOURCE
#include <ctype.h>
#include <dlfcn.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))

/* ---------------------------------------------------------------- AppNavi landmarks per firmware (A = load base) */
/* plain = 1: the two senders call the PLAIN overload QDBusAbstractInterface::call(method, 8 x QVariant) (no CallMode).
   got = 0 = keyed by its landmarks (with the build-id as a gate when it is known; a zero build_id = landmarks alone): the main program's two
   call sites must `call` one PLT stub, that stub must `jmp *` a GOT slot holding libQt5DBus's call, and each site must
   lie inside SetCANMicomRecv / SetCANTPSENDMsg as dlsym finds them. Then got / plt / setcan / settp = 0 (derived at
   run time; the reporter's own numbers are in the comment). Every address is checked against the program's mapped
   segments before it is read, so a wrong table entry leaves the shim inert instead of crashing AppNavi. */
typedef struct { const char *name; unsigned char build_id[20];
                 unsigned long got, plt, site_can, site_tp, setcan, settp; int plain; } fw_t;
#ifndef NM_240710_SITE_A          /* test/navi_mute_landmark_test.sh builds with its fake AppNavi's sites */
#define NM_240710_SITE_A 0x2431022UL
#define NM_240710_SITE_B 0x2ad20f8UL
#endif
#ifndef NM_240710_BUILD_ID        /* readelf -n /navi/Bin/AppNavi on 240710 (cheesedasher, 2026-12-20); the test passes its fake's */
#define NM_240710_BUILD_ID 0xa0,0xb7,0xa1,0xdc,0x77,0xa3,0xf7,0xcb,0x61,0x3b,0xc9,0xcb,0x2b,0xfa,0x38,0x84,0x45,0xf4,0x9d,0x32
#endif
static const fw_t FW[] = {
  /* navigation 260319 (IONIQ 6), Oldcustard e9a83a9 */
  { "260319", {0xf8,0x72,0x47,0x7e,0x61,0x8b,0x84,0x99,0x13,0x26,0xa7,0x55,0x40,0x01,0xa5,0x92,0xcc,0x59,0xf9,0xba},
    0x76d1cb8UL, 0x144dfc0UL, 0x2ba59a0UL, 0x2b955dcUL, 0x2ba55d0UL, 0x2b95380UL, 0 },
  /* navigation 260127 (head-unit firmware 260128): .got JUMP_SLOT, PLT jmp, the two `call <PLT>` sites and the symbols */
  { "260127", {0x1e,0x0e,0xbc,0xda,0xc5,0x8c,0xb9,0x02,0xbe,0x82,0xf9,0x0e,0x4d,0xf8,0x21,0x3c,0x3f,0x74,0xba,0xfc},
    0x76a9cb0UL, 0x144bd00UL, 0x2ba1320UL, 0x2b90f5cUL, 0x2ba0f50UL, 0x2b90d00UL, 0 },
  /* navigation of head-unit firmware 240710 (Ioniq 5 AU), cheesedasher's byte report (2026-12-20): the plain overload,
     its only two call sites 0x2431022 / 0x2ad20f8 (which one is which sender is decided at run time). He read GOT
     0x6352240 / PLT 0x10c3800 from the file; both are derived from the sites here, and only in an AppNavi with this build-id. */
  { "240710", {NM_240710_BUILD_ID}, 0, 0, NM_240710_SITE_A, NM_240710_SITE_B, 0, 0, 1 },
};
#define NFW ((int)(sizeof FW/sizeof FW[0]))
static const fw_t *F;             /* the validated firmware */
static unsigned char g_bid[20]; static int g_have_bid;   /* this AppNavi's GNU build-id, if it has one */
static unsigned long g_got, g_plt, g_setcan, g_settp;   /* F's values, or derived at run time (landmark-keyed entry) */
#define A_GOT_CALL  (g_got)
#define A_PLT_CALL  (g_plt)
#define A_SITE_CAN  (F->site_can)
#define A_SITE_TP   (F->site_tp)
#define A_SETCAN    (g_setcan)
#define A_SETTP     (g_settp)
static const char S_CALL[]   = "_ZN22QDBusAbstractInterface4callEN5QDBus8CallModeERK7QStringRK8QVariantS7_S7_S7_S7_S7_S7_S7_";
static const char S_CALLP[]  = "_ZN22QDBusAbstractInterface4callERK7QStringRK8QVariantS5_S5_S5_S5_S5_S5_S5_";
static const char S_SETCAN[] = "_ZN12CNaviCanComm15SetCANMicomRecvE10QByteArray";
static const char S_SETTP[]  = "_ZN12CNaviCanComm15SetCANTPSENDMsgE10QByteArray";
static const char S_MSGCTOR[]= "_ZN12QDBusMessageC1Ev";

/* ---------------------------------------------------------------- Qt 5.4.1 layouts (read-only) */
/* QArrayData { int ref; int size; uint alloc:31, capacityReserved:1; qptrdiff offset; } -> data at (char*)d + offset.
   QString / QByteArray = one pointer to it. QVariant { Data data (8 B); uint type:30, is_shared:1, is_null:1; };
   a QByteArray (QMetaType 12) is stored inline in data (movable, pointer-sized), is_shared = 0. */
#define QMT_QBYTEARRAY 12
static int qad(const void *d, const unsigned char **p, int *n){
  if (!d) return 0;
  int size = *(const int*)((const char*)d+4); long off = *(const long*)((const char*)d+16);
  if (size<0 || size>4096 || off<16 || off>64) return 0;
  *p=(const unsigned char*)d+off; *n=size; return 1; }
static int qstring_is(const void *qs, const char *want){            /* qs = const QString* */
  const unsigned char *p; int n; if (!qs || !qad(*(void*const*)qs,&p,&n)) return 0;
  int wl=(int)strlen(want); if (n!=wl) return 0;
  for (int i=0;i<n;i++) if (p[2*i]!=(unsigned char)want[i] || p[2*i+1]) return 0;
  return 1; }
static int qvariant_bytes(const void *qv, const unsigned char **p, int *n){   /* qv = const QVariant* */
  if (!qv) return 0;
  uint32_t f = *(const uint32_t*)((const char*)qv+8);
  if ((f & 0x3fffffffu)!=QMT_QBYTEARRAY || (f>>30 & 1)) return 0;
  return qad(*(void*const*)qv,p,n); }

/* ---------------------------------------------------------------- logging */
static FILE *g_log; static pthread_mutex_t g_log_mx = PTHREAD_MUTEX_INITIALIZER;
static void lg(const char *fmt, ...){
  if (!g_log) return;
  struct timespec ts; clock_gettime(CLOCK_REALTIME,&ts); struct tm tm; localtime_r(&ts.tv_sec,&tm);
  pthread_mutex_lock(&g_log_mx);
  if (ftell(g_log) < 2*1024*1024){
    fprintf(g_log,"[navi-mute %02d:%02d:%02d.%03ld] ",tm.tm_hour,tm.tm_min,tm.tm_sec,ts.tv_nsec/1000000);
    va_list ap; va_start(ap,fmt); vfprintf(g_log,fmt,ap); va_end(ap); fputc('\n',g_log); fflush(g_log); }
  pthread_mutex_unlock(&g_log_mx); }
static long mono_ms(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec*1000L+t.tv_nsec/1000000; }
static long wall_ms(void){ struct timespec t; clock_gettime(CLOCK_REALTIME,&t); return t.tv_sec*1000L+t.tv_nsec/1000000; }

/* ---------------------------------------------------------------- state */
typedef void *(*call_t)(void *ret, void *self, int mode, const void *m, const void *a1, const void *a2,
                        const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8);
typedef void *(*callp_t)(void *ret, void *self, const void *m, const void *a1, const void *a2,
                         const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8);
typedef void (*ctor_t)(void *msg);
static uintptr_t A; static int g_valid; static volatile int g_armed;
static call_t o_call; static callp_t o_callp; static ctor_t p_msg_ctor; static uintptr_t g_real_call;
/* A/B GENERIC mode: no per-build table. The GOT slot(s) holding QDBusAbstractInterface::call are found from their
   resolved address, hooked, and the hook filters purely by method name + CAN ID + the showing gate (offset-,
   call-site- and build-id-free). The pinned table stays the default on a recognised build; generic is the
   automatic fallback when the AppNavi build is not in the table (it only improves the chances of success - it
   drops strictly fewer frames than the table path, by method name + CAN ID alone). NAVI_MUTE_GENERIC=1 forces
   generic even on a recognised build (developer knob, to exercise the path on a known car). */
static int g_generic;
#define NG 2
static struct { uintptr_t slot, real, hook; int plain, on; } G[NG]; static int g_ngen;
static int generic_mode(void){   /* explicit force only; the unrecognised-build fallback is automatic (see validate) */
  const char *e=getenv("NAVI_MUTE_GENERIC"); if (e) return e[0]=='1';
  int gen=0; FILE *f=fopen("/tmp/.ndg_settings.conf","r"); char ln[128];
  if (f){ while (fgets(ln,sizeof ln,f)){ if (!strncmp(ln,"NAVI_MUTE_GENERIC=1",19)) gen=1; } fclose(f); }
  return gen; }
static const char *P_FLAG = "/tmp/.ndg_navi_mute";
static long g_arm_wall;                            /* flag mtimes before this never count */
static volatile int g_mute; static volatile long g_chk;
/* per family: 8-byte IDs, then the TP IDs (IS_TP from index NM8); the route-state ID passes unless it is exactly "no route" */
static const uint16_t MUTE3[]  = { 0x4CC, 0x640, 0x4E8, 0x63E, 0x642, 0x0C7, 0x680, 0x681, 0x6E7 };
static const uint16_t MUTE2[]  = { 0x115, 0x123, 0x1E7, 0x507, 0x3CA, 0x227, 0x49B, 0x4E1, 0x4CF };
#define NM 9
#define NM8 6
#define RS_SLOT 5
static const uint16_t *MUTE_IDS = MUTE3; static const char *g_fam = "?";
static unsigned long g_drop[NM], g_pass, g_drop_logged;
static const unsigned char NOROUTE[8]={0xFF,0,0,0,0,0,0,0};
/* the car family, from /tmp/navi_mute.fam ("2D" / "3DH", navi_mute.sh): 0 ok, -1 missing / unknown (then never armed) */
static int load_family(void){
  const char *fp=getenv("NAVI_MUTE_FAM"); char b[16]=""; FILE *f=fopen(fp?fp:"/tmp/navi_mute.fam","r");
  if (f){ if (!fgets(b,sizeof b,f)) b[0]=0; fclose(f); }
  b[strcspn(b,"\r\n ")]=0;
  if (!strcmp(b,"3DH")){ MUTE_IDS=MUTE3; g_fam="3DH"; return 0; }
  if (!strcmp(b,"2D")){ MUTE_IDS=MUTE2; g_fam="2D"; return 0; }
  lg("FAMILY unknown ('%s' in /tmp/navi_mute.fam) - not armed",b); return -1; }

static int muting(void){
  long now=mono_ms();
  if (now-g_chk >= 100){ g_chk=now; struct stat st; int m=0;
    if (!stat(P_FLAG,&st)){ long mt=(long)st.st_mtim.tv_sec*1000L+st.st_mtim.tv_nsec/1000000, w=wall_ms();
      m = mt > g_arm_wall && w-mt < 3000 && mt-w < 3000; }
    g_mute=m; }
  return g_mute; }
/* which MUTE_IDS slot this call would put on the wire, or -1 (pass) */
static int mute_slot(const void *method, const void *a1){
  const unsigned char *p; int n, tp;
  if (qstring_is(method,"SetCANMicomRecv")) tp=0; else if (qstring_is(method,"SetCANTPMicomRecv")) tp=1; else return -1;
  if (!qvariant_bytes(a1,&p,&n) || n<3) return -1;
  uint16_t id=(uint16_t)(p[0]<<8|p[1]);
  for (int i=0;i<NM;i++){ if (MUTE_IDS[i]!=id) continue;
    int is_tp = i>=NM8;
    if (is_tp!=tp) return -1;
    if (i==RS_SLOT && (n!=11 || p[2]!=8 || memcmp(p+3,NOROUTE,8))) return -1;   /* only AppNavi's "no route" */
    return i; }
  return -1; }
static void *hk_call(void *ret, void *self, int mode, const void *m, const void *a1, const void *a2,
                     const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8){
  if (g_armed && muting()){
    int k=mute_slot(m,a1);
    if (k>=0){
      __atomic_add_fetch(&g_drop[k],1,__ATOMIC_RELAXED);
      if (__atomic_add_fetch(&g_drop_logged,1,__ATOMIC_RELAXED) <= 40){
        const unsigned char *p; int n=0; char hx[3*16+1]=""; if (qvariant_bytes(a1,&p,&n)) for (int i=0;i<n && i<16;i++) snprintf(hx+3*i,4,"%02x ",p[i]);
        lg("DROPPED AppNavi 0x%03X [%s%s] (phone guidance on the cluster)",MUTE_IDS[k],hx,n>16?"..":""); }
      p_msg_ctor(ret); return ret; } }
  __atomic_add_fetch(&g_pass,1,__ATOMIC_RELAXED);
  return o_call(ret,self,mode,m,a1,a2,a3,a4,a5,a6,a7,a8); }
/* the same decision for the plain overload (no CallMode argument) */
static void *hk_callp(void *ret, void *self, const void *m, const void *a1, const void *a2,
                      const void *a3, const void *a4, const void *a5, const void *a6, const void *a7, const void *a8){
  if (g_armed && muting()){
    int k=mute_slot(m,a1);
    if (k>=0){
      __atomic_add_fetch(&g_drop[k],1,__ATOMIC_RELAXED);
      if (__atomic_add_fetch(&g_drop_logged,1,__ATOMIC_RELAXED) <= 40){
        const unsigned char *p; int n=0; char hx[3*16+1]=""; if (qvariant_bytes(a1,&p,&n)) for (int i=0;i<n && i<16;i++) snprintf(hx+3*i,4,"%02x ",p[i]);
        lg("DROPPED AppNavi 0x%03X [%s%s] (phone guidance on the cluster)",MUTE_IDS[k],hx,n>16?"..":""); }
      p_msg_ctor(ret); return ret; } }
  __atomic_add_fetch(&g_pass,1,__ATOMIC_RELAXED);
  return o_callp(ret,self,m,a1,a2,a3,a4,a5,a6,a7,a8); }
#define HOOK ((uintptr_t)(F && F->plain ? (void*)hk_callp : (void*)hk_call))

/* ---------------------------------------------------------------- validation */
/* the main program's PT_LOAD segments (offsets from its base): every landmark is range-checked before it is read */
#define NSEG 8
static struct { unsigned long lo, hi; int x; } g_seg[NSEG]; static int g_nseg; static uintptr_t g_base;
static int in_image(unsigned long off, unsigned long len, int need_x){
  for (int k=0;k<g_nseg;k++) if (off>=g_seg[k].lo && off+len<=g_seg[k].hi && (!need_x || g_seg[k].x)) return 1;
  return 0; }
static int base_cb(struct dl_phdr_info *i, size_t s, void *d){
  (void)s; (void)d;
  if (i->dlpi_name && i->dlpi_name[0]) return 0;           /* the main program has an empty name */
  g_base=i->dlpi_addr; g_nseg=0;
  for (int k=0;k<i->dlpi_phnum && g_nseg<NSEG;k++){ const ElfW(Phdr) *ph=&i->dlpi_phdr[k]; if (ph->p_type!=PT_LOAD) continue;
    g_seg[g_nseg].lo=ph->p_vaddr; g_seg[g_nseg].hi=ph->p_vaddr+ph->p_memsz; g_seg[g_nseg].x=!!(ph->p_flags&PF_X); g_nseg++; }
  for (int k=0;k<i->dlpi_phnum;k++){ const ElfW(Phdr) *ph=&i->dlpi_phdr[k]; if (ph->p_type!=PT_NOTE) continue;
    const unsigned char *q=(const unsigned char*)(i->dlpi_addr+ph->p_vaddr), *e=q+ph->p_memsz;
    while (q+12<=e){ uint32_t nn=*(const uint32_t*)q, dn=*(const uint32_t*)(q+4), ty=*(const uint32_t*)(q+8);
      const unsigned char *nm=q+12, *ds=nm+((nn+3)&~3u);
      if (ty==NT_GNU_BUILD_ID && nn==4 && !memcmp(nm,"GNU",4) && dn==20){
        memcpy(g_bid,ds,20); g_have_bid=1;
        for (int f=0;f<NFW;f++) if (FW[f].got && !memcmp(ds,FW[f].build_id,20)){ F=&FW[f]; A=i->dlpi_addr; return 1; } }
      q=ds+((dn+3)&~3u); } }
  return 1; }
static int rel_target(uintptr_t at, unsigned char op0, int oplen, uintptr_t *t){
  const unsigned char *c=(const unsigned char*)at; if (c[0]!=op0) return 0;
  int32_t d; memcpy(&d,c+oplen,4); *t=at+(uintptr_t)(oplen+4)+(uintptr_t)(intptr_t)d; return 1; }
/* GENERIC: find the one GOT slot holding `real` by scanning the program's non-exec (data/RELRO) segments for
   that exact pointer. Eager binding / RELRO is assumed - the pinned path assumes the same (it checks the slot
   already holds ::call). Exactly one match = OK; none = not imported / lazy; more than one = ambiguous, refuse. */
static int find_got_slot(uintptr_t real, uintptr_t *out){
  int found=0; uintptr_t hit=0;
  for (int k=0;k<g_nseg;k++){ if (g_seg[k].x) continue;
    for (unsigned long o=(g_seg[k].lo+7UL)&~7UL; o+8<=g_seg[k].hi; o+=8){
      uintptr_t v=*(uintptr_t*)(g_base+o);
      if (v==real){ if (found) return -2; found=1; hit=g_base+o; } } }
  if (!found) return -1; *out=hit; return 0; }
/* GENERIC validation: no table. Resolve QDBusAbstractInterface::call (both overloads), find each one's GOT slot,
   hook whichever exist. The hook filters by method name + CAN ID + the showing gate, so only CNaviCanComm's CAN
   sends are ever dropped, whatever the build. Offset-, call-site- and build-id-free. */
static int validate_generic(void){
  char exe[256]=""; ssize_t rn=readlink("/proc/self/exe",exe,sizeof exe-1); if (rn>0) exe[rn]=0;
  const char *bn=strrchr(exe,'/'); bn=bn?bn+1:exe;
  if (strcmp(bn,"AppNavi")){ lg("GENERIC: this process is %s, not AppNavi",exe); return -1; }
  A=0; F=NULL; dl_iterate_phdr(base_cb,NULL); A=g_base; F=NULL;   /* generic ignores any table match */
  if (!A || !g_nseg){ lg("GENERIC: no main-program base/segments"); return -1; }
  void *q=dlopen("libQt5DBus.so.5",RTLD_LAZY|RTLD_NOLOAD);
  if (!q){ lg("GENERIC: libQt5DBus not mapped"); return -3; }
  p_msg_ctor=(ctor_t)dlsym(q,S_MSGCTOR);
  uintptr_t rc=(uintptr_t)dlsym(q,S_CALL), rp=(uintptr_t)dlsym(q,S_CALLP);
  if (!p_msg_ctor || (!rc && !rp)){ lg("GENERIC: Qt5DBus symbols missing (ctor=%p CallMode=%#lx plain=%#lx)",(void*)p_msg_ctor,(unsigned long)rc,(unsigned long)rp); return -3; }
  g_ngen=0;
  struct { uintptr_t real; int plain; uintptr_t hook; } cand[2] = { {rc,0,(uintptr_t)hk_call}, {rp,1,(uintptr_t)hk_callp} };
  for (int i=0;i<2;i++){ if (!cand[i].real) continue; uintptr_t slot=0; int r=find_got_slot(cand[i].real,&slot);
    const char *nm=cand[i].plain?"plain":"CallMode";
    if (r==-2){ lg("GENERIC: %s overload maps to more than one GOT slot - refusing it",nm); continue; }
    if (r){ lg("GENERIC: %s overload %#lx has no bound GOT slot (not called by AppNavi, or lazy) - skipped",nm,(unsigned long)cand[i].real); continue; }
    G[g_ngen].slot=slot; G[g_ngen].real=cand[i].real; G[g_ngen].hook=cand[i].hook; G[g_ngen].plain=cand[i].plain; G[g_ngen].on=0;
    lg("GENERIC: %s overload %#lx -> GOT slot %#lx",nm,(unsigned long)cand[i].real,(unsigned long)slot); g_ngen++; }
  if (!g_ngen){ lg("GENERIC: no GOT slot for QDBusAbstractInterface::call found - nothing to hook (is AppNavi eagerly bound / RELRO?)"); return -3; }
  o_call=(call_t)rc; o_callp=(callp_t)rp; g_generic=1;
  lg("GENERIC landmarks VALIDATED: AppNavi base=%#lx, %d call-overload GOT slot(s); method-name + CAN-ID filter, no per-build offsets",(unsigned long)A,g_ngen);
  return 0; }
/* pinned-table validation; -100 = AppNavi build not recognised (caller falls back to generic), other <0 = hard fail */
static int validate_pinned(void){
  char exe[256]=""; ssize_t n=readlink("/proc/self/exe",exe,sizeof exe-1); if (n>0) exe[n]=0;
  const char *b=strrchr(exe,'/'); b=b?b+1:exe;
  if (strcmp(b,"AppNavi")){ lg("LANDMARK FAIL: this process is %s, not AppNavi",exe); return -1; }
  A=0; F=NULL; dl_iterate_phdr(base_cb,NULL);
  int ok=1; void *h=dlopen(NULL,RTLD_LAZY);
  if (A && F){ g_got=F->got; g_plt=F->plt; g_setcan=F->setcan; g_settp=F->settp;
    if (!in_image(A_SITE_CAN,5,1) || !in_image(A_SITE_TP,5,1) || !in_image(A_PLT_CALL,6,1) || !in_image(A_GOT_CALL,8,0)){ lg("LANDMARK FAIL: %s table outside the mapped image",F->name); return -1; }
    if ((uintptr_t)dlsym(h,S_SETCAN)!=A+A_SETCAN){ lg("LANDMARK FAIL: SetCANMicomRecv not at base+%#lx",A_SETCAN); ok=0; }
    if ((uintptr_t)dlsym(h,S_SETTP)!=A+A_SETTP){ lg("LANDMARK FAIL: SetCANTPSENDMsg not at base+%#lx",A_SETTP); ok=0; } }
  else {   /* no full-table match: try the landmark-keyed entries (got 0; build-id equal, or zero = landmarks alone), derive got / plt / symbol offsets */
    A=g_base; uintptr_t sc=(uintptr_t)dlsym(h,S_SETCAN), st=(uintptr_t)dlsym(h,S_SETTP);
    if (!A || !sc || !st){ lg("AppNavi build-id unknown and SetCANMicomRecv / SetCANTPSENDMsg not found by the table path"); return -100; }
    for (int f=0;f<NFW && !F;f++){ const fw_t *e=&FW[f]; static const unsigned char z[20]; if (e->got) continue;
      if (memcmp(e->build_id,z,20) && (!g_have_bid || memcmp(e->build_id,g_bid,20))){ lg("  %s: build-id differs - skipped",e->name); continue; }
      uintptr_t t1,t2; unsigned long s1=e->site_can, s2=e->site_tp;
      if (!in_image(s1,5,1) || !in_image(s2,5,1) || !rel_target(A+s1,0xe8,1,&t1) || !rel_target(A+s2,0xe8,1,&t2) || t1!=t2){ lg("  %s: call sites do not match",e->name); continue; }
      unsigned long plt=t1-A; if (!in_image(plt,6,1)){ lg("  %s: PLT %#lx outside the image",e->name,plt); continue; }
      const unsigned char *pl=(const unsigned char*)(A+plt); int32_t d; memcpy(&d,pl+2,4);
      if (pl[0]!=0xff || pl[1]!=0x25){ lg("  %s: PLT %#lx is not jmp *",e->name,plt); continue; }
      unsigned long got=plt+6+(long)d; if (!in_image(got,8,0)){ lg("  %s: GOT %#lx outside the image",e->name,got); continue; }
      /* each site inside one of the two senders (functions of up to 32 KB after their symbol), not both in the same one */
      unsigned long oc=sc-A, ot=st-A; int c1=s1>oc && s1-oc<0x8000, p1=s1>ot && s1-ot<0x8000, c2=s2>oc && s2-oc<0x8000, p2=s2>ot && s2-ot<0x8000;
      if (!((c1 && p2) || (p1 && c2))){ lg("  %s: call sites are not inside SetCANMicomRecv (base+%#lx) / SetCANTPSENDMsg (base+%#lx)",e->name,oc,ot); continue; }
      F=e; g_plt=plt; g_got=got; g_setcan=oc; g_settp=ot;
      lg("  %s: landmark-keyed: sites %#lx %#lx -> PLT %#lx -> GOT %#lx; SetCANMicomRecv base+%#lx SetCANTPSENDMsg base+%#lx",e->name,s1,s2,plt,got,oc,ot); }
    if (!F){ lg("AppNavi build-id %02x%02x%02x%02x.. is not 260319's f872477e.., 260127's 1e0ebcda.. nor 240710's a0b7a1dc.., and no landmark-keyed entry matched by the table path",g_bid[0],g_bid[1],g_bid[2],g_bid[3]); return -100; } }
  uintptr_t t;
  if (!rel_target(A+A_SITE_CAN,0xe8,1,&t) || t!=A+A_PLT_CALL){ lg("LANDMARK FAIL: SetCANMicomRecv call site"); ok=0; }
  if (!rel_target(A+A_SITE_TP,0xe8,1,&t) || t!=A+A_PLT_CALL){ lg("LANDMARK FAIL: SetCANTPSENDMsg call site"); ok=0; }
  { const unsigned char *pl=(const unsigned char*)(A+A_PLT_CALL); int32_t d; memcpy(&d,pl+2,4);
    if (pl[0]!=0xff || pl[1]!=0x25 || (long)(A_PLT_CALL+6)+(long)d!=(long)A_GOT_CALL){ lg("LANDMARK FAIL: PLT is not jmp *GOT %#lx",A_GOT_CALL); ok=0; } }
  void *q=dlopen("libQt5DBus.so.5",RTLD_LAZY|RTLD_NOLOAD);
  if (!q){ lg("LANDMARK FAIL: libQt5DBus not mapped"); return -3; }
  g_real_call=(uintptr_t)dlsym(q,F->plain?S_CALLP:S_CALL); p_msg_ctor=(ctor_t)dlsym(q,S_MSGCTOR);
  if (!g_real_call || !p_msg_ctor){ lg("LANDMARK FAIL: Qt5DBus symbols"); ok=0; }
  uintptr_t cur=*(uintptr_t*)(A+A_GOT_CALL);
  if (cur!=g_real_call && cur!=HOOK){ lg("LANDMARK FAIL: GOT slot holds %#lx, not QDBusAbstractInterface::call %#lx",(unsigned long)cur,(unsigned long)g_real_call); ok=0; }
  if (!ok) return -3;
  lg("landmarks VALIDATED: AppNavi %s base=%#lx, GOT %#lx -> QDBusAbstractInterface::call (%s overload) %#lx",
     F->name,(unsigned long)A,(unsigned long)(A+A_GOT_CALL),F->plain?"plain":"CallMode",(unsigned long)g_real_call);
  return 0; }
static int validate(void){
  if (generic_mode()){ lg("NAVI_MUTE_GENERIC=1: forcing the firmware-agnostic A/B path (table ignored)"); return validate_generic(); }
  int r=validate_pinned();
  if (r==-100){ lg("AppNavi build not in the table -> firmware-agnostic A/B fallback (method name + CAN ID, no per-build offsets)"); return validate_generic(); }
  return r; }

/* ---------------------------------------------------------------- slot patching (as aa_nav_shim.c) */
static int page_prot(uintptr_t a){
  FILE *f=fopen("/proc/self/maps","r"); if (!f) return -1; char line[512]; int prot=-1;
  while (fgets(line,sizeof line,f)){ unsigned long lo,hi; char pm[8]; if (sscanf(line,"%lx-%lx %7s",&lo,&hi,pm)!=3) continue;
    if (a>=lo && a<hi){ prot=(pm[0]=='r'?PROT_READ:0)|(pm[1]=='w'?PROT_WRITE:0)|(pm[2]=='x'?PROT_EXEC:0); break; } }
  fclose(f); return prot; }
static int write_slot(uintptr_t slot, uintptr_t val){
  long pg=sysconf(_SC_PAGESIZE); uintptr_t page=slot&~(uintptr_t)(pg-1); int prot=page_prot(slot);
  if (prot<0){ lg("  slot %#lx: not mapped",(unsigned long)slot); return -1; }
  if (!(prot&PROT_WRITE) && mprotect((void*)page,pg,prot|PROT_WRITE)){ lg("  slot %#lx: mprotect: %s",(unsigned long)slot,strerror(errno)); return -1; }
  __atomic_store_n((uintptr_t*)slot,val,__ATOMIC_SEQ_CST);
  if (!(prot&PROT_WRITE)) mprotect((void*)page,pg,prot);
  return 0; }
static int arm(void){
  if (!g_valid){ lg("arm: REFUSED (landmarks not validated)"); return -1; }
  if (load_family()){ lg("arm: REFUSED (car family unknown)"); return -1; }
  if (g_generic){
    g_arm_wall=wall_ms(); int done=0;
    for (int i=0;i<g_ngen;i++){ uintptr_t s=G[i].slot;
      if (*(uintptr_t*)s==G[i].hook){ G[i].on=1; done++; continue; }
      if (*(uintptr_t*)s!=G[i].real){ lg("arm[generic]: slot %#lx holds %#lx not %#lx - skipped",(unsigned long)s,(unsigned long)*(uintptr_t*)s,(unsigned long)G[i].real); continue; }
      if (write_slot(s,G[i].hook) || *(uintptr_t*)s!=G[i].hook){ lg("arm[generic]: FAILED writing slot %#lx",(unsigned long)s); continue; }
      G[i].on=1; done++; }
    if (!done){ lg("arm[generic]: no call GOT slot hooked"); return -1; }
    g_armed=1;
    lg("ARMED (generic): %s family, %d/%d call GOT slot(s) -> hook; AppNavi's 0x%03X/0x%03X/0x%03X/0x%03X/0x%03X/0x%03X(no route) + TP 0x%03X/0x%03X/0x%03X are dropped while %s is fresh",
       g_fam,done,g_ngen,MUTE_IDS[0],MUTE_IDS[1],MUTE_IDS[2],MUTE_IDS[3],MUTE_IDS[4],MUTE_IDS[5],MUTE_IDS[6],MUTE_IDS[7],MUTE_IDS[8],P_FLAG);
    return 0; }
  uintptr_t s=A+A_GOT_CALL;
  if (*(uintptr_t*)s==HOOK){ g_armed=1; lg("arm: already armed"); return 0; }
  if (*(uintptr_t*)s!=g_real_call){ lg("arm: REFUSED slot holds %#lx",(unsigned long)*(uintptr_t*)s); return -1; }
  o_call=(call_t)g_real_call; o_callp=(callp_t)g_real_call; g_arm_wall=wall_ms();
  if (write_slot(s,HOOK) || *(uintptr_t*)s!=HOOK){ lg("arm: FAILED writing the slot"); return -1; }
  g_armed=1;
  lg("ARMED: %s family, GOT %#lx -> hook; AppNavi's 0x%03X/0x%03X/0x%03X/0x%03X/0x%03X/0x%03X(no route) + TP 0x%03X/0x%03X/0x%03X are dropped while %s is fresh",
     g_fam,(unsigned long)s,MUTE_IDS[0],MUTE_IDS[1],MUTE_IDS[2],MUTE_IDS[3],MUTE_IDS[4],MUTE_IDS[5],MUTE_IDS[6],MUTE_IDS[7],MUTE_IDS[8],P_FLAG);
  return 0; }
static void disarm(const char *why){
  g_armed=0;                                     /* the hook passes everything from now on, even if the slot stays */
  if (g_generic){
    for (int i=0;i<g_ngen;i++){ if (!G[i].on) continue; uintptr_t s=G[i].slot;
      if (*(uintptr_t*)s==G[i].hook){ if (!write_slot(s,G[i].real)){ G[i].on=0; lg("HOOK REMOVED: slot %#lx restored (%s)",(unsigned long)s,why); }
                                      else lg("disarm[generic]: FAILED restoring slot %#lx (hook stays, passing everything)",(unsigned long)s); } }
    return; }
  uintptr_t s=A+A_GOT_CALL;
  if (g_valid && *(uintptr_t*)s==HOOK){
    if (!write_slot(s,g_real_call)) lg("HOOK REMOVED: GOT %#lx restored (%s)",(unsigned long)s,why);
    else lg("disarm: FAILED restoring the slot (hook stays, passing everything)"); }
  else lg("disarm (%s): slot not ours / not armed",why); }

/* ---------------------------------------------------------------- worker */
static void status(void){
  lg("STATUS pid=%d fw=%s fam=%s valid=%d armed=%d muting=%d passed=%lu dropped %03X=%lu %03X=%lu %03X=%lu %03X=%lu %03X=%lu %03X=%lu %03X=%lu %03X=%lu %03X=%lu",
     (int)getpid(),F?F->name:(g_generic?"generic":"?"),g_fam,g_valid,g_armed,g_mute,g_pass,MUTE_IDS[0],g_drop[0],MUTE_IDS[1],g_drop[1],MUTE_IDS[2],g_drop[2],MUTE_IDS[3],g_drop[3],
     MUTE_IDS[4],g_drop[4],MUTE_IDS[5],g_drop[5],MUTE_IDS[6],g_drop[6],MUTE_IDS[7],g_drop[7],MUTE_IDS[8],g_drop[8]); }
static void handle_cmd(char *c){
  while (*c && isspace((unsigned char)*c)) c++;
  c[strcspn(c,"\r\n")]=0; if (!*c) return;
  lg("cmd: %s",c);
  if (!strcmp(c,"status")) status();
  else if (!strcmp(c,"arm")){ if (!g_valid) g_valid=validate()==0; arm(); status(); }
  else if (!strcmp(c,"disarm")){ disarm("cmd"); status(); }
  else lg("cmd: unknown (status|arm|disarm)"); }
static void *worker(void *a){
  (void)a; const char *fifo="/tmp/navi_mute.cmd"; struct stat st;
  if (stat(fifo,&st)) { if (!mkfifo(fifo,0666)) chmod(fifo,0666); }
  int fd=open(fifo,O_RDWR|O_NONBLOCK|O_CLOEXEC);
  lg("worker: ready; commands -> %s (%s)",fifo,fd>=0?"open":strerror(errno));
  char acc[256]; size_t al=0; long last=mono_ms(); int was=0;
  for (;;){
    struct pollfd p={fd,POLLIN,0};
    if (fd>=0 && poll(&p,1,250)>0 && (p.revents&POLLIN)){
      ssize_t n=read(fd,acc+al,sizeof acc-1-al);
      if (n>0){ al+=(size_t)n; acc[al]=0; char *nl; while ((nl=strchr(acc,'\n'))){ *nl=0; handle_cmd(acc); size_t used=(size_t)(nl+1-acc); memmove(acc,nl+1,al-used+1); al-=used; }
                if (al>=sizeof acc-1) al=0; } }
    else if (fd<0) usleep(250000);
    if (g_armed){ int m=muting();
      if (m!=was){ was=m; lg("%s",m?"MUTING: nav-follow shows phone guidance (Android Auto / CarPlay) - AppNavi's cluster frames are dropped"
                                    :"UNMUTED: no phone guidance on the cluster - AppNavi's frames pass again"); status(); } }
    if (mono_ms()-last>=60000){ last=mono_ms(); if (was) status(); } }
  return NULL; }

__attribute__((constructor)) static void navimute_init(void){
  const char *lp=getenv("NAVI_MUTE_LOG"); g_log=fopen(lp?lp:"/tmp/navi_mute.log","ae");
  if (!g_log){ mkdir("/run/ndg_navimute",0777); g_log=fopen("/run/ndg_navimute/navi_mute.log","ae"); }
  if (getenv("NAVI_MUTE_FLAG")) P_FLAG=getenv("NAVI_MUTE_FLAG");    /* host tests only (a path) */
  lg("=== navi_mute shim v2 LOADED into pid %d ===",(int)getpid());
  int r=validate();
  if (!r){ g_valid=1; arm(); } else lg("landmarks NOT validated -> NOTHING hooked (inert)");
  pthread_t t; pthread_attr_t at; pthread_attr_init(&at); pthread_attr_setdetachstate(&at,PTHREAD_CREATE_DETACHED);
  if (pthread_create(&t,&at,worker,NULL)) lg("ERROR: no worker thread");
  pthread_attr_destroy(&at);
  status(); }

/* host tests: the decision function on real Qt objects (no AppNavi needed) */
EXPORT int navi_mute_probe(const void *method, const void *qvariant){ if (!strcmp(g_fam,"?")) load_family(); return mute_slot(method,qvariant); }
