/* ndg_aa_native.so — loaded INTO AppProjection by ndg_inject. Drives the FACTORY wireless-AA receiver
 * (liblinux-head-unit.so DeviceManager/RfcommManager/TcpServer), MurzzZ-style, RAM-only.
 *
 * Build: see build_aa_native.sh (debian:jessie gcc, glibc <= 2.25-safe). Pure C; C++ objects are
 * driven via their exported mangled symbols (liblinux-head-unit exports them) + verified offsets.
 *
 * Verified on OUR rootfs 260128 (= MurzzZ Appendix A fingerprints, byte-identical):
 *   AppProjection  RVA 0x14B9C0  CAAPCtrl::onStartAAPInterface (Q_FUNC_INFO string), a moc slot
 *   AppProjection  RVA 0x432AD8  CAAPCtrl vtable address point (slot0 = metaObject)
 *   CAAPCtrl+0x70  CAndroidAutoInterface* (NULL before the first AA session = needs cold start)
 *   lhu  _ZTV16CAndroidAutoMain+0x10 == 0x29CB80 ; Timer::mAAMain @0x29FCA8 (exported B symbol)
 *   CAndroidAutoMain+0x80160 DeviceManager* ; DeviceManager +0x28 RfcommManager* +0x30 TcpServer*
 *     +0x40 DeviceListManager* +0x70 mController +0x74 DeviceType(0 USB,1 wireless,2 none) +0x79 mWifiService
 *   WifiInfo (0xB0): +0x00 bssid str, +0x20 int(?), +0x28 ip str, +0x48 port int, +0x50 ssid str,
 *     +0x70 password str, +0x90 security(4 WPA,5 WPA2,6 WPA/WPA2 personal), +0x98 vector<int>
 *   WPP over the RFCOMM path: frame = u16be len, u16be id, protobuf payload. ids: 1 StartRequest(HU->ph),
 *     2 InfoRequest(ph), 3 InfoResponse(HU), 4 VersionRequest(HU), 5 VersionResponse(ph), 6 ConnectStatus(ph),
 *     7 StartResponse(ph). Flow: setWifiConnectionInfo(path,wi) -> startBluetoothConnection -> RfcommManager::start
 *     opens path (O_RDONLY + O_WRONLY), sends VersionRequest(4); a VersionResponse(5) with status 0 (= empty
 *     protobuf) -> handleWifiVersionResponse -> sendStartWifiRequest -> startTcpConnection (needs +0x79=1)
 *     -> TcpServer::start(wi.ip, wi.port) -> then StartRequest(1){ip,port} goes to the phone.
 *
 * Control: write one command per line into the FIFO /run/ndg_aa/cmd ; everything is logged to
 * /run/ndg_aa/native.log (and the module copies that to the USB).
 *   status                         landmarks + CAAPCtrl + CAndroidAutoMain + DeviceManager state
 *   coldstart                      if CAAPCtrl+0x70 == NULL: queue onStartAAPInterface (Qt::QueuedConnection)
 *   selftest [force]               NO PHONE: PTY stands in for RFCOMM, we answer VersionResponse ourselves,
 *                                  wi.ip=127.0.0.1 port 5288 -> proves the native TcpServer opens :5288
 *   start IP PORT SSID PSK BSSID [force]
 *                                  real session: PTY <-> unix socket /run/ndg_aa/spp.sock. Native start is
 *                                  triggered when the SPP bridge CONNECTS to spp.sock (= SPP established),
 *                                  NOT on the phone's first byte (MurzzZ: that deadlocks).
 *   stop                           closeBluetoothConnection(path)+closeTcpConnection, restore +0x79/+0x74
 *   aastate | notice skip|factory | autoopen on [s]|off | fg
 *                                  AA start-up behaviour (first-use notice, bring AA to the front) - see the block
 *                                  above cmd_start for the RE and exact semantics
 *   navfocus [status] | navfocus 0..3 | navfocus owner N
 *                                  navigation priority when the car's navigation and AA both guide (AA_NAV_FOCUS);
 *                                  see the block above cmd_navfocus
 * Nothing here transmits on CAN or touches MICOM.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>
#include <poll.h>
#include <sys/uio.h>
#include <sys/mman.h>
#include <dirent.h>
#include <netinet/in.h>
#include <netinet/tcp.h>

#define DIR_ "/run/ndg_aa"

/* ---------- AppProjection landmarks per firmware ----------
 * The entry is chosen by its onStartAAPInterface prologue + Q_FUNC_INFO string; every other landmark is then checked
 * against that entry before it is used (a mismatch refuses that feature, never guesses). Patterns are hex bytes,
 * "??" = any byte. The notice cmp immediate (4th byte) is checked separately: 01 factory, 7f our RAM patch.
 * caap_vt 0 = derive the CAAPCtrl vtable at run time from its typeinfo ("8CAAPCtrl"); lhu_vt 0 = take
 * _ZTV16CAndroidAutoMain+0x10 from the symbol (logged so the value can be pinned here). */
typedef struct {
    const char *name;
    uintptr_t onstart, onstart_str, caap_vt, lhu_vt;
    uintptr_t g_ptr, g_ldr;                                /* state singleton pointer; `mov rbx,[rip+X]` that loads it */
    uintptr_t n_lea, n_call, n_cmp, n_key;                 /* notice: lea rdi,key ; call read ; cmp r12d,1 ; the key */
    const char *n_call_pat, *n_cmp_pat;
    uintptr_t r_fn, r_body, r_proj, r_str;                 /* CAAPCtrlBase::onNaviRouteGuideApplication(int) */
    const char *r_body_pat, *r_proj_pat;
    uintptr_t f_fn, f_body, f_str;                         /* CAAPCtrlBase::onCBNaviFocusChange(bool) */
    const char *f_body_pat;
    uintptr_t snfc_got;                                    /* GOT slot of CAndroidAutoInterface::sendNaviFocusChange */
} appfw_t;
static const appfw_t APPFW[] = {
    /* 260128 (Inster), read from our rootfs; also matches MurzzZ's Appendix A */
    { "260128", 0x14B9C0, 0x1C2F80, 0x432AD8, 0x29CB80,
      0x436A08, 0xA2A75,
      0x7D8D0, 0x7D900, 0x7D910, 0x1ACD88,
      "e8 4b 30 fe ff 41 89 c4", "41 83 fc ?? 0f 85 f6 fe ff ff 83 bb 6c 0f 00 00 0a",
      0x75D90, 0x75E88, 0x75ED0, 0x1B0480,
      "48 8b 7b 70 48 85 ff 74 16 83 fd 6f 74 3a be 01 00 00 00 e8 c0 14 fa ff c6 83 30 0f 00 00 00",
      "be 02 00 00 00 e8 86 14 fa ff eb cb",
      0x7C8D0, 0x7CA1D, 0x1AF780,
      "41 3a 9e 30 0f 00 00 75 11 49 8b 7e 70 80 fb 01 19 f6 83 c6 02 e8 29 a9 f9 ff be 20 00 00 00 41 88 9e 30 0f 00 00",
      0x435958 },
    /* 240710 (Ioniq 5 AU, cheesedasher's byte report 2026-12-20; AppProjection sha256 2ee895c2..). Untested on a car.
       From his report: onStart, strings, singleton + loader bytes, lea, cmp context, sendNaviFocusChange call bytes and
       GOT. Ours: the route slot 0x75690 (his 0x750d0 is the function before it; 0x75690 = 260128 - 0x700 like both
       call sites, with the 260128 prologue checked at run time), the read call 0x7D2E0 (5 bytes before his
       `mov r12d,eax`; its target is not known: wildcard), the vtable (derived) and the head-unit vtable (symbol). */
    { "240710", 0x148F30, 0x1BFC60, 0, 0,
      0x433A08, 0xA2105,
      0x7D2B0, 0x7D2E0, 0x7D2F0, 0x1A9F20,
      "e8 ?? ?? ?? ?? 41 89 c4", "41 83 fc ?? 0f 85 f6 fe ff ff 8b 83 6c 0f 00 00 c7",
      0x75690, 0x75788, 0x757D0, 0x1AD5C0,
      "48 8b 7b 70 48 85 ff 74 16 83 fd 6f 74 3a be 01 00 00 00 e8 c0 1b fa ff c6 83 30 0f 00 00 00",
      "be 02 00 00 00 e8 86 1b fa ff eb cb",
      0x7C2B0, 0x7C3FD, 0x1AC8C0,
      "41 3a 9e 30 0f 00 00 75 11 49 8b 7e 70 80 fb 01 19 f6 83 c6 02 e8 49 af f9 ff be 20 00 00 00 41 88 9e 30 0f 00 00",
      0x432958 },
    /* 260820 (S5W_L). The same binaries ship across the family: Inster (AX_E), Ioniq 5 (NE), Sportage (QLe) and
       Kona (OS_E) all carry a byte-identical AppProjection on this build, so this one entry serves every S5W_L
       260820 car (issue #16). h7io reported a car-validated wireless-AA session on a Sportage MY21 (2026-12-20);
       every landmark below was then read from that firmware's own AppProjection (sha256 282841b2..) and checked.
       Shifts vs 260128: data +0x1000, .text +0x2B0 (onStart +0x290), .rodata strings +0x340 (onStart string +0x400).
       Call rel32s re-read per build: notice call identical; route-body e8 10 12 fa ff; route-proj e8 d6 11 fa ff;
       focus-body e8 79 a6 f9 ff. */
    { "260820", 0x14BC50, 0x1C3380, 0x433AD8, 0x29CB80,
      0x437A08, 0xA2D25,
      0x7DB80, 0x7DBB0, 0x7DBC0, 0x1AD0C8,
      "e8 4b 30 fe ff 41 89 c4", "41 83 fc ?? 0f 85 f6 fe ff ff 83 bb 6c 0f 00 00 0a",
      0x76040, 0x76138, 0x76180, 0x1B07C0,
      "48 8b 7b 70 48 85 ff 74 16 83 fd 6f 74 3a be 01 00 00 00 e8 10 12 fa ff c6 83 30 0f 00 00 00",
      "be 02 00 00 00 e8 d6 11 fa ff eb cb",
      0x7CB80, 0x7CCCD, 0x1AFAC0,
      "41 3a 9e 30 0f 00 00 75 11 49 8b 7e 70 80 fb 01 19 f6 83 c6 02 e8 79 a6 f9 ff be 20 00 00 00 41 88 9e 30 0f 00 00",
      0x436958 },
};
#define NAPPFW ((int)(sizeof APPFW / sizeof APPFW[0]))
/* Generic mode (an AppProjection no entry matches): the wireless start needs only the CAAPCtrl vtable (derived from its
   typeinfo, then every instance's Qt className is checked), Qt's invokeMethod by slot NAME (returns false if the slot does not
   exist) and liblinux-head-unit's exported symbols. DeviceManager / CAndroidAutoInterface have no vtables, so the member
   offsets it reads / writes (DeviceManager +0x70/+0x74/+0x79, CAndroidAutoMain +0x80160) are checked in the library's
   own exported code instead; CAAPCtrl+0x70 is only read (NULL = start needed). The notice patch,
   auto-open and navigation priority need per-firmware code addresses and are refused. UNTESTED on a car. */
static const appfw_t FW_GENERIC = { "generic", 0, 0, 0, 0,  0, 0,  0, 0, 0, 0,  NULL, NULL,  0, 0, 0, 0,  NULL, NULL,  0, 0, 0,  NULL,  0 };
#define FW_IS_GENERIC (FW == &FW_GENERIC)
static const appfw_t *FW;                 /* the matched entry (NULL = unknown AppProjection: only 'status') */
static uintptr_t CAAP_VT_RVA, LHU_VT_RVA; /* resolved (table or derived) */
#define RVA_ONSTART   (FW->onstart)
#define RVA_CAAP_VT   CAAP_VT_RVA
#define LHU_VT_AAMAIN LHU_VT_RVA

static FILE *LOG;
static void lg(const char *fmt, ...) {
    if (!LOG) return;
    struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
    struct tm tm; localtime_r(&ts.tv_sec, &tm);
    fprintf(LOG, "[%02d:%02d:%02d.%03ld] ", tm.tm_hour, tm.tm_min, tm.tm_sec, ts.tv_nsec / 1000000);
    va_list ap; va_start(ap, fmt); vfprintf(LOG, fmt, ap); va_end(ap);
    fputc('\n', LOG); fflush(LOG);
}

/* ---------- libstdc++ (cxx11 ABI) std::string, read-only use by the native lib ---------- */
typedef struct { char *p; size_t len; union { char buf[16]; size_t cap; } u; } cxxstr;
static void cxxstr_set(cxxstr *s, const char *v) {
    size_t n = strlen(v); s->len = n;
    if (n < 16) { s->p = s->u.buf; memcpy(s->u.buf, v, n + 1); }
    else { s->p = malloc(n + 1); memcpy(s->p, v, n + 1); s->u.cap = n; }   /* never freed: lib only copies */
}

/* ---------- module bases ---------- */
static uintptr_t BASE_APP, BASE_LHU;
typedef struct { uintptr_t lo, hi; int w, x; } seg;
static seg APPSEG[8]; static int NAPPSEG;   /* AppProjection's PT_LOAD segments (absolute) */
static void add_segs(struct dl_phdr_info *i, seg *S, int *N) {
    for (int k = 0; k < i->dlpi_phnum && *N < 8; k++) {
        const ElfW(Phdr) *ph = &i->dlpi_phdr[k]; if (ph->p_type != PT_LOAD) continue;
        S[*N].lo = i->dlpi_addr + ph->p_vaddr; S[*N].hi = S[*N].lo + ph->p_memsz;
        S[*N].w = !!(ph->p_flags & PF_W); S[*N].x = !!(ph->p_flags & PF_X); (*N)++;
    }
}
static int phdr_cb(struct dl_phdr_info *i, size_t sz, void *d) {
    (void)sz; (void)d;
    if (!i->dlpi_name || !i->dlpi_name[0]) {
        if (!BASE_APP) {
            BASE_APP = i->dlpi_addr; add_segs(i, APPSEG, &NAPPSEG);
        }
    }
    else if (strstr(i->dlpi_name, "liblinux-head-unit.so") && !BASE_LHU) BASE_LHU = i->dlpi_addr;
    return 0;
}

