/* ndg_vbtd_bridge.so — loaded INTO the running vbtd-51 by ndg_inject (NO vbtd restart). RAM-only.
 * Bridges the phone's Android-Auto SPP (RFCOMM) bytes <-> /run/ndg_aa/spp.sock, where ndg_aa_native.so
 * (inside AppProjection) feeds them to the FACTORY DeviceManager/RfcommManager via a PTY.
 *
 * Verified on OUR vbtd-51 (sha256 55e21d07…, = MurzzZ Appendix A / Fidel10 stock):
 *   VBTSppManager::eventHandlerMap   0xF786A0  std::unordered_map<u16, std::function<void(T_VBT_EVENT_BASE*)>>
 *       node = { next@0, u16 key@8, functor(fnptr)@0x10, _M_manager@0x20, _M_invoker@0x28 }
 *       all entries are plain fn pointers: invoker 0x499B40, manager 0x499B80
 *   VBTSppManager::VBTSppReceivedDataCfm 0x490EC0 (event 0x2916) = NO-OP (logs only on NULL) -> RX was dropped
 *   VBTProfileBase::EventHandler calls the handler SYNCHRONOUSLY from BrcmSpp_uipc_cback (data valid during call)
 *   T_VBT_SPP_RECEIVED_DATA_CFM: vptr = _ZTV27…+0x10 (0xF3E030); +0x08 bdaddr str; +0x30 service str
 *       (copy of gBrcmSppCb[conn]+0x90); +0x50 data*; +0x58 u32 len
 *   gBrcmSppCb 0xF80900: 7 slots x 0xB0: +0 in_use, +1 opened, +3 bdaddr[6], +0x0C UIPC channel, +0x90 service str
 *   BrcmSpp_send(conn, buf, len) 0x786D50 (TX; waits for UIPC TX_READY itself)
 *   UIPC_Ioctl_Client(ch, req, param) 0x9231B0 ; vbtd opens the SPP UIPC channel with BrcmSpp_uipc_cback but
 *       never sends RX_READY(8) -> no RX data. We send it (Fidel10: RX_READY is what makes BSA deliver).
 *
 * Hook = swap ONE function pointer in the 0x2916 node (validated: key, original fn, invoker, manager);
 * our hook forwards AA bytes then calls the original. 'disarm' restores the pointer.
 * Scope: only the slot whose service string contains the AA UUID 4de17a00-52cb-11e6-bdf4-0800200c9a66
 * (case-insensitive), optionally pinned to one phone (bdaddr) with 'arm AA:BB:CC:DD:EE:FF'.
 *
 * Control FIFO /run/ndg_aa/vbtd_cmd : status | arm [bdaddr] | disarm      Log: /run/ndg_aa/vbtd.log
 * When armed, a worker polls the slots every 200 ms. On an AA SPP slot appearing: RX_READY on its channel,
 * connect to /run/ndg_aa/spp.sock (= "SPP established" -> native starts and the HU sends the first WPP
 * VersionRequest; MurzzZ: never wait for the phone's first packet), then socket -> BrcmSpp_send.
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
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define DIR_ "/run/ndg_aa"
#define RVA_MAP     0xF786A0UL
#define RVA_RECV    0x490EC0UL
#define RVA_INVOKE  0x499B40UL
#define RVA_MANAGER 0x499B80UL
#define RVA_EVVT    0xF3E030UL
#define RVA_CB      0xF80900UL
#define RVA_SEND    0x786D50UL
#define RVA_IOCTL   0x9231B0UL
#define EV_RECV     0x2916
#define NSLOT 7
#define SLOT 0xB0
#define UIPC_REQ_RX_READY 8
static const uint8_t RECV_ORIG[] = { 0x41,0x55,0x41,0x54,0x55,0x53,0x48,0x81,0xec,0x88,0x00,0x00 };
static const char AAUUID[] = "4de17a00-52cb-11e6-bdf4-0800200c9a66";

static FILE *LOG; static pthread_mutex_t LK = PTHREAD_MUTEX_INITIALIZER;
static void lg(const char *fmt, ...) {
    if (!LOG) return;
    struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts); struct tm tm; localtime_r(&ts.tv_sec, &tm);
    pthread_mutex_lock(&LK);
    fprintf(LOG, "[%02d:%02d:%02d.%03ld] ", tm.tm_hour, tm.tm_min, tm.tm_sec, ts.tv_nsec / 1000000);
    va_list ap; va_start(ap, fmt); vfprintf(LOG, fmt, ap); va_end(ap); fputc('\n', LOG); fflush(LOG);
    pthread_mutex_unlock(&LK);
}
static int sread(uintptr_t a, void *o, size_t n) {
    struct iovec l = { o, n }, r = { (void *)a, n };
    return process_vm_readv(getpid(), &l, 1, &r, 1, 0) == (ssize_t)n ? 0 : -1;
}
typedef struct { char *p; size_t len; } cxxstr_hdr;   /* libstdc++ cxx11 std::string: ptr, len, ... */
static int str_read(uintptr_t sa, char *out, size_t cap) {
    cxxstr_hdr h; if (sread(sa, &h, sizeof h)) return -1;
    if (h.len >= cap) h.len = cap - 1;
    if (h.len && sread((uintptr_t)h.p, out, h.len)) return -1;
    out[h.len] = 0; return 0;
}
static int has_aa_uuid(const char *s) {
    char low[160]; size_t i; for (i = 0; s[i] && i < sizeof low - 1; i++) low[i] = tolower((unsigned char)s[i]); low[i] = 0;
    return strstr(low, AAUUID) != NULL;
}

