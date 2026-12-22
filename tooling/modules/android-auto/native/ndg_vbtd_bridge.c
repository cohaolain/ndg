/* ndg_vbtd_bridge.so — loaded INTO the running vbtd-51 by ndg_inject (NO vbtd restart). RAM-only.
 * Routes Android Auto and CarPlay iAP2 SPP (RFCOMM) bytes to protocol-specific workers.
 * AA uses a Unix socket; CarPlay uses the iap2bt BT_HDR RX/TX FIFOs. One live SPP slot is selected at a time.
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
 * our hook routes supported AA/iAP2 bytes by service UUID then calls the original. 'disarm' restores the pointer.
 * Scope: the AA UUID 4de17a00-52cb-11e6-bdf4-0800200c9a66 or iAP2 UUID
 * 00000000-deca-fade-deca-deafdecacaff (case-insensitive), optionally pinned to one phone
 * (bdaddr) with 'arm AA:BB:CC:DD:EE:FF'. One service/phone is linked at a time.
 *
 * Control FIFO /run/ndg_aa/vbtd_cmd : status | arm [bdaddr] | disarm      Log: /run/ndg_aa/vbtd.log
 * The FIFO (and the log) are re-created if /run/ndg_aa is wiped while vbtd keeps running.
 * When armed, a worker polls the slots every 200 ms. On a supported SPP slot appearing, it connects the matching
 * protocol endpoint, sends RX_READY on that channel, and routes the existing AA socket or CarPlay FIFO TX frames
 * through BrcmSpp_send. AA then sends the first WPP VersionRequest; do not wait for the phone's first packet.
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
/* Every code/data landmark is resolved at run time from vbtd-51's own exported symbols (it exports all of them,
   GLOBAL or template-WEAK), so one build serves any S5W_L firmware that keeps these symbols - 260128/260319 and
   260820 (Inster/Ioniq 5/Sportage/Kona). Between those builds the .text code symbols move (VBTSppReceivedDataCfm,
   BrcmSpp_send, UIPC_Ioctl_Client, the std::function invoker/manager) while the data/rodata ones (eventHandlerMap,
   gBrcmSppCb and the event vtable) stay put - resolving by symbol follows either. The resolved addresses are logged
   and the receiver prologue is still byte-checked, so a mismatch refuses (never guesses): strict and fail-closed,
   like libreceiver-lib, just not single-firmware fixed addresses (vbtd-51's code offsets differ per build).
   The event vtable address point is the WEAK symbol _ZTV27T_VBT_SPP_RECEIVED_DATA_CFM + 0x10 (offset-to-top + typeinfo). */
#define EV_RECV     0x2916
#define NSLOT 7
#define SLOT 0xB0
#define UIPC_REQ_RX_READY 8
static const uint8_t RECV_ORIG[] = { 0x41,0x55,0x41,0x54,0x55,0x53,0x48,0x81,0xec,0x88,0x00,0x00 };
static const char AAUUID[] = "4de17a00-52cb-11e6-bdf4-0800200c9a66";
/* Wireless iAP2 control UUID used by the CarPlay reference's ListenSPP registration. */
static const char IAP2UUID[] = "00000000-deca-fade-deca-deafdecacaff";
/* iap2bt's car-side ConnectSPP opens the iAP2 client UUID (...CAFE), not the listen UUID (...CAFF): without it the
   bridge ignored every car-initiated CarPlay link (Sportage NQ5 260319 cold boot: "no iAP2 marker from the peer") */
static const char IAP2CLIUUID[] = "00000000-deca-fade-deca-deafdecacafe";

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
static int service_kind(const char *s) {
    char low[160]; size_t i; for (i = 0; s[i] && i < sizeof low - 1; i++) low[i] = tolower((unsigned char)s[i]); low[i] = 0;
    if (strstr(low, AAUUID) != NULL) return 1;
    if (strstr(low, IAP2UUID) != NULL || strstr(low, IAP2CLIUUID) != NULL) return 2;
    return 0;
}

static uintptr_t BASE;
static int phdr_cb(struct dl_phdr_info *i, size_t s, void *d) { (void)s; (void)d; if (!i->dlpi_name || !i->dlpi_name[0]) { if (!BASE) BASE = i->dlpi_addr; } return 0; }