/* ---------- readable-memory check from /proc/self/maps ---------- */
typedef struct { uintptr_t lo, hi; int rw_anon; } region;
static region REG[4096]; static int NREG; static pthread_mutex_t MAPS_LK = PTHREAD_MUTEX_INITIALIZER;
static void load_maps(void) {
    NREG = 0; FILE *f = fopen("/proc/self/maps", "r"); if (!f) return;
    char line[512];
    while (fgets(line, sizeof line, f) && NREG < 4096) {
        unsigned long lo, hi; char perm[8]; unsigned long off; char dev[16]; unsigned long ino; char path[256] = "";
        int n = sscanf(line, "%lx-%lx %7s %lx %15s %lu %255s", &lo, &hi, perm, &off, dev, &ino, path);
        if (n < 6 || perm[0] != 'r') continue;
        REG[NREG].lo = lo; REG[NREG].hi = hi;
        REG[NREG].rw_anon = (perm[1] == 'w') && (ino == 0) && (path[0] == 0 || strcmp(path, "[heap]") == 0);
        NREG++;
    }
    fclose(f);
}
/* fault-free reads of our own memory (a region can be unmapped by another thread mid-scan) */
static int sread(uintptr_t a, void *out, size_t n) {
    struct iovec l = { out, n }, r = { (void *)a, n };
    return process_vm_readv(getpid(), &l, 1, &r, 1, 0) == (ssize_t)n ? 0 : -1;
}
static uintptr_t rq(uintptr_t a) { uintptr_t v = 0; if (sread(a, &v, 8)) return 0; return v; }
static int readable(uintptr_t a, size_t n) {
    for (int i = 0; i < NREG; i++) if (a >= REG[i].lo && a + n <= REG[i].hi) return 1;
    return 0;
}

/* ---------- landmark checks ---------- */
/* bytes at AppProjection+rva against a pattern "41 83 fc ?? ..." (?? = any); 0 = match */
static int pat(uintptr_t rva, const char *p) {
    uint8_t b[64]; size_t n = 0; const char *q = p;
    while (*q) { while (*q == ' ') q++; if (!*q) break; if (n >= sizeof b) return -1; n++; q += 2; }
    if (!n || sread(BASE_APP + rva, b, n)) return -1;
    for (size_t k = 0; k < n; k++) {
        while (*p == ' ') p++;
        if (p[0] != '?') { unsigned v; if (sscanf(p, "%2x", &v) != 1 || b[k] != v) return -1; }
        p += 2;
    }
    return 0;
}
static int str_at(uintptr_t rva, const char *s) {   /* NUL-terminated string at AppProjection+rva; 0 = match */
    char b[96]; size_t n = strlen(s) + 1; if (n > sizeof b) return -1;
    return sread(BASE_APP + rva, b, n) || memcmp(b, s, n) ? -1 : 0;
}
/* target RVA of a rip-relative instruction at rva (disp32 at rva+dpos, instruction length len) */
static uintptr_t rip_target(uintptr_t rva, int dpos, int len) {
    int32_t d; if (sread(BASE_APP + rva + dpos, &d, 4)) return 0;
    return rva + len + (intptr_t)d;
}
/* a class's vtable address point from the C++ ABI data: typeinfo name (read-only segment) <- typeinfo {vptr, name}
   (writable segment, relocated) <- vtable {offset-to-top 0, &typeinfo, slot0...}. Each step must be unique. */
static uintptr_t derive_vt(const char *nm, const seg *S, int N) {   /* absolute address point, 0 = refused */
    size_t nl = strlen(nm) + 1; uintptr_t name = 0, ti = 0, vt = 0; int nn = 0, nt = 0, nv = 0;
    for (int i = 0; i < N; i++) {
        if (S[i].w) continue;
        const char *lo = (const char *)S[i].lo, *hi = (const char *)S[i].hi, *p = lo;
        while ((p = memmem(p, hi - p, nm, nl)) != NULL) { if (p > lo && p[-1] == 0) { name = (uintptr_t)p; nn++; } p++; }
    }
    if (nn != 1) { lg("vtable: typeinfo name %s found %d times -> refusing", nm, nn); return 0; }
    for (int i = 0; i < N; i++) {
        if (!S[i].w) continue;
        for (uintptr_t a = (S[i].lo + 7) & ~7UL; a + 16 <= S[i].hi; a += 8) if (rq(a + 8) == name && rq(a)) { ti = a; nt++; }
    }
    if (nt != 1) { lg("vtable: typeinfo for %s found %d times -> refusing", nm, nt); return 0; }
    for (int i = 0; i < N; i++) {
        if (!S[i].w) continue;
        for (uintptr_t a = (S[i].lo + 15) & ~7UL; a + 16 <= S[i].hi; a += 8) if (rq(a) == ti && rq(a - 8) == 0) { vt = a + 8; nv++; }
    }
    if (nv != 1) { lg("vtable: %s primary vtable found %d times -> refusing", nm, nv); return 0; }
    int code = 0; for (int i = 0; i < N; i++) if (rq(vt) >= S[i].lo && rq(vt) < S[i].hi && S[i].x) code = 1;
    if (!code) { lg("vtable: %s slot0 %#lx is not code of its library -> refusing", nm, (unsigned long)rq(vt)); return 0; }
    return vt;
}
/* the CAAPCtrl vtable address point from the C++ ABI data: typeinfo name "8CAAPCtrl" (read-only segment) <- typeinfo
   {vptr, name} (writable segment, relocated) <- vtable {offset-to-top 0, &typeinfo, slot0...}. Each step must be
   unique. On 260128 this gives 0x432AD8 (checked against the table). Returns the RVA, 0 = refused. */
static uintptr_t derive_caap_vt(void) { uintptr_t v = derive_vt("8CAAPCtrl", APPSEG, NAPPSEG); return v ? v - BASE_APP : 0; }

/* AA_NATIVE_GENERIC (default 0): force the firmware-agnostic GENERIC mode even on a recognised build, so it
   can be exercised on a known car before it is relied on elsewhere. Gated on TRY_UNTESTED=1 (generic mode has
   not been proven on a car). Read from /tmp/.ndg_settings.conf; env AA_NATIVE_GENERIC overrides for host tests. */
static int force_generic(void) {
    static int v = -1; if (v >= 0) return v;
    const char *e = getenv("AA_NATIVE_GENERIC"); if (e) return v = (e[0] == '1');
    int gen = 0, unt = 0; FILE *f = fopen("/tmp/.ndg_settings.conf", "r"); char ln[128];
    if (f) { while (fgets(ln, sizeof ln, f)) {
        if (!strncmp(ln, "AA_NATIVE_GENERIC=1", 19)) gen = 1;
        if (!strncmp(ln, "TRY_UNTESTED=1", 14)) unt = 1;
    } fclose(f); }
    return v = (gen && unt);
}

