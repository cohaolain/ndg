/*
 * aa_nav_shim.c -> bin/aa_nav.so : Android Auto turn-by-turn RECEIVER for the cluster (RAM-only, read-only on the car side)
 * ------------------------------------------------------------------------------------------------------------------
 * Hyundai Inster EV, Gen5W S5W_L firmware 260128, x86-64, glibc 2.25. Loaded into the RUNNING AppProjection by ndg_inject
 * (same injector + discipline as ev_aa_model.so). Sibling of the EV shim, not an extension of it: separate failure
 * domain, separate arm/disarm, no shared slots.
 *
 * WHAT IT DOES
 *   The factory receiver has a complete NavigationStatus endpoint (libreceiver-lib) and the head-unit library creates it
 *   in CAndroidAutoMain::initOptionalServices ONLY if main+0x80831 is set, which only
 *   setInstanceINavigationStatusServiceCB() does - and AppProjection never calls it (MurzzZ PLAN s5: "disabled in the
 *   checked configuration"). We:
 *     1. let the FACTORY code create + register + advertise the endpoint: for the duration of one initOptionalServices
 *        call we set the flag byte, call the original, and put the flag back (MurzzZ: "original initialization is still
 *        called"; main+0x80831 / +0x80128 are their Appendix B landmarks). The factory advertises it as
 *        NavigationStatusService { minimum_interval_ms 1000, type ENUM } -> the phone sends turn events, no images.
 *     2. read every navigation message ourselves (endpoint vtable routeMessage slot), with a bounded protobuf parser
 *        (aa_nav_parse.h), and NEVER forward the nav messages to the factory handlers: those post into
 *        CAndroidAutoMain's callback chain whose AppProjection callback (main+0x800a8 -> +0x50) was never registered.
 *     3. write the result to a small RAM record /tmp/.ndg_aa_nav.json (1 Hz heartbeat + on every message). CANService
 *        nav-follow is the only thing that turns it into CAN frames. This .so has NO CAN / MICOM / D-Bus code at all.
 *     4. optionally (AA_NAV_START=1, default) send the factory's own NavigationStatusStart (0x8001, the "instrument
 *        cluster start") once per session, 1 s after the channel opened, from our worker thread (the same
 *        queueOutgoing path the EV shim uses for its sensor batches).
 *
 * SLOTS (all values checked before the swap; original kept; disarm restores; validated vs sha256 124796e1.. / 11048155..)
 *   liblinux-head-unit  GOT 0x29eb38 JUMP_SLOT  CAndroidAutoMain::initOptionalServices 0x4b1b0   -> hk_ios
 *     (sole caller CAndroidAutoMain::init(unsigned) @0x509f3 `call 21180 <..@plt>`; PLT 0x21180 = jmp *0x29eb38)
 *   libreceiver-lib     _ZTV24NavigationStatusEndpoint 0x40aa70:
 *     [0] 0x40aa80 D1 0xe59a0  [1] 0x40aa88 D0 0xe5920        -> forget the endpoint before it is freed
 *     [2] 0x40aa90 onChannelClosed 0xd97e0                     -> link down -> record says inactive at once
 *     [4] 0x40aaa0 onChannelOpened 0xd9760                     -> remember the live endpoint, schedule 0x8001
 *     [5] 0x40aaa8 routeMessage 0xe5510                        -> parse 0x8003..0x8007 ourselves
 *   The routeMessage hook is STICKY: 'disarm' stops parsing and stops creating endpoints, but while an endpoint that
 *   our flag created is alive, nav messages are still swallowed (returned 0) instead of reaching the factory handlers.
 *
 * AA VERSION (night): with AA_NAV_AAP16=1 (default) 'arm' sets the minor byte of the factory version request
 *   (Controller::sendVersionRequest 0xf2e73: c6 40 05 05 -> 06, exact-bytes guard, restored by disarm / 'aap16 off') so the
 *   phone may send the rich AAP 1.6 navigation messages 0x8006/0x8007 (destination, ETA, lanes, waypoints), for wired AND
 *   wireless. The phone's answer is logged by a log-only hook on the GOT slot of Controller::handleVersionResponse (0x419958).
 * NEWEST PROTOCOL (AA_NAV_LATEST=1, EXPERIMENT, untested on a car, off by default; needs AA_NAV_AAP16=1): ask for the newest
 *   version the phone knows (6.2 as of Android Auto 18.2; AA_NAV_VER=M.m asks for another one, to find the step that breaks)
 *   by also writing the major byte (0xf2e6b: c6 40 03 01). From 5.1 the phone sends message types receiver-lib 1.5 does not
 *   know; the factory answers those with "unexpected message" (routeMessage returns 0xffffff03 -> MessageRouter::routeMessage
 *   tail-jumps to sendUnexpectedMessage) and the phone then ends the session. So, only in this mode, two more GOT slots:
 *     0x417840 MessageRouter::routeMessage (sole caller ChannelManager::queueIncoming 0xeaee1)  -> note channel/type/body
 *     0x4177e0 MessageRouter::sendUnexpectedMessage                                               -> inside that call: LOG the
 *       message ("UNHANDLED ...") and DISCARD it instead of telling the phone; anywhere else (channel-control messages,
 *       sessions that asked for 1.x) the factory function runs unchanged.
 *   Not installed (and the request stays 1.x) unless both slots and their code landmarks validate.
 * DISCOVERY: every 0x8006/0x8007 (and any other 0x8008..0x80FF message on the nav channel) is logged as a decoded field tree
 *   ("DUMP #n"), deduplicated per type (0x8007 at most every 15 s), at most AA_NAV_DUMP (4000) lines. The log alternates
 *   between <log> and <log>.1 (both pre-created by 86) at 4 MiB; it is never truncated in place.
 * CONTROL (RAM): FIFO /tmp/aa_nav.cmd  status | arm | disarm | reload | dump | aap16 on | aap16 off | rich on | rich off | latest on | latest off
 *   CONFIG /tmp/aa_nav.conf (KEY=VALUE):  AA_NAV_AUTOARM(1)  AA_NAV_START(1)  AA_NAV_RAWLOG(200 = hex-log the first N raw
 *          nav messages, 0 = off)  AA_NAV_CREATE(1: let initOptionalServices create the endpoint)  AA_NAV_AAP16(1)  AA_NAV_DUMP(4000)
 *          AA_NAV_RICH(0; 1 = ask for AAP 1.7 instead of 1.6, the "more steps / new fields" experiment)
 *          AA_NAV_LATEST(0; 1 = ask for the newest version + discard unknown messages)  AA_NAV_VER(M.m, with AA_NAV_LATEST=1)
 * DISCOVERY+: "NEW FIELD(S)" when a nav message carries a field the public proto does not have (its path goes into the
 *   record's "unk"), "MULTI-STEP" when the phone first sends more than one step (steps 2/3: mv2/road2/lanes2.. in the record).
 *   LOG /tmp/aa_nav.log (fallback /run/ndg_aanav/aa_nav.log)   RECORD /tmp/.ndg_aa_nav.json (in place, fixed-size write)
 * The .so is never dlclose()d.
 */
#define _GNU_SOURCE
#include <ctype.h>
#include <dlfcn.h>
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
#include "aa_nav_parse.h"

#define EXPORT __attribute__((visibility("default")))