typedef void (*evfn)(void *);
typedef long (*send_fn)(unsigned conn, unsigned char *buf, int len);
typedef unsigned char (*ioctl_fn)(unsigned char ch, unsigned req, void *param);
static send_fn bSend; static ioctl_fn uIoctl; static uintptr_t CB, EVVT;
static uintptr_t A_MAP, A_RECV, A_INVOKE, A_MANAGER;   /* resolved at run time from vbtd-51's symbols */
static volatile uintptr_t *HOOK_SLOT; static evfn ORIG_RECV; static int ARMED, VALID;
static char PIN[24];                     /* optional bdaddr pin "aa:bb:…" (lowercase) */

/* bridge state (shared between the BSA RX thread and our worker) */
static volatile int CONN = -1, CH = -1, SOCK = -1, CP_RX = -1, ACTIVE_KIND = 0;
static volatile unsigned long SESSION_GEN;
static unsigned long RXB, TXB;

/* CarPlay's iap2bt consumes the exact BT_HDR stream used by the reference vbtd tap:
   {u16 event=UIPC_RX_DATA(3), u16 len, u16 offset=0, u16 layer_specific=channel, bytes}. */
static void cp_rx_record(int fd, int ch, const uint8_t *data, size_t len) {
    uint8_t rec[3008];
    while (len) {
        size_t n = len > sizeof rec - 8 ? sizeof rec - 8 : len;
        rec[0] = 3; rec[1] = 0;
        rec[2] = n & 0xff; rec[3] = (n >> 8) & 0xff;
        rec[4] = rec[5] = 0;
        rec[6] = ch & 0xff; rec[7] = (ch >> 8) & 0xff;
        memcpy(rec + 8, data, n);
        ssize_t w = write(fd, rec, n + 8);
        if (w != (ssize_t)(n + 8)) { lg("CarPlay RX FIFO write failed (%zd/%zu): %s", w, n + 8, strerror(errno)); return; }
        data += n; len -= n;
    }
}

