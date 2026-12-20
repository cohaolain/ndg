/* ndg_sysmon: head-unit load / I/O / stall sampler (module syslog, SYSMON=1). READ-ONLY: it only reads /proc and writes
 * its own log file (in RAM; _sysmon.sh copies it to the stick). No sockets, no ioctl, no exec.
 *
 * Why: on-car 2026-12-20 N Sound underran ~590 times (it fell 70 s behind real time), the hub scrolled badly and the
 * CAN decoder / CANService / D-Bus listener all slowed down together, but nothing said WHO held the CPU or the stick.
 *
 *   ndg_sysmon OUT [TICK_MS=1000] [SUM_S=10]
 *
 * Every tick: /proc/stat (CPU split, procs_running / procs_blocked), /proc/meminfo (MemAvailable, Dirty, Writeback),
 * /proc/diskstats (each whole sdX disk = the USB stick: busy %, KB written, requests in flight) and how LATE this process
 * woke up against its absolute deadline (a normal-priority process's view of a stall).
 * Every SUM_S: one "sum" line + "top" = the processes that used the most CPU in that window (comm; for shell / awk
 * processes the script name, a path inside our own build, nothing else from the command line).
 * HOT (a tick woke >= 400 ms late, >= 2 tasks in D state, or iowait >= 40 %): a "HOT" line with that tick's numbers and
 * every task (thread) in D state with its kernel wait channel (what it is blocked on: e.g. a FAT / USB writeback).
 * At most one HOT per 2 s. The log rotates at 2 MiB (OUT.1).                                                          */
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static const char *g_out; static FILE *g_f; static volatile sig_atomic_t g_stop;
static void on_term(int s){ (void)s; g_stop = 1; }

