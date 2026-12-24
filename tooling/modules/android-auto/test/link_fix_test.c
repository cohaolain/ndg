/* Host test: ndg_aa_native.c linkfix_install() against a stand-in liblinux-head-unit.so (link_fix_fake.c): the slots are
 * found by name, the ping clock / timeout / receive timeout change only where they should. argv[1] = the stand-in library,
 * argv[2] = "lazy" to load it with unresolved PLT slots. Build + run: tooling/modules/android-auto/test/link_fix_test.sh */
#include "../native/ndg_aa_native.c"
#include <arpa/inet.h>
static int fails;
static void chk(const char *what, int ok) { printf("%s %s\n", ok ? "ok  " : "FAIL", what); if (!ok) fails++; }
static long rcvto(int fd) { struct timeval tv = { 0, 0 }; socklen_t l = sizeof tv; getsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, &l); return tv.tv_sec; }
int main(int argc, char **argv) {
    LOG = stdout; if (argc < 2) return 2;
    void *h = dlopen(argv[1], (argc > 2 ? RTLD_LAZY : RTLD_NOW) | RTLD_GLOBAL); if (!h) { printf("dlopen: %s\n", dlerror()); return 2; }
    long (*f_ts)(void) = dlsym(h, "fake_ts"); long (*f_ct)(long) = dlsym(h, "fake_ct");
    int (*f_st)(long, int) = dlsym(h, "fake_st"); int (*f_so)(int, int) = dlsym(h, "fake_so");
    BASE_LHU = 0; dl_iterate_phdr(phdr_cb, NULL); chk("stand-in library found", BASE_LHU != 0);
    unsetenv("AA_LINK_FIX"); linkfix_install(); chk("off without the Untested switch (nothing armed)", !LF_ON && f_ts() > 1000000000000L);
    setenv("AA_LINK_FIX", "1", 1); linkfix_install();
    chk("ping checker armed", LF_PING == 1); chk("receive timeout armed", LF_SOCK == 1);
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); long want = ts.tv_sec * 1000L + 1000000000L, got = f_ts();
    chk("getTimestamp is the monotonic clock (+1e9 ms)", got >= want && got < want + 2000);
    LF_WL = 0; chk("cable: ping timer stays 3000 ms", f_st(3000, 1) == 3000);
    chk("cable: a slow answer is not hidden", f_ct(8000) == 8000);
    LF_WL = 1; chk("wireless: ping timer 3000 -> 15000 ms", f_st(3000, 1) == 15000);
    chk("wireless: another 3000 ms timer is untouched", f_st(3000, 0) == 3000);
    chk("wireless: a non-3000 ms ping timer is untouched", f_st(500, 1) == 500);
    chk("wireless: 8 s answer tolerated", f_ct(8000) == 2500);
    chk("wireless: 20 s answer still a timeout", f_ct(20000) == 20000);
    chk("an answer across the clock change (negative) -> 0", f_ct(-1700000000000L) == 0);
    int (*f_ac)(void *) = dlsym(h, "fake_ac"); int32_t sink[16]; load_maps();
    chk("audio window armed", LF_AUD == 1);
    memset(sink, 0, sizeof sink); sink[8] = 1; chk("audio sink call passes through", f_ac(sink) == 48000); chk("audio window 1 -> 16", sink[8] == 16);
    sink[8] = 4; f_ac(sink); chk("a window that is not the factory 1 is left alone", sink[8] == 4);
    int ls = socket(AF_INET, SOCK_STREAM, 0), one = 1; setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK), .sin_port = htons(5288) };
    if (bind(ls, (void *)&a, sizeof a) || listen(ls, 1)) printf("skip  :5288 is busy on this host - socket checks not run\n");
    else {
        int c = socket(AF_INET, SOCK_STREAM, 0); connect(c, (void *)&a, sizeof a); int s = accept(ls, NULL, NULL);
        f_so(ls, 5); chk("listener keeps its 5 s", rcvto(ls) == 5);
        f_so(s, 5); chk("phone connection: 5 s -> 120 s", rcvto(s) == 120);
        f_so(s, 60); chk("phone connection: a long timeout is left alone", rcvto(s) == 60);
        f_so(c, 5); chk("a socket that is not on :5288 locally is left alone", rcvto(c) == 5);
        struct timeval tv = { 5, 0 }; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); NTUNED = 0;
        net_tune(5288, 0); chk("net tune widens an inherited 5 s on the phone connection", rcvto(s) == 120);
    }
    printf("link fix (%s): %s\n", argc > 2 ? "lazy" : "bound", fails ? "FAILED" : "all ok"); return fails != 0;
}
