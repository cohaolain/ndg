/* Stand-in for the factory liblinux-head-unit.so in link_fix_test: the same exported names, called through the PLT the way
 * the factory library calls its own exported functions. */
#include <stddef.h>
#include <sys/socket.h>
#include <sys/time.h>
long _ZN19PeriodicPingChecker12getTimestampEv(void *self) { struct timeval tv; gettimeofday(&tv, NULL); return tv.tv_sec * 1000L + tv.tv_usec / 1000; }
long _ZN19PeriodicPingChecker12checkTimeoutEll(void *self, long rtt, long sent) { return rtt; }
int _ZN5Timer9set_timerEPilPFviPvES1_(void *self, int *key, long ms, void (*cb)(int, void *), void *arg) { return (int)ms; }
void _Z16pingTimerHandleriPv(int k, void *a) {}
static void other_cb(int k, void *a) {}
long fake_ts(void) { return _ZN19PeriodicPingChecker12getTimestampEv(NULL); }
long fake_ct(long rtt) { return _ZN19PeriodicPingChecker12checkTimeoutEll(NULL, rtt, 0); }
int fake_st(long ms, int ping) { return _ZN5Timer9set_timerEPilPFviPvES1_(NULL, NULL, ms, ping ? _Z16pingTimerHandleriPv : other_cb, NULL); }
int _ZN9AudioSink25addSupportedConfigurationEjjj(void *sink, unsigned rate, unsigned bits, unsigned ch) { return (int)rate; }
int fake_ac(void *sink) { return _ZN9AudioSink25addSupportedConfigurationEjjj(sink, 48000, 16, 2); }
int fake_so(int fd, int sec) { struct timeval tv = { sec, 0 }; return setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv); }