static double mono(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
static void hms(char *b, size_t n){ time_t t = time(NULL); struct tm tm; localtime_r(&t, &tm); strftime(b, n, "%H:%M:%S", &tm); }

static void out_open(void){ g_f = fopen(g_out, "a"); if (g_f) setvbuf(g_f, NULL, _IOLBF, 0); }
static void out_rotate(void){
  if (!g_f || ftell(g_f) < 2L * 1024 * 1024) return;
  fclose(g_f); char o[512]; snprintf(o, sizeof o, "%s.1", g_out); rename(g_out, o); out_open(); }
#define LOG(...) do { if (g_f){ fprintf(g_f, __VA_ARGS__); } } while (0)

static int slurp(const char *p, char *b, size_t n){
  int fd = open(p, O_RDONLY | O_CLOEXEC); if (fd < 0) return -1;
  ssize_t r = read(fd, b, n - 1); close(fd); if (r < 0) return -1; b[r] = 0; return (int)r; }

/* ---- system-wide counters ------------------------------------------------------------------------------------------ */
typedef struct { unsigned long long u, n, s, i, w, q, sq, st; } cpu_t;
typedef struct { cpu_t c; long run, blk; long avail_kb, dirty_kb, wb_kb; double la1;
  unsigned long long io_ms, wr_sec; long inflight; int ndisk; char disks[64]; } snap_t;

static void read_snap(snap_t *s){
  static char b[16384]; memset(s, 0, sizeof *s);
  if (slurp("/proc/stat", b, sizeof b) > 0){
    sscanf(b, "cpu %llu %llu %llu %llu %llu %llu %llu %llu", &s->c.u, &s->c.n, &s->c.s, &s->c.i, &s->c.w, &s->c.q, &s->c.sq, &s->c.st);
    char *p = strstr(b, "procs_running "); if (p) s->run = atol(p + 14);
    p = strstr(b, "procs_blocked "); if (p) s->blk = atol(p + 14); }
  if (slurp("/proc/meminfo", b, sizeof b) > 0){
    char *p = strstr(b, "MemAvailable:"); if (p) s->avail_kb = atol(p + 13);
    p = strstr(b, "\nDirty:"); if (p) s->dirty_kb = atol(p + 7);
    p = strstr(b, "\nWriteback:"); if (p) s->wb_kb = atol(p + 11); }
  if (slurp("/proc/loadavg", b, sizeof b) > 0) s->la1 = atof(b);
  if (slurp("/proc/diskstats", b, sizeof b) > 0){
    char *line = b, *nl;
    for (; line && *line; line = nl ? nl + 1 : NULL){
      nl = strchr(line, '\n'); if (nl) *nl = 0;
      unsigned maj, mnr; char name[32]; unsigned long long rd, rdm, rds, rdt, wr, wrm, wrs, wrt, inf, iot, wiot;
      if (sscanf(line, " %u %u %31s %llu %llu %llu %llu %llu %llu %llu %llu %llu %llu %llu", &maj, &mnr, name,
                 &rd, &rdm, &rds, &rdt, &wr, &wrm, &wrs, &wrt, &inf, &iot, &wiot) != 14) continue;
      if (strncmp(name, "sd", 2) || !isalpha((unsigned char)name[2]) || name[3]) continue;   /* whole sdX disks only */
      s->io_ms += iot; s->wr_sec += wrs; s->inflight += (long)inf; s->ndisk++;
      if (strlen(s->disks) + strlen(name) + 2 < sizeof s->disks){ if (s->disks[0]) strcat(s->disks, ","); strcat(s->disks, name); } } } }

static unsigned long long cpu_all(const cpu_t *c){ return c->u + c->n + c->s + c->i + c->w + c->q + c->sq + c->st; }

/* ---- per-process CPU (pid -> last utime+stime), open addressing -------------------------------------------------- */
#define HN 8192
typedef struct { int pid; unsigned long long t; unsigned long long st; } ent_t;   /* st = start time: a reused pid restarts */
static ent_t H[HN];
static ent_t *hget(int pid, int add){
  unsigned h = (unsigned)pid * 2654435761u % HN;
  for (int k = 0; k < HN; k++){ ent_t *e = &H[(h + k) % HN]; if (e->pid == pid) return e; if (!e->pid){ if (!add) return NULL; e->pid = pid; e->t = 0; e->st = 0; return e; } }
  return NULL; }

typedef struct { int pid; unsigned long long d; char name[48]; } top_t;

/* comm, plus for shells / awk the script it runs (argv[1] basename when it looks like a script path) */
static void proc_name(int pid, const char *comm, char *o, size_t n){
  snprintf(o, n, "%s", comm);
  if (strcmp(comm, "sh") && strcmp(comm, "ash") && strcmp(comm, "busybox") && strcmp(comm, "awk") && strcmp(comm, "bash")) return;
  char p[64], b[1024]; snprintf(p, sizeof p, "/proc/%d/cmdline", pid);
  int r = slurp(p, b, sizeof b); if (r <= 0) return;
  for (int i = 0; i < r; i++) if (!b[i]) b[i] = '\n';   /* argv separated by '\n' */
  char *a1 = strchr(b, '\n'); if (!a1) return; a1++;
  if (!strcmp(comm, "busybox")){ char *a2 = strchr(a1, '\n'); if (!a2) return; a1 = a2 + 1; }   /* busybox sh SCRIPT */
  char *e = strchr(a1, '\n'); if (e) *e = 0;
  if (!strstr(a1, ".sh") || strchr(a1, ' ') || strchr(a1, '=')) return;   /* only a script path, never values */
  const char *base = strrchr(a1, '/'); base = base ? base + 1 : a1;
  snprintf(o, n, "%s(%.32s)", comm, base); }

static int read_pstat(const char *path, char *comm, size_t cn, char *state, unsigned long long *t, unsigned long long *st){
  char b[1024]; if (slurp(path, b, sizeof b) <= 0) return -1;
  char *l = strchr(b, '('), *r = strrchr(b, ')'); if (!l || !r || r < l) return -1;
  size_t k = (size_t)(r - l - 1); if (k >= cn) k = cn - 1; memcpy(comm, l + 1, k); comm[k] = 0;
  unsigned long long ut = 0, stt = 0, start = 0; char s = '?';
  /* after ")": state(3) ppid pgrp session tty tpgid flags minflt cminflt majflt cmajflt utime(14) stime(15) ... starttime(22) */
  if (sscanf(r + 2, "%c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u %llu %llu %*d %*d %*d %*d %*d %*d %llu", &s, &ut, &stt, &start) < 3) return -1;
  *state = s; *t = ut + stt; *st = start; return 0; }

/* one pass over /proc: CPU ticks used since the last pass -> the top N (an entry not seen this pass is dropped) */
static int scan_top(top_t *top, int ntop, unsigned long long *gen_seen){
  static unsigned char seen[HN]; memset(seen, 0, sizeof seen);
  int nt = 0; DIR *d = opendir("/proc"); if (!d) return 0; struct dirent *de;
  while ((de = readdir(d))){
    if (!isdigit((unsigned char)de->d_name[0])) continue;
    int pid = atoi(de->d_name); char p[64], comm[32], s; unsigned long long t, st;
    snprintf(p, sizeof p, "/proc/%d/stat", pid);
    if (read_pstat(p, comm, sizeof comm, &s, &t, &st) < 0) continue;
    ent_t *e = hget(pid, 1); if (!e) continue;
    unsigned long long dd = (e->st == st && e->t <= t) ? t - e->t : (*gen_seen ? t : 0);   /* new process: all its time */
    e->t = t; e->st = st; seen[e - H] = 1;
    if (!dd) continue;
    int pos = nt < ntop ? nt++ : ntop - 1;
    if (pos == ntop - 1 && nt == ntop && top[pos].d >= dd) continue;
    top[pos].pid = pid; top[pos].d = dd; snprintf(top[pos].name, sizeof top[pos].name, "%s", comm);
    for (int j = pos; j > 0 && top[j].d > top[j-1].d; j--){ top_t x = top[j]; top[j] = top[j-1]; top[j-1] = x; } }
  closedir(d);
  for (int k = 0; k < HN; k++) if (H[k].pid && !seen[k]) H[k].pid = 0;
  /* the table is open-addressed: clearing holes breaks probe chains -> rebuild it */
  { static ent_t T[HN]; memcpy(T, H, sizeof H); memset(H, 0, sizeof H);
    for (int k = 0; k < HN; k++) if (T[k].pid){ ent_t *e = hget(T[k].pid, 1); if (e){ e->t = T[k].t; e->st = T[k].st; } } }
  for (int j = 0; j < nt; j++){ char n[48]; proc_name(top[j].pid, top[j].name, n, sizeof n); snprintf(top[j].name, sizeof top[j].name, "%s", n); }
  *gen_seen = 1; return nt; }

/* every task (thread) in D state, with its wait channel */
static void dump_dstate(void){
  DIR *d = opendir("/proc"); if (!d) return; struct dirent *de; int n = 0;
  while ((de = readdir(d)) && n < 24){
    if (!isdigit((unsigned char)de->d_name[0])) continue;
    char tp[300]; snprintf(tp, sizeof tp, "/proc/%s/task", de->d_name);
    DIR *td = opendir(tp); if (!td) continue; struct dirent *te;
    while ((te = readdir(td)) && n < 24){
      if (!isdigit((unsigned char)te->d_name[0])) continue;
      char p[600], comm[32], s; unsigned long long t, st;
      snprintf(p, sizeof p, "/proc/%s/task/%s/stat", de->d_name, te->d_name);
      if (read_pstat(p, comm, sizeof comm, &s, &t, &st) < 0 || s != 'D') continue;
      char w[96] = "?"; snprintf(p, sizeof p, "/proc/%s/task/%s/wchan", de->d_name, te->d_name);
      if (slurp(p, w, sizeof w) <= 0) snprintf(w, sizeof w, "?");
      char pc[40] = ""; if (strcmp(de->d_name, te->d_name)){ char pp[300], pcm[32], ps; unsigned long long a, b2;
        snprintf(pp, sizeof pp, "/proc/%s/stat", de->d_name); if (!read_pstat(pp, pcm, sizeof pcm, &ps, &a, &b2)) snprintf(pc, sizeof pc, "%s/", pcm); }
      char nm[48]; proc_name(atoi(de->d_name), comm, nm, sizeof nm);
      LOG("  D %s%s pid %s wchan %s\n", pc, nm, te->d_name, w[0] ? w : "-"); n++; }
    closedir(td); }
  closedir(d);
  if (!n) LOG("  D (none at this instant)\n"); }

int main(int argc, char **argv){
  if (argc < 2){ fprintf(stderr, "usage: ndg_sysmon OUT [TICK_MS=1000] [SUM_S=10]\n"); return 2; }
  g_out = argv[1]; int tick_ms = argc > 2 ? atoi(argv[2]) : 1000, sum_s = argc > 3 ? atoi(argv[3]) : 10;
  if (tick_ms < 100) tick_ms = 100; if (tick_ms > 10000) tick_ms = 10000; if (sum_s < 2) sum_s = 2; if (sum_s > 600) sum_s = 600;
  signal(SIGTERM, on_term); signal(SIGINT, on_term); signal(SIGHUP, on_term); signal(SIGPIPE, SIG_IGN);
  out_open(); if (!g_f) return 3;
  long hz = sysconf(_SC_CLK_TCK); if (hz <= 0) hz = 100; long ncpu = sysconf(_SC_NPROCESSORS_ONLN); if (ncpu <= 0) ncpu = 1;
  char ts[16]; hms(ts, sizeof ts);
  snap_t a, b; read_snap(&a);
  LOG("%s ndg_sysmon start: tick %d ms, summary %d s, %ld CPU(s), HZ %ld, disks %s (sdX = the USB stick)\n", ts, tick_ms, sum_s, ncpu, hz, a.disks[0] ? a.disks : "none");
  LOG("# sum: cpu busy%% (usr sys io irq) | run/blk max | load | MB avail | dirty/writeback KB max | usb busy%% KB/s written, in-flight max | late max ms, ticks late >=400ms\n");
  top_t top[6]; unsigned long long gen = 0; scan_top(top, 6, &gen);
  snap_t w0 = a; double tw0 = mono();
  long blk_max = 0, run_max = 0, dirty_max = 0, wb_max = 0, inf_max = 0; double late_max = 0; int nlate = 0; double last_hot = -10;
  double tprev = mono(), next = tprev + tick_ms / 1000.0;
  while (!g_stop){
    struct timespec ns = { (time_t)next, (long)((next - (time_t)next) * 1e9) };
    while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ns, NULL) == EINTR && !g_stop) {}
    if (g_stop) break;
    double now = mono(), late = (now - next) * 1000.0;
    read_snap(&b);
    unsigned long long dt = cpu_all(&b.c) - cpu_all(&a.c); if (!dt) dt = 1;
    double io = 100.0 * (b.c.w - a.c.w) / dt, busy = 100.0 * (dt - (b.c.i - a.c.i) - (b.c.w - a.c.w)) / dt;
    if (late > late_max) late_max = late; if (late >= 400) nlate++;
    if (b.blk > blk_max) blk_max = b.blk; if (b.run > run_max) run_max = b.run;
    if (b.dirty_kb > dirty_max) dirty_max = b.dirty_kb; if (b.wb_kb > wb_max) wb_max = b.wb_kb; if (b.inflight > inf_max) inf_max = b.inflight;
    if ((late >= 400 || b.blk >= 2 || io >= 40) && now - last_hot >= 2){
      hms(ts, sizeof ts); double span = (now - tprev) * 1000.0; if (span < 1) span = 1;
      LOG("%s HOT late %.0f ms | cpu %.0f%% io %.0f%% | run %ld blk %ld | dirty %ld wb %ld KB | usb busy %.0f%% in-flight %ld\n", ts, late, busy, io,
          b.run, b.blk, b.dirty_kb, b.wb_kb, b.ndisk ? 100.0 * (double)(b.io_ms - a.io_ms) / span : 0, b.inflight);
      dump_dstate(); last_hot = now; }
    a = b; tprev = now;
    if (now - tw0 >= sum_s){
      double sp = now - tw0; unsigned long long dw = cpu_all(&b.c) - cpu_all(&w0.c); if (!dw) dw = 1;
      hms(ts, sizeof ts);
      LOG("%s sum: cpu %.0f%% (%.0f %.0f %.0f %.0f) | run %ld blk %ld | la %.2f | %ld MB | dirty %ld wb %ld | usb %.0f%% %.0f KB/s if %ld | late %.0f ms x%d\n", ts,
          100.0 * (dw - (b.c.i - w0.c.i) - (b.c.w - w0.c.w)) / dw, 100.0 * (b.c.u + b.c.n - w0.c.u - w0.c.n) / dw, 100.0 * (b.c.s - w0.c.s) / dw,
          100.0 * (b.c.w - w0.c.w) / dw, 100.0 * (b.c.q + b.c.sq - w0.c.q - w0.c.sq) / dw, run_max, blk_max, b.la1, b.avail_kb / 1024,
          dirty_max, wb_max, b.ndisk ? 100.0 * (double)(b.io_ms - w0.io_ms) / (sp * 1000.0) : 0, (double)(b.wr_sec - w0.wr_sec) / 2.0 / sp, inf_max, late_max, nlate);
      memset(top, 0, sizeof top); int nt = scan_top(top, 6, &gen);
      LOG("%s top:", ts); for (int j = 0; j < nt; j++) LOG(" %s %.0f%%", top[j].name, 100.0 * top[j].d / hz / sp / ncpu); LOG(" (%% of all %ld CPUs)\n", ncpu);
      w0 = b; tw0 = now; blk_max = run_max = dirty_max = wb_max = inf_max = 0; late_max = 0; nlate = 0;
      out_rotate(); }
    next += tick_ms / 1000.0;
    if (now - next > 5) next = now + tick_ms / 1000.0;   /* after a long stall: no burst of catch-up ticks */
  }
  hms(ts, sizeof ts); LOG("%s ndg_sysmon stop\n", ts); if (g_f) fclose(g_f); return 0; }