static uintptr_t BASE;
static int phdr_cb(struct dl_phdr_info *i, size_t s, void *d) { (void)s; (void)d; if (!i->dlpi_name || !i->dlpi_name[0]) { if (!BASE) BASE = i->dlpi_addr; } return 0; }

typedef void (*evfn)(void *);
typedef long (*send_fn)(unsigned conn, unsigned char *buf, int len);
typedef unsigned char (*ioctl_fn)(unsigned char ch, unsigned req, void *param);
static send_fn bSend; static ioctl_fn uIoctl; static uintptr_t CB, EVVT;
static volatile uintptr_t *HOOK_SLOT; static evfn ORIG_RECV; static int ARMED, VALID;
static char PIN[24];                     /* optional bdaddr pin "aa:bb:…" (lowercase) */

/* bridge state (shared between the BSA RX thread and our worker) */
static volatile int CONN = -1, CH = -1, SOCK = -1;
static unsigned long RXB, TXB;

static void recv_hook(void *ev) {
    if (ARMED && ev && SOCK >= 0) {
        uintptr_t e = (uintptr_t)ev, vp = 0;
        if (!sread(e, &vp, 8) && vp == EVVT) {
            char svc[160] = "", addr[32] = ""; uintptr_t data = 0; uint32_t len = 0;
            str_read(e + 0x30, svc, sizeof svc); str_read(e + 0x08, addr, sizeof addr);
            sread(e + 0x50, &data, 8); sread(e + 0x58, &len, 4);
            for (char *c = addr; *c; c++) *c = tolower((unsigned char)*c);
            if (has_aa_uuid(svc) && (!PIN[0] || strcmp(PIN, addr) == 0) && data && len && len < 65536) {
                static uint8_t buf[65536];
                if (!sread(data, buf, len)) {
                    size_t off = 0; int s = SOCK;
                    while (off < len) { ssize_t w = send(s, buf + off, len - off, MSG_NOSIGNAL); if (w <= 0) break; off += w; }
                    if (RXB == 0) { char hx[3 * 32 + 1] = ""; for (unsigned i = 0; i < len && i < 32; i++) sprintf(hx + 3 * i, "%02x ", buf[i]); lg("RX first bytes from phone (%u B): %s", len, hx); }
                    RXB += len;
                }
                if (CH >= 0) uIoctl((unsigned char)CH, UIPC_REQ_RX_READY, NULL);   /* keep RX flowing */
            }
        }
    }
    if (ORIG_RECV) ORIG_RECV(ev);   /* preserve the vendor handler (a logging no-op) */
}

