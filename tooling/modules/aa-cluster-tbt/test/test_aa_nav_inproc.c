/* In-process host test of bin/aa_nav.so against the REAL 260128 libreceiver-lib.so + liblinux-head-unit.so, run under the
 * car's own ld-linux/glibc 2.25 (test_aa_nav.sh does that). No phone, no CAN, no D-Bus:
 *   - the real initOptionalServices runs through its real GOT slot (what CAndroidAutoMain::init does) on a zeroed
 *     CAndroidAutoMain-sized object with the real vptr -> must create the factory NavigationStatusEndpoint (ENUM type)
 *   - the endpoint's real vtable is then driven: onChannelOpened, routeMessage(0x8003..0x8007 fixtures), onChannelClosed,
 *     a second session (factory deletes + recreates the endpoint), a foreign endpoint (refused), disarm (sticky), D0.
 * Usage (via test_aa_nav.sh): harness <aa_nav.so> <dir>   ; prints PASS/FAIL lines, exit 0 = all pass */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <link.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>

static int pass, fail;
#define OK(c, ...) do{ if (c){ pass++; printf("  PASS  inproc: "); } else { fail++; printf("  FAIL  inproc: "); } printf(__VA_ARGS__); printf("\n"); fflush(stdout); }while(0)
static uintptr_t B, L;
static int cb(struct dl_phdr_info *i, size_t s, void *d){ (void)s;(void)d; const char *n=i->dlpi_name; if (!n) return 0;
  if (strstr(n,"libreceiver-lib.so")) B=i->dlpi_addr; if (strstr(n,"liblinux-head-unit.so")) L=i->dlpi_addr; return 0; }
static char g_dir[512];
static char *rec(void){ static char b[4096]; char p[600]; snprintf(p,sizeof p,"%s/nav.json",g_dir); int fd=open(p,O_RDONLY); if (fd<0) return ""; int n=(int)read(fd,b,sizeof b-1); close(fd); b[n<0?0:n]=0; return b; }
static int has(const char *k){ return strstr(rec(),k)!=NULL; }
static void cmd(const char *c){ int fd=open("/tmp/aa_nav.cmd",O_WRONLY|O_NONBLOCK); if (fd>=0){ (void)!write(fd,c,strlen(c)); (void)!write(fd,"\n",1); close(fd); } usleep(600000); }
static int logcount2(const char *k, const char *k2){ char p[600]; snprintf(p,sizeof p,"%s/aa_nav.log",g_dir); FILE *f=fopen(p,"r"); if (!f) return 0; char l[4096]; int n=0; while (fgets(l,sizeof l,f)) if (strstr(l,k) && strstr(l,k2)) n++; fclose(f); return n; }
static int logcount(const char *k){ char p[600]; snprintf(p,sizeof p,"%s/aa_nav.log",g_dir); FILE *f=fopen(p,"r"); if (!f) return 0; char l[2048]; int n=0; while (fgets(l,sizeof l,f)) if (strstr(l,k)) n++; fclose(f); return n; }

typedef struct { uint8_t *data; long cap, off, end; } iobuf_t;
typedef struct { int *cnt; iobuf_t *p; } sp_t;
typedef int (*route_t)(void*, unsigned char, unsigned short, const sp_t*);
typedef void (*chan_t)(void*, unsigned char);
typedef void (*dtor_t)(void*);
typedef unsigned long (*ios_t)(void*, unsigned char*);
static int route(void *ep, unsigned short type, const uint8_t *body, size_t n){
  static uint8_t buf[4096]; int cnt=1; iobuf_t io={buf,sizeof buf,5,0}; sp_t sp={&cnt,&io};
  buf[5]=(uint8_t)(type>>8); buf[6]=(uint8_t)type; memcpy(buf+7,body,n); io.end=5+2+(long)n;
  route_t f=(route_t)(*(uintptr_t**)ep)[5]; return f(ep,7,type,&sp); }
static size_t hex(const char *h, uint8_t *o){ size_t n=0; unsigned b; while (*h && sscanf(h,"%2x",&b)==1){ o[n++]=(uint8_t)b; h+=2; } return n; }