/* pick the table entry and resolve the vtable; 0 = OK */
static int pick_fw(void) {
    static const uint8_t PRO[] = { 0x41, 0x55, 0x41, 0x54, 0x55, 0x53, 0x48, 0x89, 0xfb };   /* onStartAAPInterface */
    int forced = force_generic();
    if (forced) lg("AA_NATIVE_GENERIC=1 (+TRY_UNTESTED=1): forcing GENERIC mode on this build for testing - the firmware table is ignored");
#ifdef NDG_FORCE_GENERIC   /* test builds only: exercise the generic mode on a known firmware */
    for (int f = NAPPFW; f < NAPPFW && !FW; f++) {
#else
    for (int f = 0; !forced && f < NAPPFW && !FW; f++) {
#endif
        uint8_t b[sizeof PRO];
        if (sread(BASE_APP + APPFW[f].onstart, b, sizeof b) || memcmp(b, PRO, sizeof b)) continue;
        if (str_at(APPFW[f].onstart_str, "void CAAPCtrl::onStartAAPInterface()")) continue;
        FW = &APPFW[f];
    }
    uintptr_t d = derive_caap_vt();
    if (!FW) {
        static const char qfi[] = "void CAAPCtrl::onStartAAPInterface()"; int have = 0;
        for (int i = 0; i < NAPPSEG && !have; i++)
            if (!APPSEG[i].w && memmem((const void *)APPSEG[i].lo, APPSEG[i].hi - APPSEG[i].lo, qfi, sizeof qfi)) have = 1;
        if (!d || !have) { lg("LANDMARK FAIL: %s and the generic mode could not resolve (CAAPCtrl vtable %s, slot string %s) -> only 'status'",
                              forced ? "AA_NATIVE_GENERIC forced generic" : "AppProjection matches no known firmware",
                              d ? "derived" : "NOT derived", have ? "present" : "ABSENT"); return -1; }
        FW = &FW_GENERIC; CAAP_VT_RVA = d;
        lg("%s -> GENERIC mode (untested): CAAPCtrl vtable %#lx derived from its typeinfo; wireless start only (notice / auto-open / navigation priority refused)",
           forced ? "AA_NATIVE_GENERIC=1 forced" : "AppProjection firmware not in the table", (unsigned long)d);
        return 0;
    }
    if (FW->caap_vt && d && d != FW->caap_vt) { lg("LANDMARK FAIL: derived CAAPCtrl vtable %#lx != table %#lx", (unsigned long)d, (unsigned long)FW->caap_vt); return -2; }
    CAAP_VT_RVA = FW->caap_vt ? FW->caap_vt : d;
    if (!CAAP_VT_RVA) return -2;
    lg("AppProjection firmware %s: onStartAAPInterface %#lx, CAAPCtrl vtable %#lx (%s)", FW->name, (unsigned long)FW->onstart,
       (unsigned long)CAAP_VT_RVA, FW->caap_vt ? (d ? "table, derived agrees" : "table; derivation refused") : "derived");
    return 0;
}

/* ---------- symbols (resolved at runtime; refuse if any is missing) ---------- */
typedef const void *(*metaobj_fn)(const void *);
typedef const char *(*classname_fn)(const void *);
typedef struct { const void *data; const char *name; } QGArg;   /* QGenericArgument / QGenericReturnArgument */
typedef int (*invoke_fn)(void *obj, const char *member, int type, QGArg ret,
                         QGArg, QGArg, QGArg, QGArg, QGArg, QGArg, QGArg, QGArg, QGArg, QGArg);
typedef void (*setwci_fn)(void *aamain, const cxxstr *path, const void *wifiinfo);
typedef void (*setbool_fn)(void *dm, int b);
typedef int  (*getint_fn)(void *dm);
typedef void (*setint_fn)(void *dm, int v);
typedef void (*closebt_fn)(void *dm, const cxxstr *path);
typedef void (*closetcp_fn)(void *dm, int b);

static classname_fn qClassName; static invoke_fn qInvoke;
static setwci_fn aaSetWCI; static setbool_fn dmSetWifiService; static getint_fn dmGetDeviceType;
static setint_fn dmSetDeviceType; static closebt_fn dmCloseBt; static closetcp_fn dmCloseTcp;
static void **pAAMain;

/* does code at fn (first n bytes) contain an instruction "op modrm(mod 01 or 10, given reg/rm don't care) disp" ?
   disp4 = 0 -> 8-bit displacement. Plain byte scan: a hit inside another instruction is possible but the four checks
   together, each in the one function that owns the member, make a false pass on a changed layout very unlikely. */
static int code_has_disp(const void *fn, size_t n, uint8_t op, uint32_t disp, int disp4) {
    const uint8_t *c = fn; if (!c) return 0;
    for (size_t i = 0; i + (disp4 ? 6 : 3) <= n; i++) {
        if (c[i] != op) continue;
        uint8_t md = c[i + 1] >> 6, rm = c[i + 1] & 7;
        if (rm == 4) continue;   /* SIB form: not used for these members */
        if (!disp4 && md == 1 && c[i + 2] == (uint8_t)disp) return 1;
        if (disp4 && md == 2 && memcmp(c + i + 2, &disp, 4) == 0) return 1;
    }
    return 0;
}
static int lhu_offsets_ok(void *lh) {
    void *getctl = dlsym(lh, "_ZN13DeviceManager17getControllerTypeEv");
    void *bye = dlsym(lh, "_ZN16CAndroidAutoMain28handleByeByeResponseCallbackEv");
    int a = code_has_disp(getctl, 32, 0x8b, 0x70, 0),             /* mov  0x70(%rdi),%eax      mController */
        b = code_has_disp((void *)dmSetDeviceType, 512, 0x89, 0x74, 0) && code_has_disp((void *)dmGetDeviceType, 512, 0x8b, 0x74, 0),
        c = code_has_disp((void *)dmSetWifiService, 32, 0x88, 0x79, 0),   /* mov %sil,0x79(%rdi) mWifiService */
        d = code_has_disp(bye, 256, 0x8b, 0x80160, 1);              /* mov  0x80160(%rbx),%rdi   DeviceManager* */
    lg("generic: liblinux-head-unit offsets  DeviceManager +0x70 %s, +0x74 %s, +0x79 %s; CAndroidAutoMain +0x80160 %s",
       a ? "ok" : "MISSING", b ? "ok" : "MISSING", c ? "ok" : "MISSING", d ? "ok" : "MISSING");
    return a && b && c && d ? 0 : -1;
}
static int resolve(void) {
    void *qt = dlopen("libQt5Core.so.5", RTLD_NOW | RTLD_NOLOAD);
    void *lh = dlopen("liblinux-head-unit.so", RTLD_NOW | RTLD_NOLOAD);
    if (!qt || !lh) { lg("RESOLVE FAIL qt=%p lhu=%p (not loaded in this process?)", qt, lh); return -1; }
    qClassName = (classname_fn)dlsym(qt, "_ZNK11QMetaObject9classNameEv");
    qInvoke = (invoke_fn)dlsym(qt, "_ZN11QMetaObject12invokeMethodEP7QObjectPKcN2Qt14ConnectionTypeE22QGenericReturnArgument16QGenericArgumentS7_S7_S7_S7_S7_S7_S7_S7_S7_");
    aaSetWCI = (setwci_fn)dlsym(lh, "_ZN16CAndroidAutoMain21setWifiConnectionInfoERKNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEEERK8WifiInfo");
    dmSetWifiService = (setbool_fn)dlsym(lh, "_ZN13DeviceManager14setWifiServiceEb");
    dmGetDeviceType = (getint_fn)dlsym(lh, "_ZN13DeviceManager13getDeviceTypeEv");
    dmSetDeviceType = (setint_fn)dlsym(lh, "_ZN13DeviceManager13setDeviceTypeE10DeviceType");
    dmCloseBt = (closebt_fn)dlsym(lh, "_ZN13DeviceManager24closeBluetoothConnectionERKNSt7__cxx1112basic_stringIcSt11char_traitsIcESaIcEEE");
    dmCloseTcp = (closetcp_fn)dlsym(lh, "_ZN13DeviceManager18closeTcpConnectionEb");
    pAAMain = (void **)dlsym(lh, "_ZN5Timer7mAAMainE");
    void *vt = dlsym(lh, "_ZTV16CAndroidAutoMain");
    lg("resolve: className=%p invoke=%p setWCI=%p setWifiService=%p getType=%p setType=%p closeBt=%p closeTcp=%p mAAMain@%p",
       qClassName, qInvoke, aaSetWCI, dmSetWifiService, dmGetDeviceType, dmSetDeviceType, dmCloseBt, dmCloseTcp, pAAMain);
    if (!qClassName || !qInvoke || !aaSetWCI || !dmSetWifiService || !dmGetDeviceType || !dmSetDeviceType ||
        !dmCloseBt || !dmCloseTcp || !pAAMain || !vt) { lg("RESOLVE FAIL: a symbol is missing -> refusing everything"); return -1; }
    uintptr_t got = (uintptr_t)vt + 0x10 - BASE_LHU;
    if (FW->lhu_vt && got != FW->lhu_vt) {
        lg("LANDMARK MISMATCH: _ZTV16CAndroidAutoMain+0x10 = base+%#lx, expected base+%#lx -> refusing",
           (unsigned long)got, (unsigned long)FW->lhu_vt); return -1;
    }
    LHU_VT_RVA = got;
    /* generic mode: DeviceManager and CAndroidAutoInterface have no vtables (no virtual functions, so no typeinfo
       either). Check instead that liblinux-head-unit's own exported code still uses the member offsets we read and
       write: DeviceManager +0x70 / +0x74 / +0x79 and CAndroidAutoMain +0x80160. */
    if (FW_IS_GENERIC && lhu_offsets_ok(lh) != 0) { lg("generic: liblinux-head-unit member offsets differ -> refusing"); return -1; }
    if (!FW->lhu_vt) lg("liblinux-head-unit: CAndroidAutoMain vtable base+%#lx (from the symbol; not pinned for %s)", (unsigned long)got, FW->name);
    return 0;
}

/* original bytes of onStartAAPInterface prologue (push r13; push r12; push rbp; push rbx; mov rbx,rdi) */
static const uint8_t ONSTART_ORIG[] = { 0x41, 0x55, 0x41, 0x54, 0x55, 0x53, 0x48, 0x89, 0xfb };

static void *find_caapctrl_u(int verbose);
static void *find_caapctrl(int verbose) { pthread_mutex_lock(&MAPS_LK); void *r = find_caapctrl_u(verbose); pthread_mutex_unlock(&MAPS_LK); return r; }
static void *find_caapctrl_u(int verbose) {
    uintptr_t vt = BASE_APP + RVA_CAAP_VT; void *found = NULL; int cands = 0, valid = 0;
    load_maps();
    for (int i = 0; i < NREG; i++) {
        if (!REG[i].rw_anon) continue;
        static uintptr_t chunk[8192];   /* 64 KiB */
        for (uintptr_t base = REG[i].lo; base < REG[i].hi; base += sizeof chunk) {
          size_t len = REG[i].hi - base < sizeof chunk ? REG[i].hi - base : sizeof chunk;
          if (sread(base, chunk, len)) continue;
          for (size_t k = 0; k + 1 < len / 8; k++) {
            if (chunk[k] != vt) continue;
            uintptr_t a = base + k * 8;
            cands++;
            uintptr_t d = chunk[k + 1];                                /* QObject::d_ptr */
            if (!d || rq(d + 8) != a) continue;                        /* QObjectData::q_ptr back-ref */
            metaobj_fn mo = ((metaobj_fn *)vt)[0];
            const void *meta = mo((const void *)a);
            const char *cn = (meta && readable((uintptr_t)meta, 8)) ? qClassName(meta) : NULL;
            if (verbose) lg("  CAAPCtrl candidate %#lx d_ptr=%#lx class=%s", (unsigned long)a, (unsigned long)d, cn ? cn : "?");
            if (cn && strcmp(cn, "CAAPCtrl") == 0) { valid++; found = (void *)a; }
          }
        }
    }
    if (verbose) lg("CAAPCtrl scan: %d vtable hits, %d validated", cands, valid);
    return valid == 1 ? found : NULL;   /* exactly one, or refuse */
}

static void *dm_of_u(void **aamain_out);
static void *dm_of(void **aamain_out) { pthread_mutex_lock(&MAPS_LK); void *r = dm_of_u(aamain_out); pthread_mutex_unlock(&MAPS_LK); return r; }
static void *dm_of_u(void **aamain_out) {
    load_maps();
    void *m = pAAMain ? (void *)rq((uintptr_t)pAAMain) : NULL;
    if (aamain_out) *aamain_out = m;
    if (!m || !readable((uintptr_t)m, 0x80168)) return NULL;
    if (rq((uintptr_t)m) != BASE_LHU + LHU_VT_AAMAIN) { lg("mAAMain=%p but vtable %#lx != CAndroidAutoMain -> refusing", m, (unsigned long)rq((uintptr_t)m)); if (aamain_out) *aamain_out = NULL; return NULL; }
    void *dm = (void *)rq((uintptr_t)m + 0x80160);
    if (!dm || !readable((uintptr_t)dm, 0x80)) return NULL;
    if (FW_IS_GENERIC && ((unsigned)*(int *)((char *)dm + 0x74) > 2 || *(uint8_t *)((char *)dm + 0x79) > 1)) {
        static int said; if (!said++) lg("generic: DeviceManager fields look wrong (deviceType %d, mWifiService %d) -> refusing",
                                         *(int *)((char *)dm + 0x74), *(uint8_t *)((char *)dm + 0x79));
        return NULL; }
    return dm;
}

static void dump_state(const char *tag) {
    void *m; void *dm = dm_of(&m);
    if (!dm) { lg("%s: CAndroidAutoMain=%p DeviceManager=NULL (AA not initialised - try coldstart)", tag, m); return; }
    char *d = dm;
    lg("%s: CAndroidAutoMain=%p DeviceManager=%p rfcomm=%p tcp=%p devlist=%p mController=%d deviceType=%d(0usb,1wl,2none) mWifiService=%d",
       tag, m, dm, *(void **)(d + 0x28), *(void **)(d + 0x30), *(void **)(d + 0x40),
       *(int *)(d + 0x70), dmGetDeviceType(dm), *(uint8_t *)(d + 0x79));
}

static int OK_LANDMARKS;
static void cmd_status(void) {
    lg("status: AppProjection base=%#lx liblinux-head-unit base=%#lx pid=%d firmware %s", (unsigned long)BASE_APP, (unsigned long)BASE_LHU,
       getpid(), FW ? FW->name : "UNKNOWN");
    if (!FW || !CAAP_VT_RVA) return;
    uint8_t pb[sizeof ONSTART_ORIG];
    if (FW_IS_GENERIC) lg("landmark onStartAAPInterface prologue: not checked (generic mode: the slot is invoked by name)");
    else { int pro = sread(BASE_APP + RVA_ONSTART, pb, sizeof pb) == 0 && memcmp(pb, ONSTART_ORIG, sizeof pb) == 0;
    lg("landmark onStartAAPInterface prologue @%#lx: %s", (unsigned long)(BASE_APP + RVA_ONSTART), pro ? "OK" : "MISMATCH"); }
    void *c = find_caapctrl(1);
    if (c) { void *ifc = *(void **)((char *)c + 0x70);
        lg("CAAPCtrl=%p  +0x70 CAndroidAutoInterface=%p%s", c, ifc, FW_IS_GENERIC ? " (generic mode: offset not pinned, only read)" : ""); }
    dump_state("state");
}

static int aaiface_ok(void *iface) {   /* generic mode only: CAndroidAutoInterface has no vtable to check; the +0x70
                                          member is only read (NULL = start needed), so require a readable heap pointer */
    if (!FW_IS_GENERIC || !iface) return 1;
    int ok; pthread_mutex_lock(&MAPS_LK); load_maps(); ok = readable((uintptr_t)iface, 0x40); pthread_mutex_unlock(&MAPS_LK);
    return ok;
}
static void cmd_coldstart(void) {
    void *c = find_caapctrl(1);
    if (!c) { lg("coldstart: REFUSED - no unique validated CAAPCtrl"); return; }
    void *iface = *(void **)((char *)c + 0x70);
    if (iface && !aaiface_ok(iface)) { lg("coldstart: REFUSED - CAAPCtrl+0x70 is not a CAndroidAutoInterface on this firmware (generic mode)"); return; }
    if (iface) { lg("coldstart: not needed, CAndroidAutoInterface already %p", iface); dump_state("coldstart"); return; }
    QGArg z = { 0, 0 };
    int r = qInvoke(c, "onStartAAPInterface", 2 /* Qt::QueuedConnection */, z, z, z, z, z, z, z, z, z, z, z);
    lg("coldstart: QUEUED_NATIVE_COLD_START invokeMethod -> %d", r);
    for (int i = 0; i < 100; i++) {
        usleep(100000);
        if (*(void **)((char *)c + 0x70) && dm_of(NULL)) { lg("coldstart: NATIVE_COLD_START_READY after %d ms", (i + 1) * 100); dump_state("coldstart"); return; }
    }
    lg("coldstart: interface=%p after 10 s; DeviceManager %s", *(void **)((char *)c + 0x70), dm_of(NULL) ? "present" : "absent");
    dump_state("coldstart");
}

/* ---------- PTY session ---------- */
static int PTM = -1, PTS_HOLD = -1; static char PTSNAME[64]; static cxxstr PATHSTR;
static uint8_t WIFI[0xB0]; static int SAVED_WS = -1, SAVED_TYPE = -1, SESSION = 0;
static char LISTEN_IP[64]; static int LISTEN_PORT;

static int open_pty(void) {
    PTM = posix_openpt(O_RDWR | O_NOCTTY);
    if (PTM < 0 || grantpt(PTM) || unlockpt(PTM) || ptsname_r(PTM, PTSNAME, sizeof PTSNAME)) { lg("pty: FAIL %s", strerror(errno)); return -1; }
    PTS_HOLD = open(PTSNAME, O_RDWR | O_NOCTTY);   /* hold the slave so termios stick + no EIO on master */
    struct termios t; if (tcgetattr(PTS_HOLD, &t) == 0) { cfmakeraw(&t); tcsetattr(PTS_HOLD, TCSANOW, &t); }
    lg("pty: master fd=%d slave=%s (raw)", PTM, PTSNAME);
    return 0;
}
static void build_wifi(const char *ip, int port, const char *ssid, const char *psk, const char *bssid) {
    memset(WIFI, 0, sizeof WIFI);
    cxxstr_set((cxxstr *)(WIFI + 0x00), bssid);
    cxxstr_set((cxxstr *)(WIFI + 0x28), ip);
    *(int *)(WIFI + 0x48) = port;
    cxxstr_set((cxxstr *)(WIFI + 0x50), ssid);
    cxxstr_set((cxxstr *)(WIFI + 0x70), psk);
    *(int *)(WIFI + 0x90) = 5;   /* WPA2_PERSONAL */
    snprintf(LISTEN_IP, sizeof LISTEN_IP, "%s", ip); LISTEN_PORT = port;
}
static int tcp_listening(int port) {
    FILE *f = fopen("/proc/net/tcp", "r"); if (!f) return -1;
    char line[256]; int hit = 0; char want[8]; snprintf(want, sizeof want, ":%04X", port);
    while (fgets(line, sizeof line, f)) if (strstr(line, want) && strstr(line, " 0A ")) { hit = 1; break; }
    fclose(f); return hit;
}
static int read_frame(int fd, int timeout_ms, int *id, uint8_t *buf, int cap) {
    uint8_t h[4]; int got = 0;
    while (got < 4) {
        struct pollfd p = { fd, POLLIN, 0 }; if (poll(&p, 1, timeout_ms) <= 0) return -1;
        int n = read(fd, h + got, 4 - got); if (n <= 0) return -1; got += n;
    }
    int len = (h[0] << 8) | h[1]; *id = (h[2] << 8) | h[3]; got = 0;
    while (got < len && got < cap) {
        struct pollfd p = { fd, POLLIN, 0 }; if (poll(&p, 1, timeout_ms) <= 0) return -1;
        int n = read(fd, buf + got, (len < cap ? len : cap) - got); if (n <= 0) return -1; got += n;
    }
    return len;
}
static void hexlog(const char *tag, const uint8_t *b, int n) {
    char s[3 * 64 + 1] = ""; int m = n < 64 ? n : 64;
    for (int i = 0; i < m; i++) sprintf(s + 3 * i, "%02x ", b[i]);
    lg("%s (%d B): %s%s", tag, n, s, n > 64 ? "..." : "");
}

static int begin_native(int force) {
    void *m; void *dm = dm_of(&m);
    if (!dm) { lg("begin: REFUSED - DeviceManager absent (run coldstart first)"); return -1; }
    char *d = dm;
    if (*(void **)(d + 0x28) == NULL) { lg("begin: REFUSED - RfcommManager NULL"); return -1; }
    int ctl = *(int *)(d + 0x70), type = dmGetDeviceType(dm);
    if (type == 0) { lg("begin: REFUSED - a USB AA session is active (deviceType=0)"); return -1; }
    if (ctl != 0) {
        if (!force) { lg("begin: REFUSED - mController=%d (native would not register our DeviceInfo). Re-run with 'force' to temporarily set 0", ctl); return -1; }
        lg("begin: force: mController %d -> 0 for this session (restored on stop)", ctl);
        *(int *)(d + 0x70) = 0;
    }
    SAVED_WS = *(uint8_t *)(d + 0x79); SAVED_TYPE = type;
    dmSetWifiService(dm, 1);
    cxxstr_set(&PATHSTR, PTSNAME);
    lg("begin: setWifiService(1) (was %d); CAndroidAutoMain::setWifiConnectionInfo(path=%s, ip=%s port=%d)", SAVED_WS, PTSNAME, LISTEN_IP, LISTEN_PORT);
    aaSetWCI(m, &PATHSTR, WIFI);
    SESSION = 1;
    dump_state("begin");
    return 0;
}

static void cmd_stop(void) {
    void *m; void *dm = dm_of(&m);
    if (dm && SESSION) {
        lg("stop: closeBluetoothConnection(%s), closeTcpConnection(0)", PTSNAME);
        dmCloseBt(dm, &PATHSTR); dmCloseTcp(dm, 0);
        if (SAVED_WS >= 0) dmSetWifiService(dm, SAVED_WS);
        if (SAVED_TYPE >= 0 && dmGetDeviceType(dm) != SAVED_TYPE) dmSetDeviceType(dm, SAVED_TYPE);
    }
    if (PTS_HOLD >= 0) close(PTS_HOLD);
    if (PTM >= 0) close(PTM);
    PTS_HOLD = PTM = -1; SESSION = 0;
    dump_state("stop");
    lg("stop: tcp :%d listening=%d", LISTEN_PORT ? LISTEN_PORT : 5288, tcp_listening(LISTEN_PORT ? LISTEN_PORT : 5288));
}

static void cmd_selftest(int force) {
    if (SESSION) { lg("selftest: REFUSED - a session is active (stop first)"); return; }
    if (tcp_listening(5288) == 1) { lg("selftest: :5288 ALREADY listening before we start (native already serving?)"); }
    if (open_pty() < 0) return;
    build_wifi("127.0.0.1", 5288, "NDG-SELFTEST", "ndg-selftest-0000", "hh:mm:ss:hh:mm:ss");
    if (begin_native(force) < 0) { cmd_stop(); return; }
    uint8_t buf[2048]; int id = -1;
    int n = read_frame(PTM, 5000, &id, buf, sizeof buf);
    if (n < 0) { lg("selftest: NO frame from native within 5 s (expected VersionRequest id 4)"); cmd_stop(); return; }
    hexlog(id == 4 ? "selftest: <- VersionRequest(4)" : "selftest: <- unexpected frame", buf, n);
    lg("selftest: <- id=%d", id);
    static const uint8_t vresp[4] = { 0, 0, 0, 5 };   /* empty WifiVersionResponse = status 0 */
    if (write(PTM, vresp, 4) != 4) lg("selftest: write VersionResponse failed: %s", strerror(errno));
    else lg("selftest: -> VersionResponse(5) empty (status 0)");
    for (int k = 0; k < 3; k++) {
        n = read_frame(PTM, 4000, &id, buf, sizeof buf);
        if (n < 0) break;
        lg("selftest: <- id=%d %s", id, id == 1 ? "StartRequest (native has started its TCP server)" : "");
        hexlog("selftest:    payload", buf, n);
        if (id == 1) break;
    }
    int l = tcp_listening(5288);
    lg("selftest: RESULT native TcpServer %s on :5288", l == 1 ? "IS LISTENING" : "is NOT listening");
    dump_state("selftest");
    cmd_stop();
}

/* real session: PTY <-> /run/ndg_aa/spp.sock ; the SPP bridge (vbtd side) connects when RFCOMM is up */

/* WPP version-response fix (on-car): the phone answers the HU's WifiVersionRequest with
 * version_status=-8 (protobuf field 4), liblinux-head-unit logs "unsupported RFCOMM version" -> wifiSupported=0
 * -> aborts before WifiStartRequest. Rewrite a COMPLETE type-5 frame's field 4 to 0 so the native exchange
 * continues (Fidel10 showed the phone proceeds through Start/Info without the version step). Frame:
 * u16 BE payload len | u16 BE msg type | payload (len excludes the 4-byte header). AA_FIX_VERSION=0 disables. */

/* WPP version-REQUEST fix (on-car, root cause of status -8): liblinux-head-unit sends
 * WifiVersionRequest {1:major 2:minor 3:supported_wifi_channel_type=CHANNELS_5GHZ_ONLY(0)} with NO field 4
 * (repeated packed supported_wifi_channels). Current Android Auto then answers
 * STATUS_NO_SUPPORTED_WIFI_CHANNELS(-8) and stops (Open Headunit wireless.proto / WppSessionChannelPolicy;
 * their HU sends e.g. CHANNELS_5GHZ_ONLY + 5745). Append field 4 = [our AP centre frequency in MHz], read from
 * /run/ndg_aa/chan_mhz (written by module 76), default 5745 (ch149). AA_FIX_CHANNELS=0 disables. */
static int fix_version_req(const unsigned char *b, int n, unsigned char *out){
  const char *e = getenv("AA_FIX_CHANNELS"); if (e && e[0]=='0') return -1;
  if (n < 4) return -1;
  int plen = (b[0]<<8)|b[1], type = (b[2]<<8)|b[3];
  if (type != 4 || plen != n-4) return -1;
  for (int i=4;i<n;){                         /* refuse if field 4 already present */
    int key=b[i++], wt=key&7;
    if ((key>>3)==4) return -1;
    if (wt==0){ while(i<n && (b[i]&0x80)) i++; i++; }
    else if (wt==2){ if (i>=n || (b[i]&0x80)) return -1; i += 1 + b[i]; }
    else return -1;
  }
  int mhz = 5745; FILE *f = fopen("/run/ndg_aa/chan_mhz","r"); if (f){ if (fscanf(f,"%d",&mhz)!=1) mhz=5745; fclose(f); }
  if (mhz < 2400 || mhz > 6000) mhz = 5745;
  unsigned char v[4]; int vl=0; unsigned x=(unsigned)mhz; do { v[vl]=x&0x7f; x>>=7; if (x) v[vl]|=0x80; vl++; } while (x);
  memcpy(out, b, n); int o=n;
  out[o++] = (4<<3)|2; out[o++] = vl; memcpy(out+o, v, vl); o += vl;
  out[0] = ((o-4)>>8)&0xff; out[1] = (o-4)&0xff;
  return o;
}

static int fix_version_resp(unsigned char *b, int n, unsigned char *out){
  const char *e = getenv("AA_FIX_VERSION"); if (e && e[0]=='0') return -1;
  if (n < 4) return -1;
  int plen = (b[0]<<8)|b[1], type = (b[2]<<8)|b[3];
  if (type != 5 || plen != n-4) return -1;
  int i=4, o=4, changed=0;
  while (i < n){
    int key = b[i], wt = key & 7, start = i; i++;
    if (wt == 0){                                  /* varint */
      int vs = i; while (i < n && (b[i] & 0x80)) i++; i++; if (i > n) return -1;
      if ((key>>3) == 4){ out[o++] = key; out[o++] = 0; changed = 1; (void)vs; continue; }
    } else if (wt == 2){                           /* length-delimited (short lengths only) */
      if (i >= n || (b[i] & 0x80)) return -1; int l = b[i++]; i += l; if (i > n) return -1;
    } else return -1;
    memcpy(out+o, b+start, i-start); o += i-start;
  }
  if (!changed) return -1;
  out[0] = ((o-4)>>8)&0xff; out[1] = (o-4)&0xff; out[2] = 0; out[3] = 5;
  return o;
}

/* WPP frame logger: logs EVERY chunk both ways (type of each complete frame + up to 256 B hex). On-car only the
 * first chunk was logged, so the Start/Info exchange (76 B HU->phone, 36 B phone->HU) could not be decoded. */
static const char *wpp_name(int t){
  switch(t){ case 1: return "WifiStartRequest"; case 2: return "WifiInfoRequest"; case 3: return "WifiInfoResponse";
    case 4: return "WifiVersionRequest"; case 5: return "WifiVersionResponse"; case 6: return "WifiConnectStatus";
    case 7: return "WifiStartResponse"; default: return "?"; } }
static void wpp_log(const char *dir, const uint8_t *b, int n){
  char s[3*256+1] = ""; int m = n < 256 ? n : 256;
  for (int i = 0; i < m; i++) sprintf(s + 3*i, "%02x ", b[i]);
  char ty[160] = ""; int o = 0;
  for (int i = 0; i + 4 <= n && o < 140; ){ int pl = (b[i]<<8)|b[i+1], t = (b[i+2]<<8)|b[i+3];
    o += snprintf(ty+o, sizeof ty-o, "%s[%d %s len %d]", o?" ":"", t, wpp_name(t), pl); i += 4 + pl; }
  lg("wpp %s %d B %s: %s%s", dir, n, ty, s, n > 256 ? "..." : "");
  /* identity the phone presents (compare across boots): WifiVersionResponse string fields (e.g. field 3) */
  if (n >= 4 && ((b[2]<<8)|b[3]) == 5) {
    int pl = (b[0]<<8)|b[1]; if (pl > n - 4) pl = n - 4;
    for (int i = 4; i < 4 + pl; ) { int key = b[i++], wt = key & 7;
      if (wt == 0) { while (i < 4 + pl && (b[i] & 0x80)) i++; i++; }
      else if (wt == 2 && i < 4 + pl && !(b[i] & 0x80)) { int l = b[i++]; char v[129]; int m = l < 128 ? l : 128;
        if (i + m > 4 + pl) break; memcpy(v, b + i, m); v[m] = 0; for (int k = 0; k < m; k++) if (v[k] < 32 || v[k] > 126) v[k] = '.';
        lg("AA_IDENTITY wpp WifiVersionResponse field %d = \"%s\"", key >> 3, v); i += l; }
      else break; }
  }
}
/* hold-after-SPP-close (on-car, the reason AA stopped): Android Auto closes RFCOMM ~2 s after the
 * Start/Info exchange and THEN joins the AP and connects to IP:5288. The old bridge called cmd_stop() on SPP close,
 * so :5288 was gone (hh:mm:ss) before the phone joined (hh:mm:ss); its BT retries then hit a closed spp.sock.
 * Now: keep the session (PTY + TcpServer) after SPP closes; keep accepting SPP; a NEW SPP connection while no phone
 * TCP session exists restarts a fresh native exchange. AA_HOLD_S (default 180) = how long a held session waits for
 * the phone's TCP before it is stopped. AA_KEEP_ON_SPP_CLOSE=0 restores the old stop-on-close behaviour. */
static int tcp_established(int port);
static volatile int BRIDGE_ON = 0, BRIDGE_QUIT = 0;   /* bridge thread alive / asked to exit (worker "stop") */
static int hold_secs(void){ const char *e = getenv("AA_HOLD_S"); int v = e ? atoi(e) : 180; return v > 0 ? v : 180; }
static int keep_on_close(void){ const char *e = getenv("AA_KEEP_ON_SPP_CLOSE"); return !(e && e[0]=='0'); }
static void *bridge_thread(void *arg) {
    int force = (int)(intptr_t)arg;
    int ls = socket(AF_UNIX, SOCK_STREAM, 0); struct sockaddr_un a = { .sun_family = AF_UNIX };
    snprintf(a.sun_path, sizeof a.sun_path, DIR_ "/spp.sock"); unlink(a.sun_path);
    if (bind(ls, (struct sockaddr *)&a, sizeof a) || listen(ls, 1)) { lg("bridge: listen %s failed: %s", a.sun_path, strerror(errno)); return NULL; }
    chmod(a.sun_path, 0600);
    lg("bridge: waiting for the SPP bridge on %s (connect = SPP established); keep-on-close=%d hold=%ds", a.sun_path, keep_on_close(), hold_secs());
    int nconn = 0; time_t held_since = 0; BRIDGE_ON = 1; BRIDGE_QUIT = 0;
    for (;;) {
        if (BRIDGE_QUIT) { lg("bridge: stop requested - listener closed"); break; }
        /* wait for the next SPP connection; while holding, time out the held session if the phone never came */
        struct pollfd lp = { ls, POLLIN, 0 };
        int pr = poll(&lp, 1, 1000);
        if (pr == 0) {
            if (held_since && tcp_established(LISTEN_PORT) != 1 && time(NULL) - held_since >= hold_secs()) {
                lg("bridge: held %ds without a phone TCP connection -> stopping the session (listener stays for a new SPP)", hold_secs());
                cmd_stop(); held_since = 0;
            }
            if (held_since && tcp_established(LISTEN_PORT) == 1) { lg("bridge: phone TCP session up - hold ends (session stays)"); held_since = 0; }
            if (!SESSION && PTM < 0 && nconn && !keep_on_close()) break;
            continue;
        }
        if (pr < 0) break;
        int c = accept(ls, NULL, NULL);
        if (c < 0) { lg("bridge: accept failed: %s", strerror(errno)); continue; }
        nconn++;
        if (SESSION && tcp_established(LISTEN_PORT) == 1) {
            lg("bridge: SPP #%d while a phone TCP session is up - bridging it to the existing PTY (no restart)", nconn);
        } else {
            if (SESSION) { lg("bridge: SPP #%d with no phone TCP yet -> restarting a fresh native exchange", nconn); cmd_stop(); }
            if (PTM < 0 && open_pty() < 0) { close(c); continue; }
            lg("bridge: SPP #%d connected -> starting native exchange (HU sends VersionRequest first)", nconn);
            if (begin_native(force) < 0) { close(c); cmd_stop(); continue; }
        }
        held_since = 0;
        uint8_t b[4096]; unsigned long up = 0, down = 0;
        for (;;) {
            struct pollfd p[2] = { { PTM, POLLIN, 0 }, { c, POLLIN, 0 } };
            if (poll(p, 2, -1) < 0) break;
            if (p[0].revents & POLLIN) { int n = read(PTM, b, sizeof b); if (n <= 0) break; down += n;
              unsigned char fq[sizeof b + 16]; int m = fix_version_req((unsigned char*)b, n, fq);
              if (m > 0){ wpp_log("HU->phone (VersionRequest + supported_wifi_channels added)", fq, m); if (write(c, fq, m) != m) break; }
              else { wpp_log("HU->phone", b, n); if (write(c, b, n) != n) break; } }
            if (p[1].revents & POLLIN) { int n = read(c, b, sizeof b); if (n <= 0) break; up += n;
              unsigned char fx[sizeof b + 16]; int m = fix_version_resp((unsigned char*)b, n, fx);
              wpp_log("phone->HU", b, n);
              if (m > 0){ wpp_log("phone->HU (status rewritten to 0)", fx, m); if (write(PTM, fx, m) != m) break; }
              else if (write(PTM, b, n) != n) break; }
            if ((p[0].revents | p[1].revents) & (POLLHUP | POLLERR)) break;
        }
        close(c);
        lg("bridge: SPP #%d closed (HU->phone %lu B, phone->HU %lu B); tcp :%d listening=%d established=%d", nconn, down, up,
           LISTEN_PORT, tcp_listening(LISTEN_PORT), tcp_established(LISTEN_PORT));
        if (!keep_on_close()) { lg("bridge: AA_KEEP_ON_SPP_CLOSE=0 -> ending native session"); cmd_stop(); break; }
        lg("bridge: HOLDING the session (PTY + :%d stay up) for up to %ds - the phone should now join the AP and connect", LISTEN_PORT, hold_secs());
        held_since = time(NULL);
    }
    close(ls); unlink(a.sun_path); BRIDGE_ON = 0;
    return NULL;
}
static int tcp_established(int port) {
    FILE *f = fopen("/proc/net/tcp", "r"); if (!f) return -1;
    char line[256]; int hit = 0; char want[8]; snprintf(want, sizeof want, ":%04X", port);
    while (fgets(line, sizeof line, f)) {
        char loc[64], st[8]; if (sscanf(line, "%*d: %63s %*s %7s", loc, st) != 2) continue;
        if (strstr(loc, want) && strcmp(st, "01") == 0) { hit = 1; break; }
    }
    fclose(f); return hit;
}
/* AA_NET_TUNE (default 1; 0 in /tmp/.ndg_settings.conf = off): the factory TcpServer's :5288 sockets get a big receive
   buffer (video comes in from the phone), no Nagle, quick ACKs and the Wi-Fi video priority (SO_PRIORITY 5, DSCP CS4 /
   IP_TOS 0x88 -> WMM video queue). The listener is tuned first (accepted sockets inherit all but TCP_QUICKACK), then each
   established socket once. Same process, so a plain setsockopt on AppProjection's own fd. (After addioCable, which tunes
   the same socket.) wireless.sh raises net.core.rmem_max / wmem_max so the buffer size is not clamped. */
static int net_tune_on(void) {
    static int v = -1; if (v >= 0) return v;
    v = 1; FILE *f = fopen("/tmp/.ndg_settings.conf", "r"); char ln[128];
    if (f) { while (fgets(ln, sizeof ln, f)) if (!strncmp(ln, "AA_NET_TUNE=0", 13)) v = 0; fclose(f); }
    return v;
}
static int lf_rcvtimeo_on(void);
static unsigned long TUNED[16]; static int TUNED_RB[16], NTUNED;   /* socket inode + the buffer size it got */
static int tune_fd(int fd, int est) {
    int one = 1, rb = 2 * 1024 * 1024, pr = 5, tos = 0x88, bad = 0;
    bad += setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rb, sizeof rb) != 0;
    bad += setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one) != 0;
    bad += setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, sizeof tos) != 0;          /* first: IP_TOS also resets the priority */
    bad += setsockopt(fd, SOL_SOCKET, SO_PRIORITY, &pr, sizeof pr) != 0;
    if (est) bad += setsockopt(fd, IPPROTO_TCP, TCP_QUICKACK, &one, sizeof one) != 0;
    if (est && lf_rcvtimeo_on()) { struct timeval w = { 120, 0 }; if (!setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &w, sizeof w)) lg("link fix: receive timeout 120 s on the phone connection (fd %d; accepted sockets inherit the listener's 5 s)", fd); }
    int got = 0; socklen_t gl = sizeof got; getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &got, &gl);
    lg("net tune: %s fd %d: rcvbuf %d B, nodelay, priority 5, tos 0x88%s%s", est ? "phone connection" : "listener", fd, got,
       est ? ", quickack" : "", bad ? " (some options refused)" : "");
    return got;
}
/* recheck = also look again at sockets tuned before: liblinux-head-unit sets its own small SO_RCVBUF (16 KB per addioCable),
   possibly after we tuned an accepted socket; one below the size it got from us is tuned again (logged, so a fight shows) */