/* ---------------------------------------------------------------- libreceiver-lib landmarks (B = base) */
#define R_ROUTE      0x0e5510UL  /* _ZN24NavigationStatusEndpoint12routeMessageEhtRK10shared_ptrI8IoBufferE */
#define R_ADI        0x0e5180UL  /* _ZN24NavigationStatusEndpoint16addDiscoveryInfoEP24ServiceDiscoveryResponse */
#define R_START      0x0e5780UL  /* _ZN24NavigationStatusEndpoint5startEv (sends 0x8001) */
#define R_OPENED     0x0d9760UL  /* _ZN20ProtocolEndpointBase15onChannelOpenedEh */
#define R_CLOSED     0x0d97e0UL  /* _ZN20ProtocolEndpointBase15onChannelClosedEh */
#define R_D1         0x0e59a0UL  /* ~NavigationStatusEndpoint complete (local) */
#define R_D0         0x0e5920UL  /* ~NavigationStatusEndpoint deleting (local) */
#define R_VTBL       0x40aa70UL  /* _ZTV24NavigationStatusEndpoint */
#define R_VPTR       (R_VTBL + 0x10)
#define RS_D1        0x40aa80UL
#define RS_D0        0x40aa88UL
#define RS_CLOSED    0x40aa90UL
#define RS_OPENED    0x40aaa0UL
#define RS_ROUTE     0x40aaa8UL
#define RS_ADI       0x40aab8UL  /* identity check only */
/* AA protocol version (AAP 1.6 for the rich 0x8006/0x8007 navigation messages; MurzzZ ran 1.6 on these exact binaries) */
#define R_SENDVER    0x0f2e30UL  /* _ZN10Controller18sendVersionRequestEv: builds 00 01 00 01 00 05 */
#define R_VERMINOR   0x0f2e73UL  /* c6 40 05 05 = movb $0x5,0x5(%rax): the minor version byte is at +3 (0xf2e76) */
#define R_VERMAJOR   0x0f2e6bUL  /* c6 40 03 01 = movb $0x1,0x3(%rax): the major version byte is at +3 (0xf2e6e) */
/* AA_NAV_LATEST: messages the 1.5 receiver does not know (MessageRouter, see the header) */
#define R_MRROUTE    0x0d3200UL  /* _ZN13MessageRouter12routeMessageEhRK10shared_ptrI8IoBufferE */
#define R_UNEXP      0x0d3120UL  /* _ZN13MessageRouter21sendUnexpectedMessageEh (queues 00 ff on the channel) */
#define RS_MRROUTE   0x417840UL  /* .got JUMP_SLOT, PLT 0xcd340 */
#define RS_UNEXP     0x4177e0UL  /* .got JUMP_SLOT, PLT 0xcd280 */
#define R_MR_CMP     0x0d326dUL  /* 3d 03 ff ff ff 74 44 = cmp $0xffffff03,%eax; je d32b8 (the endpoint said "unexpected") */
#define R_MR_TAIL    0x0d32d7UL  /* e9 a4 9f ff ff = jmp cd280 <sendUnexpectedMessage@plt> */
#define R_MR_IO      0x0d324aUL  /* 48 8b 42 08 48 8b 70 10 48 03 30 = IoBuffer* at sp+8, type at data+off (as P_ROUTE_IO) */
static const unsigned char P_MRROUTE[16]={0x41,0x55,0x41,0x54,0x55,0x53,0x48,0x83,0xec,0x18,0x64,0x48,0x8b,0x04,0x25,0x28};
static const unsigned char P_UNEXP[16]  ={0x41,0x54,0x49,0x89,0xfc,0x55,0x48,0x8d,0x0d,0xab,0xdb,0x0d,0x00,0x53,0x48,0x8d};
static const unsigned char P_MR_CMP[7]  ={0x3d,0x03,0xff,0xff,0xff,0x74,0x44};
static const unsigned char P_MR_TAIL[5] ={0xe9,0xa4,0x9f,0xff,0xff};
static const unsigned char P_MR_IO[11]  ={0x48,0x8b,0x42,0x08,0x48,0x8b,0x70,0x10,0x48,0x03,0x30};
#define R_HVR        0x0f2fc0UL  /* _ZN10Controller21handleVersionResponseEPvm (phone's answer: major BE16, minor BE16, status) */
#define RS_HVR       0x419958UL  /* .got JUMP_SLOT of handleVersionResponse (sole caller 0xf3d49 via PLT 0xd1570), BIND_NOW */
static const unsigned char P_HVR[16]   ={0x41,0x57,0x48,0x8d,0x15,0xe7,0xf1,0x0b,0x00,0x41,0x56,0x49,0x89,0xfe,0x41,0x55};
static const unsigned char P_SENDVER[4]={0x55,0x48,0x89,0xfd};
static const unsigned char P_ROUTE[16] ={0x41,0x55,0x41,0x54,0x49,0x89,0xfc,0x55,0x53,0x48,0x83,0xec,0x58,0x64,0x48,0x8b};
static const unsigned char P_START[16] ={0x55,0x53,0x48,0x89,0xfb,0x48,0x83,0xec,0x58,0x64,0x48,0x8b,0x04,0x25,0x28,0x00};
static const unsigned char P_OPENED[16]={0x48,0x83,0xec,0x18,0x40,0x88,0x77,0x09,0x64,0x48,0x8b,0x04,0x25,0x28,0x00,0x00};
static const unsigned char P_CLOSED[16]={0x48,0x83,0xec,0x18,0x64,0x48,0x8b,0x04,0x25,0x28,0x00,0x00,0x00,0x48,0x89,0x44};
static const unsigned char P_D1[16]    ={0x53,0x48,0x83,0xec,0x10,0x64,0x48,0x8b,0x04,0x25,0x28,0x00,0x00,0x00,0x48,0x89};
static const unsigned char P_D0[16]    ={0x53,0x48,0x89,0xfb,0x48,0x83,0xec,0x10,0x64,0x48,0x8b,0x04,0x25,0x28,0x00,0x00};
/* routeMessage body: the IoBuffer arithmetic we replicate (mov 0x8(%rcx),%rax; mov 0x10(%rax),%rcx; mov (%rax),%rsi;
   mov 0x18(%rax),%rax; lea 0x2(%rsi,%rcx,1),%r13; sub $0x2,%rax; sub %rcx,%rax) + the 0x8004 compare */
static const unsigned char P_ROUTE_IO[33]={0x48,0x8b,0x41,0x08,0x48,0x8b,0x48,0x10,0x48,0x8b,0x30,0x48,0x8b,0x40,0x18,0x4c,0x8d,0x6c,0x0e,0x02,
                                           0x48,0x83,0xe8,0x02,0x48,0x29,0xc8,0x48,0x89,0xc3,0x66,0x81,0xfa};
#define R_ROUTE_IO   0x0e552dUL
/* endpoint object (operator new 0x48 in initOptionalServices @0x4b967): +0x08 channel open, +0x09 channel id,
   +0x10 MessageRouter*, +0x20 minimum_interval 1000, +0x30 type 2 (ENUM) */
#define EP_OPEN  0x08
#define EP_CH    0x09
#define EP_ROUTER 0x10
#define EP_TYPE  0x30

/* ---------------------------------------------------------------- liblinux-head-unit landmarks (L = base) */
#define L_IOS        0x04b1b0UL  /* _ZN16CAndroidAutoMain20initOptionalServicesEPh */
#define L_SETNAVCB   0x046770UL  /* _ZN16CAndroidAutoMain37setInstanceINavigationStatusServiceCBEP26INavigationStatusServiceCB */
#define L_NAVINIT    0x059710UL  /* _ZN29LinuxNavigationStatusEndpoint4initEv */
#define L_MAINVT     0x29cb70UL  /* _ZTV16CAndroidAutoMain */
#define L_MAINVPTR   (L_MAINVT + 0x10)
#define LS_IOS       0x29eb38UL  /* .got JUMP_SLOT initOptionalServices */
#define L_PLT_IOS    0x021180UL
#define L_CALLSITE   0x0509f3UL
#define M_NAVFLAG    0x80831UL   /* uint8: create the NavigationStatus endpoint */
#define M_NAVWRAP    0x80128UL   /* LinuxNavigationStatusEndpoint* (0x30) */
static const unsigned char P_IOS[16]   ={0x41,0x57,0x41,0x56,0x41,0x55,0x41,0x54,0x55,0x48,0x89,0xf5,0x53,0x48,0x89,0xfb};
static const struct { uintptr_t at; unsigned char b[13]; int n; const char *what; } LCTX[] = {
  { 0x04b1f4, {0x80,0xbb,0x31,0x08,0x08,0x00,0x00,0x0f,0x85,0x27,0x07,0x00,0x00}, 13, "initOptionalServices: cmpb $0,0x80831(%rbx); jne 4b928" },
  { 0x04b97c, {0x4c,0x8b,0xab,0x28,0x01,0x08,0x00}, 7, "initOptionalServices: mov 0x80128(%rbx),%r13 (old endpoint)" },
  { 0x04b9fe, {0x4c,0x89,0xa3,0x28,0x01,0x08,0x00}, 7, "initOptionalServices: mov %r12,0x80128(%rbx) (new endpoint)" },
  { 0x046790, {0xc6,0x87,0x31,0x08,0x08,0x00,0x01}, 7, "setInstanceINavigationStatusServiceCB: movb $1,0x80831(%rdi)" },
  { 0x0509f3, {0xe8,0x88,0x07,0xfd,0xff}, 5, "CAndroidAutoMain::init: call 21180 <initOptionalServices@plt>" },
};

