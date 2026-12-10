/* ndg_wrec.so — true video recording of the head-unit display, loaded INTO weston by ndg_inject. RAM-only.
 *
 * What it does (the same thing weston's own built-in recorder does, minus the in-compositor RLE encoder):
 *   - finds the compositor through weston's own static `segv_compositor` (resolved from /usr/bin/weston .symtab),
 *   - validates every struct offset it uses against the build (offsets from the binaries' own DWARF, 260128 build),
 *   - adds a wl_listener to output->frame_signal. The IAS gl-renderer emits it inside gl_renderer_repaint_output
 *     AFTER the scene is drawn and BEFORE eglSwapBuffers, so renderer->read_pixels() reads the finished frame,
 *   - bumps output->disable_planes while recording (exactly like weston's recorder/screenshooter): every view, incl. a
 *     client-flipped fullscreen GPU buffer (Android Auto / camera if they ever qualify), is GL-composited -> visible
 *     to read_pixels,
 *   - copies frames at a capped rate (default 10 fps) into one of 3 buffers; a writer thread sends a constant-rate raw
 *     stream (latest frame each tick, top-down rows) into a FIFO read by an out-of-process gst-launch-1.0 encoder.
 *
 * Thread safety: weston is single-threaded. EVERY mutation of weston state (listener add/remove, disable_planes,
 * repaint scheduling) runs on weston's main thread, inside a wl_event_loop fd callback (eventfd) registered from the
 * constructor (which itself runs on the main thread: ndg_inject hijacks it while parked in epoll_wait). Our worker
 * thread only posts requests and waits for an ack (cancellable: a request that times out is withdrawn, never run late).
 *
 * Control: FIFO /run/ndg_wrec/cmd (one command per line); log /run/ndg_wrec/wrec.log; info /run/ndg_wrec/info;
 * status (1 line, every second) /run/ndg_wrec/status.
 *   probe                 validate + write info: W H FMT(bgrx|rgbx) OUTPUT name
 *   start <fifo> [fps]    open <fifo> (a reader must exist), start capturing (fps 1..30, default 10)
 *   stop                  remove the listener (main thread), restore disable_planes, close the FIFO (= EOS for gst)
 *   fps N                 change the rate while recording
 *   status                one-line status into the log
 * Unload safety: we never dlclose. The listener is only ever linked while recording; 'stop', a writer error
 * (encoder died: EPIPE), and output destruction all unlink it on the main thread.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <link.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

#define DIR_ "/run/ndg_wrec"

/* ---- offsets: weston 1.10.0 IAS fork ("1.10.0-r21_9"), read from the DWARF of the car's own 260128 binaries ---- */
#define C_WL_DISPLAY     16    /* weston_compositor.wl_display */
#define C_OUTPUT_LIST   488    /* weston_compositor.output_list (wl_list) */
#define C_CAPS          776    /* weston_compositor.capabilities */
#define C_RENDERER      784    /* weston_compositor.renderer */
#define C_READ_FORMAT   792    /* weston_compositor.read_format */
#define C_SIZE          936
#define O_NAME            8    /* weston_output.name */
#define O_LINK           24    /* weston_output.link */
#define O_COMPOSITOR     64
#define O_X             224
#define O_WIDTH         232
#define O_HEIGHT        236
#define O_FRAME_SIGNAL  512
#define O_DESTROY_SIGNAL 528
#define O_DISABLE_PLANES 568
#define O_TRANSFORM     620
#define O_CURRENT_MODE  648
#define O_REPAINT       688    /* weston_output.repaint (backend fn) */
#define O_ASSIGN_PLANES 704
#define O_PLUGIN        792    /* weston_output.plugin (IAS) */
#define O_SIZE          800
#define IAS_O_NAME      800    /* ias_output.name (ias_output embeds weston_output at 0) */
#define IAS_O_PLUGIN   1064    /* ias_output.plugin: non-NULL = IAS layout plugin draws this output (sprites possible) */
#define M_WIDTH           4    /* weston_mode.width */
#define M_HEIGHT          8
#define R_READ_PIXELS     0    /* weston_renderer.read_pixels */
#define CAP_YFLIP      0x0002
#define PIXMAN_a8r8g8b8 0x20028888u
#define PIXMAN_a8b8g8r8 0x20038888u
#define PIXMAN_x8r8g8b8 0x20020888u   /* pixman renderer (VM) - same byte order as a8r8g8b8: B,G,R,X */
#define PIXMAN_x8b8g8r8 0x20030888u
#define IS_BGRX(f) ((f) == PIXMAN_a8r8g8b8 || (f) == PIXMAN_x8r8g8b8)

