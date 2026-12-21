# Sourced (carplay/worker.sh, carplay/cpaac-premount.sh): the CarPlay media audio shim (cpaac/cpaac.c). libcpaac.so is
# bind-mounted over the vendor framework, so AppProjection loads it when it STARTS (symbol interposition; AppProjection
# runs AT_SECURE, no LD_PRELOAD): either mounted before AppProjection first starts (cpaac-premount.sh, at plug) or followed
# by one AppProjection restart (worker.sh). Needs $L (log) and $BIN (the build's binaries).
FW=/app/lib/libCarPlayAppFramework.so
CPFW=/run/.ndg_cp_fw                                  # the shim's DT_NEEDED is $CPFW/libCarPlayAppFramework.real.so
CPAAC_FW_SHA="e3603e6b0744cf07724cc5cc79ea01ea3d9207d7eaf37c544c7ce26536ecd7a2 a19b62aea8cb6ca08a4dfd344856676e04910028713391492e4b5d0c3e4e513f"   # frameworks the shim knows: 260128, 260319
CPAACLOG=/run/iap2bt/cpaac.log
cpaac_fw_known(){ case " $CPAAC_FW_SHA " in *" ${1:-none} "*) return 0;; esac; return 1; }   # $1 = sha256 of a framework
ap_pid(){ pidof AppProjection 2>/dev/null | cut -d' ' -f1; }
fw_bound(){ grep -q " $FW " /proc/mounts 2>/dev/null; }
unbind_fw(){ _n=0; while umount -l "$FW" 2>/dev/null; do _n=$((_n+1)); [ "$_n" -ge 8 ] && break; done; [ "$_n" -gt 0 ] && echo "audio shim: unbound $_n framework mount(s)" >>"$L"; return 0; }
shim_in_ap(){ _p=$(ap_pid); [ -n "$_p" ] && grep -q "/run/.ndg_cp_fw/libCarPlayAppFramework.real.so" "/proc/$_p/maps" 2>/dev/null; }
apple_on_usb(){ grep -qx 05ac /sys/bus/usb/devices/*/idVendor 2>/dev/null; }
smk(){ _lb=$1; shift; command -v chsmack >/dev/null 2>&1 && chsmack -a "$_lb" "$@" 2>/dev/null; return 0; }
cp_runfiles(){   # what the shim reads / writes in /run/iap2bt (AppProjection may not be root: world-usable, Smack '*')
  chmod 1777 /run/iap2bt; smk '*' /run/iap2bt
  rm -f /run/iap2bt/cpaac.off /run/iap2bt/cpaac.log /run/iap2bt/cpaac.ids /run/iap2bt/cpaac.diag
  : > "$CPAACLOG"; chmod 666 "$CPAACLOG"
  # NowPlaying bridge + iAP2 inside the CarPlay session (only with the shim: it opens these FIFOs, iap2bt too if present)
  mkfifo /run/iap2bt/cptun.up /run/iap2bt/cptun.down /run/iap2bt/cpnp.down 2>/dev/null
  chmod 666 /run/iap2bt/cptun.up /run/iap2bt/cptun.down /run/iap2bt/cpnp.down 2>/dev/null
  # receiver identity for /info (AppProjection leaves deviceID 00:..:00 and no bluetoothIDs): the AP MAC + the HU's own BT MAC
  _dev=$( { tr a-f A-F < /sys/class/net/wlan0/address; } 2>/dev/null)
  _bt=$( { tr -d '\r\n' < /app/data/vbt/VBTConfig.json; } 2>/dev/null | sed -n 's/.*"Device Address"[^"]*"\([0-9A-Fa-f:]*\)".*/\1/p' | tr a-f A-F)
  printf 'deviceID=%s\nbluetoothID=%s\nsourceVersion=950.7.1\nenabledFeatures=iAPChannel\nextendedFeatures=vocoderInfo,enhancedRequestCarUI\n' "$_dev" "$_bt" > /run/iap2bt/cpaac.ids
  chmod 644 /run/iap2bt/cpaac.ids
  smk '*' "$CPAACLOG" /run/iap2bt/cpaac.ids /run/iap2bt/cptun.up /run/iap2bt/cptun.down /run/iap2bt/cpnp.down
  [ -d /app/data/AppProjection/CP-AlbumArt ] || echo "audio shim: no CP-AlbumArt folder (not created: /app/data is flash) - NowPlaying without artwork" >>"$L"
}
# stage the genuine framework + the shim on tmpfs, write the run files, bind the shim over $FW. rc 0 = bound.
cp_stage_bind(){
  unbind_fw   # $FW must be the genuine framework when it is copied (its sha is checked below)
  mkdir -p /run/.ndg_cp_fw; chmod 755 /run/.ndg_cp_fw
  _rn=/run/.ndg_cp_fw/libCarPlayAppFramework.real.so; _sn=/run/.ndg_cp_fw/libcpaac.so
  if ! cp "$FW" "$_rn.new" || ! cp "$BIN/libcpaac.so" "$_sn.new" || ! cpaac_fw_known "$(sha256sum "$_rn.new" | cut -c1-64)"; then
    rm -f "$_rn.new" "$_sn.new"; echo "audio shim: staging into /run/.ndg_cp_fw failed - skipped" >>"$L"; return 1; fi
  mv -f "$_rn.new" "$_rn"; mv -f "$_sn.new" "$_sn"; chmod 755 "$_rn" "$_sn"
  smk '_' /run/.ndg_cp_fw "$_rn" "$_sn"
  cp_runfiles
  rm -f /run/iap2bt/also.done; cp_stage_preload
  mount --bind "$_sn" "$FW" 2>>"$L" || { echo "audio shim: bind FAILED - skipped" >>"$L"; return 1; }
  return 0
}
# Shared shim (CP_AA_PRELOAD=1, default): the AppProjection restart for the audio shim also loads the Android Auto helpers
# that this plug's settings want, so they are in the new process from its start instead of being ptrace-injected after it.
# libcpaac.so dlopen()s each path in $CPFW/also.list once liblinux-head-unit + libreceiver-lib are mapped (only names it
# knows, only from $CPFW), skips one that is already mapped, then writes /run/iap2bt/also.done "<pid> <n>". The arm scripts
# (wireless.sh S2, ev-model/arm.sh, aa-cluster-tbt/arm.sh) wait for that (_aa_pid.sh aa_shim_preload_wait), find the helper
# loaded and only re-arm it. An empty list = nothing preloaded: the injections work as before.
cp_runf(){ for _f in "$@"; do : >> "$_f"; chmod 666 "$_f"; smk '*' "$_f"; done; }
cp_fifo(){ [ -p "$1" ] || { rm -f "$1"; mkfifo "$1"; }; chmod 666 "$1"; smk '*' "$1"; }
cp_sv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
# The same gates as payload.sh's own launches: the wireless helper not on a Bluetooth-only head unit (pcb 11/12, vbtd-63),
# the EV model only on a car payload.sh accepted (EV_MODEL_OK=1 in /tmp/.ndg_car.conf). At plug the premount runs before the
# car is identified, so payload.sh calls cp_stage_preload again after that (only while the shim has not loaded them yet:
# it reads the list once, when AppProjection's receiver libraries are up).
cp_stage_preload(){
  _al=$CPFW/also.list; rm -f "$_al.new"
  [ "$(cp_sv CP_AA_PRELOAD)" = 0 ] && { rm -f "$_al"; echo "audio shim: CP_AA_PRELOAD=0 - Android Auto helpers are injected separately" >>"$L"; return 0; }
  _want=""; _pc=$(cp_sv AA_PRECOND)
  _pcb=$(tr -cd '0-9' < /sys/module/micom/parameters/pcb_version 2>/dev/null | head -c 4); _vb=$(basename "$(readlink -f /tmp/vbtd 2>/dev/null)" 2>/dev/null)
  case "$_pcb:$_vb" in 11:*|12:*|*:vbtd-63) ;; *) [ "$(cp_sv AA_WIRELESS_AUTO)" = 1 ] && _want="$_want ndg_aa_native.so";; esac
  [ "$(cp_sv AA_EV_MODEL)" = 1 ] && grep -qx 'EV_MODEL_OK=1' /tmp/.ndg_car.conf 2>/dev/null && _want="$_want ev_aa_model.so"
  { [ "$(cp_sv AA_CLUSTER_TBT)" = 1 ] || [ "$_pc" = 1 ] || [ "$_pc" = 2 ]; } && _want="$_want aa_nav.so"
  : > "$_al.new"; _got=""
  # the helpers' run files, made here as the arm scripts make them (world-writable, Smack '*'): a helper loaded by the shim
  # would otherwise create them itself with AppProjection's label, and the arm scripts (label '_') could not write them
  for _so in $_want; do case "$_so" in
    ndg_aa_native.so) mkdir -p /run/ndg_aa; chmod 777 /run/ndg_aa; : >> /run/ndg_aa/native.log; chmod 666 /run/ndg_aa/native.log
      smk '*' /run/ndg_aa /run/ndg_aa/native.log;;
    ev_aa_model.so) cp_runf /tmp/ev_aa_model.log /tmp/ev_aa_model.conf; cp_fifo /tmp/ev_aa_model.cmd;;
    aa_nav.so) cp_runf /tmp/aa_nav.log /tmp/aa_nav.log.1 /tmp/aa_nav.conf /tmp/.ndg_aa_nav.json; cp_fifo /tmp/aa_nav.cmd;; esac; done
  for _so in $_want; do
    [ -f "$BIN/$_so" ] || continue
    cp "$BIN/$_so" "$CPFW/$_so.new" && mv -f "$CPFW/$_so.new" "$CPFW/$_so" || { rm -f "$CPFW/$_so.new"; continue; }   # new inode: never rewrite a mapped .so
    chmod 755 "$CPFW/$_so"; smk '_' "$CPFW/$_so"; echo "$CPFW/$_so" >> "$_al.new"; _got="$_got $_so"
  done
  chmod 644 "$_al.new"; smk '_' "$_al.new"; mv -f "$_al.new" "$_al"
  echo "audio shim: Android Auto helpers loaded with it:${_got:- none}" >>"$L"
}
