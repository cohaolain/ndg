/* Host test: ndg_aa_native.c net_tune() on real sockets (listener, accepted phone connection, the head unit shrinking the
 * buffer again). Build + run: tooling/modules/android-auto/test/net_tune_test.sh */
#include "../native/ndg_aa_native.c"
#include <arpa/inet.h>
static int fails;
static void chk(const char *what, int ok) { printf("%s %s\n", ok ? "ok  " : "FAIL", what); if (!ok) fails++; }
static int opt(int fd, int lvl, int name) { int v = 0; socklen_t l = sizeof v; getsockopt(fd, lvl, name, &v, &l); return v; }
int main(void) {
    LOG = stdout;
    int ls = socket(AF_INET, SOCK_STREAM, 0), one = 1, small = 16384;
    setsockopt(ls, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    setsockopt(ls, SOL_SOCKET, SO_RCVBUF, &small, sizeof small);   /* what the head unit does (16 KB) */
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) }; socklen_t al = sizeof a;
    if (bind(ls, (void *)&a, sizeof a) || listen(ls, 1) || getsockname(ls, (void *)&a, &al)) { perror("listen"); return 2; }
    int port = ntohs(a.sin_port);
    net_tune(port, 0);
    chk("listener rcvbuf raised (>= 1 MB, or the host's rmem_max cap)", opt(ls, SOL_SOCKET, SO_RCVBUF) > 2 * small);
    chk("listener TCP_NODELAY", opt(ls, IPPROTO_TCP, TCP_NODELAY) != 0);
    chk("listener SO_PRIORITY 5", opt(ls, SOL_SOCKET, SO_PRIORITY) == 5);
    chk("listener IP_TOS 0x88", opt(ls, IPPROTO_IP, IP_TOS) == 0x88);
    int c = socket(AF_INET, SOCK_STREAM, 0); connect(c, (void *)&a, sizeof a);
    int s = accept(ls, NULL, NULL);
    setsockopt(s, SOL_SOCKET, SO_RCVBUF, &small, sizeof small);    /* the head unit shrinks the accepted one again */
    int before = opt(s, SOL_SOCKET, SO_RCVBUF);
    net_tune(port, 0);                                              /* a new inode (the connection) -> tuned */
    chk("phone connection tuned (rcvbuf raised)", opt(s, SOL_SOCKET, SO_RCVBUF) > before);
    chk("phone connection TCP_NODELAY", opt(s, IPPROTO_TCP, TCP_NODELAY) != 0);
    setsockopt(s, SOL_SOCKET, SO_RCVBUF, &small, sizeof small);    /* shrunk after we tuned it */
    net_tune(port, 0);
    chk("no rescan without recheck", opt(s, SOL_SOCKET, SO_RCVBUF) == before);
    net_tune(port, 1);
    chk("recheck tunes it again", opt(s, SOL_SOCKET, SO_RCVBUF) > before);
    printf("net tune: %s\n", fails ? "FAILED" : "all ok"); return fails != 0;
}