struct wl_list { struct wl_list *prev, *next; };
struct wl_listener { struct wl_list link; void (*notify)(struct wl_listener *, void *); };
typedef int (*read_pixels_fn)(void *output, uint32_t fmt, void *px, uint32_t x, uint32_t y, uint32_t w, uint32_t h);
typedef void *(*get_loop_fn)(void *display);
typedef void *(*add_fd_fn)(void *loop, int fd, uint32_t mask, int (*cb)(int, uint32_t, void *), void *data);
typedef void (*out_fn)(void *output);

static FILE *LOG;
static void lg(const char *fmt, ...) {
    if (!LOG) return;
    struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
    struct tm tm; localtime_r(&ts.tv_sec, &tm);
    fprintf(LOG, "[%02d:%02d:%02d.%03ld] ", tm.tm_hour, tm.tm_min, tm.tm_sec, ts.tv_nsec / 1000000);
    va_list ap; va_start(ap, fmt); vfprintf(LOG, fmt, ap); va_end(ap);
    fputc('\n', LOG); fflush(LOG);
}
static uint64_t now_us(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint64_t)t.tv_sec * 1000000u + t.tv_nsec / 1000; }

/* ---------- fault-free memory reads ---------- */
static int sread(uintptr_t a, void *out, size_t n) {
    struct iovec l = { out, n }, r = { (void *)a, n };
    return process_vm_readv(getpid(), &l, 1, &r, 1, 0) == (ssize_t)n ? 0 : -1;
}
static int rq(uintptr_t a, uintptr_t *v) { return sread(a, v, 8); }
static int ri(uintptr_t a, int32_t *v) { return sread(a, v, 4); }
static int rstr(uintptr_t a, char *out, size_t n) {   /* printable NUL-terminated string, else -1 */
    if (!a || sread(a, out, 1)) return -1;
    size_t i = 0;
    for (; i < n - 1; i++) {
        if (sread(a + i, out + i, 1)) return -1;
        if (!out[i]) return i > 0 ? 0 : -1;
        if (out[i] < 0x20 || out[i] > 0x7e) return -1;
    }
    out[n - 1] = 0; return -1;
}

/* ---------- ELF .symtab lookup (weston + its modules ship with symtab+DWARF) ---------- */
static uint64_t symtab_value(const char *path, const char *want, int *is_exec) {
    int fd = open(path, O_RDONLY); if (fd < 0) return 0;
    struct stat st; if (fstat(fd, &st) < 0) { close(fd); return 0; }
    uint8_t *m = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0); close(fd);
    if (m == MAP_FAILED) return 0;
    uint64_t res = 0; Elf64_Ehdr *eh = (Elf64_Ehdr *)m;
    if (memcmp(eh->e_ident, ELFMAG, SELFMAG) == 0 && eh->e_shoff + (uint64_t)eh->e_shnum * sizeof(Elf64_Shdr) <= (uint64_t)st.st_size) {
        if (is_exec) *is_exec = eh->e_type == ET_EXEC;
        Elf64_Shdr *sh = (Elf64_Shdr *)(m + eh->e_shoff);
        for (int i = 0; i < eh->e_shnum && !res; i++) {
            if (sh[i].sh_type != SHT_SYMTAB && sh[i].sh_type != SHT_DYNSYM) continue;
            Elf64_Sym *sy = (Elf64_Sym *)(m + sh[i].sh_offset);
            const char *str = (const char *)(m + sh[sh[i].sh_link].sh_offset);
            size_t n = sh[i].sh_size / sizeof(Elf64_Sym);
            for (size_t j = 0; j < n; j++)
                if (sy[j].st_value && strcmp(str + sy[j].st_name, want) == 0) { res = sy[j].st_value; break; }
        }
    }
    munmap(m, st.st_size); return res;
}
static uintptr_t GLR_BASE, IAS_BASE; static char GLR_PATH[256]; static const char *RENDERER;
static int phdr_cb(struct dl_phdr_info *i, size_t sz, void *d) {
    (void)sz; (void)d;
    if (i->dlpi_name && strstr(i->dlpi_name, "/gl-renderer.so")) { GLR_BASE = i->dlpi_addr; snprintf(GLR_PATH, sizeof GLR_PATH, "%s", i->dlpi_name); }
    if (i->dlpi_name && strstr(i->dlpi_name, "/ias-backend.so")) IAS_BASE = i->dlpi_addr;
    return 0;
}