static void net_tune(int port, int recheck) {
    if (!port || !net_tune_on()) return;
    FILE *f = fopen("/proc/net/tcp", "r"); if (!f) return;
    char line[256], want[8]; unsigned long ino[8]; int st[8], n = 0, fresh = 0; snprintf(want, sizeof want, ":%04X", port);
    while (fgets(line, sizeof line, f) && n < 8) {
        char loc[64]; unsigned s2; unsigned long in;
        if (sscanf(line, "%*d: %63s %*s %x %*s %*s %*s %*s %*s %lu", loc, &s2, &in) != 3 || !in) continue;
        size_t ll = strlen(loc); if (ll < 5 || strcmp(loc + ll - 5, want)) continue;
        if (s2 != 0x0A && s2 != 0x01) continue;
        int seen = 0; for (int k = 0; k < NTUNED && k < 16; k++) if (TUNED[k] == in) seen = 1;
        if (!seen) fresh = 1;
        ino[n] = in; st[n] = s2; n++;
    }
    fclose(f); if (!n || (!fresh && !recheck)) return;
    DIR *d = opendir("/proc/self/fd"); if (!d) return; struct dirent *e;
    while ((e = readdir(d))) {
        char pth[300], tg[64]; snprintf(pth, sizeof pth, "/proc/self/fd/%s", e->d_name);
        ssize_t l = readlink(pth, tg, sizeof tg - 1); if (l <= 0) continue; tg[l] = 0;
        unsigned long in; if (sscanf(tg, "socket:[%lu]", &in) != 1) continue;
        for (int k = 0; k < n; k++) if (ino[k] == in) {
            int fd = atoi(e->d_name), seen = -1, rb = 0; socklen_t gl = sizeof rb;
            for (int j = 0; j < NTUNED && j < 16; j++) if (TUNED[j] == in) seen = j;
            if (seen >= 0 && (getsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rb, &gl) || rb >= TUNED_RB[seen])) continue;
            if (seen >= 0) lg("net tune: fd %d receive buffer back at %d B (set by the head unit) - tuning again", fd, rb);
            int got = tune_fd(fd, st[k] == 0x01);
            if (seen >= 0) TUNED_RB[seen] = got;
            else { TUNED[NTUNED % 16] = in; TUNED_RB[NTUNED % 16] = got; NTUNED++; } }
    }
    closedir(d);
}
/* ---------- wireless link fixes: AA_LINK_FIX (untested: only with TRY_UNTESTED=1; AA_LINK_FIX=0 keeps them off) ----------
 * After addioCable (vendor/aawireless.c, GPL-3.0-or-later), which found both faults in the factory liblinux-head-unit:
 *   1. PeriodicPingChecker::getTimestamp() is the wall clock. When the head unit corrects its time by more than 3 s (GPS /
 *      radio time), the ping in flight looks 3 s late and the factory ends a healthy session. -> monotonic clock here.
 *   2. The ping "no answer" timer is 3000 ms, a wired-USB figure; a Wi-Fi scan or a Bluetooth coexistence pause can take
 *      longer. -> 15000 ms, only while the device type is wireless (a cable session keeps 3000 ms).
 *   3. The phone's :5288 socket has a 5 s receive timeout and the factory read treats a timeout as a dead link. -> 120 s on
 *      the phone connection (the ping checker still watches the link). The listener keeps its factory timeout.
 *   4. The audio sinks are set up with max_unacked = 1: every audio packet waits for the previous one's acknowledgement,
 *      so one late ACK over Wi-Fi is an audible gap. -> 16, written when the factory registers a sink's audio format
 *      (AudioSink::addSupportedConfiguration), and only if the field (AudioSink+0x20, addioCable's offset) reads exactly
 *      the factory 1 at that moment: on a build where the layout differs it is left alone and the log says what was
 *      there. Not for a cable session (device type USB).
 * addioCable interposes the symbols with LD_PRELOAD. This helper arrives in a running process, so it redirects the
 * library's own JUMP_SLOTs instead, found BY NAME in its relocation table (no per-firmware address): a slot is taken only
 * if its symbol resolves into liblinux-head-unit (libc for setsockopt) and the slot still holds that function or the
 * library's lazy stub. The three ping slots go in together or not at all. Nothing is ever put back (the .so stays loaded). */