/* ---------------------------------------------------------------- logging */
static FILE *g_log; static char g_logpath[256]; static int g_logalt, g_log_full; static pthread_mutex_t g_log_mx = PTHREAD_MUTEX_INITIALIZER;
static void lg(const char *fmt, ...){
  if (!g_log) return;
  struct timespec ts; clock_gettime(CLOCK_REALTIME,&ts); struct tm tm; localtime_r(&ts.tv_sec,&tm);
  pthread_mutex_lock(&g_log_mx);
  /* : the old rename()-rotation failed on the car (AppProjection may not rename a root-owned file in sticky /tmp)
     and fell back to TRUNCATING -> the whole drive log was lost. Now: two files that 86 pre-creates (<log> and <log>.1,
     0666, SMACK '*'); at 4 MiB we switch to the other one (opened "w": truncating needs only write permission). If that
     fails we never truncate: we keep appending, only the bulk lines (RAW/DUMP) stop (g_log_full). */
  if (!g_log_full && ftell(g_log) > 4*1024*1024){
    char o[300]; int alt = g_logalt ^ 1; if (alt) snprintf(o,sizeof o,"%s.1",g_logpath); else snprintf(o,sizeof o,"%s",g_logpath);
    FILE *n = g_logpath[0] ? fopen(o,"we") : NULL;
    if (n){ fprintf(g_log,"[log continues in %s]\n",o); fclose(g_log); g_log=n; g_logalt=alt; fprintf(g_log,"[log switched here at 4 MiB; the previous part is in the other file]\n"); }
    else { g_log_full=1; fprintf(g_log,"[log at 4 MiB and %s not writable: RAW/DUMP lines stop, nothing is truncated]\n",o); } }
  fprintf(g_log,"[aa-nav %02d:%02d:%02d.%03ld] ",tm.tm_hour,tm.tm_min,tm.tm_sec,ts.tv_nsec/1000000);
  va_list ap; va_start(ap,fmt); vfprintf(g_log,fmt,ap); va_end(ap); fputc('\n',g_log); fflush(g_log);
  pthread_mutex_unlock(&g_log_mx); }
static long mono_ms(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec*1000L+t.tv_nsec/1000000; }
static long wall_ms(void){ struct timespec t; clock_gettime(CLOCK_REALTIME,&t); return t.tv_sec*1000L+t.tv_nsec/1000000; }

/* ---------------------------------------------------------------- config */
static int g_autoarm=1, g_send_start=1, g_rawlog=200, g_create=1, g_aap16=1, g_dump_max=4000, g_rich, g_latest;
#define VER_LATEST 0x602u                    /* 6.2: the highest version Android Auto 18.2 answers with */
static unsigned g_ver_latest=VER_LATEST;      /* (major<<8)|minor asked for with AA_NAV_LATEST=1 */
static const char *P_JSON = "/tmp/.ndg_aa_nav.json";
static void set_kv(const char *k, const char *v){
  if (!strcmp(k,"AA_NAV_AUTOARM")) g_autoarm=atoi(v);
  else if (!strcmp(k,"AA_NAV_START")) g_send_start=atoi(v);
  else if (!strcmp(k,"AA_NAV_RAWLOG")){ int x=atoi(v); g_rawlog = x<0?0 : x>5000?5000 : x; }
  else if (!strcmp(k,"AA_NAV_CREATE")) g_create=atoi(v);
  else if (!strcmp(k,"AA_NAV_AAP16")) g_aap16=atoi(v)!=0;
  else if (!strcmp(k,"AA_NAV_RICH")) g_rich=atoi(v)==1;
  else if (!strcmp(k,"AA_NAV_LATEST")) g_latest=atoi(v)==1;
  else if (!strcmp(k,"AA_NAV_VER")){ int a=0,b=-1;      /* M.m above 1.7, e.g. 4.5 / 5.0 / 5.1 / 6.0: which step breaks? */
    g_ver_latest = (sscanf(v,"%d.%d",&a,&b)==2 && a>=1 && a<=99 && b>=0 && b<=99 && ((unsigned)a<<8|(unsigned)b)>0x107) ? ((unsigned)a<<8|(unsigned)b) : VER_LATEST; }
  else if (!strcmp(k,"AA_NAV_DUMP")){ int x=atoi(v); g_dump_max = x<0?0 : x>20000?20000 : x; } }
static void load_config(void){
  static const char *keys[]={"AA_NAV_AUTOARM","AA_NAV_START","AA_NAV_RAWLOG","AA_NAV_CREATE","AA_NAV_AAP16","AA_NAV_DUMP","AA_NAV_RICH","AA_NAV_LATEST","AA_NAV_VER"};
  for (unsigned i=0;i<sizeof keys/sizeof keys[0];i++){ const char *e=getenv(keys[i]); if (e) set_kv(keys[i],e); }
  if (getenv("AA_NAV_JSON")) P_JSON=getenv("AA_NAV_JSON");      /* host tests only (a path, nothing else) */
  FILE *f=fopen("/tmp/aa_nav.conf","r");
  if (f){ char line[256]; while (fgets(line,sizeof line,f)){ line[strcspn(line,"\r\n")]=0; char *eq=strchr(line,'='); if (!eq||line[0]=='#') continue; *eq=0; set_kv(line,eq+1); } fclose(f); }
  lg("config: autoarm=%d send_start(0x8001)=%d rawlog=%d create_endpoint=%d aap16=%d rich(1.7)=%d latest=%d(%u.%u) dump=%d record=%s",g_autoarm,g_send_start,g_rawlog,g_create,g_aap16,g_rich,g_latest,g_ver_latest>>8,g_ver_latest&255,g_dump_max,P_JSON); }

/* ---------------------------------------------------------------- resolution + validation */
typedef int (*route_t)(void *self, unsigned char ch, unsigned short type, const void *sp);
typedef void (*chan_t)(void *self, unsigned char ch);
typedef void (*dtor_t)(void *self);
typedef void (*start_t)(void *self);
typedef unsigned long (*ios_t)(void *main, unsigned char *ch);
static uintptr_t B, L; static int g_valid;
static int g_um_ok;                           /* AA_NAV_LATEST landmarks (checked apart: they never block the nav receiver) */
static start_t p_start;

static int base_cb(struct dl_phdr_info *i, size_t s, void *d){
  (void)s; (void)d; const char *n=i->dlpi_name; if (!n) return 0; const char *sl=strrchr(n,'/'); const char *b=sl?sl+1:n;
  if (!strcmp(b,"libreceiver-lib.so")) B=i->dlpi_addr; else if (!strcmp(b,"liblinux-head-unit.so")) L=i->dlpi_addr;
  return 0; }
static int check_syms(const char *lib, uintptr_t base, const char *const *names, const uintptr_t *rvas, int n){
  void *h=dlopen(lib,RTLD_LAZY|RTLD_NOLOAD); if (!h){ lg("LANDMARK FAIL %s mapped but dlopen(NOLOAD): %s",lib,dlerror()); return 0; }
  int ok=1; for (int i=0;i<n;i++){ void *a=dlsym(h,names[i]); if ((uintptr_t)a!=base+rvas[i]){ lg("LANDMARK FAIL %s dlsym=%p expected=%#lx",names[i],a,(unsigned long)(base+rvas[i])); ok=0; } }
  dlclose(h); return ok; }
static int bytes_at(uintptr_t a, const unsigned char *b, size_t n, const char *what){
  if (memcmp((void*)a,b,n)){ lg("LANDMARK FAIL %s @%#lx bytes differ",what,(unsigned long)a); return 0; } return 1; }