/* ---------- resolved state ---------- */
static uintptr_t COMP, OUT;               /* weston_compositor*, weston_output* (validated) */
static read_pixels_fn READ_PIXELS;
static uint32_t FMT; static int YFLIP; static int W, H; static char OUTNAME[64];
static out_fn SCHED_REPAINT, OUT_DAMAGE;
static get_loop_fn GET_LOOP; static add_fd_fn ADD_FD;
static int EVFD = -1; static int OK_BASE;

/* validate everything; returns 0 and fills COMP/OUT/W/H/FMT... or -1 (logs why). Pure reads. */
static int validate(int verbose) {
    char exe[256] = ""; ssize_t el = readlink("/proc/self/exe", exe, sizeof exe - 1); if (el > 0) exe[el] = 0;
    if (!strstr(exe, "/weston")) { lg("REFUSE: exe=%s is not weston", exe); return -1; }
    int is_exec = 0;
    uint64_t segv = symtab_value("/proc/self/exe", "segv_compositor", &is_exec);
    if (!segv || !is_exec) { lg("REFUSE: segv_compositor not in weston .symtab (sym=%#lx exec=%d)", (unsigned long)segv, is_exec); return -1; }
    uintptr_t comp; if (rq(segv, &comp) || !comp) { lg("REFUSE: segv_compositor unreadable/NULL"); return -1; }
    uint8_t probe[C_SIZE]; if (sread(comp, probe, sizeof probe)) { lg("REFUSE: compositor %#lx unreadable", (unsigned long)comp); return -1; }
    uintptr_t disp, rend; uint32_t fmt, caps;
    rq(comp + C_WL_DISPLAY, &disp); rq(comp + C_RENDERER, &rend);
    sread(comp + C_READ_FORMAT, &fmt, 4); sread(comp + C_CAPS, &caps, 4);
    dl_iterate_phdr(phdr_cb, NULL);
    /* the car: ias-backend + gl-renderer.so; the VM: headless-backend + --use-pixman (pixman renderer is built into weston) */
    uint64_t rp_gl = GLR_BASE ? symtab_value(GLR_PATH, "gl_renderer_read_pixels", NULL) : 0;
    uint64_t rp_px = symtab_value("/proc/self/exe", "pixman_renderer_read_pixels", NULL);
    uintptr_t rp = 0; if (rend) rq(rend + R_READ_PIXELS, &rp);
    RENDERER = (GLR_BASE && rp_gl && rp == GLR_BASE + rp_gl) ? "gl" : (rp_px && rp == rp_px) ? "pixman" : NULL;
    if (verbose) lg("compositor=%#lx wl_display=%#lx renderer=%#lx read_pixels=%#lx (gl-renderer %s base %#lx sym %#lx; pixman sym %#lx) -> %s; read_format=%#x caps=%#x",
                    (unsigned long)comp, (unsigned long)disp, (unsigned long)rend, (unsigned long)rp, GLR_PATH[0] ? GLR_PATH : "-", (unsigned long)GLR_BASE,
                    (unsigned long)rp_gl, (unsigned long)rp_px, RENDERER ? RENDERER : "UNKNOWN", fmt, caps);
    if (!disp || !rend || !RENDERER) { lg("REFUSE: renderer->read_pixels is neither gl_renderer_read_pixels nor pixman_renderer_read_pixels (layout/build mismatch)"); return -1; }
    if (fmt != PIXMAN_a8r8g8b8 && fmt != PIXMAN_a8b8g8r8 && fmt != PIXMAN_x8r8g8b8 && fmt != PIXMAN_x8b8g8r8) { lg("REFUSE: read_format %#x unsupported", fmt); return -1; }
    /* outputs */
    uintptr_t head = comp + C_OUTPUT_LIST, l, chosen = 0; int n = 0;
    if (rq(head + 8, &l)) return -1;
    const char *want = getenv("WREC_OUTPUT");
    while (l != head && n < 8) {
        uintptr_t o = l - O_LINK, oc = 0, prev = 0, mode = 0, fsn = 0, fsp = 0; char nm[64] = "", inm[64] = ""; int32_t w = 0, h = 0, mw = 0, mh = 0, tr = -1, dp = -1;
        uintptr_t iplug = 0, wplug = 0;
        if (sread(o, probe, O_SIZE) || rq(o + O_COMPOSITOR, &oc) || rq(l, &prev)) { lg("REFUSE: output %#lx unreadable", (unsigned long)o); return -1; }
        int name_ok = 0;   /* NULL name is legal (headless backend in the VM); a non-NULL one must be a printable string */
        if (!rq(o + O_NAME, &mode)) name_ok = mode == 0 ? (snprintf(nm, sizeof nm, "(unnamed)"), 1) : rstr(mode, nm, sizeof nm) == 0;
        mode = 0;
        ri(o + O_WIDTH, &w); ri(o + O_HEIGHT, &h); ri(o + O_TRANSFORM, &tr); ri(o + O_DISABLE_PLANES, &dp);
        rq(o + O_CURRENT_MODE, &mode); if (mode) { ri(mode + M_WIDTH, &mw); ri(mode + M_HEIGHT, &mh); }
        rq(o + O_FRAME_SIGNAL, &fsp); rq(o + O_FRAME_SIGNAL + 8, &fsn);
        if (IAS_BASE) { uintptr_t p = 0; if (!rq(o + IAS_O_NAME, &p)) rstr(p, inm, sizeof inm); rq(o + IAS_O_PLUGIN, &iplug); }
        rq(o + O_PLUGIN, &wplug);
        uintptr_t fs_ok = 0, a = 0, b = 0;   /* list sanity: head->next->prev == head, head->prev->next == head */
        if (fsn && fsp && !rq(fsn, &a) && !rq(fsp + 8, &b)) fs_ok = (a == o + O_FRAME_SIGNAL && b == o + O_FRAME_SIGNAL);
        if (verbose) lg("output #%d %#lx name='%s' ias_name='%s' %dx%d mode %dx%d transform=%d disable_planes=%d frame_signal_ok=%d compositor_backref=%d ias_plugin=%#lx weston_plugin=%#lx",
                        n, (unsigned long)o, nm, inm, w, h, mw, mh, tr, dp, (int)fs_ok, oc == comp, (unsigned long)iplug, (unsigned long)wplug);
        int good = oc == comp && name_ok && w > 0 && h > 0 && w <= 4096 && h <= 4096 && mw == w && mh == h && tr == 0 && fs_ok && dp >= 0 && dp < 16;
        if (good && !chosen && (!want || !strcmp(want, nm))) { chosen = o; W = w; H = h; snprintf(OUTNAME, sizeof OUTNAME, "%s", nm); }
        if (rq(l + 8, &l)) return -1;
        n++;
    }
    if (!chosen) { lg("REFUSE: no output passed validation (%d seen)", n); return -1; }
    COMP = comp; OUT = chosen; READ_PIXELS = (read_pixels_fn)rp; FMT = fmt; YFLIP = !!(caps & CAP_YFLIP);
    return 0;
}