static volatile int LF_WL;       /* 1 while DeviceManager's device type is wireless (monitor thread) */
static int LF_ON, LF_PING, LF_SOCK, LF_AUD;
typedef int (*lf_ac_fn)(void *, unsigned, unsigned, unsigned); static lf_ac_fn lf_o_ac;
static int lf_devtype(void);
static int hk_lf_ac(void *sink, unsigned rate, unsigned bits, unsigned ch) {
    if (sink) {
        int32_t *p = (int32_t *)((char *)sink + 0x20), cur = 0; int dt = lf_devtype();
        if (dt == 0) lg("link fix: audio sink %u Hz %u ch on a cable session - window left alone", rate, ch);
        else if (sread((uintptr_t)p, &cur, 4) || cur != 1) lg("link fix: audio sink %u Hz %u ch: the window field reads %d, not the factory 1 -> left alone", rate, ch, (int)cur);
        else { *p = 16; lg("link fix: audio sink %u Hz %u-bit %u ch: unacknowledged-packet window 1 -> 16", rate, bits, ch); }
    }
    return lf_o_ac(sink, rate, bits, ch);
}
typedef long (*lf_ts_fn)(void *); typedef int (*lf_st_fn)(void *, int *, long, void (*)(int, void *), void *);
typedef long (*lf_ct_fn)(void *, long, long); typedef int (*lf_so_fn)(int, int, int, const void *, socklen_t);
static lf_ts_fn lf_o_ts; static lf_st_fn lf_o_st; static lf_ct_fn lf_o_ct; static lf_so_fn lf_o_so; static void *lf_pingcb;
#define LF_PING_WIRED_MS 3000L
#define LF_PING_WIFI_MS  15000L
#define LF_RCVTIMEO_S    120
static int linkfix_wanted(void) {
    const char *e = getenv("AA_LINK_FIX"); if (e) return e[0] == '1';       /* host tests */
    int unt = 0, off = 0; FILE *f = fopen("/tmp/.ndg_settings.conf", "r"); char ln[128];
    if (f) { while (fgets(ln, sizeof ln, f)) {
        if (!strncmp(ln, "TRY_UNTESTED=1", 14)) unt = 1;
        if (!strncmp(ln, "AA_LINK_FIX=0", 13)) off = 1;
    } fclose(f); }
    return unt && !off;
}
static long hk_lf_ts(void *self) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) return (long)ts.tv_sec * 1000L + ts.tv_nsec / 1000000L + 1000000000L;   /* never 0 after a cold boot */
    return lf_o_ts(self);
}
static int hk_lf_st(void *self, int *key, long ms, void (*cb)(int, void *), void *arg) {
    if (ms == LF_PING_WIRED_MS && lf_pingcb && (void *)cb == lf_pingcb && LF_WL) {
        static int once; if (!__atomic_exchange_n(&once, 1, __ATOMIC_SEQ_CST)) lg("link fix: ping timeout %ld -> %ld ms for this wireless session", ms, LF_PING_WIFI_MS);
        ms = LF_PING_WIFI_MS;
    }
    return lf_o_st(self, key, ms, cb, arg);
}
static long hk_lf_ct(void *self, long rtt, long sent) {
    if (rtt < 0) rtt = 0;                       /* a ping sent on the old clock, answered on the new one */
    else if (LF_WL && rtt > LF_PING_WIRED_MS && rtt <= LF_PING_WIFI_MS) {
        static unsigned n; unsigned k = __atomic_add_fetch(&n, 1, __ATOMIC_RELAXED);
        if (k <= 30 || k % 50 == 0) lg("link fix: slow ping answer %ld ms tolerated (#%u; the factory limit is %ld ms)", rtt, k, LF_PING_WIRED_MS);
        rtt = LF_PING_WIRED_MS - 500;
    } else if (LF_WL && rtt > LF_PING_WIFI_MS) lg("link fix: ping answer %ld ms is over the %ld ms wireless limit", rtt, LF_PING_WIFI_MS);
    return lf_o_ct(self, rtt, sent);
}
static int lf_phone_sock(int fd) {              /* a connected TCP socket on local port 5288 */
    struct sockaddr_storage a; socklen_t al = sizeof a; int ty = 0; socklen_t tl = sizeof ty;
    if (getsockname(fd, (struct sockaddr *)&a, &al) || (a.ss_family != AF_INET && a.ss_family != AF_INET6)) return 0;
    if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &ty, &tl) || ty != SOCK_STREAM) return 0;
    unsigned lp = a.ss_family == AF_INET ? ntohs(((struct sockaddr_in *)&a)->sin_port) : ntohs(((struct sockaddr_in6 *)&a)->sin6_port);
    if (lp != 5288) return 0;
    al = sizeof a; return getpeername(fd, (struct sockaddr *)&a, &al) == 0;
}
static int hk_lf_so(int fd, int level, int opt, const void *val, socklen_t len) {
    if (level == SOL_SOCKET && opt == SO_RCVTIMEO && val && len >= (socklen_t)sizeof(struct timeval)) {
        const struct timeval *tv = val;
        if (tv->tv_sec > 0 && tv->tv_sec < 30 && lf_phone_sock(fd)) {
            struct timeval w = { LF_RCVTIMEO_S, 0 }; int e = errno;
            lg("link fix: receive timeout %lds -> %ds on the phone connection (fd %d)", (long)tv->tv_sec, LF_RCVTIMEO_S, fd); errno = e;
            return lf_o_so(fd, level, opt, &w, sizeof w);
        }
    }
    return lf_o_so(fd, level, opt, val, len);
}
struct lf_dyn { uintptr_t base; const ElfW(Dyn) *dyn; };
static int lf_phdr(struct dl_phdr_info *i, size_t sz, void *d) {
    struct lf_dyn *o = d; (void)sz;
    if (!i->dlpi_name || !strstr(i->dlpi_name, "liblinux-head-unit") || (uintptr_t)i->dlpi_addr != BASE_LHU) return 0;
    for (int k = 0; k < i->dlpi_phnum; k++) if (i->dlpi_phdr[k].p_type == PT_DYNAMIC) {
        o->base = i->dlpi_addr; o->dyn = (const ElfW(Dyn) *)(i->dlpi_addr + i->dlpi_phdr[k].p_vaddr); return 1; }
    return 0;
}
static int lf_in_lhu(const void *a) { Dl_info di; return a && dladdr(a, &di) && di.dli_fname && strstr(di.dli_fname, "liblinux-head-unit"); }
/* the library's JUMP_SLOT for an imported / preemptible symbol, by name; 0 = none */
static uintptr_t lf_slot(const struct lf_dyn *L, const char *name) {
    uintptr_t jr = 0, sym = 0, str = 0; size_t jsz = 0, ssz = 0; long plt = 0;
    for (const ElfW(Dyn) *d = L->dyn; d->d_tag != DT_NULL; d++) {
        uintptr_t v = d->d_un.d_ptr;
        switch (d->d_tag) {
            case DT_JMPREL: jr = v < L->base ? v + L->base : v; break;
            case DT_SYMTAB: sym = v < L->base ? v + L->base : v; break;
            case DT_STRTAB: str = v < L->base ? v + L->base : v; break;
            case DT_PLTRELSZ: jsz = d->d_un.d_val; break;
            case DT_STRSZ: ssz = d->d_un.d_val; break;
            case DT_PLTREL: plt = (long)d->d_un.d_val; break;
        }
    }
    if (!jr || !sym || !str || !jsz || plt != DT_RELA) return 0;
    const ElfW(Rela) *r = (const ElfW(Rela) *)jr; size_t n = jsz / sizeof *r, nl = strlen(name);
    for (size_t k = 0; k < n; k++) {
        if (ELF64_R_TYPE(r[k].r_info) != R_X86_64_JUMP_SLOT) continue;
        const ElfW(Sym) *sy = (const ElfW(Sym) *)sym + ELF64_R_SYM(r[k].r_info);
        if (ssz && (size_t)sy->st_name + nl >= ssz) continue;
        if (!strcmp((const char *)str + sy->st_name, name)) return L->base + r[k].r_offset;
    }
    return 0;
}
static int lf_write(uintptr_t slot, uintptr_t val) {
    long pg = sysconf(_SC_PAGESIZE); uintptr_t page = slot & ~(uintptr_t)(pg - 1); int prot = -1;
    FILE *f = fopen("/proc/self/maps", "r"); char line[256]; if (!f) return -1;
    while (fgets(line, sizeof line, f)) { unsigned long lo, hi; char pm[8]; if (sscanf(line, "%lx-%lx %7s", &lo, &hi, pm) != 3) continue;
        if (slot >= lo && slot < hi) { prot = (pm[0] == 'r' ? PROT_READ : 0) | (pm[1] == 'w' ? PROT_WRITE : 0) | (pm[2] == 'x' ? PROT_EXEC : 0); break; } }
    fclose(f); if (prot < 0) return -1;
    if (!(prot & PROT_WRITE) && mprotect((void *)page, pg, prot | PROT_WRITE)) return -1;
    __atomic_store_n((uintptr_t *)slot, val, __ATOMIC_SEQ_CST);
    if (!(prot & PROT_WRITE)) mprotect((void *)page, pg, prot);
    return 0;
}
/* slot + the real function for one symbol; 0 = usable. lhu = the function must live in liblinux-head-unit */
static int lf_find(const struct lf_dyn *L, const char *name, int lhu, uintptr_t *slot, void **real) {
    *slot = lf_slot(L, name); *real = dlsym(RTLD_DEFAULT, name);
    if (!*slot || !*real) { lg("link fix: %s: %s", name, !*slot ? "no slot in liblinux-head-unit" : "symbol not found"); return -1; }
    if (lhu && !lf_in_lhu(*real)) { lg("link fix: %s resolves outside liblinux-head-unit (someone else interposes it) -> left alone", name); return -1; }
    uintptr_t cur = rq(*slot);
    if (cur != (uintptr_t)*real && !lf_in_lhu((void *)cur)) { lg("link fix: %s: the slot already points elsewhere (%#lx) -> left alone", name, (unsigned long)cur); return -1; }
    return 0;
}
static void linkfix_install(void) {
    if (LF_ON) return;
    if (!linkfix_wanted()) { lg("link fix: off (untested: needs Untested features on; AA_LINK_FIX=0 keeps it off)"); return; }
    struct lf_dyn L = { 0, NULL }; dl_iterate_phdr(lf_phdr, &L);
    if (!L.dyn) { lg("link fix: liblinux-head-unit's dynamic section not found -> nothing changed"); return; }
    uintptr_t s_ts, s_st, s_ct, s_so; void *r_ts, *r_st, *r_ct, *r_so;
    lf_pingcb = dlsym(RTLD_DEFAULT, "_Z16pingTimerHandleriPv"); if (!lf_in_lhu(lf_pingcb)) lf_pingcb = NULL;
    int a = lf_find(&L, "_ZN19PeriodicPingChecker12getTimestampEv", 1, &s_ts, &r_ts),
        b = lf_find(&L, "_ZN19PeriodicPingChecker12checkTimeoutEll", 1, &s_ct, &r_ct),
        c = lf_find(&L, "_ZN5Timer9set_timerEPilPFviPvES1_", 1, &s_st, &r_st);
    if (!a && !b && !c && lf_pingcb) {
        lf_o_ts = (lf_ts_fn)r_ts; lf_o_ct = (lf_ct_fn)r_ct; lf_o_st = (lf_st_fn)r_st;
        /* checkTimeout first: it is what makes a clock change mid-ping harmless */
        if (!lf_write(s_ct, (uintptr_t)hk_lf_ct) && !lf_write(s_st, (uintptr_t)hk_lf_st) && !lf_write(s_ts, (uintptr_t)hk_lf_ts)) LF_PING = 1;
        lg("link fix: ping checker %s (monotonic clock; %ld ms timeout while wireless)", LF_PING ? "ARMED" : "write FAILED", LF_PING_WIFI_MS);
    } else lg("link fix: ping checker left stock (a symbol or slot is missing on this firmware)");
    if (!lf_find(&L, "setsockopt", 0, &s_so, &r_so)) {
        lf_o_so = (lf_so_fn)r_so; if (!lf_write(s_so, (uintptr_t)hk_lf_so)) LF_SOCK = 1;
        lg("link fix: phone-connection receive timeout %s (%d s)", LF_SOCK ? "ARMED" : "write FAILED", LF_RCVTIMEO_S);
    }
    uintptr_t s_ac; void *r_ac;
    if (!lf_find(&L, "_ZN9AudioSink25addSupportedConfigurationEjjj", 0, &s_ac, &r_ac)) {
        lf_o_ac = (lf_ac_fn)r_ac; if (!lf_write(s_ac, (uintptr_t)hk_lf_ac)) LF_AUD = 1;
        lg("link fix: audio window %s (1 -> 16 from the next session's sink set-up)", LF_AUD ? "ARMED" : "write FAILED");
    }
    LF_ON = 1;
}
static int lf_rcvtimeo_on(void) { return LF_SOCK; }
static int lf_devtype(void) {   /* 0 usb, 1 wireless, 2 none; -1 unknown */
    if (!OK_LANDMARKS || !dmGetDeviceType) return -1;
    void *m; void *dm = dm_of(&m); return dm ? dmGetDeviceType(dm) : -1;
}
static void *monitor_thread(void *u) {
    (void)u; int l0 = -1, e0 = -1;
    for (int i = 0; i < 20 && !BRIDGE_ON; i++) usleep(50000);
    while (BRIDGE_ON || SESSION || PTM >= 0) {
        int l = tcp_listening(LISTEN_PORT), e = tcp_established(LISTEN_PORT);
        if (l != l0) { lg(l == 1 ? "TCP_LISTENING :%d (native TcpServer up)" : "tcp :%d not listening", LISTEN_PORT); l0 = l; }
        if (e != e0) { lg(e == 1 ? "PHONE_TCP_CONNECTED on :%d (AA session over Wi-Fi)" : "no established :%d connection", LISTEN_PORT); e0 = e; }
        static unsigned tk; tk++;
        if (l == 1 || e == 1) net_tune(LISTEN_PORT, tk % 5 == 0);
        void *m; void *dm = dm_of(&m);
        static int t0 = -9; int t = dm ? dmGetDeviceType(dm) : -1;
        if (t != t0) { lg("DeviceManager deviceType=%d (0 usb,1 wireless,2 none)%s", t, t == 1 ? "  NATIVE_CONNECTED_DEVICE=1" : ""); t0 = t; }
        LF_WL = t == 1;
        sleep(1);
    }
    LF_WL = 0;
    return NULL;
}
/* opt-in: advertise AAP 1.6 instead of 1.5 (libreceiver-lib Controller::sendVersionRequest builds
   00 01 00 01 00 05 via 'c6 40 05 05' @0xF2E73). MurzzZ used 1.6 for navigation metadata; video works on 1.5. */
