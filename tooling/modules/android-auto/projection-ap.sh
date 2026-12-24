#!/bin/sh
# One RAM-only SoftAP/DHCP owner shared by Android Auto and CarPlay.
# acquire OWNER PID SSID PSK CHANNEL BUSYBOX HIDDEN
# release OWNER
# verify OWNER [PID]   rc 0 = the AP is really serving: wpa_supplicant + udhcpd alive, wlan0 in AP mode with our IP,
#                      AP-ENABLED logged, and OWNER's record present (and = PID if given). Prints what is missing.
# Bounded: no busybox `timeout` on the car, so slow vendor calls (systemctl/connmanctl) go through tmo(); process lookups
# use pidof + the candidates' cmdlines instead of a /proc walk (on-car the walk forked 2 processes per pid, printed
# "/proc/N/cmdline: No such file" for every short-lived pid, and with the rest took acquire to 7-30 s).
set +e
ROOT=${NDG_PJ_ROOT:-/run/ndg_projection_ap}   # (overridable for the host test only)
LOCK=/run/.ndg_projection_ap.lock
WLAN=wlan0
IP=10.10.0.1
usage(){ echo "usage: $0 acquire aa|carplay PID SSID PSK CHANNEL BUSYBOX [HIDDEN] | release aa|carplay | verify aa|carplay [PID] | guard"; exit 2; }
T0=$(cut -d' ' -f1 /proc/uptime 2>/dev/null | cut -d. -f1)
el(){ echo "$(( $(cut -d' ' -f1 /proc/uptime 2>/dev/null | cut -d. -f1) - ${T0:-0} ))"; }   # seconds since this call started
# tmo SECS CMD... : run CMD with a silent watchdog (no "Terminated" job notices in the caller's log)
tmo(){ _t=$1; shift; "$@" & _p=$!; ( sleep "$_t"; kill -9 "$_p" 2>/dev/null ) >/dev/null 2>&1 & _w=$!
  wait "$_p" 2>/dev/null; _r=$?; { kill "$_w"; wait "$_w"; } >/dev/null 2>&1; return "$_r"; }