static int resolve_and_validate(void){
  B=L=0; dl_iterate_phdr(base_cb,NULL);
  if (!B || !L) return -1;
  static const char *const rn[]={"_ZN24NavigationStatusEndpoint12routeMessageEhtRK10shared_ptrI8IoBufferE",
    "_ZN24NavigationStatusEndpoint16addDiscoveryInfoEP24ServiceDiscoveryResponse","_ZN24NavigationStatusEndpoint5startEv",
    "_ZN20ProtocolEndpointBase15onChannelOpenedEh","_ZN20ProtocolEndpointBase15onChannelClosedEh","_ZTV24NavigationStatusEndpoint"};
  static const uintptr_t rr[]={R_ROUTE,R_ADI,R_START,R_OPENED,R_CLOSED,R_VTBL};
  static const char *const ln[]={"_ZN16CAndroidAutoMain20initOptionalServicesEPh",
    "_ZN16CAndroidAutoMain37setInstanceINavigationStatusServiceCBEP26INavigationStatusServiceCB",
    "_ZN29LinuxNavigationStatusEndpoint4initEv","_ZTV16CAndroidAutoMain"};
  static const uintptr_t lr[]={L_IOS,L_SETNAVCB,L_NAVINIT,L_MAINVT};
  int ok = check_syms("libreceiver-lib.so",B,rn,rr,6);
  { static const char *const vn[]={"_ZN10Controller18sendVersionRequestEv","_ZN10Controller21handleVersionResponseEPvm"};
    static const uintptr_t vr[]={R_SENDVER,R_HVR}; ok &= check_syms("libreceiver-lib.so",B,vn,vr,2); }
  ok &= bytes_at(B+R_HVR,P_HVR,16,"handleVersionResponse prologue");
  ok &= bytes_at(B+R_SENDVER,P_SENDVER,4,"sendVersionRequest prologue");
  ok &= check_syms("liblinux-head-unit.so",L,ln,lr,4);
  ok &= bytes_at(B+R_ROUTE,P_ROUTE,16,"routeMessage prologue");
  ok &= bytes_at(B+R_ROUTE_IO,P_ROUTE_IO,sizeof P_ROUTE_IO,"routeMessage IoBuffer arithmetic");
  ok &= bytes_at(B+R_START,P_START,16,"start() prologue");
  ok &= bytes_at(B+R_OPENED,P_OPENED,16,"onChannelOpened prologue");
  ok &= bytes_at(B+R_CLOSED,P_CLOSED,16,"onChannelClosed prologue");
  ok &= bytes_at(B+R_D1,P_D1,16,"~NavigationStatusEndpoint D1 prologue");
  ok &= bytes_at(B+R_D0,P_D0,16,"~NavigationStatusEndpoint D0 prologue");
  ok &= bytes_at(L+L_IOS,P_IOS,16,"initOptionalServices prologue");
  for (unsigned i=0;i<sizeof LCTX/sizeof LCTX[0];i++) ok &= bytes_at(L+LCTX[i].at,LCTX[i].b,(size_t)LCTX[i].n,LCTX[i].what);
  { const unsigned char *pl=(const unsigned char*)(L+L_PLT_IOS); int32_t d; memcpy(&d,pl+2,4);
    if (pl[0]!=0xff || pl[1]!=0x25 || L_PLT_IOS+6+(long)d != (long)LS_IOS){ lg("LANDMARK FAIL PLT 0x21180 is not jmp *0x29eb38"); ok=0; } }
  if (*(uintptr_t*)(B+RS_ADI)!=B+R_ADI){ lg("LANDMARK FAIL nav vtable[7] addDiscoveryInfo = %#lx",(unsigned long)*(uintptr_t*)(B+RS_ADI)); ok=0; }
  if (!ok) return -3;
  { static const char *const un[]={"_ZN13MessageRouter12routeMessageEhRK10shared_ptrI8IoBufferE","_ZN13MessageRouter21sendUnexpectedMessageEh"};
    static const uintptr_t ur[]={R_MRROUTE,R_UNEXP}; static const unsigned char pmaj[3]={0xc6,0x40,0x03};
    int u = check_syms("libreceiver-lib.so",B,un,ur,2);
    u &= bytes_at(B+R_MRROUTE,P_MRROUTE,16,"MessageRouter::routeMessage prologue");
    u &= bytes_at(B+R_MR_IO,P_MR_IO,sizeof P_MR_IO,"MessageRouter::routeMessage IoBuffer access");
    u &= bytes_at(B+R_MR_CMP,P_MR_CMP,sizeof P_MR_CMP,"MessageRouter::routeMessage cmp $0xffffff03");
    u &= bytes_at(B+R_MR_TAIL,P_MR_TAIL,sizeof P_MR_TAIL,"MessageRouter::routeMessage jmp sendUnexpectedMessage@plt");
    u &= bytes_at(B+R_UNEXP,P_UNEXP,16,"sendUnexpectedMessage prologue");
    u &= bytes_at(B+R_VERMAJOR,pmaj,3,"sendVersionRequest major byte context");
    g_um_ok=u; if (!u) lg("AA_NAV_LATEST landmarks NOT validated: the newest-protocol experiment stays off (navigation is not affected)"); }
  p_start=(start_t)(B+R_START);
  lg("landmarks VALIDATED: libreceiver-lib base=%#lx liblinux-head-unit base=%#lx (route=%#lx ios=%#lx navvtbl=%#lx mainvptr=%#lx)",
     (unsigned long)B,(unsigned long)L,(unsigned long)(B+R_ROUTE),(unsigned long)(L+L_IOS),(unsigned long)(B+R_VTBL),(unsigned long)(L+L_MAINVPTR));
  return 0; }

/* ---------------------------------------------------------------- state */
static pthread_mutex_t g_mx = PTHREAD_MUTEX_INITIALIZER;      /* guards everything below */
static nav_state_t g_nav;
static void *volatile g_ep;               /* live NavigationStatusEndpoint (ours) */
static void *g_wrap;                      /* the LinuxNavigationStatusEndpoint our flag made (main+0x80128) */
static void *volatile g_our_ep;           /* its NavigationStatusEndpoint (wrapper+0x10) */
static volatile int g_armed, g_route_sticky, g_link;
static unsigned long g_gen, g_rec, g_raw_logged;
static long g_open_at=-1, g_last_msg=-1; static int g_started;
static int g_fd=-1;
static int g_aap_maj=-1, g_aap_min=-1;     /* the phone's answer to our version request (this connection) */
static unsigned long g_dumps; static uint32_t g_last_h[256];   /* discovery dump count + last body hash per type 0x80xx */
static void nav_reinit(void){ nav_init(&g_nav); g_nav.aap_major=g_aap_maj; g_nav.aap_minor=g_aap_min; }

static void write_record_locked(void){
  char buf[4096]; long now=mono_ms();
  int n=nav_json(&g_nav,buf,sizeof buf,++g_rec,now,wall_ms(),g_last_msg<0?-1:now-g_last_msg,g_link,g_gen);
  if (n<=0 || n>=(int)sizeof buf-1) return;
  memset(buf+n,' ',sizeof buf-1-(size_t)n); buf[sizeof buf-1]='\n';   /* fixed 4096 B: no truncate, one pwrite */
  if (g_fd<0) g_fd=open(P_JSON,O_WRONLY|O_CREAT|O_CLOEXEC,0644);
  if (g_fd>=0 && pwrite(g_fd,buf,sizeof buf,0)!=(ssize_t)sizeof buf){ close(g_fd); g_fd=-1; } }

static int is_ep(void *p){ return p && *(uintptr_t*)p==B+R_VPTR; }
static int is_main(void *p){ return p && *(uintptr_t*)p==L+L_MAINVPTR; }
/* the AA version the head unit asks for = two immediates in Controller::sendVersionRequest; here (major<<8)|minor */
static unsigned ver_cur(void){ return (unsigned)*(volatile unsigned char*)(B+R_VERMAJOR+3)<<8 | *(volatile unsigned char*)(B+R_VERMINOR+3); }

/* ---------------------------------------------------------------- hooks */
static route_t o_route; static chan_t o_opened, o_closed; static dtor_t o_d1, o_d0; static ios_t o_ios;

static uint32_t fnv(const uint8_t *p, long n){ uint32_t h=2166136261u; for (long i=0;i<n;i++){ h^=p[i]; h*=16777619u; } return h^(uint32_t)n; }
/* discovery: every field of the rich messages (and of any other message on the nav channel), deduplicated per type, bounded */
static long g_dump_t[256]; static unsigned long g_bad_logged, g_min_n[5]; static long g_min_t;
static void dump_msg(unsigned short type, const uint8_t *body, long len){
  if (!g_dump_max || g_dumps>=(unsigned long)g_dump_max || !body || len<0 || g_log_full) return;
  uint32_t h=fnv(body,len); unsigned k=type&0xFF; if (g_last_h[k]==h) return;
  /* 0x8007 (position) changes every second: one dump per 15 s is enough to learn its fields; everything else on change */
  long now=mono_ms(); if ((type==0x8007 || type==0x8005) && g_dump_t[k] && now-g_dump_t[k]<15000) return;
  g_last_h[k]=h; g_dump_t[k]=now;
  char o[1800]; pb_dump(body,(size_t)len,o,sizeof o);
  g_dumps++; lg("DUMP #%lu 0x%04x len=%ld: %s%s",g_dumps,type,len,o,g_dumps==(unsigned long)g_dump_max?"  [AA_NAV_DUMP limit reached]":""); }