/* ---------- capture state ---------- */
#define NSLOT 3
static uint8_t *SLOT[NSLOT]; static uint8_t *OUTBUF; static size_t FB;
static int LATEST = -1, READING = -1;                 /* guarded by BUF_LK */
static uint64_t SLOT_SEQ[NSLOT];
static pthread_mutex_t BUF_LK = PTHREAD_MUTEX_INITIALIZER;
static volatile int FPS = 10;
static volatile int REC;                              /* main thread: listener linked */
static struct wl_listener FRAME_L, DESTROY_L;
static uint64_t LAST_CAP_US, CAP_SEQ;
static volatile uint64_t N_CAP, N_READFAIL, RP_US_SUM, RP_US_MAX, N_WRITTEN, N_DUP, N_LATE, N_FRAMES_SEEN;
static uint64_t REC_T0;
static int FIFO_FD = -1; static pthread_t WRITER; static volatile int WRITER_QUIT, WRITER_FAILED, WRITER_ON;

static void list_insert_tail(struct wl_list *head, struct wl_list *elm) {   /* == wl_signal_add */
    struct wl_list *after = head->prev;
    elm->prev = after; elm->next = after->next; after->next->prev = elm; after->next = elm;
}
static void list_remove(struct wl_list *elm) {
    elm->prev->next = elm->next; elm->next->prev = elm->prev; elm->prev = elm->next = NULL;
}