# pids of processes named $1 (pidof) whose command line contains $2
pids_of(){ for _q in $(pidof "$1" 2>/dev/null); do case "$(tr '\000' ' ' 2>/dev/null <"/proc/$_q/cmdline")" in *"$2"*) echo "$_q";; esac; done; }
lock(){
  n=0
  while ! mkdir "$LOCK" 2>/dev/null; do
    p=$(cat "$LOCK/pid" 2>/dev/null)
    [ -n "$p" ] && [ -d "/proc/$p" ] || { rm -rf "$LOCK"; continue; }
    # up to 30 s: AA and CarPlay start together at plug, and one acquire can take ~10 s (was 10 s -> the 2nd one failed)
    n=$((n+1)); [ "$n" -lt 300 ] || { echo "AP supervisor lock timed out (held by pid $p)"; exit 1; }
    sleep 0.1
  done
  echo $$ > "$LOCK/pid"
  trap 'rm -rf "$LOCK"' EXIT; trap 'exit 1' HUP INT TERM
}
live_owners(){
  mkdir -p "$ROOT/owners"
  for f in "$ROOT"/owners/*; do
    [ -f "$f" ] || continue
    p=$(cat "$f" 2>/dev/null)
    [ -n "$p" ] && [ -d "/proc/$p" ] || { rm -f "$f"; continue; }
  done
  ls "$ROOT"/owners/* 2>/dev/null | sed -n '1p'
}
# same SSID/channel/key as the running AP
ap_same(){ [ "$(cat "$ROOT/ssid" 2>/dev/null)" = "$1" ] && [ "$(cat "$ROOT/channel" 2>/dev/null)" = "$2" ] && [ "$(cat "$ROOT/psk" 2>/dev/null)" = "$3" ]; }
# both daemons of the running AP alive (udhcpd too: without it the phone stalls at "Obtaining IP address")
ap_alive(){ p=$(cat "$ROOT/wpa.pid" 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null || return 1
  p=$(cat "$ROOT/udhcpd.pid" 2>/dev/null); [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }
ap_up(){ ap_same "$@" && ap_alive; }
ap_down(){
  # $1 = quick: the AP is rebuilt right after (acquire) -> skip handing wlan0 back to connman/supplicantmanager, which
  # start_ap would stop again at once (on-car that round trip was unbounded and part of the 7-30 s acquire)
  [ -f "$ROOT/udhcpd.pid" ] && kill "$(cat "$ROOT/udhcpd.pid" 2>/dev/null)" 2>/dev/null
  [ -f "$ROOT/wpa.pid" ] && kill "$(cat "$ROOT/wpa.pid" 2>/dev/null)" 2>/dev/null
  for p in $(pids_of wpa_supplicant "$ROOT/wpa.conf") $(pids_of busybox "udhcpd -f $ROOT/udhcpd.conf") $(pids_of ndg_busybox "udhcpd -f $ROOT/udhcpd.conf") $(pids_of udhcpd "$ROOT/udhcpd.conf"); do
    kill "$p" 2>/dev/null
  done
  while iptables -D INPUT -i "$WLAN" -p udp --dport 67 -j ACCEPT 2>/dev/null; do :; done
  radio_post
  ip addr flush dev "$WLAN" 2>/dev/null
  ip link set "$WLAN" down 2>/dev/null
  iw dev "$WLAN" set type managed 2>/dev/null
  ip link set "$WLAN" up 2>/dev/null
  if [ "$1" = quick ]; then   # keep owners/ (another projection's reference survives a same-config rebuild)
    for f in "$ROOT"/* "$ROOT"/.[!.]*; do [ -e "$f" ] && [ "$f" != "$ROOT/owners" ] && rm -rf "$f"; done
    echo "previous projection AP state cleared (rebuilding)"; return 0; fi
  # both at once (Oldcustard 59baa46): on 260319 connmanctl can answer 'Method ... doesn't exist' and then hang until
  # its timeout; the client hand-back no longer waits for it in series
  ( tmo 3 connmanctl enable wifi >/dev/null 2>&1 ) & _cm=$!; tmo 6 systemctl start supplicantmanager.path >/dev/null 2>&1; wait "$_cm" 2>/dev/null
  rm -rf "$ROOT"; echo "shared projection AP stopped; wlan0 returned to managed mode"
}
# regulatory country: projection-config.sh decides it (PT unless ndg-projection.conf COUNTRY= / AA_AP_COUNTRY)
ap_country(){ _c=${PROJ_COUNTRY:-$(cat /tmp/.ndg_ap_country 2>/dev/null)}; case "$_c" in [A-Z][A-Z]) echo "$_c";; *) echo PT;; esac; }
# a home-Wi-Fi client unit that some installs add (wifi-connect.service; not part of NDG) would take wlan0 back from the
# AP: stop it while a projection owns the radio (Oldcustard 59baa46 ap_guard). Absent unit = nothing happens.
# udhcpd for the AP ($bb = the stick's busybox when there is one); pid in $ROOT/udhcpd.pid
dhcp_up(){
  if [ -x "${bb:-}" ]; then "$bb" udhcpd -f "$ROOT/udhcpd.conf" >>"$ROOT/dhcp.log" 2>&1 &
  elif command -v udhcpd >/dev/null 2>&1; then udhcpd -f "$ROOT/udhcpd.conf" >>"$ROOT/dhcp.log" 2>&1 &
  else echo "no udhcpd binary available"; return 1; fi
  echo $! > "$ROOT/udhcpd.pid"; }
client_guard(){ command -v systemctl >/dev/null 2>&1 || return 0
  tmo 3 systemctl is-active wifi-connect.service >/dev/null 2>&1 || return 0
  tmo 10 systemctl stop wifi-connect.service >/dev/null 2>&1; echo "ap: stopped wifi-connect.service (a home-Wi-Fi client would take wlan0 back)"; }
# PROJ_AP_WIDE (default 1): 802.11ac 80 MHz (VHT80, HT40 under it) instead of 20 MHz: about 4x the PHY rate for AA / CarPlay
# video (after addioCable: p2p_go_ht40 / p2p_go_vht in the mode=2 config). If the AP does not come up that way it is started
# again at 20 MHz in the same acquire (logged). 0 = always 20 MHz (as before).
ap_wide(){ [ "${PJ_WIDE:-$(sed -n 's/^PROJ_AP_WIDE=\([01]\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)}" != 0 ]; }
# AA_NET_TUNE (default 1): socket buffer ceilings big enough for the native helper's 2 MB :5288 receive buffer, and the Wi-Fi
# chip's channel-interference mitigation off (the AP's channel is fixed; chanim moves were followed by video stalls in
# addioCable's traces). 0 = leave both alone.
net_tune(){
  [ "$(sed -n 's/^AA_NET_TUNE=\([01]\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)" = 0 ] && return 0
  for _k in rmem_max wmem_max; do _v=$(cat /proc/sys/net/core/$_k 2>/dev/null); [ "${_v:-0}" -lt 4194304 ] && echo 4194304 > /proc/sys/net/core/$_k 2>/dev/null; done
  if command -v wl >/dev/null 2>&1; then _cr=$(tmo 4 wl -i "$WLAN" chanim_mode 0 2>&1)
  elif [ -x "${NDG_CODE:-/nonexistent}/bin/iap2bt" ]; then _cr=$(tmo 4 "$NDG_CODE/bin/iap2bt" wlcmd "$WLAN" chanim_mode 0 2>&1)
  else _cr="no wl / iap2bt"; fi
  echo "ap: net tune: rmem_max $(cat /proc/sys/net/core/rmem_max 2>/dev/null) wmem_max $(cat /proc/sys/net/core/wmem_max 2>/dev/null); chanim_mode 0: $(echo "$_cr" | tr '\n' ' ' | cut -c1-120)"
}
# Untested radio settings (only with AA_NET_TUNE on AND Untested features on; after addioCable's findings on the same
# Broadcom chip, not seen on our car): the Wi-Fi Direct part of wpa_supplicant off (its background scans), U-APSD power save
# off for the AP (its video / voice queues stalled for seconds), no off-channel scans while the AP runs, and on a European
# head unit on channels 149-161 a 40 MHz AP instead of 80 MHz: 80 MHz there reaches 5815 MHz, into the road-toll band
# (5795-5815 MHz), which punched holes in the stream under toll gantries. radio_post puts the chip's settings back.
radio_untested(){ [ "$(sed -n 's/^AA_NET_TUNE=\([01]\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)" != 0 ] && grep -q '^TRY_UNTESTED=1' /tmp/.ndg_settings.conf 2>/dev/null && command -v wl >/dev/null 2>&1; }
radio_eu(){ if [ -n "${PJ_EU:-}" ]; then [ "$PJ_EU" = 1 ]; else grep -q '\.EUR\.' /etc/version.txt 2>/dev/null || [ -e /app/bin/AppEURadio ]; fi; }
# radio_width WIDE CH -> 80 | 40 | 20: what start_ap1 asks for
radio_width(){ [ "$1" = 1 ] || { echo 20; return; }; if radio_untested && radio_eu && [ "$2" -ge 149 ]; then echo 40; else echo 80; fi; }
radio_pre(){   # $1 = width (80/40/20). mpc 0 before 'down': without the chip clock bw_cap answers "clock not active"
  radio_untested || return 0
  tmo 3 wl -i "$WLAN" mpc 0 >/dev/null 2>&1; tmo 3 wl -i "$WLAN" down >/dev/null 2>&1; tmo 3 wl -i "$WLAN" mpc 0 >/dev/null 2>&1
  if [ "$1" = 40 ]; then tmo 3 wl -i "$WLAN" bw_cap 5g 0x3 >/dev/null 2>&1; tmo 3 wl -i "$WLAN" vhtmode 0 >/dev/null 2>&1; echo 40 > "$ROOT/radio_bw" 2>/dev/null; fi
  tmo 3 wl -i "$WLAN" wme_apsd 0 >/dev/null 2>&1; tmo 3 wl -i "$WLAN" scansuppress 1 >/dev/null 2>&1
  tmo 3 wl -i "$WLAN" up >/dev/null 2>&1; tmo 3 wl -i "$WLAN" mpc 0 >/dev/null 2>&1
  : > "$ROOT/radio_untested" 2>/dev/null
  echo "ap: radio (untested settings): width $1 MHz; bw_cap $(tmo 3 wl -i "$WLAN" bw_cap 5g 2>&1 | tr '\n' ' ' | cut -c1-20) vhtmode $(tmo 3 wl -i "$WLAN" vhtmode 2>&1 | tr '\n' ' ' | cut -c1-12) wme_apsd $(tmo 3 wl -i "$WLAN" wme_apsd 2>&1 | tr '\n' ' ' | cut -c1-12) scansuppress $(tmo 3 wl -i "$WLAN" scansuppress 2>&1 | tr '\n' ' ' | cut -c1-12) mpc $(tmo 3 wl -i "$WLAN" mpc 2>&1 | tr '\n' ' ' | cut -c1-12)"
}
radio_post(){   # the chip as the factory leaves it, before wlan0 goes back to the home-Wi-Fi client
  [ -f "$ROOT/radio_untested" ] && command -v wl >/dev/null 2>&1 || return 0
  tmo 3 wl -i "$WLAN" scansuppress 0 >/dev/null 2>&1
  tmo 3 wl -i "$WLAN" down >/dev/null 2>&1
  [ -f "$ROOT/radio_bw" ] && { tmo 3 wl -i "$WLAN" bw_cap 5g 0x7 >/dev/null 2>&1; tmo 3 wl -i "$WLAN" vhtmode 1 >/dev/null 2>&1; }
  tmo 3 wl -i "$WLAN" wme_apsd 1 >/dev/null 2>&1; tmo 3 wl -i "$WLAN" mpc 1 >/dev/null 2>&1; tmo 3 wl -i "$WLAN" up >/dev/null 2>&1
  rm -f "$ROOT/radio_untested" "$ROOT/radio_bw"; echo "ap: radio settings put back (scans, U-APSD, 80 MHz capability, power save)"
}
start_ap(){
  if ap_wide && start_ap1 "$@" 1; then return 0; fi
  ap_wide && { echo "ap: 80 MHz start failed - retrying at 20 MHz (PROJ_AP_WIDE=0 skips the 80 MHz attempt)"; _k=$(cat "$ROOT/wpa.pid" 2>/dev/null); [ -n "$_k" ] && kill -9 "$_k" 2>/dev/null; sleep 0.5; }
  start_ap1 "$@" 0
}
start_ap1(){
  ssid=$1; psk=$2; ch=$3; bb=$4; hidden=${5:-0}; wide=${6:-0}; freq=$((5000 + ch * 5))
  [ -d "/sys/class/net/$WLAN" ] || { grep -qi bcmdhd /proc/modules 2>/dev/null || modprobe bcmdhd 2>/dev/null; n=0; while [ ! -d "/sys/class/net/$WLAN" ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n+1)); done; }
  [ -d "/sys/class/net/$WLAN" ] || { echo "no wlan0 device"; return 1; }
  command -v wl >/dev/null 2>&1 && { tmo 4 wl -i "$WLAN" country "$(ap_country)" >/dev/null 2>&1; [ "$wide" = 1 ] || tmo 4 wl -i "$WLAN" chanspec "$ch/20" >/dev/null 2>&1; }
  tmo 8 systemctl stop supplicantmanager.path supplicantmanager.service >/dev/null 2>&1
  client_guard
  _k=$(pidof wpa_supplicant 2>/dev/null); [ -n "$_k" ] && kill -9 $_k 2>/dev/null
  echo "ap: client Wi-Fi stopped (+$(el)s)"
  # wait for the killed client to go (was a blind 1 s)
  _n=0; while [ -n "$(pidof wpa_supplicant 2>/dev/null)" ] && [ "$_n" -lt 8 ]; do sleep 0.25; _n=$((_n+1)); done
  _bw=$(radio_width "$wide" "$ch"); radio_pre "$_bw"
  ip link set "$WLAN" down 2>/dev/null
  iw dev "$WLAN" set type __ap 2>/dev/null || { echo "iw could not set wlan0 to AP mode"; return 1; }
  ip link set "$WLAN" up 2>/dev/null
  ip addr flush dev "$WLAN" 2>/dev/null
  ip addr add "$IP/24" dev "$WLAN" 2>/dev/null || { echo "could not assign $IP to wlan0"; return 1; }
  mkdir -p "$ROOT/ctrl" "$ROOT/owners"
  _wl=""; [ "$_bw" = 80 ] && _wl="p2p_go_ht40=1
p2p_go_vht=1"
  [ "$_bw" = 40 ] && _wl="p2p_go_ht40=1"
  radio_untested && _wl="p2p_disabled=1
$_wl"
  cat > "$ROOT/wpa.conf" <<EOF
ctrl_interface=$ROOT/ctrl
ap_scan=2
$_wl
max_num_sta=2
network={
 ssid="$ssid"
 mode=2
 frequency=$freq
 key_mgmt=WPA-PSK
 proto=RSN
 pairwise=CCMP
 group=CCMP
 psk="$psk"
 ignore_broadcast_ssid=$hidden
}
EOF
  chmod 600 "$ROOT/wpa.conf"; chmod 700 "$ROOT"
  : > "$ROOT/wpa.log"
  wpa_supplicant -t -Dnl80211 -i"$WLAN" -c"$ROOT/wpa.conf" >>"$ROOT/wpa.log" 2>&1 & echo $! > "$ROOT/wpa.pid"
  n=0; while [ "$n" -lt 40 ]; do   # up to 10 s
    grep -q AP-ENABLED "$ROOT/wpa.log" 2>/dev/null && break
    kill -0 "$(cat "$ROOT/wpa.pid")" 2>/dev/null || { echo "wpa_supplicant exited: $(tail -n 8 "$ROOT/wpa.log")"; return 1; }
    sleep 0.25; n=$((n+1))
  done
  grep -q AP-ENABLED "$ROOT/wpa.log" 2>/dev/null || { echo "wpa_supplicant did not report AP-ENABLED within 10 s: $(tail -n 4 "$ROOT/wpa.log" | tr '\n' ' ')"; return 1; }
  echo "ap: AP-ENABLED (+$(el)s, $([ "$_bw" = 20 ] && echo "20 MHz" || echo "$_bw MHz requested"))"
  net_tune
  # what the radio is really doing (drops were tied to the country / channel on one car, PR #17): country asked for and
  # read back, channel width and transmit power
  _rc="no wl"; command -v wl >/dev/null 2>&1 && _rc=$(tmo 4 wl -i "$WLAN" country 2>&1 | tr '\n' ' ' | cut -c1-40)
  # `iw dev info` prints no channel / txpower line on the car (every plug logged an empty tail): ask the driver instead
  _rw=$(tmo 4 iw dev "$WLAN" info 2>/dev/null | grep -E 'channel|txpower' | tr -s ' \t\n' ' ' | cut -c1-120)
  [ -n "$_rw" ] || { command -v wl >/dev/null 2>&1 && _rw="chanspec $(tmo 4 wl -i "$WLAN" chanspec 2>&1 | tr '\n' ' ' | cut -c1-30), txpwr $(tmo 4 wl -i "$WLAN" txpwr1 2>&1 | tr '\n' ' ' | cut -c1-60)"; }
  echo "ap: radio: country asked $(ap_country), reports ${_rc}; ${_rw}"
  printf 'start 10.10.0.10\nend 10.10.0.50\ninterface %s\nlease_file %s/leases\nopt router %s\nopt dns %s\nopt subnet 255.255.255.0\nopt lease 3600\n' "$WLAN" "$ROOT" "$IP" "$IP" > "$ROOT/udhcpd.conf"
  # udhcpd exits at once when $IP is missing from wlan0, and the car's own Wi-Fi client can flush it between
  # AP-ENABLED and here: the phone then joins the AP but never gets an address (WifiConnectStatus -11).
  # Re-add it right before udhcpd; the guard restarts a udhcpd that died later. (Oldcustard 0540683)
  ip -4 addr show "$WLAN" 2>/dev/null | grep -q "inet $IP/" || { ip addr add "$IP/24" dev "$WLAN" 2>/dev/null; echo "ap: re-added $IP on $WLAN before udhcpd (flushed after AP-ENABLED)"; }
  printf '%s\n' "$bb" > "$ROOT/udhcpd.bb"
  dhcp_up || return 1
  sleep 0.25; kill -0 "$(cat "$ROOT/udhcpd.pid")" 2>/dev/null || { echo "udhcpd exited: $(tail -n 4 "$ROOT/dhcp.log" 2>/dev/null | tr '\n' ' ')"; return 1; }
  iptables -I INPUT 1 -i "$WLAN" -p udp --dport 67 -j ACCEPT 2>/dev/null
  printf '%s\n' "$ssid" > "$ROOT/ssid"; printf '%s\n' "$psk" > "$ROOT/psk"; printf '%s\n' "$ch" > "$ROOT/channel"
  _bs=$(tr 'A-F' 'a-f' < /sys/class/net/$WLAN/address 2>/dev/null); . "$(dirname "$0")/../_privacy.sh" 2>/dev/null && _bs=$(ndg_hash "$_bs" mac)   # PRIVACY: the car's Wi-Fi MAC
  echo "shared AP ready: $ssid channel=$ch bssid=$_bs ip=$IP"
}

case "$1" in
  acquire)
    [ "$#" -ge 7 ] || usage
    owner=$2; opid=$3; ssid=$4; psk=$5; ch=$6; bb=$7; hidden=${8:-0}
    case "$owner" in aa|carplay) ;; *) usage;; esac
    case "$ch" in 36|40|44|48|149|153|157|161) ;; *) echo "unsupported shared AP channel: $ch"; exit 2;; esac
    [ ${#psk} -ge 8 ] || { echo "shared AP PSK is too short"; exit 2; }
    lock; mkdir -p "$ROOT/owners"
    if ap_up "$ssid" "$ch" "$psk"; then echo "ap: shared AP already up - adding $owner"
    else
      live_owners >/dev/null
      if [ -n "$(live_owners)" ] && ! ap_same "$ssid" "$ch" "$psk"; then echo "AP already owned with different config; refusing to interrupt the other projection"; exit 1; fi
      [ -n "$(live_owners)" ] && echo "ap: same-config AP of $(ls "$ROOT"/owners 2>/dev/null | tr '\n' ' ')is not healthy - rebuilding it"
      [ -d "$ROOT" ] && ap_down quick >/dev/null 2>&1
      mkdir -p "$ROOT/owners"
      start_ap "$ssid" "$psk" "$ch" "$bb" "$hidden" || { echo "ap: start failed after $(el)s"; ap_down >/dev/null 2>&1; exit 1; }
    fi
    echo "$opid" > "$ROOT/owners/$owner"; chmod 600 "$ROOT/owners/$owner"
    echo "AP acquired by $owner (pid $opid) in $(el)s";;
  guard)   # cheap re-check while the AP is up: home client stopped again, our address still on wlan0
    [ -f "$ROOT/wpa.pid" ] || { echo "guard: no shared AP up"; exit 0; }
    client_guard
    ip -4 addr show "$WLAN" 2>/dev/null | grep -q "inet $IP/" || { ip addr add "$IP/24" dev "$WLAN" 2>/dev/null; echo "guard: re-added $IP on $WLAN (another client flushed it)"; }
    # a dead udhcpd = the phone can join but gets no address (Oldcustard 0540683)
    if [ -f "$ROOT/udhcpd.conf" ] && ! kill -0 "$(cat "$ROOT/udhcpd.pid" 2>/dev/null)" 2>/dev/null; then
      bb=$(cat "$ROOT/udhcpd.bb" 2>/dev/null); dhcp_up && echo "guard: restarted udhcpd (it had exited: $(tail -n 2 "$ROOT/dhcp.log" 2>/dev/null | tr '\n' ' '))"; fi
    exit 0;;
  verify)
    [ "$#" -ge 2 ] || usage; owner=$2; opid=${3:-}
    case "$owner" in aa|carplay) ;; *) usage;; esac
    bad=""
    p=$(cat "$ROOT/wpa.pid" 2>/dev/null); { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; } || bad="$bad wpa_supplicant-not-running"
    p=$(cat "$ROOT/udhcpd.pid" 2>/dev/null); { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; } || bad="$bad udhcpd-not-running"
    grep -q AP-ENABLED "$ROOT/wpa.log" 2>/dev/null || bad="$bad no-AP-ENABLED"
    # the last AP state change in the log must be ENABLED (an AP-DISABLED after it = the AP went away)
    [ "$(grep -o 'AP-ENABLED\|AP-DISABLED' "$ROOT/wpa.log" 2>/dev/null | tail -n 1)" = AP-DISABLED ] && bad="$bad AP-DISABLED-after-enable"
    if command -v iw >/dev/null 2>&1; then tmo 4 iw dev "$WLAN" info 2>/dev/null | grep -q 'type AP' || bad="$bad $WLAN-not-in-AP-mode"; fi
    ip -4 addr show "$WLAN" 2>/dev/null | grep -q "inet $IP/" || bad="$bad no-$IP-on-$WLAN"
    o=$(cat "$ROOT/owners/$owner" 2>/dev/null); [ -n "$o" ] || bad="$bad no-$owner-owner-record"
    [ -n "$opid" ] && [ -n "$o" ] && [ "$o" != "$opid" ] && bad="$bad owner-record-is-$o-not-$opid"
    if [ -n "$bad" ]; then echo "AP verify FAILED:$bad"; exit 1; fi
    echo "AP verified: wpa_supplicant + udhcpd up, $WLAN in AP mode at $IP, $(sed -n 1p "$ROOT/ssid" 2>/dev/null) owned by $owner";;
  release)
    [ "$#" -eq 2 ] || usage; owner=$2
    case "$owner" in aa|carplay) ;; *) usage;; esac
    lock; rm -f "$ROOT/owners/$owner"; live_owners >/dev/null
    if [ -n "$(live_owners)" ]; then echo "AP kept for active projection(s): $(ls "$ROOT"/owners 2>/dev/null | tr '\n' ' ')"
    elif [ -d "$ROOT" ]; then ap_down
    else echo "shared projection AP already stopped"; fi;;
  *) usage;;
esac