static int hk_route(void *self, unsigned char ch, unsigned short type, const void *sp){
  if (!is_ep(self)) return o_route(self,ch,type,sp);
  if (type<0x8003 || type>0x8007){
    if (type>=0x8008 && type<=0x80FF && g_armed){                /* unknown nav-service message: log it, the factory decides */
      const void *io = sp ? *(void *const*)((const char*)sp+8) : NULL;
      if (io){ const uint8_t *data=*(const uint8_t *const*)io; long off=*(const long*)((const char*)io+0x10), end=*(const long*)((const char*)io+0x18);
               long ln=end-2-off; if (ln>=0 && ln<=65536){ pthread_mutex_lock(&g_mx); dump_msg(type,data+off+2,ln); pthread_mutex_unlock(&g_mx); } } }
    return o_route(self,ch,type,sp); }
  int ours = self==g_our_ep;   /* made by our flag: its factory callbacks lead to an unset AppProjection CB */
  if (!g_armed) return ours ? 0 : o_route(self,ch,type,sp);   /* sticky: swallow, never reach the factory nav callbacks */
  const uint8_t *body=NULL; long len=-1;
  const void *io = sp ? *(void *const*)((const char*)sp+8) : NULL;          /* shared_ptr<IoBuffer>: {count*, IoBuffer*} */
  if (io){ const uint8_t *data=*(const uint8_t *const*)io; long off=*(const long*)((const char*)io+0x10), end=*(const long*)((const char*)io+0x18);
           len=end-2-off; body=data+off+2; }
  pthread_mutex_lock(&g_mx);
  if (g_ep!=self){ g_ep=self; }
  size_t unk_was=strlen(g_nav.unk); int steps_was=g_nav.nsteps;
  int r = (body && len>=0 && len<=65536) ? nav_feed(&g_nav,type,body,(size_t)len) : -1;
  if (r==-1 && !(body && len>=0)) g_nav.bad++;
  if (r==0){                                             /* discovery: what the phone sends beyond the public proto */
    if (strlen(g_nav.unk)!=unk_was)
      lg("NEW FIELD(S) not in the public proto, 0x%04x: unk='%s' (see the DUMP line for values; AA %d.%d, req %u.%u)",type,g_nav.unk,
         g_aap_maj,g_aap_min,ver_cur()>>8,ver_cur()&255);
    if (type==0x8006 && g_nav.nsteps>1 && steps_was<2)
      lg("MULTI-STEP: the phone sent %d steps (step 2 type %d lanes '%s', step 3 type %d) - AA %d.%d, req %u.%u",g_nav.nsteps,g_nav.mvn[0],
         g_nav.lanesn[0],g_nav.mvn[1],g_aap_maj,g_aap_min,ver_cur()>>8,ver_cur()&255); }
  g_last_msg=mono_ms();
  if (g_raw_logged < (unsigned long)g_rawlog && body && len>=0 && !g_log_full){
    char hx[3*256+8]; int k=0; for (long i=0;i<len && i<256;i++) k+=snprintf(hx+k,sizeof hx-k,"%02x ",body[i]);
    g_raw_logged++; lg("RAW #%lu 0x%04x len=%ld ch=%u: %s%s",g_raw_logged,type,len,ch,hx,len>256?"...":""); }
  if (body && len>=0) dump_msg(type,body,len);           /* every nav message type (1.5 and 1.6+), deduplicated, bounded */
  g_min_n[type-0x8003]++;
  if (r==0) lg("NAV 0x%04x -> active=%d %s(%d) side=%d dist=%ld m road='%s' dest=%ld m eta=%s/%ld s name='%s' angle=%d exit=%d disp=%ld/%d%s%s%s%s",type,g_nav.active,
               nav_type_name(g_nav.mv),g_nav.mv,g_nav.side,g_nav.dist_m,g_nav.road,g_nav.dest_m,g_nav.eta_hhmm,g_nav.eta_s,g_nav.dest_name,
               g_nav.angle,g_nav.exit_no,g_nav.disp_e3,g_nav.disp_unit,
               g_nav.lanes[0]?" lanes=":"",g_nav.lanes,g_nav.ndest>1?" stops=":"",g_nav.ndest>1?g_nav.wps:"");
  else { lg("NAV 0x%04x len=%ld DROPPED (malformed; state unchanged, %lu dropped so far)",type,len,g_nav.bad);
         if (body && len>=0 && g_bad_logged<50){                 /* the bytes, so we can see why (bounded: 50 x 512 B) */
           char hx[3*512+8]; int k=0; for (long i=0;i<len && i<512;i++) k+=snprintf(hx+k,sizeof hx-k,"%02x ",body[i]);
           g_bad_logged++; lg("BAD #%lu 0x%04x len=%ld: %s%s",g_bad_logged,type,len,hx,len>512?"...":""); } }
  write_record_locked();
  pthread_mutex_unlock(&g_mx);
  return ours ? 0 : o_route(self,ch,type,sp); }

static void hk_opened(void *self, unsigned char ch){
  o_opened(self,ch);
  if (!is_ep(self)) return;
  pthread_mutex_lock(&g_mx);
  g_ep=self; g_link=1; g_gen++; g_open_at=mono_ms(); g_started=0; nav_reinit(); g_raw_logged=0; write_record_locked();
  pthread_mutex_unlock(&g_mx);
  lg("NAV CHANNEL OPENED ch=%u endpoint=%p type=%d (2=ENUM) gen=%lu - the phone sees the navigation-status service",ch,self,*(int*)((char*)self+EP_TYPE),g_gen); }
static void hk_closed(void *self, unsigned char ch){
  if (is_ep(self)){ pthread_mutex_lock(&g_mx); g_link=0; nav_reinit(); g_nav.active=0; write_record_locked(); pthread_mutex_unlock(&g_mx);
                    lg("NAV CHANNEL CLOSED ch=%u (record -> inactive: the follower clears the cluster)",ch); }
  o_closed(self,ch); }
static void forget(void *self){
  if (g_ep!=self && g_our_ep!=self) return;
  pthread_mutex_lock(&g_mx);
  if (g_our_ep==self) g_our_ep=NULL;
  if (g_ep==self){ g_ep=NULL; g_link=0; nav_reinit(); g_nav.active=0; write_record_locked(); lg("endpoint %p destroyed (session ended)",self); }
  pthread_mutex_unlock(&g_mx); }
static void hk_d1(void *self){ forget(self); o_d1(self); }
static void hk_d0(void *self){ forget(self); o_d0(self); }

static int page_prot(uintptr_t a);
/* ---- AA_NAV_LATEST: LOG + DISCARD the messages receiver-lib 1.5 has no handler for (header: NEWEST PROTOCOL).
   hk_mrroute notes what is being routed; if the endpoint answers "unexpected" the factory router tail-jumps to
   sendUnexpectedMessage = hk_unexp, still inside hk_mrroute's call on the same thread: that is the only case we swallow. */
typedef int (*mrroute_t)(void *router, unsigned char ch, const void *sp);
typedef int (*unexp_t)(void *router, unsigned char ch);
static mrroute_t o_mrroute; static unexp_t o_unexp;
static int g_um_on;                           /* both slots hooked */
static volatile int g_sess_hi;                /* this connection was opened with a request above 1.7 */
static volatile int g_um_in; static pthread_t g_um_tid;
static unsigned short g_um_type; static const uint8_t *g_um_body; static long g_um_len;
static pthread_mutex_t g_um_mx = PTHREAD_MUTEX_INITIALIZER;
#define UM_KINDS 32
static struct { unsigned char ch; unsigned short type; unsigned long n; } g_um_seen[UM_KINDS];
static int g_um_nseen, g_um_over; static unsigned long g_um_total, g_um_min;
static int hk_mrroute(void *router, unsigned char ch, const void *sp){
  if (!g_sess_hi) return o_mrroute(router,ch,sp);
  const void *io = sp ? *(void *const*)((const char*)sp+8) : NULL;          /* shared_ptr<IoBuffer>, as hk_route */
  g_um_type=0; g_um_body=NULL; g_um_len=-1;
  if (io){ const uint8_t *data=*(const uint8_t *const*)io; long off=*(const long*)((const char*)io+0x10), end=*(const long*)((const char*)io+0x18);
           if (data && off>=0 && end-off>=2 && end-off<=0x400000){ g_um_type=(unsigned short)(data[off]<<8|data[off+1]); g_um_body=data+off+2; g_um_len=end-off-2; } }
  g_um_tid=pthread_self(); g_um_in=1;
  int r=o_mrroute(router,ch,sp);
  g_um_in=0;
  return r; }