static void recv_hook(void *ev) {
    if (ARMED && ev && (SOCK >= 0 || CP_RX >= 0)) {
        uintptr_t e = (uintptr_t)ev, vp = 0;
        if (!sread(e, &vp, 8) && vp == EVVT) {
            char svc[160] = "", addr[32] = ""; uintptr_t data = 0; uint32_t len = 0;
            str_read(e + 0x30, svc, sizeof svc); str_read(e + 0x08, addr, sizeof addr);
            sread(e + 0x50, &data, 8); sread(e + 0x58, &len, 4);
            for (char *c = addr; *c; c++) *c = tolower((unsigned char)*c);
            uint8_t active_hdr[16]; char active_addr[24] = "";
            if (CONN >= 0 && !sread(CB + (uintptr_t)CONN * SLOT, active_hdr, sizeof active_hdr))
                snprintf(active_addr, sizeof active_addr, "%02x:%02x:%02x:%02x:%02x:%02x", active_hdr[3], active_hdr[4], active_hdr[5], active_hdr[6], active_hdr[7], active_hdr[8]);
            if (ACTIVE_KIND && service_kind(svc) == ACTIVE_KIND && !strcmp(active_addr, addr) &&
                (!PIN[0] || strcmp(PIN, addr) == 0) && data && len && len < 65536) {
                static uint8_t buf[65536];
                if (!sread(data, buf, len)) {
                    if (ACTIVE_KIND == 1 && SOCK >= 0) {
                        size_t off = 0; int s = SOCK;
                        while (off < len) { ssize_t w = send(s, buf + off, len - off, MSG_NOSIGNAL); if (w <= 0) break; off += w; }
                    } else if (ACTIVE_KIND == 2 && CP_RX >= 0) cp_rx_record(CP_RX, CH, buf, len);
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
    /* Resolve every landmark from vbtd-51's own symbols and derive its address; no hardcoded per-firmware RVA.
       The RECV prologue byte-check below is the correctness guard. */
    struct { const char *n; uintptr_t *abs; void **out; } t[] = {
        { "_ZN13VBTSppManager15eventHandlerMapE", &A_MAP, NULL },
        { "_ZN13VBTSppManager21VBTSppReceivedDataCfmEP16T_VBT_EVENT_BASE", &A_RECV, NULL },
        { "_Z12BrcmSpp_sendjPhi", NULL, (void **)&bSend },
        { "UIPC_Ioctl_Client", NULL, (void **)&uIoctl },
        { "gBrcmSppCb", &CB, NULL },
        { "_ZNSt17_Function_handlerIFvP16T_VBT_EVENT_BASEEPS2_E9_M_invokeERKSt9_Any_dataOS1_", &A_INVOKE, NULL },
        { "_ZNSt14_Function_base13_Base_managerIPFvP16T_VBT_EVENT_BASEEE10_M_managerERSt9_Any_dataRKS6_St18_Manager_operation", &A_MANAGER, NULL },
    };
    for (unsigned i = 0; i < sizeof t / sizeof t[0]; i++) {
        void *a = dlsym(self, t[i].n);
        if (!a || (uintptr_t)a < BASE) { lg("LANDMARK FAIL %s dlsym=%p (base %#lx)", t[i].n, a, (unsigned long)BASE); return -1; }
        if (t[i].abs) *t[i].abs = (uintptr_t)a;
        if (t[i].out) *t[i].out = a;
        if (verbose) lg("  resolved %s -> rva %#lx", t[i].n, (unsigned long)((uintptr_t)a - BASE));
    }
    /* event vtable address point = _ZTV27T_VBT_SPP_RECEIVED_DATA_CFM (WEAK) + 0x10 (offset-to-top + typeinfo ptr) */
    void *evt = dlsym(self, "_ZTV27T_VBT_SPP_RECEIVED_DATA_CFM");
    if (!evt || (uintptr_t)evt < BASE) { lg("LANDMARK FAIL _ZTV27T_VBT_SPP_RECEIVED_DATA_CFM dlsym=%p (base %#lx)", evt, (unsigned long)BASE); return -1; }
    EVVT = (uintptr_t)evt + 0x10;
    if (verbose) lg("  resolved _ZTV27T_VBT_SPP_RECEIVED_DATA_CFM -> rva %#lx, event vtable address point %#lx (rva %#lx)",
                    (unsigned long)((uintptr_t)evt - BASE), (unsigned long)EVVT, (unsigned long)(EVVT - BASE));
    uint8_t pb[sizeof RECV_ORIG];
    if (sread(A_RECV, pb, sizeof pb) || memcmp(pb, RECV_ORIG, sizeof pb)) { lg("LANDMARK FAIL VBTSppReceivedDataCfm prologue"); return -1; }
    /* walk the unordered_map singly-linked node list from _M_before_begin (map+0x10) */
    uintptr_t node = 0; int n = 0; HOOK_SLOT = NULL;
    if (sread(A_MAP + 0x10, &node, 8)) return -1;
    while (node && n < 256) {
        uintptr_t nx = 0, fn = 0, mg = 0, iv = 0; uint16_t key = 0;
        if (sread(node, &nx, 8) || sread(node + 8, &key, 2) || sread(node + 0x10, &fn, 8) || sread(node + 0x20, &mg, 8) || sread(node + 0x28, &iv, 8)) { lg("map walk read fail at %#lx", (unsigned long)node); return -1; }
        if (verbose) lg("  map node key=%#06x fn=%#lx(rva %#lx) mgr_ok=%d inv_ok=%d", key, (unsigned long)fn, (unsigned long)(fn - BASE), mg == A_MANAGER, iv == A_INVOKE);
        if (key == EV_RECV) {
            if (mg != A_MANAGER || iv != A_INVOKE) { lg("REFUSE: 0x2916 node is not a plain-fnptr std::function"); return -1; }
            if (fn != A_RECV && fn != (uintptr_t)recv_hook) { lg("REFUSE: 0x2916 handler is %#lx (neither vendor nor ours) - another hook present?", (unsigned long)fn); return -1; }
            HOOK_SLOT = (volatile uintptr_t *)(node + 0x10);
        }
        node = nx; n++;
    }
    if (!HOOK_SLOT) { lg("REFUSE: event 0x2916 not in eventHandlerMap (%d nodes)", n); return -1; }
    if (verbose) lg("map: %d nodes, 0x2916 node slot @%p", n, (void *)HOOK_SLOT);
    return 0;
}

static int find_projection_slot(int verbose) {
    int hit = -1;
    for (int i = 0; i < NSLOT; i++) {
        uintptr_t s = CB + (uintptr_t)i * SLOT; uint8_t hdr[16]; char svc[160] = "";
        if (sread(s, hdr, sizeof hdr)) continue;
        if (!hdr[0]) { if (verbose) lg("  slot %d: free", i); continue; }
        str_read(s + 0x90, svc, sizeof svc);
        char a[24]; snprintf(a, sizeof a, "%02x:%02x:%02x:%02x:%02x:%02x", hdr[3], hdr[4], hdr[5], hdr[6], hdr[7], hdr[8]);
        int kind = service_kind(svc);
        int projection = kind && (!PIN[0] || strcmp(PIN, a) == 0);
        if (verbose) lg("  slot %d: in_use opened=%d bd=%s uipc_ch=%d svc='%s'%s", i, hdr[1], a, hdr[12], svc,
                        projection ? (kind == 1 ? "  <- Android Auto" : "  <- CarPlay iAP2") : "");
        if (projection && hdr[1] && hit < 0) { hit = i; CH = hdr[12]; ACTIVE_KIND = kind; }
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
    __atomic_add_fetch(&SESSION_GEN, 1, __ATOMIC_SEQ_CST);
    int s = SOCK; SOCK = -1;
    if (s >= 0) { shutdown(s, SHUT_RDWR); close(s); lg("bridge: CLOSED (%s) phone->HU %lu B, HU->phone %lu B", why, RXB, TXB); }
    if (CP_RX >= 0) { close(CP_RX); CP_RX = -1; lg("bridge: CLOSED CarPlay RX FIFO (%s)", why); }
    CONN = -1; CH = -1; ACTIVE_KIND = 0;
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
    unsigned long gen = (unsigned long)(uintptr_t)u; uint8_t b[4096];
    while (gen == __atomic_load_n(&SESSION_GEN, __ATOMIC_SEQ_CST)) {
        int s = SOCK, c = CONN; if (s < 0 || c < 0) break;
        struct pollfd p = { s, POLLIN, 0 }; int r = poll(&p, 1, 500);
        if (r == 0) continue;
        if (r < 0) break;
        if (gen != __atomic_load_n(&SESSION_GEN, __ATOMIC_SEQ_CST)) break;
        ssize_t n = recv(s, b, sizeof b, 0);
        if (n <= 0) { if (gen == __atomic_load_n(&SESSION_GEN, __ATOMIC_SEQ_CST)) close_bridge("native side closed"); break; }
        if (gen != __atomic_load_n(&SESSION_GEN, __ATOMIC_SEQ_CST)) break;
        if (TXB == 0) { char hx[3 * 32 + 1] = ""; for (int i = 0; i < n && i < 32; i++) sprintf(hx + 3 * i, "%02x ", b[i]); lg("TX first bytes to phone (%zd B): %s", n, hx); }
        long rc = bSend((unsigned)c, b, (int)n);
        TXB += n;
        if (TXB == (unsigned long)n) lg("BrcmSpp_send(conn=%d, %zd) -> %ld", c, n, rc);
    }
    return NULL;
}

static void *cp_tx_thread(void *u) {   /* CarPlay's fixed 1028-byte FIFO frames -> phone */
    unsigned long gen = (unsigned long)(uintptr_t)u; uint8_t frame[1028]; size_t have = 0;
    int fd = open("/run/iap2bt/tx", O_RDONLY | O_NONBLOCK);
    if (fd < 0) { lg("CarPlay TX FIFO open failed: %s", strerror(errno)); return NULL; }
    while (gen == __atomic_load_n(&SESSION_GEN, __ATOMIC_SEQ_CST) && ACTIVE_KIND == 2 && CONN >= 0) {
        struct pollfd p = { fd, POLLIN, 0 }; int pr = poll(&p, 1, 200);
        if (pr <= 0) continue;
        ssize_t r = read(fd, frame + have, sizeof frame - have);
        if (r < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        if (r == 0) { have = 0; usleep(100000); continue; }  /* no writer; wait for iap2bt */
        if (r < 0) continue;
        have += (size_t)r;
        if (have < sizeof frame) continue;
        unsigned ch = frame[0] | ((unsigned)frame[1] << 8), n = frame[2] | ((unsigned)frame[3] << 8);
        if (!n || n > 1024 || (int)ch != CH) lg("CarPlay TX FIFO refused frame ch=%u len=%u (active ch=%d)", ch, n, CH);
        else if (gen == __atomic_load_n(&SESSION_GEN, __ATOMIC_SEQ_CST) && ACTIVE_KIND == 2 && CONN >= 0) {
            long rc = bSend((unsigned)CONN, frame + 4, (int)n); TXB += n;
            if (TXB == n) lg("CarPlay BrcmSpp_send(conn=%d, %u) -> %ld", CONN, n, rc);
        }
        have = 0;
    }
    close(fd);
    return NULL;
}

static void *poll_thread(void *u) {
    (void)u;
    for (;;) {
        usleep(200000);
        if (!ARMED) continue;
        /* Hold one chosen connection until its own slot closes. Do not switch workers if a
           second phone/protocol opens another slot while the first projection is active. */
        if (SOCK >= 0 || CP_RX >= 0) {
            uint8_t hdr[16]; char svc[160] = "";
            int live = CONN >= 0 && !sread(CB + (uintptr_t)CONN * SLOT, hdr, sizeof hdr) && hdr[0] && hdr[1];
            if (live) { str_read(CB + (uintptr_t)CONN * SLOT + 0x90, svc, sizeof svc); live = service_kind(svc) == ACTIVE_KIND; }
            if (!live) close_bridge("active SPP slot gone");
            continue;
        }
        int slot = find_projection_slot(0);
        if (slot >= 0) {
            int kind = ACTIVE_KIND, ch = CH;
            lg("SPP_CONNECTED: %s slot %d uipc_ch=%d -> linking protocol worker", kind == 1 ? "Android Auto" : "CarPlay iAP2", slot, ch);
            find_projection_slot(1);
            int s = -1; struct sockaddr_un a = { .sun_family = AF_UNIX };
            if (kind == 1) {
                snprintf(a.sun_path, sizeof a.sun_path, DIR_ "/spp.sock");
                s = socket(AF_UNIX, SOCK_STREAM, 0);
                if (s < 0 || connect(s, (struct sockaddr *)&a, sizeof a) < 0) {
                    lg("bridge: connect %s failed: %s (native 'start' not armed?) - retrying", a.sun_path, strerror(errno));
                    if (s >= 0) close(s); usleep(800000); continue;
                }
            } else {
                s = open("/run/iap2bt/rx", O_WRONLY | O_NONBLOCK);
                if (s < 0) { lg("bridge: CarPlay RX FIFO unavailable: %s - retrying", strerror(errno)); usleep(250000); continue; }
            }
            RXB = TXB = 0; CONN = slot; CH = ch; ACTIVE_KIND = kind;
            unsigned long gen = __atomic_add_fetch(&SESSION_GEN, 1, __ATOMIC_SEQ_CST);
            if (kind == 1) SOCK = s; else CP_RX = s;
            /* Install the protocol endpoint before RX_READY: data can arrive as soon as the
               Bluetooth stack is armed, and must not race into an unconnected worker. */
            unsigned char ok = uIoctl((unsigned char)ch, UIPC_REQ_RX_READY, NULL);
            lg("UIPC_Ioctl(ch=%d, RX_READY) -> %d", ch, ok);
            lg("bridge: LINKED %s slot %d -> %s", kind == 1 ? "Android Auto" : "CarPlay iAP2", slot, kind == 1 ? a.sun_path : "/run/iap2bt/{rx,tx}");
            pthread_t t; pthread_create(&t, NULL, kind == 1 ? tx_thread : cp_tx_thread, (void *)(uintptr_t)gen); pthread_detach(t);
        }
    }
    return NULL;
}

/* (Re)create the control FIFO: a non-FIFO in its place is removed; the FIFO is opened O_RDWR (never sees EOF) and its
   inode is remembered, so the command thread can tell when someone deleted or replaced it (e.g. /run/ndg_aa wiped by
   a module reset) and re-create it instead of reading a dead, unlinked FIFO for the rest of vbtd's life. */
static int cmd_fifo_open(const char *path, ino_t *ino) {
    struct stat st;
    mkdir(DIR_, 0700);
    if (lstat(path, &st) == 0 && !S_ISFIFO(st.st_mode)) unlink(path);
    if (mkfifo(path, 0600) != 0 && errno != EEXIST) lg("cmd: mkfifo %s failed: %s", path, strerror(errno));
    int fd = open(path, O_RDWR | O_CLOEXEC);
    if (fd >= 0 && fstat(fd, &st) == 0) { *ino = st.st_ino; return fd; }
    *ino = 0; return fd;
}

static void cmd_line(char *line) {
    lg("cmd: %s", line);
    if (!VALID && strcmp(line, "status")) { lg("refused: landmarks not validated"); return; }
    if (!strcmp(line, "status")) { lg("status: base=%#lx armed=%d hook=%p bridge sock=%d conn=%d ch=%d protocol=%s rx=%lu tx=%lu", (unsigned long)BASE, ARMED, (void *)(HOOK_SLOT ? *HOOK_SLOT : 0), SOCK, CONN, CH, ACTIVE_KIND == 1 ? "AA" : ACTIVE_KIND == 2 ? "CarPlay" : "none", RXB, TXB); if (VALID) { resolve_and_find(1); find_projection_slot(1); } }
    else if (!strncmp(line, "arm", 3)) arm(line[3] == ' ' ? line + 4 : NULL);
    else if (!strcmp(line, "disarm")) disarm();
    else lg("unknown command");
}

static void *cmd_thread(void *u) {
    (void)u; char path[] = DIR_ "/vbtd_cmd"; ino_t ino = 0;
    char buf[512]; size_t have = 0;
    int fd = cmd_fifo_open(path, &ino);
    if (fd < 0) lg("cmd: open %s failed: %s (retrying)", path, strerror(errno));
    lg("worker: ready; commands -> %s", path);
    for (;;) {
        struct pollfd p = { fd, POLLIN, 0 };
        if (poll(&p, 1, 2000) > 0) {
            ssize_t r = read(fd, buf + have, sizeof buf - 1 - have);
            if (r <= 0) continue;
            buf[have + r] = 0;
            char *s = buf, *nl;
            while ((nl = strchr(s, '\n')) != NULL) {
                *nl = 0;
                s[strcspn(s, "\r\n")] = 0;
                if (s[0]) cmd_line(s);
                s = nl + 1;
            }
            have = strlen(s);
            memmove(buf, s, have + 1);
            if (have >= sizeof buf - 1) { have = 0; lg("cmd: over-long line dropped"); }
            continue;
        }
        /* idle (or poll error): check that the FIFO we hold is still the one at the path */
        struct stat st;
        if (fd >= 0 && stat(path, &st) == 0 && S_ISFIFO(st.st_mode) && st.st_ino == ino) continue;
        if (fd >= 0) close(fd);
        fd = cmd_fifo_open(path, &ino);
        if (access(DIR_ "/vbtd.log", F_OK) != 0) {       /* the log went with the directory: reopen it */
            FILE *nf = fopen(DIR_ "/vbtd.log", "a");
            if (nf) { pthread_mutex_lock(&LK); FILE *old = LOG; LOG = nf; pthread_mutex_unlock(&LK); if (old) fclose(old); }
        }
        have = 0;
        lg("cmd: control FIFO %s was missing -> re-created (%s)", path, fd >= 0 ? "ready" : strerror(errno));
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
    { char cmd[] = DIR_ "/vbtd_cmd"; mkfifo(cmd, 0600); }   /* before the "landmarks" line: bridge-ensure.sh writes as soon as it sees it */
    lg("landmarks %s", VALID ? "VALIDATED (not armed yet)" : "FAILED -> only 'status'");
    pthread_t t; pthread_create(&t, NULL, cmd_thread, NULL); pthread_detach(t);
    pthread_create(&t, NULL, poll_thread, NULL); pthread_detach(t);
}