/* main thread, inside gl_renderer_repaint_output (GL context current, frame drawn, not yet swapped) */
static void on_frame(struct wl_listener *l, void *data) {
    (void)l;
    N_FRAMES_SEEN++;
    if (!REC || (uintptr_t)data != OUT) return;
    uint64_t t = now_us(), iv = 1000000u / (unsigned)(FPS > 0 ? FPS : 1);
    if (LAST_CAP_US && t - LAST_CAP_US < iv - iv / 8) return;          /* rate cap (small slack vs 60 Hz aliasing) */
    pthread_mutex_lock(&BUF_LK);
    int s = 0; while (s == LATEST || s == READING) s++;
    pthread_mutex_unlock(&BUF_LK);
    uint64_t a = now_us();
    int r = READ_PIXELS((void *)OUT, FMT, SLOT[s], 0, 0, (uint32_t)W, (uint32_t)H);
    uint64_t d = now_us() - a;
    if (r != 0) { N_READFAIL++; return; }
    RP_US_SUM += d; if (d > RP_US_MAX) RP_US_MAX = d;
    LAST_CAP_US = t; N_CAP++;
    pthread_mutex_lock(&BUF_LK); LATEST = s; SLOT_SEQ[s] = ++CAP_SEQ; pthread_mutex_unlock(&BUF_LK);
}
static void main_stop(void);
static void on_output_destroy(struct wl_listener *l, void *data) { (void)l; (void)data; lg("output destroyed -> stopping"); main_stop(); }

static void main_start(void) {          /* main thread */
    if (REC) return;
    if (validate(0) != 0) { lg("main_start: revalidation FAILED -> not starting"); return; }
    FRAME_L.notify = on_frame; DESTROY_L.notify = on_output_destroy;
    list_insert_tail((struct wl_list *)(OUT + O_FRAME_SIGNAL), &FRAME_L.link);
    list_insert_tail((struct wl_list *)(OUT + O_DESTROY_SIGNAL), &DESTROY_L.link);
    (*(int32_t *)(OUT + O_DISABLE_PLANES))++;
    LAST_CAP_US = 0; REC = 1;
    if (OUT_DAMAGE) OUT_DAMAGE((void *)OUT);
    if (SCHED_REPAINT) SCHED_REPAINT((void *)OUT);
    lg("main: listener linked on output %s, disable_planes=%d", OUTNAME, *(int32_t *)(OUT + O_DISABLE_PLANES));
}
static void main_stop(void) {           /* main thread */
    if (!REC) return;
    REC = 0;
    list_remove(&FRAME_L.link); list_remove(&DESTROY_L.link);
    int32_t *dp = (int32_t *)(OUT + O_DISABLE_PLANES); if (*dp > 0) (*dp)--;
    if (OUT_DAMAGE) OUT_DAMAGE((void *)OUT);
    if (SCHED_REPAINT) SCHED_REPAINT((void *)OUT);
    lg("main: listener unlinked, disable_planes=%d", *dp);
}

/* ---------- worker -> main-thread requests (cancellable) ---------- */
enum { REQ_NONE, REQ_START, REQ_STOP };
static pthread_mutex_t REQ_LK = PTHREAD_MUTEX_INITIALIZER; static pthread_cond_t REQ_CV = PTHREAD_COND_INITIALIZER;
static int REQ, REQ_DONE;
static int on_evfd(int fd, uint32_t mask, void *data) {
    (void)mask; (void)data; uint64_t v; ssize_t rr = read(fd, &v, 8); (void)rr;
    pthread_mutex_lock(&REQ_LK);
    int r = REQ; REQ = REQ_NONE;
    if (r == REQ_START) main_start(); else if (r == REQ_STOP) main_stop();
    if (r != REQ_NONE) { REQ_DONE = 1; pthread_cond_broadcast(&REQ_CV); }
    pthread_mutex_unlock(&REQ_LK);
    return 0;
}
static int post_main(int r) {           /* worker thread; 0 = ran on the main thread, -1 = withdrawn (never runs late) */
    pthread_mutex_lock(&REQ_LK);
    REQ = r; REQ_DONE = 0;
    uint64_t one = 1; ssize_t wr = write(EVFD, &one, 8); (void)wr;
    struct timespec dl; clock_gettime(CLOCK_REALTIME, &dl); dl.tv_sec += 3;
    while (!REQ_DONE) if (pthread_cond_timedwait(&REQ_CV, &REQ_LK, &dl) == ETIMEDOUT) break;
    int ok = REQ_DONE; if (!ok) REQ = REQ_NONE;
    pthread_mutex_unlock(&REQ_LK);
    return ok ? 0 : -1;
}