static int hk_unexp(void *router, unsigned char ch){
  if (!g_um_in || !pthread_equal(g_um_tid,pthread_self())) return o_unexp(router,ch);   /* channel-control path: factory */
  unsigned short type=g_um_type; long len=g_um_len; const uint8_t *body=g_um_body;
  pthread_mutex_lock(&g_um_mx);
  int k; for (k=0;k<g_um_nseen;k++) if (g_um_seen[k].ch==ch && g_um_seen[k].type==type) break;
  if (k==g_um_nseen && k<UM_KINDS){ g_um_seen[k].ch=ch; g_um_seen[k].type=type; g_um_seen[k].n=0; g_um_nseen++; }
  unsigned long n = k<UM_KINDS ? ++g_um_seen[k].n : 0, tot=++g_um_total; g_um_min++;
  int over = k>=UM_KINDS && !g_um_over; if (over) g_um_over=1;
  pthread_mutex_unlock(&g_um_mx);
  if (over) lg("UNHANDLED: more than %d different channel/type pairs - further kinds are discarded and counted only",UM_KINDS);
  if (n && (n<=3 || n==10 || n==100 || n==1000 || n%10000==0)){           /* bounded: the first 3 of a kind in full, then milestones */
    char hx[3*48+8]="", pd[700]="";
    if (n<=3 && body && len>0 && !g_log_full){ int q=0; for (long i=0;i<len && i<48;i++) q+=snprintf(hx+q,sizeof hx-(size_t)q,"%02x ",body[i]);
      if (len<=4096) pb_dump(body,(size_t)len,pd,sizeof pd); }
    lg("UNHANDLED ch=%u type=0x%04x len=%ld #%lu (%lu in all): receiver-lib 1.5 has no handler - DISCARDED, the phone is not told (factory: 'unexpected message', which ends the session)%s%s%s%s%s",
       ch,type,len,n,tot,hx[0]?" | hex: ":"",hx,len>48&&hx[0]?"...":"",pd[0]?" | fields: ":"",pd); }
  return 0; }
static int um_install(void); static void um_remove(const char *why);

typedef unsigned long (*hvr_t)(void *ctrl, void *data, unsigned long len);
static hvr_t o_hvr;
static unsigned long hk_hvr(void *ctrl, void *data, unsigned long len){
  if (data && len>=4 && len<=64){ const uint8_t *d=(const uint8_t*)data; int maj=d[0]<<8|d[1], mi=d[2]<<8|d[3], st=len>=6?(d[4]<<8|d[5]):-1;
    pthread_mutex_lock(&g_mx); g_aap_maj=maj; g_aap_min=mi; g_nav.aap_major=maj; g_nav.aap_minor=mi; pthread_mutex_unlock(&g_mx);
    unsigned req=ver_cur(); g_sess_hi = req>0x107 && g_um_on;
    lg("AA VERSION: head unit asked for %u.%u, the phone answered %d.%d status %d (%s)%s",req>>8,req&255,maj,mi,st,
       (maj>1 || mi>=6)?"AAP 1.6+: the phone may send the rich 0x8006/0x8007 navigation messages":"AAP 1.5: only the old 0x8004/0x8005 (no destination)",
       g_sess_hi?" | AA_NAV_LATEST: messages the 1.5 receiver does not know are logged (UNHANDLED) and discarded for this connection":
       req>0x107?" | WARN: above 1.7 without the unknown-message hooks (not set by this receiver)":""); }
  else lg("AA VERSION: response len=%lu (not decoded)",len);
  return o_hvr(ctrl,data,len); }
/* AAP 1.6: one byte in Controller::sendVersionRequest (exact-bytes guard, restorable, same as the wireless helper's 'ver16').
   AA_NAV_RICH=1 asks for 1.7 instead (experiment: more than one step / new fields?). AA_NAV_LATEST=1 asks for g_ver_latest
   (6.2) and needs the major byte too; only with the unknown-message hooks in place. 'off' puts back the value we found
   (1.5, or the helper's 1.6), and only if nobody changed it since we wrote it. Versions here are (major<<8)|minor. */
static int g_aap_patched; static unsigned g_aap_found, g_aap_set;
static int ver_write(unsigned v){
  long pg=sysconf(_SC_PAGESIZE); uintptr_t am=B+R_VERMAJOR+3, an=B+R_VERMINOR+3, page=am&~(uintptr_t)(pg-1);
  size_t span=(size_t)(((an&~(uintptr_t)(pg-1))-page)+(uintptr_t)pg); int prot=page_prot(am), prot2=page_prot(an);
  if (prot<0 || prot2!=prot || mprotect((void*)page,span,PROT_READ|PROT_WRITE|PROT_EXEC)){ lg("AAP16: mprotect failed: %s",strerror(errno)); return -1; }
  /* the two bytes are not written at once: keep the value in between at major >= the old one (the hooks are in place then) */
  if ((v>>8)>1){ *(volatile unsigned char*)am=(unsigned char)(v>>8); *(volatile unsigned char*)an=(unsigned char)v; }
  else         { *(volatile unsigned char*)an=(unsigned char)v; *(volatile unsigned char*)am=(unsigned char)(v>>8); }
  mprotect((void*)page,span,prot);
  return 0; }
static void aap16_apply(int on){
  if (!g_valid) return;
  volatile unsigned char *c=(volatile unsigned char*)(B+R_VERMINOR), *cm=(volatile unsigned char*)(B+R_VERMAJOR);
  unsigned cur=ver_cur();
  if (!(c[0]==0xc6 && c[1]==0x40 && c[2]==0x05 && cm[0]==0xc6 && cm[1]==0x40 && cm[2]==0x03 && ((cur>=0x105 && cur<=0x107) || (g_aap_patched && cur==g_aap_set)))){
    lg("AAP16: REFUSED, context bytes %02x %02x %02x %02x / %02x %02x %02x %02x (want c6 40 05 05|06|07 and c6 40 03 01, or the version this receiver set)",
       c[0],c[1],c[2],c[3],cm[0],cm[1],cm[2],cm[3]); return; }
  if (!on){
    if (!g_aap_patched){ if (cur!=0x105) lg("AAP16: off, but %u.%u was set by someone else (wireless helper 'ver16') - left alone",cur>>8,cur&255); um_remove("off"); return; }
    g_aap_patched=0;
    if (cur!=g_aap_set){ lg("AAP16: off, but the request was changed to %u.%u by someone else since - left alone",cur>>8,cur&255); return; }
    if (ver_write(g_aap_found)) return;
    lg("AAP16: AA version request now %u.%u (%s) - applies at the NEXT phone connection",g_aap_found>>8,g_aap_found&255,
       g_aap_found==0x105?"factory 1.5 restored":"restored as found: set by the wireless helper");
    um_remove("off");
    return; }
  unsigned want = g_rich ? 0x107 : 0x106, found;
  if (g_latest){ if (!um_install()) want=g_ver_latest;
                 else lg("AAP16: AA_NAV_LATEST not applied (the unknown-message hooks are not in place) - asking for %u.%u",want>>8,want&255); }
  if (cur==want){ if (g_aap_patched) g_aap_set=cur; lg("AAP16: version request already %u.%u%s",cur>>8,cur&255,g_aap_patched?"":" (set by the wireless helper; left to it)"); }
  else {
    found=g_aap_found;
    if (!g_aap_patched){ if (cur>want){ lg("AAP16: version request is %u.%u (set by someone else) - left alone",cur>>8,cur&255); return; } found=cur; }
    if (ver_write(want)) return;
    g_aap_found=found; g_aap_set=want; g_aap_patched=1;
    lg("AAP16: AA version request now %u.%u (%s) - applies at the NEXT phone connection",want>>8,want&255,
       want>0x107?"AA_NAV_LATEST experiment, untested: the newest protocol; unknown messages are logged as UNHANDLED and discarded":
       want==0x107?"AA_NAV_RICH experiment: 1.7, the value the phone answers anyway; looking for more steps / new fields":"rich navigation messages"); }
  if (want<=0x107) um_remove("the request is 1.x");
}
static unsigned long hk_ios(void *main, unsigned char *ch){
  if (g_armed && g_create && !is_main(main)) lg("initOptionalServices: object %p is not a CAndroidAutoMain (vptr %#lx) -> untouched",main,main?(unsigned long)*(uintptr_t*)main:0UL);
  if (!g_armed || !g_create || !is_main(main)) return o_ios(main,ch);
  volatile unsigned char *flag=(unsigned char*)main+M_NAVFLAG; void **wrap=(void**)((char*)main+M_NAVWRAP);
  if (*flag){ lg("initOptionalServices: factory nav flag already set (someone registered a nav callback) -> not touching it"); return o_ios(main,ch); }
  if (*wrap && *wrap!=g_wrap){ lg("initOptionalServices: REFUSED - main+0x80128 holds a foreign endpoint %p",*wrap); return o_ios(main,ch); }
  *flag=1;
  unsigned long r=o_ios(main,ch);
  *flag=0;
  g_wrap=*wrap;
  lg("initOptionalServices(main=%p): NAV ENDPOINT CREATED by the factory code (wrapper=%p endpoint=%p) rc=%lu - advertised at this connection's service discovery",
     main,g_wrap,g_wrap?*(void**)((char*)g_wrap+0x10):NULL,r&0xff);
  void *ep = g_wrap ? *(void**)((char*)g_wrap+0x10) : NULL;
  if (is_ep(ep)){ pthread_mutex_lock(&g_mx); g_our_ep=ep; g_ep=ep; pthread_mutex_unlock(&g_mx); g_route_sticky=1; }
  else lg("initOptionalServices: WARN no NavigationStatusEndpoint at wrapper+0x10 (%p)",ep);
  return r; }