static void cmd_ver16(int on) {
    uintptr_t b = 0; void *h = dlopen("libreceiver-lib.so", RTLD_NOW | RTLD_NOLOAD);
    void *f = h ? dlsym(h, "_ZN10Controller18sendVersionRequestEv") : NULL;
    if (!f) { lg("ver16: libreceiver-lib / sendVersionRequest not found"); return; }
    b = (uintptr_t)f - 0xF2E30;
    uint8_t cur[4]; if (sread(b + 0xF2E73, cur, 4)) { lg("ver16: read fail"); return; }
    if (!(cur[0] == 0xc6 && cur[1] == 0x40 && cur[2] == 0x05 && (cur[3] == 0x05 || cur[3] == 0x06))) { lg("ver16: REFUSED context bytes %02x %02x %02x %02x", cur[0], cur[1], cur[2], cur[3]); return; }
    /* the major byte (c6 40 03 01 @0xF2E6B): the nav receiver's AA_NAV_LATEST experiment sets it above 1; then the minor is not ours */
    uint8_t mj[4]; if (sread(b + 0xF2E6B, mj, 4) || !(mj[0] == 0xc6 && mj[1] == 0x40 && mj[2] == 0x03 && mj[3] == 0x01)) { lg("ver16: REFUSED, the major version byte is not 1 (%02x %02x %02x %02x): left to the nav receiver", mj[0], mj[1], mj[2], mj[3]); return; }
    uint8_t want = on ? 6 : 5;
    if (cur[3] == want) { lg("ver16: already minor=%d", want); return; }
    uintptr_t pg = (b + 0xF2E76) & ~0xFFFUL;
    if (mprotect((void *)pg, 0x1000, PROT_READ | PROT_WRITE | PROT_EXEC)) { lg("ver16: mprotect: %s", strerror(errno)); return; }
    *(volatile uint8_t *)(b + 0xF2E76) = want;
    mprotect((void *)pg, 0x1000, PROT_READ | PROT_EXEC);
    lg("ver16: AAP version request now 1.%d (reconnect the phone for it to apply)", want);
}

/* AA DPI: liblinux-head-unit TargetStatusSetting::getTargetDensity(int) just returns a constant
   (mov eax,0xF0 = 240 dpi at +0xD1, followed by jne +0x0a), advertised to the phone in the video config at session
   start. Lower dpi = the phone draws everything smaller (more map, smaller text). RAM-only: patch the imm32 in place
   (mprotect RWX briefly). Verified context bytes; refuses otherwise. Applies from the NEXT phone connection.
   density 0 = restore 240. Allowed 100..400. */
static void cmd_density(int want) {
    void *h = dlopen("liblinux-head-unit.so", RTLD_NOW | RTLD_NOLOAD);
    void *f = h ? dlsym(h, "_ZN19TargetStatusSetting16getTargetDensityEi") : NULL;
    if (!f) { lg("density: liblinux-head-unit / getTargetDensity not found"); return; }
    if (want == 0) want = 240;
    if (want < 100 || want > 400) { lg("density: REFUSED %d (allowed 100..400, 0 = default 240)", want); return; }
    uintptr_t at = (uintptr_t)f + 0xD1; uint8_t cur[7];
    if (sread(at, cur, 7)) { lg("density: read fail"); return; }
    if (!(cur[0] == 0xB8 && cur[3] == 0 && cur[4] == 0 && cur[5] == 0x75 && cur[6] == 0x0A)) {
        lg("density: REFUSED context bytes %02x %02x %02x %02x %02x %02x %02x (expected b8 ?? ?? 00 00 75 0a)", cur[0],cur[1],cur[2],cur[3],cur[4],cur[5],cur[6]); return; }
    int was = cur[1] | (cur[2] << 8);
    if (was == want) { lg("density: already %d dpi", want); return; }
    uintptr_t pg = (at + 1) & ~0xFFFUL, pg2 = (at + 2) & ~0xFFFUL;
    if (mprotect((void *)pg, pg2 == pg ? 0x1000 : 0x2000, PROT_READ | PROT_WRITE | PROT_EXEC)) { lg("density: mprotect: %s", strerror(errno)); return; }
    *(volatile uint8_t *)(at + 1) = (uint8_t)(want & 0xFF);
    *(volatile uint8_t *)(at + 2) = (uint8_t)(want >> 8);
    mprotect((void *)pg, pg2 == pg ? 0x1000 : 0x2000, PROT_READ | PROT_EXEC);
    lg("density: AA video density %d -> %d dpi (factory 240; applies when the phone next connects)", was, want);
}

/* ---------- AA start-up behaviour: first-use notice + bring AA to the front (night) ----------
 * On-car: with wireless AA the head unit showed the first-use notice ("While Android Auto is running, some
 * user and vehicle information will be provided...") at start-up instead of opening AA, and on a reconnect it stayed
 * on the current screen. RE (AppProjection 260128, VMAs = Ghidra - 0x100000):
 *   0x7D7B0 CAAPCtrlBase::onCBServiceDiscoveryRequest: r12d = PCL read (ldbid 0xFF) of APP_PROJECTION_AA_INITPOPUP_SHOW;
 *           0x7D910 `cmp r12d,1` -> 1 = request the notice (mInitPopup=+0x64), anything else = no notice.
 *           Writers: 0x51100 handleSystemPopupResponse (button -> 0), 0x80AC0 handleSystemDefaultSet (-> 1, on the
 *           NotifySystemDefaultSet D-Bus signal with FrsStatus=false), 0x80D20 (-> 1, CEngineMain::onNotifyFactoryReset).
 *   0x4D610 CAAPCtrl::onCBVideoChange(bool) (moc slot; = the phone's VideoFocusRequest): not blocked (0x81200: IsAgreed
 *           +0xF31, +0xF38, +0xF08, cam) -> requestScreenTransition(1002) = com.lge.hyundai.avn.appmanager /transition
 *           (the factory "show AA" request); blocked -> pending (+0xFD0), retried by updatePendingVideoFocus on Confirm.
 *   global CAAP state (singleton ptr @0x436A08): +0 AOAP(USB) connected, +1 AAP mounted, +2 AAP enabled, +3 AA in FG
 *           (procFG/procBG), +0x93 AA setting on.
 * Commands: aastate | notice skip|factory | autoopen on [delay_s]|off | fg
 * late (the maintainer): both workarounds are OFF unless the stick enables them (AA_NOTICE_SKIP / AA_AUTO_OPEN,
 * default 0, "TBD whether needed"); aastate + the watch (logging) always run.
 *   notice skip    RAM-only: the 1-byte immediate of that cmp becomes 0x7F, so a stored 1 is NOT acted on (the stored
 *                  value is never written; 'notice factory' restores the byte).
 *   autoopen on    once per phone TCP session: when AA is enabled, the start-up Confirm is done (IsAgreed) and the
 *                  notice is not on screen, and AA did not come to the front by itself within delay_s (default 4),
 *                  queue the factory slot onCBVideoChange(true) on AppProjection's main thread = exactly what the
 *                  phone's own video-focus request does (factory gates apply). Never more than once per session. */
#define RVA_GLOBAL_PTR (FW->g_ptr)
#define RVA_NOTICE_CMP (FW->n_cmp)
/* 260128: @0xA2A75 mov rbx,[rip+X] -> singleton; @0x7D8D0 lea rdi,[rip+X] -> key; @0x7D900 call read; mov r12d,eax;
   @0x7D910 cmp r12d,imm8 ; jne ; (context). Both rip-relative operands must land on the table's singleton / key. */