static int resolve_and_find(int verbose) {
    void *self = dlopen(NULL, RTLD_NOW);
    struct { const char *n; uintptr_t rva; void **out; } t[] = {
        { "_ZN13VBTSppManager15eventHandlerMapE", RVA_MAP, NULL },
        { "_ZN13VBTSppManager21VBTSppReceivedDataCfmEP16T_VBT_EVENT_BASE", RVA_RECV, NULL },
        { "_Z12BrcmSpp_sendjPhi", RVA_SEND, (void **)&bSend },
        { "UIPC_Ioctl_Client", RVA_IOCTL, (void **)&uIoctl },
        { "gBrcmSppCb", RVA_CB, NULL },
    };
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        void *a = dlsym(self, t[i].n);
        if (!a || (uintptr_t)a != BASE + t[i].rva) { lg("LANDMARK FAIL %s dlsym=%p expected=%#lx", t[i].n, a, (unsigned long)(BASE + t[i].rva)); return -1; }
        if (t[i].out) *t[i].out = a;
    }
    CB = BASE + RVA_CB; EVVT = BASE + RVA_EVVT;
    uint8_t pb[sizeof RECV_ORIG];
    if (sread(BASE + RVA_RECV, pb, sizeof pb) || memcmp(pb, RECV_ORIG, sizeof pb)) { lg("LANDMARK FAIL VBTSppReceivedDataCfm prologue"); return -1; }
    /* walk the unordered_map singly-linked node list from _M_before_begin (map+0x10) */
    uintptr_t node = 0; int n = 0; HOOK_SLOT = NULL;
    if (sread(BASE + RVA_MAP + 0x10, &node, 8)) return -1;
    while (node && n < 256) {
        uintptr_t nx = 0, fn = 0, mg = 0, iv = 0; uint16_t key = 0;
        if (sread(node, &nx, 8) || sread(node + 8, &key, 2) || sread(node + 0x10, &fn, 8) || sread(node + 0x20, &mg, 8) || sread(node + 0x28, &iv, 8)) { lg("map walk read fail at %#lx", (unsigned long)node); return -1; }
        if (verbose) lg("  map node key=%#06x fn=%#lx(rva %#lx) mgr_ok=%d inv_ok=%d", key, (unsigned long)fn, (unsigned long)(fn - BASE), mg == BASE + RVA_MANAGER, iv == BASE + RVA_INVOKE);
        if (key == EV_RECV) {
            if (mg != BASE + RVA_MANAGER || iv != BASE + RVA_INVOKE) { lg("REFUSE: 0x2916 node is not a plain-fnptr std::function"); return -1; }
            if (fn != BASE + RVA_RECV && fn != (uintptr_t)recv_hook) { lg("REFUSE: 0x2916 handler is %#lx (neither vendor nor ours) - another hook present?", (unsigned long)fn); return -1; }
            HOOK_SLOT = (volatile uintptr_t *)(node + 0x10);
        }
        node = nx; n++;
    }
    if (!HOOK_SLOT) { lg("REFUSE: event 0x2916 not in eventHandlerMap (%d nodes)", n); return -1; }
    if (verbose) lg("map: %d nodes, 0x2916 node slot @%p", n, (void *)HOOK_SLOT);
    return 0;
}

static int find_aa_slot(int verbose) {
    int hit = -1;
    for (int i = 0; i < NSLOT; i++) {
        uintptr_t s = CB + (uintptr_t)i * SLOT; uint8_t hdr[16]; char svc[160] = "";
        if (sread(s, hdr, sizeof hdr)) continue;
        if (!hdr[0]) { if (verbose) lg("  slot %d: free", i); continue; }
        str_read(s + 0x90, svc, sizeof svc);
        char a[24]; snprintf(a, sizeof a, "%02x:%02x:%02x:%02x:%02x:%02x", hdr[3], hdr[4], hdr[5], hdr[6], hdr[7], hdr[8]);
        int aa = has_aa_uuid(svc) && (!PIN[0] || strcmp(PIN, a) == 0);
        if (verbose) lg("  slot %d: in_use opened=%d bd=%s uipc_ch=%d svc='%s'%s", i, hdr[1], a, hdr[12], svc, aa ? "  <- AA" : "");
        if (aa && hdr[1] && hit < 0) { hit = i; CH = hdr[12]; }
    }
    return hit;
}

static void arm(const char *pin) {
    PIN[0] = 0;
    if (pin && *pin) { snprintf(PIN, sizeof PIN, "%s", pin); for (char *c = PIN; *c; c++) *c = tolower((unsigned char)*c); }
    if (resolve_and_find(1) < 0) { lg("arm: REFUSED"); return; }
    uintptr_t cur = *HOOK_SLOT;
    if (cur == (uintptr_t)recv_hook) { ARMED = 1; lg("arm: already hooked (pin=%s)", PIN[0] ? PIN : "any"); return; }
    ORIG_RECV = (evfn)cur;
    __atomic_store_n(HOOK_SLOT, (uintptr_t)recv_hook, __ATOMIC_SEQ_CST);
    ARMED = 1;
    lg("arm: HOOKED 0x2916 %#lx -> recv_hook %p (pin=%s)", (unsigned long)cur, (void *)recv_hook, PIN[0] ? PIN : "any");
}
static void close_bridge(const char *why) {
    int s = SOCK; SOCK = -1;
    if (s >= 0) { shutdown(s, SHUT_RDWR); close(s); lg("bridge: CLOSED (%s) phone->HU %lu B, HU->phone %lu B", why, RXB, TXB); }
    CONN = -1; CH = -1;
}
static void disarm(void) {
    close_bridge("disarm");
    if (HOOK_SLOT && *HOOK_SLOT == (uintptr_t)recv_hook && ORIG_RECV) {
        __atomic_store_n(HOOK_SLOT, (uintptr_t)ORIG_RECV, __ATOMIC_SEQ_CST);
        lg("disarm: RESTORED 0x2916 -> %p", (void *)ORIG_RECV);
    }
    ARMED = 0;
}

