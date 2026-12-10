/* ndg_inject — guarded ptrace dlopen() injector (x86-64, Linux). RAM-only: nothing on disk is changed.
 *
 *   ndg_inject <pid> </abs/path/lib.so>
 *
 * Guards (refuses = exit != 0, process untouched):
 *   - target must exist, not be traced already (TracerPid == 0), and must NOT already map <lib.so>
 *   - target libc is located from /proc/<pid>/maps and __libc_dlopen_mode is resolved from THAT file's
 *     .dynsym (no hard-coded offsets, no assumption that our libc == theirs)
 * Mechanism: PTRACE_ATTACH the main thread, save regs + the stack bytes we touch, call
 * __libc_dlopen_mode(path, RTLD_NOW|__RTLD_DLOPEN) with a 0 return address (we catch the SIGSEGV at rip=0),
 * then restore regs (incl. orig_rax so an interrupted syscall restarts correctly) + stack and detach.
 * Exit 0 = handle != 0 (library loaded; its constructor ran). Prints the handle.
 */
#define _GNU_SOURCE
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/ptrace.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/uio.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <unistd.h>

#define DIE(...) do { fprintf(stderr, "ndg_inject: " __VA_ARGS__); fputc('\n', stderr); exit(2); } while (0)

static uint64_t sym_off_in_file(const char *path, const char *want) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    struct stat st; if (fstat(fd, &st) < 0) { close(fd); return 0; }
    uint8_t *m = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0); close(fd);
    if (m == MAP_FAILED) return 0;
    Elf64_Ehdr *eh = (Elf64_Ehdr *)m; uint64_t res = 0;
    Elf64_Shdr *sh = (Elf64_Shdr *)(m + eh->e_shoff);
    for (int i = 0; i < eh->e_shnum; i++) {
        if (sh[i].sh_type != SHT_DYNSYM) continue;
        Elf64_Sym *sy = (Elf64_Sym *)(m + sh[i].sh_offset);
        const char *str = (const char *)(m + sh[sh[i].sh_link].sh_offset);
        size_t n = sh[i].sh_size / sizeof(Elf64_Sym);
        for (size_t j = 0; j < n; j++)
            if (sy[j].st_value && strcmp(str + sy[j].st_name, want) == 0) { res = sy[j].st_value; break; }
    }
    munmap(m, st.st_size);
    return res;   /* libc is ET_DYN with first PT_LOAD at vaddr 0 -> st_value == offset from load base */
}

static uint64_t libc_base(pid_t pid, char *path_out, size_t n) {
    char p[64]; snprintf(p, sizeof p, "/proc/%d/maps", pid);
    FILE *f = fopen(p, "r"); if (!f) return 0;
    char line[512]; uint64_t base = 0;
    while (fgets(line, sizeof line, f)) {
        char *s = strchr(line, '/');
        if (!s) continue;
        if (!strstr(s, "/libc-") && !strstr(s, "/libc.so")) continue;
        unsigned long lo, hi, off; char pm[8]; if (sscanf(line, "%lx-%lx %7s %lx", &lo, &hi, pm, &off) != 4) continue; (void)hi;
        if (off != 0) continue;
        s[strcspn(s, "\n")] = 0; snprintf(path_out, n, "%s", s); base = lo; break;
    }
    fclose(f); return base;
}

static int maps_contains(pid_t pid, const char *needle) {
    char p[64]; snprintf(p, sizeof p, "/proc/%d/maps", pid);
    FILE *f = fopen(p, "r"); if (!f) return -1;
    char line[512]; int hit = 0;
    while (fgets(line, sizeof line, f)) if (strstr(line, needle)) { hit = 1; break; }
    fclose(f); return hit;
}

static int tracer_pid(pid_t pid) {
    char p[64]; snprintf(p, sizeof p, "/proc/%d/status", pid);
    FILE *f = fopen(p, "r"); if (!f) return -1;
    char line[256]; int t = -1;
    while (fgets(line, sizeof line, f)) if (sscanf(line, "TracerPid: %d", &t) == 1) break;
    fclose(f); return t;
}