/* ---------- writer thread: constant-rate raw stream into the FIFO ---------- */
static int write_all(int fd, const uint8_t *p, size_t n) {
    while (n) {
        if (WRITER_QUIT) return -1;
        ssize_t w = write(fd, p, n);
        if (w > 0) { p += w; n -= (size_t)w; continue; }
        if (w < 0 && errno == EAGAIN) { struct pollfd pf = { fd, POLLOUT, 0 }; poll(&pf, 1, 200); continue; }
        if (w < 0 && errno == EINTR) continue;
        return -1;
    }
    return 0;
}
static void *writer(void *u) {
    (void)u;
    sigset_t ss; sigemptyset(&ss); sigaddset(&ss, SIGPIPE); pthread_sigmask(SIG_BLOCK, &ss, NULL);   /* EPIPE, never kill weston */
    size_t stride = (size_t)W * 4;
    uint64_t next = now_us(), last_seq = 0, last_status = 0;
    while (!WRITER_QUIT) {
        uint64_t t = now_us();
        if (t < next) { usleep((useconds_t)(next - t)); continue; }
        uint64_t iv = 1000000u / (unsigned)(FPS > 0 ? FPS : 1);
        next += iv;
        if (now_us() > next + iv) { uint64_t behind = (now_us() - next) / iv; N_LATE += behind; next += behind * iv; }
        pthread_mutex_lock(&BUF_LK);
        int s = LATEST; uint64_t seq = s >= 0 ? SLOT_SEQ[s] : 0; READING = s;
        pthread_mutex_unlock(&BUF_LK);
        if (s >= 0) {
            if (YFLIP) for (int y = 0; y < H; y++) memcpy(OUTBUF + (size_t)y * stride, SLOT[s] + (size_t)(H - 1 - y) * stride, stride);
            else memcpy(OUTBUF, SLOT[s], FB);
        }
        pthread_mutex_lock(&BUF_LK); READING = -1; pthread_mutex_unlock(&BUF_LK);
        if (s < 0) continue;                                     /* nothing captured yet */
        if (seq == last_seq) N_DUP++;                            /* screen unchanged since last tick: repeat frame */
        last_seq = seq;
        if (write_all(FIFO_FD, OUTBUF, FB) != 0) {
            if (!WRITER_QUIT) {
                struct timespec z = { 0, 0 }; sigtimedwait(&ss, NULL, &z);
                lg("writer: FIFO write failed (%s) - encoder gone? stopping", strerror(errno)); WRITER_FAILED = 1;
            }
            break;
        }
        N_WRITTEN++;
        if (now_us() - last_status > 1000000) {
            last_status = now_us();
            FILE *f = fopen(DIR_ "/status.tmp", "w");
            if (f) {
                double secs = (now_us() - REC_T0) / 1e6;
                fprintf(f, "on: %.0fs %dx%d@%d written=%lu captured=%lu dup=%lu late=%lu readfail=%lu read_pixels avg=%.1fms max=%.1fms repaints=%lu\n",
                        secs, W, H, FPS, (unsigned long)N_WRITTEN, (unsigned long)N_CAP, (unsigned long)N_DUP, (unsigned long)N_LATE,
                        (unsigned long)N_READFAIL, N_CAP ? RP_US_SUM / 1000.0 / N_CAP : 0.0, RP_US_MAX / 1000.0, (unsigned long)N_FRAMES_SEEN);
                fclose(f); rename(DIR_ "/status.tmp", DIR_ "/status");
            }
        }
    }
    WRITER_ON = 0;
    return NULL;
}

static void put_status(const char *s) { FILE *f = fopen(DIR_ "/status", "w"); if (f) { fprintf(f, "%s\n", s); fclose(f); } }
static void free_bufs(void) {
    for (int i = 0; i < NSLOT; i++) if (SLOT[i]) { munmap(SLOT[i], FB); SLOT[i] = NULL; }
    if (OUTBUF) { munmap(OUTBUF, FB); OUTBUF = NULL; }
    LATEST = READING = -1;
}
static int BUFS_PINNED;   /* set if the main thread never acked a stop: the listener may still read the buffers */