static void *tx_thread(void *u) {   /* socket -> phone */
    (void)u; uint8_t b[4096];
    for (;;) {
        int s = SOCK, c = CONN; if (s < 0 || c < 0) break;
        struct pollfd p = { s, POLLIN, 0 }; int r = poll(&p, 1, 500);
        if (r == 0) continue;
        if (r < 0) break;
        ssize_t n = recv(s, b, sizeof b, 0);
        if (n <= 0) { close_bridge("native side closed"); break; }
        if (TXB == 0) { char hx[3 * 32 + 1] = ""; for (int i = 0; i < n && i < 32; i++) sprintf(hx + 3 * i, "%02x ", b[i]); lg("TX first bytes to phone (%zd B): %s", n, hx); }
        long rc = bSend((unsigned)c, b, (int)n);
        TXB += n;
        if (TXB == (unsigned long)n) lg("BrcmSpp_send(conn=%d, %zd) -> %ld", c, n, rc);
    }
    return NULL;
}

static void *poll_thread(void *u) {
    (void)u;
    for (;;) {
        usleep(200000);
        if (!ARMED) continue;
        int slot = find_aa_slot(0);
        if (slot >= 0 && SOCK < 0) {
            lg("SPP_CONNECTED: AA slot %d uipc_ch=%d -> RX_READY + linking to native", slot, CH);
            find_aa_slot(1);
            unsigned char ok = uIoctl((unsigned char)CH, UIPC_REQ_RX_READY, NULL);
            lg("UIPC_Ioctl(ch=%d, RX_READY) -> %d", CH, ok);
            int s = socket(AF_UNIX, SOCK_STREAM, 0); struct sockaddr_un a = { .sun_family = AF_UNIX };
            snprintf(a.sun_path, sizeof a.sun_path, DIR_ "/spp.sock");
            if (connect(s, (struct sockaddr *)&a, sizeof a) < 0) { lg("bridge: connect %s failed: %s (native 'start' not armed?) - retrying", a.sun_path, strerror(errno)); close(s); usleep(800000); continue; }
            RXB = TXB = 0; CONN = slot; SOCK = s;
            lg("bridge: LINKED slot %d <-> %s", slot, a.sun_path);
            pthread_t t; pthread_create(&t, NULL, tx_thread, NULL); pthread_detach(t);
        } else if (slot < 0 && SOCK >= 0) {
            close_bridge("SPP slot gone (phone disconnected)");
        }
    }
    return NULL;
}

static void *cmd_thread(void *u) {
    (void)u; char path[] = DIR_ "/vbtd_cmd"; mkfifo(path, 0600);
    int fd = open(path, O_RDWR); if (fd < 0) { lg("cmd: open %s failed", path); return NULL; }
    FILE *in = fdopen(fd, "r"); char line[256];
    lg("worker: ready; commands -> %s", path);
    while (fgets(line, sizeof line, in)) {
        line[strcspn(line, "\r\n")] = 0; if (!line[0]) continue;
        lg("cmd: %s", line);
        if (!VALID && strcmp(line, "status")) { lg("refused: landmarks not validated"); continue; }
        if (!strcmp(line, "status")) { lg("status: base=%#lx armed=%d hook=%p bridge sock=%d conn=%d ch=%d rx=%lu tx=%lu", (unsigned long)BASE, ARMED, (void *)(HOOK_SLOT ? *HOOK_SLOT : 0), SOCK, CONN, CH, RXB, TXB); if (VALID) { resolve_and_find(1); find_aa_slot(1); } }
        else if (!strncmp(line, "arm", 3)) arm(line[3] == ' ' ? line + 4 : NULL);
        else if (!strcmp(line, "disarm")) disarm();
        else lg("unknown command");
    }
    return NULL;
}

__attribute__((constructor)) static void init(void) {
    mkdir(DIR_, 0700);
    LOG = fopen(DIR_ "/vbtd.log", "a");
    char exe[256] = ""; ssize_t el = readlink("/proc/self/exe", exe, sizeof exe - 1); if (el > 0) exe[el] = 0;
    dl_iterate_phdr(phdr_cb, NULL);
    lg("=== ndg_vbtd_bridge loaded into pid %d exe=%s base=%#lx", getpid(), exe, (unsigned long)BASE);
    if (!strstr(exe, "/vbtd-51")) { lg("not vbtd-51 -> idle"); return; }
    VALID = resolve_and_find(1) == 0;
    lg("landmarks %s", VALID ? "VALIDATED (not armed yet)" : "FAILED -> only 'status'");
    pthread_t t; pthread_create(&t, NULL, cmd_thread, NULL); pthread_detach(t);
    pthread_create(&t, NULL, poll_thread, NULL); pthread_detach(t);
}