static int aa_landmarks(void) {
    uint8_t v = 0;
    if (FW_IS_GENERIC) return -10;   /* no per-firmware addresses */
    if (pat(FW->g_ldr, "48 8b 1d ?? ?? ?? ??") || rip_target(FW->g_ldr, 3, 7) != FW->g_ptr) return -1;
    if (pat(FW->n_lea, "48 8d 3d ?? ?? ?? ??") || rip_target(FW->n_lea, 3, 7) != FW->n_key) return -2;
    if (pat(FW->n_call, FW->n_call_pat)) return -3;
    if (pat(FW->n_cmp, FW->n_cmp_pat) || sread(BASE_APP + FW->n_cmp + 3, &v, 1) || !(v == 0x01 || v == 0x7f)) return -4;
    if (str_at(FW->n_key, "APP_PROJECTION_AA_INITPOPUP_SHOW")) return -5;
    return 0;
}
static uint8_t *aa_global(void) {   /* the singleton is created once and never freed while AppProjection runs */
    static uintptr_t G; uintptr_t g = rq(BASE_APP + RVA_GLOBAL_PTR);
    if (g && g == G) return (uint8_t *)g;
    pthread_mutex_lock(&MAPS_LK); load_maps(); int ok = g && readable(g, 0xC8); pthread_mutex_unlock(&MAPS_LK);
    if (ok) G = g;
    return ok ? (uint8_t *)g : NULL;
}
static void *CTRL;   /* cached validated CAAPCtrl (re-checked: vtable at +0) */
static void *aa_ctrl(void) {
    if (CTRL && rq((uintptr_t)CTRL) == BASE_APP + RVA_CAAP_VT) return CTRL;
    CTRL = find_caapctrl(0); return CTRL;
}
typedef int (*pclread_fn)(unsigned, const char *, unsigned, unsigned, unsigned char *, int);
static void pcl_notice(char *out, size_t n) {   /* READ-ONLY: what AppProjection's own read would see */
    static pclread_fn rd; if (!rd) rd = (pclread_fn)dlsym(RTLD_DEFAULT, "pclKeyReadData");
    if (!rd) { snprintf(out, n, "pclKeyReadData not found"); return; }
    unsigned char buf[64]; memset(buf, 0, sizeof buf);
    int r = rd(0xFF, "APP_PROJECTION_AA_INITPOPUP_SHOW", 0, 0, buf, sizeof buf - 1);
    if (r < 0) snprintf(out, n, "read error %d (= no notice)", r);
    else { char s[40] = ""; for (int i = 0; i < r && i < 8; i++) sprintf(s + strlen(s), "%02x", buf[i]);
           snprintf(out, n, "\"%.16s\" (%d B, hex %s)%s", buf, r, s, atoi((char *)buf) == 1 ? " -> factory WOULD show the notice" : ""); }
}
static int notice_skipped(void) { uint8_t v = 0; sread(BASE_APP + RVA_NOTICE_CMP + 3, &v, 1); return v == 0x7f; }
typedef struct { int init, tmr, agreed, regnoti, homereq, f38, f08, poweroff, blcall, pendvid, front; int aoap, aap, en, fg, aaset; } aasnap;
static int snap(aasnap *s) {
    memset(s, -1, sizeof *s);
    uint8_t *c = aa_ctrl(), *g = aa_global();
    if (c) { s->tmr = *(int *)(c + 0x60); s->init = *(int *)(c + 0x64); s->f08 = c[0xF08]; s->poweroff = c[0xF09];
             s->blcall = c[0xF1A]; s->agreed = c[0xF31]; s->regnoti = c[0xF32]; s->homereq = c[0xF33]; s->f38 = c[0xF38];
             s->front = *(int *)(c + 0xF6C); s->pendvid = c[0xFD0]; }
    if (g) { s->aoap = g[0]; s->aap = g[1]; s->en = g[2]; s->fg = g[3]; s->aaset = g[0x93]; }
    return c && g ? 0 : -1;
}
static void snap_log(const char *tag, const aasnap *s) {
    lg("%s: notice(mInitPopup)=%d(0 none,1 wanted,2 SHOWN) IsAgreed=%d DbusRegNoti=%d HomeForNotice=%d pendingVideoFocus=%d "
       "AAinFG=%d AAenabled=%d AAPmounted=%d AOAP(usb)=%d AAsetting=%d front=%d powerOff=%d blcall=%d f08=%d f38=%d",
       tag, s->init, s->agreed, s->regnoti, s->homereq, s->pendvid, s->fg, s->en, s->aap, s->aoap, s->aaset, s->front,
       s->poweroff, s->blcall, s->f08, s->f38);
}
static int AA_OK = -9;
static void cmd_aastate(const char *tag) {
    if (AA_OK) { lg("%s: REFUSED - AA start-up landmarks failed (%d)", tag, AA_OK); return; }
    aasnap s; if (snap(&s)) lg("%s: CAAPCtrl=%p global=%p (not both found)", tag, CTRL, aa_global());
    snap_log(tag, &s);
    char p[160]; pcl_notice(p, sizeof p);
    lg("%s: stored APP_PROJECTION_AA_INITPOPUP_SHOW = %s ; notice patch=%s", tag, p, notice_skipped() ? "SKIP (RAM)" : "factory");
}
static void cmd_notice(int skip) {
    if (AA_OK) { lg("notice: REFUSED - landmarks failed (%d)", AA_OK); return; }
    uintptr_t at = BASE_APP + RVA_NOTICE_CMP + 3; uint8_t want = skip ? 0x7f : 0x01, cur = 0;
    sread(at, &cur, 1);
    if (cur == want) { lg("notice: already %s", skip ? "SKIP" : "factory"); return; }
    uintptr_t pg = at & ~0xFFFUL;
    if (mprotect((void *)pg, 0x1000, PROT_READ | PROT_WRITE | PROT_EXEC)) { lg("notice: mprotect: %s", strerror(errno)); return; }
    *(volatile uint8_t *)at = want;
    mprotect((void *)pg, 0x1000, PROT_READ | PROT_EXEC);
    lg("notice: %s (onCBServiceDiscoveryRequest cmp imm %02x -> %02x; stored PCL value untouched)",
       skip ? "SKIP - a stored 1 no longer requests the first-use notice" : "FACTORY restored", cur, want);
}
static int invoke_videochange(void) {
    void *c = aa_ctrl(); if (!c) { lg("fg: REFUSED - no unique validated CAAPCtrl"); return -1; }
    static char on = 1; QGArg z = { 0, 0 }, a = { &on, "bool" };
    int r = qInvoke(c, "onCBVideoChange", 2 /* Qt::QueuedConnection -> AppProjection main thread */, z, a, z, z, z, z, z, z, z, z, z);
    lg("fg: queued CAAPCtrl::onCBVideoChange(true) (factory video-focus path -> requestScreenTransition(1002)) -> %d", r);
    return r ? 0 : -1;
}
static volatile int AUTOOPEN = 0, WATCH_ON = 0, OPEN_DELAY = 4;
static void *watch_thread(void *u) {
    (void)u; aasnap o; memset(&o, -2, sizeof o);
    int e0 = 0, fired = 0, waited_note = 0, fg_at_start = 0; time_t t_sess = 0, t_en = 0;
    for (;;) {
        aasnap s; snap(&s);
        if (memcmp(&s, &o, sizeof s)) {
            if (o.init == 2 && s.init != 2) { char p[160]; usleep(800000); pcl_notice(p, sizeof p);
                lg("aawatch: NOTICE_ANSWERED (mInitPopup 2 -> %d); stored flag now %s", s.init, p); }
            if (o.init != 2 && s.init == 2) lg("aawatch: NOTICE_SHOWN (the first-use notice is on screen)");
            snap_log("aawatch", &s); o = s; }
        int e = tcp_established(LISTEN_PORT ? LISTEN_PORT : 5288) == 1;
        time_t now = time(NULL);
        if (e && !e0) { t_sess = now; t_en = 0; fired = 0; waited_note = 0; fg_at_start = s.fg;
                        char p[160]; pcl_notice(p, sizeof p); lg("aawatch: phone session up; stored notice flag %s", p); }
        if (!e && e0) lg("aawatch: phone session down%s", fired ? "" : " (auto-open never fired in this session)");
        e0 = e;
        if (e && !fired && AUTOOPEN) {
            if (s.en == 1 && !t_en) t_en = now;
            int grace = t_en && now - t_en >= OPEN_DELAY;
            if (s.fg == 1 && !fg_at_start) { lg("autoopen: AA came to the front by itself (factory path) - nothing to do"); fired = 1; }
            else if (now - t_sess > 600) { lg("autoopen: gave up after 600 s (enabled=%d agreed=%d notice=%d)", s.en, s.agreed, s.init); fired = 1; }
            else if (grace) {
                if (s.init == 2 || s.agreed != 1) {
                    if (!waited_note) { lg("autoopen: waiting - %s", s.init == 2 ? "the first-use notice is on screen (answer it)" : "start-up Confirm not done yet (IsAgreed=0)"); waited_note = 1; }
                } else {
                    lg("autoopen: AA enabled %lds ago, not in front -> asking the factory to show it", (long)(now - t_en));
                    invoke_videochange(); fired = 1; sleep(3); snap(&s); snap_log("autoopen: after", &s);
                    if (s.fg != 1) lg("autoopen: AA still not in front - %s", s.pendvid == 1 ? "factory set it PENDING (blocked: IsAgreed/cam/f38/f08)" : "see blcall/front above");
                }
            }
        }
        if (!AUTOOPEN && !WATCH_ON) break;
        usleep(500000);
    }
    return NULL;
}
static void watch_start(void) {
    static int started; if (started) return; started = 1; WATCH_ON = 1;
    pthread_t t; pthread_create(&t, NULL, watch_thread, NULL); pthread_detach(t);
}

/* ---------- navigation priority ("there can be only one" navigation): navfocus ----------
 * When the car's own navigation and Android Auto both guide, the factory lets the last one started win: AppProjection
 * tells the phone NATIVE (car navigation owns guidance; Maps stops) whenever the route-guidance owner changes to
 * anything but Android Auto. RE (AppProjection 260128, VMAs = Ghidra - 0x100000):
 *   0x75D90 CAAPCtrlBase::onNaviRouteGuideApplication(int owner) (Q_FUNC_INFO string @0x1B0480): owner = who owns route
 *           guidance (ApplicationManager: 30 the car's navigation, 111 Android Auto, 0 nobody). @0x75E88: with an AA
 *           interface (+0x70): owner 111 -> sendNaviFocusChange(2 PROJECTED), else -> sendNaviFocusChange(1 NATIVE) and
 *           +0xF30 (= the phone has navigation focus) = 0.
 *   0x7C8D0 CAAPCtrlBase::onCBNaviFocusChange(bool) (string @0x1AF780) = the phone asks for (1) / releases (0)
 *           navigation focus; @0x7CA1D: answers sendNaviFocusChange(focus ? 2 : 1) and stores +0xF30 = focus.
 *   GOT @0x435958 = CAndroidAutoInterface::sendNaviFocusChange(int) (liblinux-head-unit), validated against dlsym.
 * Modes (AA_NAV_FOCUS, sent as 'navfocus N'): 0 stock (last one started wins), 1 Android Auto wins (a new car route
 * does not take focus from a guiding phone), 2 both allowed (1 + the phone may take focus while the car guides; we
 * answer PROJECTED ourselves, ApplicationManager is not told so the car keeps guiding too), 3 car navigation wins
 * (while the car guides, the phone's request is answered NATIVE).
 * Hooks: both functions get a 12-byte detour (movabs rax,hook; jmp rax) over their position-independent prologue
 * (validated byte for byte); the original runs through an mmap'd trampoline (the validated prologue bytes + jump back).
 * 'navfocus 0' writes the factory bytes back. Anything not a validated CAAPCtrl goes straight to the original.
 * State for the hub / scripts: /tmp/.ndg_navfocus.json (written atomically; removed in mode 0).
 * Commands: navfocus [status] | navfocus 0..3 | navfocus owner N (seed the owner, read by the script from D-Bus). */
#define RVA_NF_ROUTE      (FW->r_fn)
#define RVA_NF_FOCUS      (FW->f_fn)
#define RVA_NF_SNFC_GOT   (FW->snfc_got)
#define NF_JSON "/tmp/.ndg_navfocus.json"
#define OWNER_CAR 30
#define OWNER_AA  111
/* @0x75D90: push r15; push r14; push r13; push r12; push rbp; mov ebp,esi; push rbx */
static const uint8_t NF_ROUTE_PRO[] = { 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x55, 0x89, 0xf5, 0x53 };
/* (table r_body_pat) @0x75E88: mov rdi,[rbx+0x70]; test rdi,rdi; je; cmp ebp,0x6f; je; mov esi,1; call sendNaviFocusChange;
   mov byte [rbx+0xf30],0.   (r_proj_pat) @0x75ED0: mov esi,2; call sendNaviFocusChange; jmp */
/* @0x7C8D0: push r15; push r14; mov r14,rdi; push r13; push r12; push rbp; push rbx */
static const uint8_t NF_FOCUS_PRO[] = { 0x41, 0x57, 0x41, 0x56, 0x49, 0x89, 0xfe, 0x41, 0x55, 0x41, 0x54, 0x55, 0x53 };
/* (table f_body_pat) @0x7CA1D: cmp bl,[r14+0xf30]; jne; mov rdi,[r14+0x70]; cmp bl,1; sbb esi,esi; add esi,2;
   call sendNaviFocusChange; mov esi,0x20; mov [r14+0xf30],bl.  Every call in these bodies must reach the GOT slot. */
static uintptr_t call_got(uintptr_t call_rva) {   /* call rel32 -> PLT `jmp *[rip+X]` -> the GOT slot RVA */
    uint8_t op = 0; if (sread(BASE_APP + call_rva, &op, 1) || op != 0xe8) return 0;
    uintptr_t plt = rip_target(call_rva, 1, 5);
    if (!plt || pat(plt, "ff 25 ?? ?? ?? ??")) return 0;
    return rip_target(plt, 2, 6);
}
typedef void (*nf_route_fn)(void *ctrl, int owner);
typedef void (*nf_focus_fn)(void *ctrl, char focus);
typedef void (*nf_snfc_fn)(void *iface, int focus);
static int NF_OK = -9, NF_HOOKED, NF_MODE, OWNER = -1;
static nf_route_fn NF_ORIG_ROUTE; static nf_focus_fn NF_ORIG_FOCUS; static nf_snfc_fn NF_SNFC;
static void *NF_CTRL;                 /* the CAAPCtrl the hooks last saw */
static char NF_LAST[160]; static long NF_SEQ;
static pthread_mutex_t NF_LK = PTHREAD_MUTEX_INITIALIZER;

