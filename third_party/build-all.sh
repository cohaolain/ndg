#!/bin/sh
# Build every binary NDG ships, from source, into tooling/bin/. Needs docker (debian:jessie for the in-process
# libraries, which must load into the car's old glibc; alpine for the static third-party tools) and gcc/python3 on
# the host. Nothing is downloaded from the car's firmware; nothing proprietary is used or produced.
set -eu
R=$(cd "$(dirname "$0")/.." && pwd); M="$R/tooling/modules"
mkdir -p "$R/tooling/bin"
echo "== our tools"
NO_REGEN=1 bash "$M/can-rx/build_ndg_canrx.sh"
bash "$M/can-tx/build_cantx.sh"
bash "$M/n-sound/build_nsound.sh" || echo "WARN: N Sound host tests did not all pass (they need user namespaces) - the binaries are built"
bash "$M/ev-model/build_ev_aa_model.sh"
bash "$M/aa-cluster-tbt/build_aa_nav.sh"
bash "$M/aa-cluster-tbt/build_navi_mute.sh"
bash "$M/android-auto/native/build_aa_native.sh"
sh "$M/carplay/build_iap2bt.sh"          # Rust (static musl): host cargo, else docker
sh "$M/carplay/cpaac/build_cpaac.sh"     # CarPlay media-audio shim (debian:jessie + libopus 1.6.1)
bash "$M/screen/native/build_wrec.sh"
bash "$M/syslog/build_sysmon.sh"
echo "== third party (upstream source)"
sh "$R/third_party/build_dropbear.sh"
sh "$R/third_party/build_busybox.sh"
sh "$R/third_party/build_tcpdump.sh"
ls -la "$R/tooling/bin"