int main(int argc, char **argv){
  if (argc<3) return 2; snprintf(g_dir,sizeof g_dir,"%s",argv[2]);
  /* AppProjection links these itself; the head-unit libraries rely on them being global (as in the real process) */
  dlopen("libdlt.so.2",RTLD_NOW|RTLD_GLOBAL); dlopen("libusb-1.0.so.0",RTLD_NOW|RTLD_GLOBAL);
  void *hr=dlopen("libreceiver-lib.so",RTLD_NOW|RTLD_GLOBAL), *hl=dlopen("liblinux-head-unit.so",RTLD_NOW|RTLD_GLOBAL);
  OK(hr && hl,"real libreceiver-lib + liblinux-head-unit loaded under the car's glibc (%s)",hr&&hl?"ok":dlerror());
  if (!hr || !hl) return 1;
  dl_iterate_phdr(cb,NULL);
  uintptr_t ios_orig=L+0x4b1b0, route_orig=B+0xe5510;
  OK(*(uintptr_t*)(L+0x29eb38)==ios_orig && *(uintptr_t*)(B+0x40aaa8)==route_orig,"before load: GOT initOptionalServices + nav vtable[5] hold the factory functions");
  void *hs=dlopen(argv[1],RTLD_NOW); OK(hs!=NULL,"dlopen aa_nav.so (%s)",hs?"ok":dlerror()); if (!hs) return 1;
  int (*st)(void)=(int(*)(void))dlsym(hs,"aa_nav_state");
  OK(st && (st()&3)==3,"constructor: landmarks validated + armed (state=%d)",st?st():-1);
  OK(*(uintptr_t*)(L+0x29eb38)!=ios_orig && *(uintptr_t*)(B+0x40aaa8)!=route_orig && *(uintptr_t*)(B+0x40aab8)==B+0xe5180,
     "6 slots hooked (GOT initOptionalServices, nav vtbl D1/D0/closed/opened/route); addDiscoveryInfo untouched");
  OK(*(uintptr_t*)(B+0x419958)!=B+0xf2fc0 && logcount("HOOK INSTALLED GOT handleVersionResponse")==1,"7th slot: GOT handleVersionResponse hooked (log-only: the phone's AA version)");
  { const unsigned char *v=(const unsigned char*)(B+0xf2e73);
    OK(v[0]==0xc6 && v[1]==0x40 && v[2]==0x05 && v[3]==0x06 && logcount("AA version request now 1.6")==1,
       "AAP 1.6 (AA_NAV_AAP16 default 1): sendVersionRequest minor byte 05 -> 06 behind the exact-bytes guard (%02x %02x %02x %02x)",v[0],v[1],v[2],v[3]); }

  /* ---- session 1: the factory creates the endpoint through our flag */
  unsigned char *m=calloc(1,0x81000); *(uintptr_t*)m=L+0x29cb80; unsigned char chn=3;
  ios_t ios=(ios_t)*(uintptr_t*)(L+0x29eb38);           /* exactly what CAndroidAutoMain::init calls via the PLT */
  unsigned long r=ios(m,&chn);
  void *w1=*(void**)(m+0x80128), *ep=w1?*(void**)((char*)w1+0x10):NULL;
  OK(w1 && ep && *(uintptr_t*)ep==B+0x40aa80,"initOptionalServices -> factory LinuxNavigationStatusEndpoint %p, NavigationStatusEndpoint %p (real vptr)",w1,ep);
  OK(m[0x80831]==0,"flag main+0x80831 put back to 0 after the call");
  OK(ep && *(int*)((char*)ep+0x30)==2 && *(int*)((char*)ep+0x20)==1000,"endpoint advertises type ENUM(2), minimum interval 1000 ms (factory defaults)");
  /* the fake main has no GalReceiver (main+0x800b8 = NULL): LinuxNavigationStatusEndpoint::init then skips
     registerService and returns 0 by design (`test %rdi,%rdi; je` @0x598db). On the car registerService decides. */
  OK(chn==4 && (r&0xff)==0,"channel counter advanced 3 -> %u (the factory gave the endpoint a channel id); rc %lu = no GalReceiver in the fake",chn,r&0xff);
  OK(st && (st()&16),"shim tracks it as OUR endpoint (state=%d)",st?st():-1);
  if (!ep) return 1;

  chan_t opened=(chan_t)(*(uintptr_t**)ep)[4], closed=(chan_t)(*(uintptr_t**)ep)[2];
  opened(ep,7); usleep(100000);
  OK(((unsigned char*)ep)[8]==1 && ((unsigned char*)ep)[9]==7 && has("\"link\":1"),"onChannelOpened (factory + hook): open=1 ch=7, record link=1");
  uint8_t b[512]; size_t n;
  n=hex("0801",b);                                         OK(route(ep,0x8003,b,n)==0 && has("\"active\":1"),"0x8003 ACTIVE -> active=1, return 0 (not forwarded)");
  n=hex("0a0c48617570747374726173736510021804",b);         OK(route(ep,0x8004,b,n)==0 && has("\"mv\":8,") && has("\"road\":\"Hauptstrasse\""),"0x8004 right turn 'Hauptstrasse' -> mv 8");
  n=hex("08de021019",b);                                   OK(route(ep,0x8005,b,n)==0 && has("\"distance_m\":350,"),"0x8005 350 m -> distance_m 350");
  n=hex("0a040a02081912060a04486f6d65",b);
  OK(route(ep,0x8006,b,n)==0 && has("\"mv\":25,") && has("\"dest_name\":\"Home\""),"0x8006 rich fork left + destination 'Home'");
  n=hex("0a050a0308b406120c0a0308e05f120531323a3334",b);
  OK(route(ep,0x8007,b,n)==0 && has("\"distance_m\":820,") && has("\"dest_m\":12256,") && has("\"eta_hhmm\":\"12:34\""),"0x8007 rich 820 m / 12256 m / 12:34");
  /* AAP 1.6 rich state: roundabout (32, exit 2, 180 deg), 2 lanes (straight highlighted | right), charger stop + home */
  n=hex("0a1e0a070820100218b40112050a034d30301a060a04080110011a040a020805120e0a0c494f4e495459204e6f72746812060a04486f6d65",b);
  OK(route(ep,0x8006,b,n)==0 && has("\"mv\":32,") && has("\"angle\":180,") && has("\"ndest\":2,") && has("\"dests\":\"IONITY North | Home\""),"0x8006 1.6: roundabout angle 180, 2 destinations recorded");
  OK(logcount("DUMP #")>=1,"discovery: the rich message is logged as a decoded field tree (%d DUMP lines)",logcount("DUMP #"));
  n=hex("08",b);                                           OK(route(ep,0x8005,b,n)==0 && has("\"bad\":1,"),"truncated 0x8005: swallowed, counted bad, state kept");
  OK(logcount("DUMP #")>=4 && logcount2("DUMP #"," 0x8004 len=")>=1 && logcount2("DUMP #"," 0x8005 len=")>=1 && logcount2("DUMP #"," 0x8006 len=")>=1 && logcount2("DUMP #"," 0x8007 len=")>=1,
     "every phone nav message type is dumped field by field: 1.5 (0x8004/0x8005) AND 1.6 (0x8006/0x8007) (%d DUMP lines)",logcount("DUMP #"));
  OK(logcount("BAD #1 0x8005 len=1: 08")==1,"the malformed message is logged raw (BAD #1 ...: 08) so we can see why it was dropped");
  n=hex("",b);                                             OK(route(ep,0x8001,b,n)==(int)0xffffff03,"non-nav id 0x8001 reaches the factory routeMessage (returns 0xffffff03)");
  OK(logcount("RAW #")>=6,"raw hex of every nav message logged for on-car decoding (%d lines)",logcount("RAW #"));
  closed(ep,7); usleep(100000);
  OK(((unsigned char*)ep)[8]==0 && has("\"active\":0") && has("\"link\":0"),"onChannelClosed: factory clears open, record active=0 link=0");

  /* ---- session 2: the factory replaces our endpoint (deletes the old one through its own code) */
  opened(ep,7); n=hex("0801",b); route(ep,0x8003,b,n);
  r=ios(m,&chn); void *w2=*(void**)(m+0x80128), *ep2=w2?*(void**)((char*)w2+0x10):NULL;
  OK(w2 && ep2 && w2!=w1 && *(uintptr_t*)ep2==B+0x40aa80 && logcount("destroyed (session ended)")>=1,"2nd initOptionalServices: old endpoint destroyed via hooked D0/D1, new one %p",ep2);
  OK(has("\"active\":0"),"record inactive after the old endpoint died");
  /* ---- foreign endpoint: refuse to touch it */
  void *save=*(void**)(m+0x80128); static char fake[0x30]; *(void**)(m+0x80128)=fake;
  ios(m,&chn); OK(*(void**)(m+0x80128)==fake && m[0x80831]==0 && logcount("foreign endpoint")>=1,"foreign main+0x80128 -> refused, nothing replaced, flag untouched");
  *(void**)(m+0x80128)=save;
  /* ---- not a CAndroidAutoMain */
  unsigned char *m2=calloc(1,0x81000); ios(m2,&chn); OK(*(void**)(m2+0x80128)==NULL && logcount("is not a CAndroidAutoMain")>=1,"wrong vptr -> flag path not taken");
  /* ---- disarm: sticky while our endpoint lives */
  cmd("disarm");
  OK(*(uintptr_t*)(L+0x29eb38)==ios_orig,"disarm: GOT initOptionalServices restored");
  OK(*(uintptr_t*)(B+0x40aaa8)!=route_orig && logcount("keeping nav vtbl[5] routeMessage")>=1,"disarm: routeMessage stays hooked (sticky) while our endpoint %p lives",ep2);
  opened(ep2,9); n=hex("0801",b); OK(route(ep2,0x8003,b,n)==0 && has("\"active\":0"),"disarmed: nav message swallowed (0), not parsed, never forwarded");
  dtor_t d0=(dtor_t)(*(uintptr_t**)ep2)[1]; *(void**)((char*)w2+0x10)=NULL; d0(ep2);
  OK(st && !(st()&16),"endpoint deleted (D0) -> shim forgets it");
  cmd("disarm");
  OK(*(uintptr_t*)(B+0x40aaa8)==route_orig && *(uintptr_t*)(B+0x40aa80)==B+0xe59a0 && *(uintptr_t*)(B+0x40aa88)==B+0xe5920 &&
     *(uintptr_t*)(B+0x40aa90)==B+0xd97e0 && *(uintptr_t*)(B+0x40aaa0)==B+0xd9760,"second disarm: all 6 slots back to the factory values");
  OK(*(uintptr_t*)(B+0x419958)==B+0xf2fc0 && *(const unsigned char*)(B+0xf2e76)==0x05,"disarm: handleVersionResponse slot restored and the version request is factory 1.5 again");
  cmd("arm");
  OK(st && (st()&2) && *(uintptr_t*)(L+0x29eb38)!=ios_orig,"re-arm in place works");
  OK(*(const unsigned char*)(B+0xf2e76)==0x06,"re-arm: AAP 1.6 again");
  cmd("aap16 off"); OK(*(const unsigned char*)(B+0xf2e76)==0x05 && logcount("factory 1.5 restored")>=1,"'aap16 off' restores 1.5 at once (applies to the next connection)");

  /* ---- AA_NAV_LATEST (untested experiment): newest protocol + unknown messages logged and discarded, through the REAL
     MessageRouter::routeMessage (its GOT slot, as ChannelManager::queueIncoming calls it) on a fake router that maps
     channel 7 to a live factory NavigationStatusEndpoint. The fake has no ChannelManager (router+0x8f8 = NULL): the
     factory sendUnexpectedMessage would crash on it, so a clean return proves the message never got that far. */
  { uintptr_t mr_orig=B+0xd3200, ux_orig=B+0xd3120; const unsigned char *vm=(const unsigned char*)(B+0xf2e6e), *vn=(const unsigned char*)(B+0xf2e76);
    OK(*(uintptr_t*)(B+0x417840)==mr_orig && *(uintptr_t*)(B+0x4177e0)==ux_orig && *vm==1 && logcount("UNHANDLED")==0,
       "default: the two MessageRouter GOT slots hold the factory functions, major version byte 1");
    cmd("aap16 on"); cmd("latest on");
    OK(*vm==6 && *vn==2 && logcount("AA version request now 6.2")==1,"'latest on': version request 6.2 (major byte 01 -> 06, minor -> 02)");
    OK(*(uintptr_t*)(B+0x417840)!=mr_orig && *(uintptr_t*)(B+0x4177e0)!=ux_orig && logcount("HOOK INSTALLED GOT sendUnexpectedMessage")==1 &&
       logcount("HOOK INSTALLED GOT MessageRouter::routeMessage")==1,"'latest on': routeMessage + sendUnexpectedMessage slots hooked");
    r=ios(m,&chn); void *w3=*(void**)(m+0x80128), *ep3=w3?*(void**)((char*)w3+0x10):NULL;
    OK(ep3 && *(uintptr_t*)ep3==B+0x40aa80 && ((unsigned char*)ep3)[0x1c]==0,"a live factory endpoint for the router test (%p)",ep3);
    if (!ep3) return 1;
    unsigned char *rt=calloc(1,0x1000); memset(rt,0xff,256); rt[7]=0; *(void**)(rt+0x100)=ep3;
    typedef int (*mr_t)(void*, unsigned char, const sp_t*); mr_t mr=(mr_t)*(uintptr_t*)(B+0x417840);
    static uint8_t mb[64]; int cnt=1; iobuf_t io={mb,sizeof mb,5,9}; sp_t sp={&cnt,&io};
    /* the phone's answer for this connection, through the hooked slot; status ff ff: the factory then skips its app callback */
    typedef unsigned long (*hv_t)(void*, void*, unsigned long); hv_t hv=(hv_t)*(uintptr_t*)(B+0x419958);
    unsigned char *ctl=calloc(1,0x400); unsigned char ans[6]={0,6,0,2,0xff,0xff}; hv(ctl,ans,6);
    OK(logcount2("AA VERSION: head unit asked for 6.2, the phone answered 6.2","logged (UNHANDLED) and discarded")==1,"the phone's answer to a 6.2 request switches the discard on for this connection");
    mb[5]=0x80; mb[6]=0x03; mb[7]=0x08; mb[8]=0x01;
    OK(mr(rt,7,&sp)==0 && logcount("UNHANDLED ch=")==0,"a known message (0x8003) through the router: handled, nothing logged as unhandled");
    mb[5]=0x80; mb[6]=0x14; mb[7]=0x08; mb[8]=0x01;
    int rr=mr(rt,7,&sp);
    OK(rr==0 && logcount2("UNHANDLED ch=7 type=0x8014 len=2 #1","DISCARDED")==1 && logcount2("UNHANDLED ch=7 type=0x8014","fields: 1:1")==1,
       "unknown 0x8014: the endpoint answers 'unexpected', the router's reply to the phone is replaced by a log line + discard (rc %d)",rr);
    for (int i=0;i<12;i++) mr(rt,7,&sp);
    OK(logcount("UNHANDLED ch=7 type=0x8014")==4,"repeats are counted, not logged every time (#1 #2 #3 #10: %d lines for 13 messages)",logcount("UNHANDLED ch=7 type=0x8014"));
    cmd("latest off");
    OK(*vm==1 && *vn==6 && *(uintptr_t*)(B+0x4177e0)!=ux_orig && logcount("UNHANDLED hooks kept")>=1,
       "'latest off': the request is 1.6 again; the hooks stay while the connection that asked for 6.2 lives");
    OK(mr(rt,7,&sp)==0,"that connection's unknown messages are still discarded");
    unsigned char ans2[6]={0,1,0,7,0xff,0xff}; hv(ctl,ans2,6);        /* next connection: asked 1.6, answered 1.7 */
    cmd("latest off");
    OK(*(uintptr_t*)(B+0x417840)==mr_orig && *(uintptr_t*)(B+0x4177e0)==ux_orig && logcount("HOOK REMOVED GOT sendUnexpectedMessage")==1,
       "after the next connection (1.x): both MessageRouter slots are back to the factory functions");
    cmd("latest on"); cmd("disarm");
    OK(*vm==1 && *vn==5 && *(uintptr_t*)(B+0x417840)==mr_orig && *(uintptr_t*)(B+0x4177e0)==ux_orig,"latest on, then disarm with no 6.x connection: factory 1.5 and factory slots restored"); }

  printf("== inproc: %d passed, %d failed ==\n",pass,fail);
  return fail?1:0; }