static void cmd_stop(const char *why) {
    if (!WRITER_ON && FIFO_FD < 0 && !REC) { lg("stop: not recording"); return; }
    int r = post_main(REQ_STOP);
    if (r != 0 && REC) { lg("stop: MAIN THREAD DID NOT ACK - leaving buffers allocated (listener may still be linked)"); BUFS_PINNED = 1; }
    WRITER_QUIT = 1; if (WRITER_ON || WRITER) { pthread_join(WRITER, NULL); WRITER = 0; }
    if (FIFO_FD >= 0) { close(FIFO_FD); FIFO_FD = -1; }
    double secs = (now_us() - REC_T0) / 1e6;
    char st[320];
    snprintf(st, sizeof st, "off: %s; %.0fs, %lu frames written (%lu captured, avg read_pixels %.1f ms, max %.1f ms)", why, secs,
             (unsigned long)N_WRITTEN, (unsigned long)N_CAP, N_CAP ? RP_US_SUM / 1000.0 / N_CAP : 0.0, RP_US_MAX / 1000.0);
    lg("%s", st); put_status(st);
    if (!REC && !BUFS_PINNED) free_bufs();
}
static void cmd_start(char *args) {
    char path[200] = ""; int fps = 10;
    if (sscanf(args, "%199s %d", path, &fps) < 1 || path[0] != '/') { lg("start: usage start /path/fifo [fps]"); return; }
    if (REC || WRITER_ON || FIFO_FD >= 0) { lg("start: REFUSED - already recording"); return; }
    if (BUFS_PINNED) { lg("start: REFUSED - an earlier stop was not acked by weston's main thread"); return; }
    if (fps < 1) fps = 1;
    if (fps > 30) fps = 30;
    if (validate(1) != 0) { put_status("error: validation failed (see wrec.log)"); return; }
    struct stat st; if (stat(path, &st) || !S_ISFIFO(st.st_mode)) { lg("start: %s is not a FIFO", path); put_status("error: no FIFO"); return; }
    int fd = -1;
    for (int i = 0; i < 50 && fd < 0; i++) { fd = open(path, O_WRONLY | O_NONBLOCK | O_CLOEXEC); if (fd < 0) usleep(100000); }
    if (fd < 0) { lg("start: no reader on %s (%s)", path, strerror(errno)); put_status("error: encoder not reading"); return; }
    FB = (size_t)W * H * 4;
    for (int i = 0; i < NSLOT; i++) { SLOT[i] = mmap(NULL, FB, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); if (SLOT[i] == MAP_FAILED) SLOT[i] = NULL; }
    OUTBUF = mmap(NULL, FB, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0); if (OUTBUF == MAP_FAILED) OUTBUF = NULL;
    if (!SLOT[0] || !SLOT[1] || !SLOT[2] || !OUTBUF) { lg("start: out of memory"); free_bufs(); close(fd); return; }
    FPS = fps; N_CAP = N_READFAIL = RP_US_SUM = RP_US_MAX = N_WRITTEN = N_DUP = N_LATE = N_FRAMES_SEEN = 0; CAP_SEQ = 0;
    FIFO_FD = fd; WRITER_QUIT = 0; WRITER_FAILED = 0; REC_T0 = now_us();
    if (post_main(REQ_START) != 0 || !REC) { lg("start: main thread did not start capture"); close(fd); FIFO_FD = -1; if (!REC) free_bufs(); put_status("error: weston main thread did not start capture"); return; }
    WRITER_ON = 1;
    if (pthread_create(&WRITER, NULL, writer, NULL) != 0) { WRITER_ON = 0; WRITER = 0; cmd_stop("writer thread failed"); return; }
    lg("start: recording %s %dx%d fmt=%s yflip=%d @%d fps -> %s", OUTNAME, W, H, IS_BGRX(FMT) ? "bgrx" : "rgbx", YFLIP, FPS, path);
    put_status("on: starting");
}
static void cmd_probe(void) {
    if (validate(1) != 0) { put_status("error: validation failed (see wrec.log)"); return; }
    FILE *f = fopen(DIR_ "/info.tmp", "w");
    if (f) { fprintf(f, "W=%d\nH=%d\nFMT=%s\nOUTPUT=%s\nYFLIP=%d\nRENDERER=%s\n", W, H, IS_BGRX(FMT) ? "bgrx" : "rgbx", OUTNAME, YFLIP, RENDERER); fclose(f); rename(DIR_ "/info.tmp", DIR_ "/info"); }
    lg("probe OK: %s %dx%d", OUTNAME, W, H);
}