/* ---------------------------------------------------------------- slot patching (as ev_aa_model_shim.c) */
typedef struct { const char *name; uintptr_t *base; uintptr_t slot, orig; void *hook; void **save; int on; } hookdef;
static hookdef H[] = {   /* arm order: lifecycle first, routeMessage, then the endpoint creator last */
  { "nav vtbl[0] D1",              &B, RS_D1,     R_D1,     (void*)hk_d1,     (void**)&o_d1,     0 },
  { "nav vtbl[1] D0",              &B, RS_D0,     R_D0,     (void*)hk_d0,     (void**)&o_d0,     0 },
  { "nav vtbl[2] onChannelClosed", &B, RS_CLOSED, R_CLOSED, (void*)hk_closed, (void**)&o_closed, 0 },
  { "nav vtbl[4] onChannelOpened", &B, RS_OPENED, R_OPENED, (void*)hk_opened, (void**)&o_opened, 0 },
  { "nav vtbl[5] routeMessage",    &B, RS_ROUTE,  R_ROUTE,  (void*)hk_route,  (void**)&o_route,  0 },
  { "GOT initOptionalServices",    &L, LS_IOS,    L_IOS,    (void*)hk_ios,    (void**)&o_ios,    0 },
  { "GOT handleVersionResponse",   &B, RS_HVR,    R_HVR,    (void*)hk_hvr,    (void**)&o_hvr,    0 },   /* log only */
};
#define NH ((int)(sizeof H/sizeof H[0]))
#define IDX_ROUTE 4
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
/* AA_NAV_LATEST slots: installed only while the newest protocol is asked for; sendUnexpectedMessage first (without the
   other one it is the factory function), removed in the reverse order, kept while a connection that asked for > 1.7 lives */
static hookdef U[] = {
  { "GOT sendUnexpectedMessage",       &B, RS_UNEXP,   R_UNEXP,   (void*)hk_unexp,   (void**)&o_unexp,   0 },
  { "GOT MessageRouter::routeMessage", &B, RS_MRROUTE, R_MRROUTE, (void*)hk_mrroute, (void**)&o_mrroute, 0 },
};
static int um_install(void){
  if (g_um_on) return 0;
  if (!g_um_ok){ lg("UNHANDLED hooks: REFUSED (landmarks not validated)"); return -1; }
  for (int i=0;i<2;i++){ uintptr_t cur=*(uintptr_t*)(B+U[i].slot); if (U[i].on) continue;
    if (cur!=B+U[i].orig){ lg("UNHANDLED hooks: REFUSED %s slot %#lx holds %#lx, expected the original %#lx",U[i].name,(unsigned long)(B+U[i].slot),(unsigned long)cur,(unsigned long)(B+U[i].orig)); return -1; } }
  for (int i=0;i<2;i++){ uintptr_t sl=B+U[i].slot; if (U[i].on) continue; *U[i].save=(void*)*(uintptr_t*)sl;
    if (write_slot(sl,(uintptr_t)U[i].hook) || *(uintptr_t*)sl!=(uintptr_t)U[i].hook){ lg("UNHANDLED hooks: FAILED writing %s - rolling back",U[i].name);
      for (int j=i-1;j>=0;j--) if (!write_slot(B+U[j].slot,(uintptr_t)*U[j].save)) U[j].on=0;
      return -1; }
    U[i].on=1; lg("HOOK INSTALLED %-28s slot %#lx: %#lx -> %#lx",U[i].name,(unsigned long)sl,(unsigned long)(uintptr_t)*U[i].save,(unsigned long)(uintptr_t)U[i].hook); }
  g_um_on=1; return 0; }
static void um_remove(const char *why){
  if (!U[0].on && !U[1].on) return;
  if (g_sess_hi){ lg("UNHANDLED hooks kept (%s): the current connection asked for a version above 1.7, its unknown messages are still discarded; removed by a later 'disarm' / 'latest off' after the next connection",why); return; }
  for (int i=1;i>=0;i--){ uintptr_t sl=B+U[i].slot; if (!U[i].on) continue;
    if (*(uintptr_t*)sl!=(uintptr_t)U[i].hook){ lg("UNHANDLED hooks: %s slot holds %#lx (not ours) - left alone",U[i].name,(unsigned long)*(uintptr_t*)sl); U[i].on=0; continue; }
    if (!write_slot(sl,(uintptr_t)*U[i].save)){ U[i].on=0; lg("HOOK REMOVED %-28s slot %#lx restored (%s)",U[i].name,(unsigned long)sl,why); }
    else lg("UNHANDLED hooks: FAILED restoring %s",U[i].name); }
  g_um_on = U[0].on && U[1].on; }
static void disarm(const char *why);
static int arm(void){
  if (!g_valid){ lg("arm: REFUSED (landmarks not validated)"); return -1; }
  for (int i=0;i<NH;i++){ if (H[i].on) continue; uintptr_t cur=*(uintptr_t*)(*H[i].base+H[i].slot), want=*H[i].base+H[i].orig;
    if (cur!=want){ lg("arm: REFUSED %s slot %#lx holds %#lx, expected the original %#lx",H[i].name,(unsigned long)(*H[i].base+H[i].slot),(unsigned long)cur,(unsigned long)want); return -1; } }
  g_armed=1;
  for (int i=0;i<NH;i++){ if (H[i].on) continue; uintptr_t s=*H[i].base+H[i].slot, orig=*(uintptr_t*)s; *H[i].save=(void*)orig;
    if (write_slot(s,(uintptr_t)H[i].hook) || *(uintptr_t*)s!=(uintptr_t)H[i].hook){ lg("arm: FAILED writing %s - rolling back",H[i].name); disarm("arm failure"); return -1; }
    H[i].on=1; lg("HOOK INSTALLED %-28s slot %#lx: %#lx -> %#lx",H[i].name,(unsigned long)s,(unsigned long)orig,(unsigned long)(uintptr_t)H[i].hook); }
  lg("ARMED: the next Android Auto connection gets the navigation-status service (factory endpoint, ENUM type)");
  if (g_aap16) aap16_apply(1);
  return 0; }
static void disarm(const char *why){
  g_armed=0;
  if (g_aap_patched) aap16_apply(0);
  for (int i=NH-1;i>=0;i--){
    if (!H[i].on) continue;
    /* sticky route + lifecycle hooks while an endpoint our flag created is alive (nav messages must not reach the
       factory handlers); they are removed by a later 'disarm' once it is gone */
    if (g_our_ep && i<=IDX_ROUTE){ lg("disarm: keeping %s (endpoint %p alive; nav messages are swallowed, not parsed)",H[i].name,g_our_ep); continue; }
    uintptr_t s=*H[i].base+H[i].slot;
    if (*(uintptr_t*)s!=(uintptr_t)H[i].hook){ lg("disarm: %s slot holds %#lx (not ours) - left alone",H[i].name,(unsigned long)*(uintptr_t*)s); H[i].on=0; continue; }
    if (!write_slot(s,(uintptr_t)*H[i].save)){ H[i].on=0; lg("HOOK REMOVED %-28s slot %#lx restored",H[i].name,(unsigned long)s); }
    else lg("disarm: FAILED restoring %s",H[i].name); }
  pthread_mutex_lock(&g_mx); nav_reinit(); g_nav.active=0; write_record_locked(); pthread_mutex_unlock(&g_mx);
  lg("disarm (%s): parsing off, record inactive",why); }