static int peek_buf(pid_t pid, uint64_t addr, void *buf, size_t len) {
    struct iovec l = { buf, len }, r = { (void *)addr, len };
    return process_vm_readv(pid, &l, 1, &r, 1, 0) == (ssize_t)len ? 0 : -1;
}
static int poke_buf(pid_t pid, uint64_t addr, const void *buf, size_t len) {
    /* PTRACE_POKEDATA works even where process_vm_writev is refused; word-granular, read-modify-write tail */
    size_t i = 0;
    for (; i + 8 <= len; i += 8) {
        uint64_t w; memcpy(&w, (const uint8_t *)buf + i, 8);
        if (ptrace(PTRACE_POKEDATA, pid, (void *)(addr + i), (void *)w) < 0) return -1;
    }
    if (i < len) {
        errno = 0; uint64_t w = ptrace(PTRACE_PEEKDATA, pid, (void *)(addr + i), NULL);
        if (errno) return -1;
        memcpy(&w, (const uint8_t *)buf + i, len - i);
        if (ptrace(PTRACE_POKEDATA, pid, (void *)(addr + i), (void *)w) < 0) return -1;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: %s <pid> </abs/lib.so>\n", argv[0]); return 1; }
    pid_t pid = atoi(argv[1]); const char *lib = argv[2];
    if (pid <= 1 || lib[0] != '/') DIE("bad args");
    if (access(lib, R_OK) != 0) DIE("lib not readable: %s", lib);
    int tp = tracer_pid(pid);
    if (tp != 0) DIE("refuse: pid %d TracerPid=%d (missing or already traced)", pid, tp);
    const char *base = strrchr(lib, '/') + 1;
    if (maps_contains(pid, base) != 0) DIE("refuse: %s already mapped in pid %d", base, pid);

    char libcpath[256] = ""; uint64_t lb = libc_base(pid, libcpath, sizeof libcpath);
    if (!lb) DIE("libc not found in target maps");
    char rootpath[320]; snprintf(rootpath, sizeof rootpath, "/proc/%d/root%s", pid, libcpath);
    /* glibc < 2.34 (the car: 2.25): __libc_dlopen_mode(path, RTLD_NOW|__RTLD_DLOPEN).
       glibc >= 2.34 (host tests): dlopen lives in libc itself -> dlopen(path, RTLD_NOW). */
    const char *which = "__libc_dlopen_mode"; unsigned long mode = 0x80000000UL | 2;
    uint64_t off = sym_off_in_file(rootpath, which);
    if (!off) off = sym_off_in_file(libcpath, which);
    if (!off) { which = "dlopen"; mode = 2; off = sym_off_in_file(rootpath, which); if (!off) off = sym_off_in_file(libcpath, which); }
    if (!off) DIE("neither __libc_dlopen_mode nor dlopen found in %s", libcpath);
    uint64_t fn = lb + off;
    printf("target pid=%d libc=%s base=%#lx %s=%#lx\n", pid, libcpath, (unsigned long)lb, which, (unsigned long)fn);

    /* Only inject while the main thread is parked in an event-loop wait syscall: if we hijack it mid-malloc
       (heap lock held) or mid-anything-else, dlopen() could deadlock or corrupt it. Retry up to ~10 s. */
    int st; struct user_regs_struct saved, r; int tries = 0;
    for (;;) {
        if (ptrace(PTRACE_ATTACH, pid, NULL, NULL) < 0) DIE("PTRACE_ATTACH: %s", strerror(errno));
        for (;;) {   /* wait for the attach-stop; re-deliver anything else unchanged */
            if (waitpid(pid, &st, __WALL) < 0) DIE("waitpid: %s", strerror(errno));
            if (WIFSTOPPED(st) && WSTOPSIG(st) == SIGSTOP) break;
            if (WIFEXITED(st) || WIFSIGNALED(st)) DIE("target died during attach");
            ptrace(PTRACE_CONT, pid, NULL, (void *)(long)WSTOPSIG(st));
        }
        if (ptrace(PTRACE_GETREGS, pid, NULL, &saved) < 0) { ptrace(PTRACE_DETACH, pid, NULL, NULL); DIE("GETREGS"); }
        long sc = (long)saved.orig_rax;
        int safe = sc == 7 /*poll*/ || sc == 271 /*ppoll*/ || sc == 232 /*epoll_wait*/ || sc == 281 /*epoll_pwait*/ ||
                   sc == 23 /*select*/ || sc == 270 /*pselect6*/ || sc == 35 /*nanosleep*/ || sc == 230 /*clock_nanosleep*/;
        if (safe) { printf("main thread parked in syscall %ld -> safe to inject (attempt %d)\n", sc, tries + 1); break; }
        ptrace(PTRACE_DETACH, pid, NULL, NULL);
        if (++tries >= 100) DIE("refuse: main thread never parked in a wait syscall (last orig_rax=%ld)", sc);
        usleep(100000);
    }

    /* scratch: 4 KiB well below the current stack pointer (beyond the 128-byte red zone) */
    uint64_t scratch = (saved.rsp - 0x2000) & ~0xFULL;
    uint8_t backup[0x200];
    if (peek_buf(pid, scratch - 0x100, backup, sizeof backup) < 0) {
        /* fall back to PEEKDATA */
        for (size_t i = 0; i < sizeof backup; i += 8) {
            errno = 0; uint64_t w = ptrace(PTRACE_PEEKDATA, pid, (void *)(scratch - 0x100 + i), NULL);
            if (errno) { ptrace(PTRACE_DETACH, pid, NULL, NULL); DIE("cannot read target stack"); }
            memcpy(backup + i, &w, 8);
        }
    }
    uint64_t str_at = scratch;                 /* path string */
    uint64_t sp = scratch - 0x80;              /* call frame: [sp] = return address 0 */
    sp &= ~0xFULL; sp -= 8;                    /* at function entry rsp % 16 == 8 */
    uint64_t zero = 0;
    size_t sl = strlen(lib) + 1; if (sl > 0x100) { ptrace(PTRACE_DETACH, pid, NULL, NULL); DIE("path too long"); }
    if (poke_buf(pid, str_at, lib, sl) < 0 || poke_buf(pid, sp, &zero, 8) < 0) {
        ptrace(PTRACE_DETACH, pid, NULL, NULL); DIE("cannot write target stack");
    }
    r = saved;
    r.rip = fn; r.rdi = str_at; r.rsi = mode; r.rsp = sp;
    r.rax = 0; r.orig_rax = (unsigned long long)-1;   /* no syscall-restart fixup on our fake frame */
    if (ptrace(PTRACE_SETREGS, pid, NULL, &r) < 0) { ptrace(PTRACE_DETACH, pid, NULL, NULL); DIE("SETREGS"); }
    if (ptrace(PTRACE_CONT, pid, NULL, NULL) < 0) { ptrace(PTRACE_DETACH, pid, NULL, NULL); DIE("CONT"); }

    unsigned long handle = 0; int ok = 0;
    for (;;) {
        if (waitpid(pid, &st, __WALL) < 0) DIE("waitpid(call): %s", strerror(errno));
        if (WIFEXITED(st) || WIFSIGNALED(st)) DIE("TARGET DIED during dlopen (status %#x)", st);
        if (!WIFSTOPPED(st)) continue;
        int sig = WSTOPSIG(st);
        if (ptrace(PTRACE_GETREGS, pid, NULL, &r) < 0) DIE("GETREGS(call)");
        if (sig == SIGSEGV && r.rip == 0) { handle = r.rax; ok = 1; break; }
        /* any other stop (e.g. SIGCHLD/SIGPROF from the app) - suppress and continue our call */
        fprintf(stderr, "ndg_inject: note: signal %d during call at rip=%#llx (suppressed)\n", sig, r.rip);
        if (sig == SIGSEGV || sig == SIGBUS || sig == SIGILL || sig == SIGABRT) {
            /* real fault inside dlopen/ctor: restore state and leave (do not kill the app ourselves) */
            break;
        }
        ptrace(PTRACE_CONT, pid, NULL, NULL);
    }
    /* restore stack + registers exactly, then detach */
    poke_buf(pid, scratch - 0x100, backup, sizeof backup);
    if (ptrace(PTRACE_SETREGS, pid, NULL, &saved) < 0) fprintf(stderr, "ndg_inject: WARN restore SETREGS failed\n");
    ptrace(PTRACE_DETACH, pid, NULL, NULL);
    if (!ok) { fprintf(stderr, "ndg_inject: FAULT inside dlopen - registers restored, detached\n"); return 3; }
    printf("dlopen handle=%#lx %s\n", handle, handle ? "LOADED" : "FAILED (dlopen returned NULL)");
    return handle ? 0 : 4;
}
