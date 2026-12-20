/* ndg_aa_native.so — loaded INTO AppProjection by ndg_inject. Drives the FACTORY wireless-AA receiver
 * (liblinux-head-unit.so DeviceManager/RfcommManager/TcpServer), MurzzZ-style, RAM-only.
 *
 * Build: see build_aa_native.sh (debian:jessie gcc, glibc <= 2.25-safe). Pure C; C++ objects are
 * driven via their exported mangled symbols (liblinux-head-unit exports them) + verified offsets.
 *
 * Verified on OUR rootfs 260128 (= MurzzZ Appendix A fingerprints, byte-identical);
 * -DNDG_TARGET_KIA builds the same helper for the Kia Sportage MY21 (QLe) fw ...260820
 * (offsets re-derived from that firmware 2026-12-20; see the per-target blocks below):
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

#define DIR_ "/run/ndg_aa"
/* ---- per-target offsets ---------------------------------------------------
   Default: OUR rootfs 260128 (= MurzzZ Appendix A, byte-identical; the Inster/Ceed build).
   -DNDG_TARGET_KIA: Kia Sportage MY21 (car type QLe), fw QLE_21.EUR.S5W_L.001.001.260820
   (Gen5W_L). Derived 2026-12-20 from the owner's own firmware (AppProjection +
   liblinux-head-unit.so of that build), same method as the 260128 landmarks: the code
   moved, but every structure/field layout and every checked byte pattern was
   re-verified against the Kia binaries (notes at each block). liblinux-head-unit needs
   nothing here: _ZTV16CAndroidAutoMain+0x10, getTargetDensity and the DeviceManager /
   WifiInfo layouts are identical. The helper stays fail-closed: any mismatch at load
   time refuses the affected commands. */
#if defined(NDG_TARGET_KIA)
#define NDG_TARGET_STR "Kia S5W_L 260820 (Sportage MY21, QLe)"
/* Car-validated 2026-12-20: full wireless-AA session on the Sportage MY21 (user test). */
#define RVA_ONSTART   0x14BC50UL   /* CAAPCtrl::onStartAAPInterface; prologue identical to 260128 */
#define RVA_CAAP_VT   0x433AD8UL   /* CAAPCtrl vtable address point (ctor stores it; typeinfo "8CAAPCtrl" @0x433AB0;
                                      slot0 = metaObject @0x178DE0 returns CAAPCtrl::staticMetaObject @0x433C80) */
#define LHU_VT_AAMAIN 0x29CB80UL   /* _ZTV16CAndroidAutoMain+0x10 - same address in the Kia lhu */
#else
#define NDG_TARGET_STR "260128 (Inster/Ceed)"
#define RVA_ONSTART   0x14B9C0UL
#define RVA_CAAP_VT   0x432AD8UL
#define LHU_VT_AAMAIN 0x29CB80UL
#endif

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
static int phdr_cb(struct dl_phdr_info *i, size_t sz, void *d) {
    (void)sz; (void)d;
    if (!i->dlpi_name || !i->dlpi_name[0]) { if (!BASE_APP) BASE_APP = i->dlpi_addr; }
    else if (strstr(i->dlpi_name, "liblinux-head-unit.so")) BASE_LHU = i->dlpi_addr;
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
    if ((uintptr_t)vt + 0x10 != BASE_LHU + LHU_VT_AAMAIN) {
        lg("LANDMARK MISMATCH: _ZTV16CAndroidAutoMain+0x10=%#lx expected base+%#lx -> refusing",
           (unsigned long)vt + 0x10, (unsigned long)(BASE_LHU + LHU_VT_AAMAIN)); return -1;
    }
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
    return (dm && readable((uintptr_t)dm, 0x80)) ? dm : NULL;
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
    lg("status: AppProjection base=%#lx liblinux-head-unit base=%#lx pid=%d", (unsigned long)BASE_APP, (unsigned long)BASE_LHU, getpid());
    uint8_t pb[sizeof ONSTART_ORIG];
    int pro = sread(BASE_APP + RVA_ONSTART, pb, sizeof pb) == 0 && memcmp(pb, ONSTART_ORIG, sizeof pb) == 0;
    lg("landmark onStartAAPInterface prologue @%#lx: %s", (unsigned long)(BASE_APP + RVA_ONSTART), pro ? "OK" : "MISMATCH");
    void *c = find_caapctrl(1);
    if (c) lg("CAAPCtrl=%p  +0x70 CAndroidAutoInterface=%p", c, *(void **)((char *)c + 0x70));
    dump_state("state");
}