/* ---------------------------------------------------------------- worker */
static void status(void){
  void *ep=g_ep;
  lg("STATUS pid=%d armed=%d aap_req=%u.%u latest=%d unk_hooks=%d%d hi=%d unhandled=%lu phone=%d.%d hooks=%d%d%d%d%d%d%d ep=%p open=%d ch=%d link=%d gen=%lu active=%d mv=%d dist=%ld dest=%ld msgs=%lu/%lu/%lu/%lu/%lu bad=%lu start_sent=%d",
     (int)getpid(),g_armed,g_valid?ver_cur()>>8:0,g_valid?ver_cur()&255:0,g_latest,U[0].on,U[1].on,g_sess_hi,g_um_total,g_aap_maj,g_aap_min,H[0].on,H[1].on,H[2].on,H[3].on,H[4].on,H[5].on,H[6].on,ep,ep?*(volatile unsigned char*)((char*)ep+EP_OPEN):-1,
     ep?*(unsigned char*)((char*)ep+EP_CH):-1,g_link,g_gen,g_nav.active,g_nav.mv,g_nav.dist_m,g_nav.dest_m,
     g_nav.n[0],g_nav.n[1],g_nav.n[2],g_nav.n[3],g_nav.n[4],g_nav.bad,g_started); }
static void handle_cmd(char *c){
  while (*c && isspace((unsigned char)*c)) c++;
  c[strcspn(c,"\r\n")]=0; if (!*c) return;
  lg("cmd: %s",c);
  if (!strcmp(c,"status")) status();
  else if (!strcmp(c,"arm")){ if (!g_valid) g_valid=resolve_and_validate()==0; arm(); status(); }
  else if (!strcmp(c,"disarm")){ disarm("cmd"); status(); }
  else if (!strcmp(c,"reload")){ load_config(); if (g_armed) aap16_apply(g_aap16); }
  else if (!strcmp(c,"rich on")){ g_rich=1; if (g_armed && g_aap16) aap16_apply(1); else lg("rich: stored (applies with aap16 on + armed)"); }
  else if (!strcmp(c,"rich off")){ g_rich=0; if (g_armed && g_aap16) aap16_apply(1); }
  else if (!strcmp(c,"latest on")){ g_latest=1; if (g_armed && g_aap16) aap16_apply(1); else lg("latest: stored (applies with aap16 on + armed)"); }
  else if (!strcmp(c,"latest off")){ g_latest=0; if (g_armed && g_aap16) aap16_apply(1); }
  else if (!strcmp(c,"aap16 on")){ g_aap16=1; aap16_apply(1); }
  else if (!strcmp(c,"aap16 off")){ g_aap16=0; aap16_apply(0); }
  else if (!strcmp(c,"dump")){ pthread_mutex_lock(&g_mx); write_record_locked(); pthread_mutex_unlock(&g_mx); status(); }
  else lg("cmd: unknown (status|arm|disarm|reload|dump|aap16 on|aap16 off|rich on|rich off|latest on|latest off)"); }
static void tick(void){
  pthread_mutex_lock(&g_mx);
  void *ep=g_ep;
  int open = ep && is_ep(ep) && *(volatile unsigned char*)((char*)ep+EP_OPEN);
  if (!open && g_link){ g_link=0; g_nav.active=0; lg("nav channel no longer open -> record inactive"); }
  /* NavigationStatusStart (0x8001) once per session, >= 1 s after the open, from this thread (queueOutgoing copies) */
  if (open && g_armed && g_send_start && !g_started && g_open_at>=0 && mono_ms()-g_open_at>=1000 && *(void**)((char*)ep+EP_ROUTER)){
    g_started=1; pthread_mutex_unlock(&g_mx);
    p_start(ep); lg("sent NavigationStatusStart (0x8001) via the factory NavigationStatusEndpoint::start()");
    pthread_mutex_lock(&g_mx); }
  if (g_armed) write_record_locked();       /* 1 Hz heartbeat: freshness = this .so is alive in AppProjection */
  /* one summary line a minute while the nav channel is open: a gap in the phone's messages is obvious in the log */
  if (g_min_t==0) g_min_t=mono_ms();
  if (mono_ms()-g_min_t>=60000){ g_min_t=mono_ms();
    if (g_link || g_um_min || g_min_n[0]+g_min_n[1]+g_min_n[2]+g_min_n[3]+g_min_n[4])
      lg("MINUTE: phone msgs 8003=%lu 8004=%lu 8005=%lu 8006=%lu 8007=%lu (last 60 s) | total bad=%lu dumps=%lu | AA phone=%d.%d req=%u.%u unhandled=%lu | link=%d active=%d mv=%d dest=%ld m",
         g_min_n[0],g_min_n[1],g_min_n[2],g_min_n[3],g_min_n[4],g_nav.bad,g_dumps,g_aap_maj,g_aap_min,
         ver_cur()>>8,ver_cur()&255,g_um_min,g_link,g_nav.active,g_nav.mv,g_nav.dest_m);
    memset(g_min_n,0,sizeof g_min_n); g_um_min=0; }
  pthread_mutex_unlock(&g_mx); }
static void *worker(void *a){
  (void)a; const char *fifo="/tmp/aa_nav.cmd"; struct stat st;
  if (stat(fifo,&st)) { if (!mkfifo(fifo,0666)) chmod(fifo,0666); }
  int fd=open(fifo,O_RDWR|O_NONBLOCK|O_CLOEXEC);
  lg("worker: ready; commands -> %s (%s)",fifo,fd>=0?"open":strerror(errno));
  char acc[512]; size_t al=0; long last=0, last_try=0; int gave_up=0;
  for (;;){
    if (!g_valid && !gave_up && mono_ms()-last_try>=1000){ last_try=mono_ms(); int r=resolve_and_validate();
      if (!r){ g_valid=1; if (g_autoarm) arm(); status(); } else if (r<-1){ lg("worker: landmarks invalid -> staying inert"); gave_up=1; } }
    struct pollfd p={fd,POLLIN,0};
    if (fd>=0 && poll(&p,1,250)>0 && (p.revents&POLLIN)){
      ssize_t n=read(fd,acc+al,sizeof acc-1-al);
      if (n>0){ al+=(size_t)n; acc[al]=0; char *nl; while ((nl=strchr(acc,'\n'))){ *nl=0; handle_cmd(acc); size_t used=(size_t)(nl+1-acc); memmove(acc,nl+1,al-used+1); al-=used; }
                if (al>=sizeof acc-1) al=0; } }
    else if (fd<0) usleep(250000);
    if (mono_ms()-last>=1000){ last=mono_ms(); if (g_valid) tick(); } }
  return NULL; }

__attribute__((constructor)) static void aanav_init(void){
  const char *lp=getenv("AA_NAV_LOG"); snprintf(g_logpath,sizeof g_logpath,"%s",lp?lp:"/tmp/aa_nav.log"); g_log=fopen(g_logpath,"ae");
  if (!g_log){ mkdir("/run/ndg_aanav",0777); snprintf(g_logpath,sizeof g_logpath,"/run/ndg_aanav/aa_nav.log"); g_log=fopen(g_logpath,"ae"); }
  char exe[256]=""; ssize_t n=readlink("/proc/self/exe",exe,sizeof exe-1); if (n>0) exe[n]=0;
  lg("=== aa_nav shim v1 LOADED into pid %d (%s) ===",(int)getpid(),exe);
  nav_init(&g_nav); g_nav.active=0;
  load_config();
  int r=resolve_and_validate();
  if (!r){ g_valid=1; if (g_autoarm) arm(); else lg("autoarm=0: send 'arm'"); }
  else if (r==-1) lg("libreceiver-lib / liblinux-head-unit not mapped yet; worker retries every second");
  else lg("landmarks NOT validated -> NOTHING hooked (inert)");
  pthread_t t; pthread_attr_t a; pthread_attr_init(&a); pthread_attr_setdetachstate(&a,PTHREAD_CREATE_DETACHED);
  if (pthread_create(&t,&a,worker,NULL)) lg("ERROR: no worker thread");
  pthread_attr_destroy(&a);
  status(); }

/* host tests: bit 0 valid, 1 armed, 2 endpoint live, 3 route sticky */
EXPORT int aa_nav_state(void){ return (g_valid?1:0)|(g_armed?2:0)|(g_ep?4:0)|(g_route_sticky?8:0)|(g_our_ep?16:0); }
