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
#define RVA_ONSTART   0x14B9C0UL
#define RVA_CAAP_VT   0x432AD8UL
#define LHU_VT_AAMAIN 0x29CB80UL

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
        lg("LANDMARK MISMATCH: _ZTV16CAndroidAutoMain+0x10=%#lx expected base+0x29CB80=%#lx -> refusing",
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
#define RVA_GLOBAL_PTR 0x436A08UL
#define RVA_GLOBAL_LDR 0xA2A75UL
#define RVA_NOTICE_CMP 0x7D910UL
#define RVA_NOTICE_KEY 0x1ACD88UL
static const uint8_t GLOBAL_LDR_ORIG[] = { 0x48, 0x8b, 0x1d, 0x8c, 0x3f, 0x39, 0x00 };          /* mov rbx,[rip+0x393f8c] */
static const uint8_t NOTICE_LEA_ORIG[] = { 0x48, 0x8d, 0x3d, 0xb1, 0xf4, 0x12, 0x00 };          /* @0x7D8D0 lea rdi,key */
static const uint8_t NOTICE_CALL_ORIG[] = { 0xe8, 0x4b, 0x30, 0xfe, 0xff, 0x41, 0x89, 0xc4 };   /* @0x7D900 call read; mov r12d,eax */
/* @0x7D910 cmp r12d,imm8 ; jne ; cmpl $0xa,0xf6c(%rbx) */
static const uint8_t NOTICE_CMP_CTX[] = { 0x41, 0x83, 0xfc, 0x01, 0x0f, 0x85, 0xf6, 0xfe, 0xff, 0xff, 0x83, 0xbb, 0x6c, 0x0f, 0x00, 0x00, 0x0a };
static int aa_landmarks(void) {
    uint8_t b[32];
    if (sread(BASE_APP + RVA_GLOBAL_LDR, b, sizeof GLOBAL_LDR_ORIG) || memcmp(b, GLOBAL_LDR_ORIG, sizeof GLOBAL_LDR_ORIG)) return -1;
    if (sread(BASE_APP + 0x7D8D0, b, sizeof NOTICE_LEA_ORIG) || memcmp(b, NOTICE_LEA_ORIG, sizeof NOTICE_LEA_ORIG)) return -2;
    if (sread(BASE_APP + 0x7D900, b, sizeof NOTICE_CALL_ORIG) || memcmp(b, NOTICE_CALL_ORIG, sizeof NOTICE_CALL_ORIG)) return -3;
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
    uint8_t pb[sizeof ONSTART_ORIG];
    int pro = sread(BASE_APP + RVA_ONSTART, pb, sizeof pb) == 0 && memcmp(pb, ONSTART_ORIG, sizeof pb) == 0;
    OK_LANDMARKS = pro && resolve() == 0;
    lg("landmarks %s", OK_LANDMARKS ? "VALIDATED" : "FAILED -> only 'status' is accepted");
    AA_OK = OK_LANDMARKS ? aa_landmarks() : -9;
    lg("AA start-up landmarks (notice read @0x7D910, global @0x436A08, key string) %s (%d)", AA_OK ? "FAILED -> aastate/notice/autoopen/fg refused" : "VALIDATED", AA_OK);
    pthread_t t; pthread_create(&t, NULL, worker, NULL); pthread_detach(t);   /* return to dlopen fast */
}
