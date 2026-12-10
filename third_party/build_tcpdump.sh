#!/bin/sh
# tcpdump + libpcap (BSD licences) from upstream source, static (musl). Full build only (pcap module).
# Output: tooling/bin/tcpdump.   Usage: third_party/build_tcpdump.sh   (needs docker)
set -eu
TV=${TCPDUMP_VER:-4.99.4}; PV=${LIBPCAP_VER:-1.10.4}
OUT=$(cd "$(dirname "$0")/../tooling/bin" && pwd)
docker run --rm -v "$OUT":/out alpine:3.20 /bin/sh -euc "
  apk add --no-cache build-base curl flex bison linux-headers >/dev/null
  cd /tmp && curl -fsSL https://www.tcpdump.org/release/libpcap-$PV.tar.gz | tar xz && curl -fsSL https://www.tcpdump.org/release/tcpdump-$TV.tar.gz | tar xz
  cd libpcap-$PV && ./configure --disable-shared --disable-dbus --disable-rdma --without-libnl >/dev/null && make -j4 >/dev/null && cd ..
  cd tcpdump-$TV && LDFLAGS=-static ./configure --without-crypto >/dev/null && make -j4 LDFLAGS=-static >/dev/null
  strip tcpdump && cp tcpdump /out/tcpdump && chown $(id -u):$(id -g) /out/tcpdump"
echo "built $OUT/tcpdump (tcpdump $TV, libpcap $PV, static)"