static int nf_landmarks(void) {
    uint8_t b[64];
    if (FW_IS_GENERIC) return -10;
    if (sread(BASE_APP + RVA_NF_ROUTE, b, sizeof NF_ROUTE_PRO) || memcmp(b, NF_ROUTE_PRO, sizeof NF_ROUTE_PRO)) return -1;
    if (pat(FW->r_body, FW->r_body_pat) || call_got(FW->r_body + 19) != FW->snfc_got) return -2;
    if (pat(FW->r_proj, FW->r_proj_pat) || call_got(FW->r_proj + 5) != FW->snfc_got) return -3;
    if (sread(BASE_APP + RVA_NF_FOCUS, b, sizeof NF_FOCUS_PRO) || memcmp(b, NF_FOCUS_PRO, sizeof NF_FOCUS_PRO)) return -4;
    if (pat(FW->f_body, FW->f_body_pat) || call_got(FW->f_body + 21) != FW->snfc_got) return -5;
    if (str_at(FW->r_str, "void CAAPCtrlBase::onNaviRouteGuideApplication(int)")) return -6;
    if (str_at(FW->f_str, "void CAAPCtrlBase::onCBNaviFocusChange(bool)")) return -7;
    void *lh = dlopen("liblinux-head-unit.so", RTLD_NOW | RTLD_NOLOAD);
    NF_SNFC = lh ? (nf_snfc_fn)dlsym(lh, "_ZN21CAndroidAutoInterface19sendNaviFocusChangeEi") : NULL;
    if (!NF_SNFC || (uintptr_t)NF_SNFC != rq(BASE_APP + RVA_NF_SNFC_GOT)) return -8;
    return 0;
}
static const char *nf_mode_name(int m) {
    return m == 0 ? "stock (last one started wins)" : m == 1 ? "Android Auto wins" : m == 2 ? "both allowed" : m == 3 ? "car navigation wins" : "?";
}
static void nf_json(void *c) {
    pthread_mutex_lock(&NF_LK);
    int phone = -1;
    if (c || (c = NF_CTRL) != NULL) { uint8_t v = 0; sread((uintptr_t)c + 0xF30, &v, 1); phone = v; }
    char tmp[300]; snprintf(tmp, sizeof tmp, "%s.tmp", NF_JSON);
    FILE *f = fopen(tmp, "w");
    if (f) {
        fprintf(f, "{\"mode\":%d,\"owner\":%d,\"native\":%d,\"phone\":%d,\"car_owns_cluster\":%d,\"pid\":%d,\"seq\":%ld,\"last\":\"%s\"}\n",
                NF_MODE, OWNER, OWNER == OWNER_CAR, phone, OWNER == OWNER_CAR && NF_MODE != 0, getpid(), NF_SEQ, NF_LAST);
        fclose(f); rename(tmp, NF_JSON);
    }
    pthread_mutex_unlock(&NF_LK);
}
/* one decision: log it, keep it as "last" (JSON-safe) and refresh the state file */
static void nf_note(void *c, const char *fmt, ...) {
    va_list ap; va_start(ap, fmt); vsnprintf(NF_LAST, sizeof NF_LAST, fmt, ap); va_end(ap);
    for (unsigned char *p = (unsigned char *)NF_LAST; *p; p++) if (*p == '"' || *p == '\\' || *p < 0x20) *p = '\'';
    NF_SEQ++;
    lg("navfocus: %s", NF_LAST);
    nf_json(c);
}
static void nf_route_hook(void *c, int owner) {   /* CAAPCtrlBase::onNaviRouteGuideApplication(int) */
    if (!c || rq((uintptr_t)c) != BASE_APP + RVA_CAAP_VT) { NF_ORIG_ROUTE(c, owner); return; }
    NF_CTRL = c;
    uint8_t phone = 0; sread((uintptr_t)c + 0xF30, &phone, 1);
    int was = OWNER; OWNER = owner;
    if ((NF_MODE == 1 || NF_MODE == 2) && owner != OWNER_AA && phone) {
        nf_note(c, "owner %d -> %d with the phone guiding: SUPPRESSED the factory NATIVE (Maps keeps navigation focus; mode %d)", was, owner, NF_MODE);
        return;
    }
    NF_ORIG_ROUTE(c, owner);
    nf_note(c, "owner %d -> %d: factory (%s to the phone)", was, owner, owner == OWNER_AA ? "PROJECTED" : "NATIVE");
}
static void nf_focus_hook(void *c, char focus) {  /* CAAPCtrlBase::onCBNaviFocusChange(bool) */
    if (!c || rq((uintptr_t)c) != BASE_APP + RVA_CAAP_VT) { NF_ORIG_FOCUS(c, focus); return; }
    NF_CTRL = c;
    const char *how = " (no AA interface)";
    if (NF_MODE && focus && OWNER == OWNER_CAR && (NF_MODE == 2 || NF_MODE == 3)) {
        uint8_t phone = 0; sread((uintptr_t)c + 0xF30, &phone, 1);
        uintptr_t iface = rq((uintptr_t)c + 0x70);
        if (iface) {
            if (NF_MODE == 2) {
                *(volatile uint8_t *)((char *)c + 0xF30) = 1; NF_SNFC((void *)iface, 2);
                nf_note(c, "phone asks for navigation focus while the car guides: PROJECTED answered directly, ApplicationManager NOT told (mode %d)", NF_MODE);
            } else {
                *(volatile uint8_t *)((char *)c + 0xF30) = 0; NF_SNFC((void *)iface, 1);
                nf_note(c, "phone asks for navigation focus while the car guides: DENIED (NATIVE; mode %d car navigation wins)", NF_MODE);
            }
            return;
        }
        NF_ORIG_FOCUS(c, focus);
    } else {
        /* the phone releasing focus while the car does not own guidance: the factory only answers when its stored
           state matches, so in modes 1/2 make sure the phone hears NATIVE */
        int answer = NF_MODE && !focus && (NF_MODE == 1 || NF_MODE == 2) && OWNER != OWNER_AA;
        uint8_t phone = 0; sread((uintptr_t)c + 0xF30, &phone, 1);
        uintptr_t iface = rq((uintptr_t)c + 0x70);
        NF_ORIG_FOCUS(c, focus);
        if (answer && phone) { if (iface) { NF_SNFC((void *)iface, 1); how = " + NATIVE answered directly (the owner is not 111)"; } }
        else if (iface) how = "";
    }
    nf_note(c, "phone %s navigation focus (owner %d): factory%s", focus ? "asks for" : "releases", OWNER, how);
}
/* a trampoline: the validated original prologue, then jump back behind it */
static void *nf_tramp(uintptr_t at, const uint8_t *pro, size_t n) {
    uint8_t *t = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (t == MAP_FAILED) return NULL;
    memcpy(t, pro, n);
    t[n] = 0x48; t[n + 1] = 0xb8; uintptr_t back = at + n; memcpy(t + n + 2, &back, 8); t[n + 10] = 0xff; t[n + 11] = 0xe0;
    if (mprotect(t, 0x1000, PROT_READ | PROT_EXEC)) { munmap(t, 0x1000); return NULL; }
    return t;
}
/* write 12 bytes at a slot, last byte first (the first instruction changes last) */
static int nf_write12(uintptr_t at, const uint8_t *b) {
    uintptr_t pg = at & ~0xFFFUL, len = ((at + 11 + 0x1000) & ~0xFFFUL) - pg;
    if (mprotect((void *)pg, len, PROT_READ | PROT_WRITE | PROT_EXEC)) { lg("navfocus: mprotect: %s", strerror(errno)); return -1; }
    for (int i = 11; i >= 0; i--) ((volatile uint8_t *)at)[i] = b[i];
    mprotect((void *)pg, len, PROT_READ | PROT_EXEC);
    return 0;
}
static int nf_install(void) {
    uintptr_t ra = BASE_APP + RVA_NF_ROUTE, fa = BASE_APP + RVA_NF_FOCUS;
    if (nf_landmarks()) return -2;
    if (!NF_ORIG_ROUTE) NF_ORIG_ROUTE = (nf_route_fn)nf_tramp(ra, NF_ROUTE_PRO, sizeof NF_ROUTE_PRO);
    if (!NF_ORIG_FOCUS) NF_ORIG_FOCUS = (nf_focus_fn)nf_tramp(fa, NF_FOCUS_PRO, sizeof NF_FOCUS_PRO);
    if (!NF_ORIG_ROUTE || !NF_ORIG_FOCUS) return -3;
    uint8_t ja[12] = { 0x48, 0xb8 }, jf[12] = { 0x48, 0xb8 };
    uintptr_t h = (uintptr_t)nf_route_hook; memcpy(ja + 2, &h, 8); ja[10] = 0xff; ja[11] = 0xe0;
    h = (uintptr_t)nf_focus_hook; memcpy(jf + 2, &h, 8); jf[10] = 0xff; jf[11] = 0xe0;
    if (nf_write12(ra, ja)) return -4;
    if (nf_write12(fa, jf)) { nf_write12(ra, NF_ROUTE_PRO); return -5; }
    NF_HOOKED = 1;
    return 0;
}
static void cmd_navfocus(char *a) {
    while (*a == ' ') a++;
    if (!*a || !strncmp(a, "status", 6)) {
        long phone = -1;
        if (NF_CTRL) { uint8_t v = 0; sread((uintptr_t)NF_CTRL + 0xF30, &v, 1); phone = v; }
        lg("navfocus: mode %d = %s, hooks %s, landmarks %s (%d), owner %d (%s), phone focus %d, last: %s",
           NF_MODE, nf_mode_name(NF_MODE), NF_HOOKED ? "IN" : "out", NF_OK ? "FAILED" : "VALIDATED", NF_OK, OWNER,
           OWNER == OWNER_CAR ? "car navigation" : OWNER == OWNER_AA ? "Android Auto" : OWNER < 0 ? "unknown" : "none/other",
           (int)phone, NF_LAST[0] ? NF_LAST : "-");
        return;
    }
    char *e;
    if (!strncmp(a, "owner ", 6)) {
        a += 6; unsigned long v = (unsigned long)strtol(a, &e, 10);
        if (e == a || v > 1000) { lg("navfocus: owner REFUSED '%s'", a); return; }
        OWNER = (int)v; lg("navfocus: owner seeded = %d", OWNER);
        if (NF_MODE) nf_json(NULL);
        return;
    }
    long m = strtol(a, &e, 10);
    if (e == a || (unsigned)m > 3) { lg("navfocus: REFUSED '%s' (0 stock, 1 AA wins, 2 both, 3 car wins)", a); return; }
    if (m == 0) {
        if (NF_HOOKED) {
            if (nf_write12(BASE_APP + RVA_NF_ROUTE, NF_ROUTE_PRO) || nf_write12(BASE_APP + RVA_NF_FOCUS, NF_FOCUS_PRO)) {
                lg("navfocus: REFUSED - %s failed (%d); stock behaviour kept", "restore", -1); return; }
            NF_HOOKED = 0;
        }
        NF_MODE = 0; unlink(NF_JSON);
        lg("navfocus: mode 0 = stock; factory bytes restored");
        return;
    }
    if (NF_OK) { lg("navfocus: REFUSED - landmarks failed (%d); stock behaviour kept", NF_OK); return; }
    if (NF_HOOKED != 1) {
        int r = nf_install();
        if (r) { lg("navfocus: REFUSED - %s failed (%d); stock behaviour kept", "install", r); NF_MODE = 0; unlink(NF_JSON); return; }
    }
    NF_MODE = (int)m;
    lg("navfocus: mode %d = %s; slots detoured (%#lx, %#lx); owner %d", NF_MODE, nf_mode_name(NF_MODE), (unsigned long)FW->r_fn, (unsigned long)FW->f_fn, OWNER);
    nf_json(NULL);
}

static void cmd_start(char *args) {
    if (SESSION || BRIDGE_ON) { lg("start: REFUSED - session/bridge active (stop first)"); return; }
    char ip[64], ssid[64], psk[96], bssid[32], f[16] = ""; int port;
    if (sscanf(args, "%63s %d %63s %95s %31s %15s", ip, &port, ssid, psk, bssid, f) < 5) { lg("start: usage start IP PORT SSID PSK BSSID [force]"); return; }
    if (open_pty() < 0) return;
    build_wifi(ip, port, ssid, psk, bssid);
    pthread_t t; pthread_create(&t, NULL, bridge_thread, (void *)(intptr_t)(strcmp(f, "force") == 0)); pthread_detach(t);
    pthread_create(&t, NULL, monitor_thread, NULL); pthread_detach(t);
}

static void *worker(void *u) {
    (void)u;
    char cmdpath[] = DIR_ "/cmd";
    mkfifo(cmdpath, 0600);
    int fd = open(cmdpath, O_RDWR);   /* RDWR: never sees EOF */
    if (fd < 0) { lg("worker: cannot open %s: %s", cmdpath, strerror(errno)); return NULL; }
    FILE *in = fdopen(fd, "r"); char line[512];
    lg("worker: ready; commands -> %s", cmdpath);
    while (fgets(line, sizeof line, in)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!line[0]) continue;
        lg("cmd: %s", line);
        if (!OK_LANDMARKS && strcmp(line, "status") != 0) { lg("refused: landmarks/symbols not validated"); continue; }
        if (!strcmp(line, "status")) cmd_status();
        else if (!strcmp(line, "coldstart")) cmd_coldstart();
        else if (!strncmp(line, "selftest", 8)) cmd_selftest(strstr(line, "force") != NULL);
        else if (!strncmp(line, "start ", 6)) cmd_start(line + 6);
        else if (!strcmp(line, "stop")) { BRIDGE_QUIT = 1; cmd_stop(); }
        else if (!strncmp(line, "density ", 8)) cmd_density(atoi(line + 8));
        else if (!strcmp(line, "ver16 on")) cmd_ver16(1);
        else if (!strcmp(line, "ver16 off")) cmd_ver16(0);
        else if (!strcmp(line, "aastate")) { cmd_aastate("aastate"); if (!AA_OK) watch_start(); }
        else if (!strcmp(line, "notice skip")) cmd_notice(1);
        else if (!strcmp(line, "notice factory")) cmd_notice(0);
        else if (!strncmp(line, "autoopen on", 11)) {
            if (AA_OK) lg("autoopen: REFUSED - landmarks failed (%d)", AA_OK);
            else { int d = atoi(line + 11); OPEN_DELAY = d > 0 && d < 120 ? d : 4; AUTOOPEN = 1; watch_start();
                   lg("autoopen: ON (once per phone session, %d s after AA is enabled, only if it is not already in front)", OPEN_DELAY); } }
        else if (!strcmp(line, "autoopen off")) { AUTOOPEN = 0; lg("autoopen: OFF"); }
        else if (!strncmp(line, "navfocus", 8)) cmd_navfocus(line + 8);
        else if (!strcmp(line, "fg")) { if (AA_OK) lg("fg: REFUSED - landmarks failed (%d)", AA_OK); else invoke_videochange(); }
        else lg("unknown command");
    }
    return NULL;
}

__attribute__((constructor)) static void ndg_init(void) {
    mkdir(DIR_, 0700);
    LOG = fopen(DIR_ "/native.log", "a");
    dl_iterate_phdr(phdr_cb, NULL);
    lg("=== ndg_aa_native loaded into pid %d (AppProjection base %#lx, liblinux-head-unit base %#lx)",
       getpid(), (unsigned long)BASE_APP, (unsigned long)BASE_LHU);
    char exe[256] = ""; ssize_t el = readlink("/proc/self/exe", exe, sizeof exe - 1); if (el > 0) exe[el] = 0;
    if (!BASE_APP || !BASE_LHU || !strstr(exe, "/AppProjection")) { lg("exe=%s is not AppProjection with liblinux-head-unit -> idle (nothing done)", exe); return; }
    OK_LANDMARKS = pick_fw() == 0 && resolve() == 0;
    lg("landmarks %s", OK_LANDMARKS ? "VALIDATED" : "FAILED -> only 'status' is accepted");
    AA_OK = OK_LANDMARKS ? aa_landmarks() : -9;
    if (FW) lg("AA start-up landmarks (%s: notice read @%#lx, global @%#lx, key string) %s (%d)", FW->name, (unsigned long)FW->n_cmp,
               (unsigned long)FW->g_ptr, AA_OK ? "FAILED -> aastate/notice/autoopen/fg refused" : "VALIDATED", AA_OK);
    NF_OK = OK_LANDMARKS ? nf_landmarks() : -9;
    if (FW) lg("navigation-focus landmarks (%s: slots %#lx / %#lx, sendNaviFocusChange GOT %#lx) %s (%d)", FW->name, (unsigned long)FW->r_fn,
               (unsigned long)FW->f_fn, (unsigned long)FW->snfc_got, NF_OK ? "FAILED -> navfocus stays stock" : "VALIDATED", NF_OK);
    linkfix_install();
    pthread_t t; pthread_create(&t, NULL, worker, NULL); pthread_detach(t);   /* return to dlopen fast */
}