static void cmd_coldstart(void) {
    void *c = find_caapctrl(1);
    if (!c) { lg("coldstart: REFUSED - no unique validated CAAPCtrl"); return; }
    void *iface = *(void **)((char *)c + 0x70);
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
static void *monitor_thread(void *u) {
    (void)u; int l0 = -1, e0 = -1;
    for (int i = 0; i < 20 && !BRIDGE_ON; i++) usleep(50000);
    while (BRIDGE_ON || SESSION || PTM >= 0) {
        int l = tcp_listening(LISTEN_PORT), e = tcp_established(LISTEN_PORT);
        if (l != l0) { lg(l == 1 ? "TCP_LISTENING :%d (native TcpServer up)" : "tcp :%d not listening", LISTEN_PORT); l0 = l; }
        if (e != e0) { lg(e == 1 ? "PHONE_TCP_CONNECTED on :%d (AA session over Wi-Fi)" : "no established :%d connection", LISTEN_PORT); e0 = e; }
        void *m; void *dm = dm_of(&m);
        static int t0 = -9; int t = dm ? dmGetDeviceType(dm) : -1;
        if (t != t0) { lg("DeviceManager deviceType=%d (0 usb,1 wireless,2 none)%s", t, t == 1 ? "  NATIVE_CONNECTED_DEVICE=1" : ""); t0 = t; }
        sleep(1);
    }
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
#if defined(NDG_TARGET_KIA)
/* Kia 260820: the singleton slot moved +0x1000; its loader (the destructor-side
   `mov rbx,[rip+X]`) sits at the same +0x2B0 text shift as the notice function.
   The read/decision site in onCBServiceDiscoveryRequest (entry 0x7D6D0): lea key
   @0x7DB80 -> PCL read @0x7DBB0 -> cmp @0x7DBC0. The CMP context bytes (and the
   jne distance) are identical to 260128; the LEA displacement differs (key string
   moved +0x340). */
#define RVA_GLOBAL_PTR 0x437A08UL   /* CAAP-state singleton ptr (lazy getter: operator new(0xC8)) */
#define RVA_GLOBAL_LDR 0xA2D25UL
#define RVA_NOTICE_LEA  0x7DB80UL
#define RVA_NOTICE_CALL 0x7DBB0UL
#define RVA_NOTICE_CMP  0x7DBC0UL
#define RVA_NOTICE_KEY  0x1AD0C8UL
static const uint8_t GLOBAL_LDR_ORIG[] = { 0x48, 0x8b, 0x1d, 0xdc, 0x4c, 0x39, 0x00 };   /* mov rbx,[rip+0x394cdc] -> 0x437A08 */
static const uint8_t NOTICE_LEA_ORIG[] = { 0x48, 0x8d, 0x3d, 0x41, 0xf5, 0x12, 0x00 };   /* @0x7DB80 lea rdi,key */
#else
#define RVA_GLOBAL_PTR 0x436A08UL
#define RVA_GLOBAL_LDR 0xA2A75UL
#define RVA_NOTICE_LEA  0x7D8D0UL
#define RVA_NOTICE_CALL 0x7D900UL
#define RVA_NOTICE_CMP  0x7D910UL
#define RVA_NOTICE_KEY  0x1ACD88UL
static const uint8_t GLOBAL_LDR_ORIG[] = { 0x48, 0x8b, 0x1d, 0x8c, 0x3f, 0x39, 0x00 };          /* mov rbx,[rip+0x393f8c] */
static const uint8_t NOTICE_LEA_ORIG[] = { 0x48, 0x8d, 0x3d, 0xb1, 0xf4, 0x12, 0x00 };          /* @0x7D8D0 lea rdi,key */
#endif
static const uint8_t NOTICE_CALL_ORIG[] = { 0xe8, 0x4b, 0x30, 0xfe, 0xff, 0x41, 0x89, 0xc4 };   /* call read; mov r12d,eax - same bytes in both targets */
/* cmp r12d,imm8 ; jne ; cmpl $0xa,0xf6c(%rbx) - identical bytes in both targets */
static const uint8_t NOTICE_CMP_CTX[] = { 0x41, 0x83, 0xfc, 0x01, 0x0f, 0x85, 0xf6, 0xfe, 0xff, 0xff, 0x83, 0xbb, 0x6c, 0x0f, 0x00, 0x00, 0x0a };
static int aa_landmarks(void) {
    uint8_t b[32];
    if (sread(BASE_APP + RVA_GLOBAL_LDR, b, sizeof GLOBAL_LDR_ORIG) || memcmp(b, GLOBAL_LDR_ORIG, sizeof GLOBAL_LDR_ORIG)) return -1;
    if (sread(BASE_APP + RVA_NOTICE_LEA, b, sizeof NOTICE_LEA_ORIG) || memcmp(b, NOTICE_LEA_ORIG, sizeof NOTICE_LEA_ORIG)) return -2;
    if (sread(BASE_APP + RVA_NOTICE_CALL, b, sizeof NOTICE_CALL_ORIG) || memcmp(b, NOTICE_CALL_ORIG, sizeof NOTICE_CALL_ORIG)) return -3;
    if (sread(BASE_APP + RVA_NOTICE_CMP, b, sizeof NOTICE_CMP_CTX)) return -4;
    if (!(b[3] == 0x01 || b[3] == 0x7f)) return -4;
    b[3] = 0x01; if (memcmp(b, NOTICE_CMP_CTX, sizeof NOTICE_CMP_CTX)) return -4;
    if (sread(BASE_APP + RVA_NOTICE_KEY, b, 33) || memcmp(b, "APP_PROJECTION_AA_INITPOPUP_SHOW", 33)) return -5;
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
#if defined(NDG_TARGET_KIA)
/* Kia 260820: same functions, same prologues, same body layout - only the call rel32 to
   sendNaviFocusChange@plt differs (the call distance moved). Sites: route entry 0x76040
   (body +0xF8, proj +0x140), focus entry 0x7CB80 (body +0x14D); the GOT slot moved +0x1000. */
#define RVA_NF_ROUTE      0x76040UL
#define RVA_NF_ROUTE_BODY 0x76138UL
#define RVA_NF_ROUTE_PROJ 0x76180UL
#define RVA_NF_FOCUS      0x7CB80UL
#define RVA_NF_FOCUS_BODY 0x7CCCDUL
#define RVA_NF_SNFC_GOT   0x436958UL   /* GOT slot of CAndroidAutoInterface::sendNaviFocusChange (JUMP_SLOT rel) */
#define RVA_QFI_ROUTE     0x1B07C0UL   /* "void CAAPCtrlBase::onNaviRouteGuideApplication(int)" */
#define RVA_QFI_FOCUS     0x1AFAC0UL   /* "void CAAPCtrlBase::onCBNaviFocusChange(bool)" */
/* body: mov rdi,[rbx+0x70]; test rdi,rdi; je; cmp ebp,0x6f; je; mov esi,1; call sendNaviFocusChange; mov byte [rbx+0xf30],0 */
static const uint8_t NF_ROUTE_BODY[] = { 0x48, 0x8b, 0x7b, 0x70, 0x48, 0x85, 0xff, 0x74, 0x16, 0x83, 0xfd, 0x6f, 0x74, 0x3a, 0xbe, 0x01,
                                         0x00, 0x00, 0x00, 0xe8, 0x10, 0x12, 0xfa, 0xff, 0xc6, 0x83, 0x30, 0x0f, 0x00, 0x00, 0x00 };
/* mov esi,2; call sendNaviFocusChange; jmp */
static const uint8_t NF_ROUTE_PROJ[] = { 0xbe, 0x02, 0x00, 0x00, 0x00, 0xe8, 0xd6, 0x11, 0xfa, 0xff, 0xeb, 0xcb };
/* cmp bl,[r14+0xf30]; jne; mov rdi,[r14+0x70]; cmp bl,1; sbb esi,esi; add esi,2; call sendNaviFocusChange;
   mov esi,0x20; mov [r14+0xf30],bl */
static const uint8_t NF_FOCUS_BODY[] = { 0x41, 0x3a, 0x9e, 0x30, 0x0f, 0x00, 0x00, 0x75, 0x11, 0x49, 0x8b, 0x7e, 0x70, 0x80, 0xfb, 0x01,
                                         0x19, 0xf6, 0x83, 0xc6, 0x02, 0xe8, 0x79, 0xa6, 0xf9, 0xff, 0xbe, 0x20, 0x00, 0x00, 0x00, 0x41,
                                         0x88, 0x9e, 0x30, 0x0f, 0x00, 0x00 };
#else
#define RVA_NF_ROUTE      0x75D90UL
#define RVA_NF_ROUTE_BODY 0x75E88UL
#define RVA_NF_ROUTE_PROJ 0x75ED0UL
#define RVA_NF_FOCUS      0x7C8D0UL
#define RVA_NF_FOCUS_BODY 0x7CA1DUL
#define RVA_NF_SNFC_GOT   0x435958UL
#define RVA_QFI_ROUTE     0x1B0480UL
#define RVA_QFI_FOCUS     0x1AF780UL
static const uint8_t NF_ROUTE_BODY[] = { 0x48, 0x8b, 0x7b, 0x70, 0x48, 0x85, 0xff, 0x74, 0x16, 0x83, 0xfd, 0x6f, 0x74, 0x3a, 0xbe, 0x01,
                                         0x00, 0x00, 0x00, 0xe8, 0xc0, 0x14, 0xfa, 0xff, 0xc6, 0x83, 0x30, 0x0f, 0x00, 0x00, 0x00 };
static const uint8_t NF_ROUTE_PROJ[] = { 0xbe, 0x02, 0x00, 0x00, 0x00, 0xe8, 0x86, 0x14, 0xfa, 0xff, 0xeb, 0xcb };
static const uint8_t NF_FOCUS_BODY[] = { 0x41, 0x3a, 0x9e, 0x30, 0x0f, 0x00, 0x00, 0x75, 0x11, 0x49, 0x8b, 0x7e, 0x70, 0x80, 0xfb, 0x01,
                                         0x19, 0xf6, 0x83, 0xc6, 0x02, 0xe8, 0x29, 0xa9, 0xf9, 0xff, 0xbe, 0x20, 0x00, 0x00, 0x00, 0x41,
                                         0x88, 0x9e, 0x30, 0x0f, 0x00, 0x00 };
#endif
#define NF_JSON "/tmp/.ndg_navfocus.json"
#define OWNER_CAR 30
#define OWNER_AA  111
/* prologues - identical in both targets:
   route entry: push r15; push r14; push r13; push r12; push rbp; mov ebp,esi; push rbx
   focus entry: push r15; push r14; mov r14,rdi; push r13; push r12; push rbp; push rbx */
static const uint8_t NF_ROUTE_PRO[] = { 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54, 0x55, 0x89, 0xf5, 0x53 };
static const uint8_t NF_FOCUS_PRO[] = { 0x41, 0x57, 0x41, 0x56, 0x49, 0x89, 0xfe, 0x41, 0x55, 0x41, 0x54, 0x55, 0x53 };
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
    if (sread(BASE_APP + RVA_NF_ROUTE, b, sizeof NF_ROUTE_PRO) || memcmp(b, NF_ROUTE_PRO, sizeof NF_ROUTE_PRO)) return -1;
    if (sread(BASE_APP + RVA_NF_ROUTE_BODY, b, sizeof NF_ROUTE_BODY) || memcmp(b, NF_ROUTE_BODY, sizeof NF_ROUTE_BODY)) return -2;
    if (sread(BASE_APP + RVA_NF_ROUTE_PROJ, b, sizeof NF_ROUTE_PROJ) || memcmp(b, NF_ROUTE_PROJ, sizeof NF_ROUTE_PROJ)) return -3;
    if (sread(BASE_APP + RVA_NF_FOCUS, b, sizeof NF_FOCUS_PRO) || memcmp(b, NF_FOCUS_PRO, sizeof NF_FOCUS_PRO)) return -4;
    if (sread(BASE_APP + RVA_NF_FOCUS_BODY, b, sizeof NF_FOCUS_BODY) || memcmp(b, NF_FOCUS_BODY, sizeof NF_FOCUS_BODY)) return -5;
    if (sread(BASE_APP + RVA_QFI_ROUTE, b, 52) || memcmp(b, "void CAAPCtrlBase::onNaviRouteGuideApplication(int)", 52)) return -6;
    if (sread(BASE_APP + RVA_QFI_FOCUS, b, 45) || memcmp(b, "void CAAPCtrlBase::onCBNaviFocusChange(bool)", 45)) return -7;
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
    lg("navfocus: mode %d = %s; slots detoured (%#lx, %#lx); owner %d", NF_MODE, nf_mode_name(NF_MODE),
       (unsigned long)RVA_NF_ROUTE, (unsigned long)RVA_NF_FOCUS, OWNER);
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
    lg("=== ndg_aa_native [%s] loaded into pid %d (AppProjection base %#lx, liblinux-head-unit base %#lx)",
       NDG_TARGET_STR, getpid(), (unsigned long)BASE_APP, (unsigned long)BASE_LHU);
    char exe[256] = ""; ssize_t el = readlink("/proc/self/exe", exe, sizeof exe - 1); if (el > 0) exe[el] = 0;
    if (!BASE_APP || !BASE_LHU || !strstr(exe, "/AppProjection")) { lg("exe=%s is not AppProjection with liblinux-head-unit -> idle (nothing done)", exe); return; }
    uint8_t pb[sizeof ONSTART_ORIG];
    int pro = sread(BASE_APP + RVA_ONSTART, pb, sizeof pb) == 0 && memcmp(pb, ONSTART_ORIG, sizeof pb) == 0;
    OK_LANDMARKS = pro && resolve() == 0;
    lg("landmarks %s", OK_LANDMARKS ? "VALIDATED" : "FAILED -> only 'status' is accepted");
    AA_OK = OK_LANDMARKS ? aa_landmarks() : -9;
    lg("AA start-up landmarks (notice read @%#lx, global @%#lx, key string) %s (%d)",
       (unsigned long)RVA_NOTICE_CMP, (unsigned long)RVA_GLOBAL_PTR,
       AA_OK ? "FAILED -> aastate/notice/autoopen/fg refused" : "VALIDATED", AA_OK);
    NF_OK = OK_LANDMARKS ? nf_landmarks() : -9;
    lg("navigation-focus landmarks (slots %#lx / %#lx, sendNaviFocusChange GOT) %s (%d)",
       (unsigned long)RVA_NF_ROUTE, (unsigned long)RVA_NF_FOCUS,
       NF_OK ? "FAILED -> navfocus stays stock" : "VALIDATED", NF_OK);
    pthread_t t; pthread_create(&t, NULL, worker, NULL); pthread_detach(t);   /* return to dlopen fast */
}