static void *worker(void *u) {
    (void)u;
    char cmdpath[] = DIR_ "/cmd";
    unlink(cmdpath); mkfifo(cmdpath, 0600);
    int fd = open(cmdpath, O_RDWR | O_CLOEXEC);   /* RDWR: never sees EOF */
    if (fd < 0) { lg("worker: cannot open %s: %s", cmdpath, strerror(errno)); return NULL; }
    char buf[1024]; size_t have = 0;
    lg("worker: ready; commands -> %s", cmdpath);
    for (;;) {
        struct pollfd pf = { fd, POLLIN, 0 };
        int pr = poll(&pf, 1, 1000);
        if (WRITER_FAILED && (REC || FIFO_FD >= 0)) { WRITER_FAILED = 0; cmd_stop("encoder stopped reading"); }
        if (pr <= 0) continue;
        ssize_t n = read(fd, buf + have, sizeof buf - 1 - have); if (n <= 0) continue;
        have += (size_t)n; buf[have] = 0;
        char *nl;
        while ((nl = strchr(buf, '\n'))) {
            *nl = 0; char line[512]; snprintf(line, sizeof line, "%s", buf);
            memmove(buf, nl + 1, have - (size_t)(nl + 1 - buf)); have -= (size_t)(nl + 1 - buf); buf[have] = 0;
            line[strcspn(line, "\r")] = 0; if (!line[0]) continue;
            lg("cmd: %s", line);
            if (!OK_BASE) { lg("refused: helper not armed (see above)"); continue; }
            if (!strcmp(line, "probe")) cmd_probe();
            else if (!strncmp(line, "start ", 6)) cmd_start(line + 6);
            else if (!strcmp(line, "stop")) cmd_stop("stopped");
            else if (!strncmp(line, "fps ", 4)) { int f = atoi(line + 4); if (f >= 1 && f <= 30) { FPS = f; lg("fps=%d", f); } }
            else if (!strcmp(line, "status")) lg("status: rec=%d writer=%d written=%lu captured=%lu repaints=%lu", REC, WRITER_ON, (unsigned long)N_WRITTEN, (unsigned long)N_CAP, (unsigned long)N_FRAMES_SEEN);
            else lg("unknown command");
        }
        if (have >= sizeof buf - 1) have = 0;
    }
    return NULL;
}

/* constructor: runs on weston's MAIN thread (ndg_inject hijacks it while it is parked in epoll_wait) */
__attribute__((constructor)) static void ndg_init(void) {
    mkdir(DIR_, 0700);
    LOG = fopen(DIR_ "/wrec.log", "a");
    lg("=== ndg_wrec loaded into pid %d", getpid());
    if (validate(1) != 0) { lg("validation FAILED -> idle (nothing linked into weston)"); return; }
    GET_LOOP = (get_loop_fn)dlsym(RTLD_DEFAULT, "wl_display_get_event_loop");
    ADD_FD = (add_fd_fn)dlsym(RTLD_DEFAULT, "wl_event_loop_add_fd");
    SCHED_REPAINT = (out_fn)dlsym(RTLD_DEFAULT, "weston_output_schedule_repaint");
    OUT_DAMAGE = (out_fn)dlsym(RTLD_DEFAULT, "weston_output_damage");
    lg("syms: get_event_loop=%p add_fd=%p schedule_repaint=%p output_damage=%p", GET_LOOP, ADD_FD, SCHED_REPAINT, OUT_DAMAGE);
    if (!GET_LOOP || !ADD_FD || !SCHED_REPAINT) { lg("REFUSE: libwayland/weston symbols missing"); return; }
    uintptr_t disp = 0; rq(COMP + C_WL_DISPLAY, &disp);
    void *loop = GET_LOOP((void *)disp);
    EVFD = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (!loop || EVFD < 0 || !ADD_FD(loop, EVFD, 0x01 /*WL_EVENT_READABLE*/, on_evfd, NULL)) { lg("REFUSE: cannot hook weston's event loop"); return; }
    OK_BASE = 1;
    lg("armed: output %s %dx%d renderer=%s backend=%s read_format=%#x yflip=%d (nothing linked until 'start')", OUTNAME, W, H, RENDERER, IAS_BASE ? "ias" : "other", FMT, YFLIP);
    pthread_t t; pthread_create(&t, NULL, worker, NULL); pthread_detach(t);
}
