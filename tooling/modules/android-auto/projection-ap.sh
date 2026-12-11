#!/bin/sh
# One RAM-only SoftAP/DHCP owner shared by Android Auto and CarPlay.
# acquire OWNER PID SSID PSK CHANNEL BUSYBOX HIDDEN
# release OWNER
set +e
ROOT=/run/ndg_projection_ap
LOCK=/run/.ndg_projection_ap.lock
WLAN=wlan0
IP=10.10.0.1
usage(){ echo "usage: $0 acquire aa|carplay PID SSID PSK CHANNEL BUSYBOX [HIDDEN] | release aa|carplay"; exit 2; }
lock(){
  n=0
  while ! mkdir "$LOCK" 2>/dev/null; do
    p=$(cat "$LOCK/pid" 2>/dev/null)
    [ -n "$p" ] && [ -d "/proc/$p" ] || { rm -rf "$LOCK"; continue; }
    n=$((n+1)); [ "$n" -lt 100 ] || { echo "AP supervisor lock timed out"; exit 1; }
    sleep 0.1
  done
  echo $$ > "$LOCK/pid"
  trap 'rm -rf "$LOCK"' EXIT HUP INT TERM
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
ap_up(){
  p=$(cat "$ROOT/wpa.pid" 2>/dev/null)
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null && [ "$(cat "$ROOT/ssid" 2>/dev/null)" = "$1" ] && \
    [ "$(cat "$ROOT/channel" 2>/dev/null)" = "$2" ] && [ "$(cat "$ROOT/psk" 2>/dev/null)" = "$3" ]
}
ap_down(){
  [ -f "$ROOT/udhcpd.pid" ] && kill "$(cat "$ROOT/udhcpd.pid" 2>/dev/null)" 2>/dev/null
  [ -f "$ROOT/wpa.pid" ] && kill "$(cat "$ROOT/wpa.pid" 2>/dev/null)" 2>/dev/null
  for p in /proc/[0-9]*; do
    c=$(tr '\000' ' ' <"$p/cmdline" 2>/dev/null)
    case "$c" in *"$ROOT/wpa.conf"*) kill "${p#/proc/}" 2>/dev/null;; *"udhcpd $ROOT/udhcpd.conf"*) kill "${p#/proc/}" 2>/dev/null;; esac
  done
  while iptables -D INPUT -i "$WLAN" -p udp --dport 67 -j ACCEPT 2>/dev/null; do :; done
  ip addr flush dev "$WLAN" 2>/dev/null
  ip link set "$WLAN" down 2>/dev/null
  iw dev "$WLAN" set type managed 2>/dev/null
  ip link set "$WLAN" up 2>/dev/null
  T="$(command -v timeout 2>/dev/null)"
  if [ -n "$T" ]; then timeout 6 connmanctl enable wifi >/dev/null 2>&1; timeout 6 systemctl start supplicantmanager.path >/dev/null 2>&1
  else connmanctl enable wifi >/dev/null 2>&1; systemctl start supplicantmanager.path >/dev/null 2>&1; fi
  rm -rf "$ROOT"; echo "shared projection AP stopped; wlan0 returned to managed mode"
}
start_ap(){
  ssid=$1; psk=$2; ch=$3; bb=$4; hidden=${5:-0}; freq=$((5000 + ch * 5))
  [ -d "/sys/class/net/$WLAN" ] || { grep -qi bcmdhd /proc/modules 2>/dev/null || modprobe bcmdhd 2>/dev/null; n=0; while [ ! -d "/sys/class/net/$WLAN" ] && [ "$n" -lt 30 ]; do sleep 1; n=$((n+1)); done; }
  [ -d "/sys/class/net/$WLAN" ] || { echo "no wlan0 device"; return 1; }
  command -v wl >/dev/null 2>&1 && { wl -i "$WLAN" country PT >/dev/null 2>&1; wl -i "$WLAN" chanspec "$ch/20" >/dev/null 2>&1; }
  systemctl stop supplicantmanager.path supplicantmanager.service >/dev/null 2>&1
  for p in /proc/[0-9]*; do c=$(tr '\000' ' ' <"$p/cmdline" 2>/dev/null); case "$c" in *wpa_supplicant*) kill -9 "${p#/proc/}" 2>/dev/null;; esac; done
  sleep 1
  ip link set "$WLAN" down 2>/dev/null
  iw dev "$WLAN" set type __ap 2>/dev/null || { echo "iw could not set wlan0 to AP mode"; return 1; }
  ip link set "$WLAN" up 2>/dev/null
  ip addr flush dev "$WLAN" 2>/dev/null
  ip addr add "$IP/24" dev "$WLAN" 2>/dev/null || { echo "could not assign $IP to wlan0"; return 1; }
  mkdir -p "$ROOT/ctrl" "$ROOT/owners"
  cat > "$ROOT/wpa.conf" <<EOF
ctrl_interface=$ROOT/ctrl
ap_scan=2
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
  wpa_supplicant -Dnl80211 -i"$WLAN" -c"$ROOT/wpa.conf" >>"$ROOT/wpa.log" 2>&1 & echo $! > "$ROOT/wpa.pid"
  n=0; while [ "$n" -lt 20 ]; do
    grep -q AP-ENABLED "$ROOT/wpa.log" 2>/dev/null && break
    kill -0 "$(cat "$ROOT/wpa.pid")" 2>/dev/null || { echo "wpa_supplicant exited: $(tail -n 8 "$ROOT/wpa.log")"; return 1; }
    sleep 0.25; n=$((n+1))
  done
  grep -q AP-ENABLED "$ROOT/wpa.log" 2>/dev/null || { echo "wpa_supplicant did not report AP-ENABLED"; return 1; }
  printf 'start 10.10.0.10\nend 10.10.0.50\ninterface %s\nlease_file %s/leases\nopt router %s\nopt dns %s\nopt subnet 255.255.255.0\nopt lease 3600\n' "$WLAN" "$ROOT" "$IP" "$IP" > "$ROOT/udhcpd.conf"
  if [ -x "$bb" ]; then "$bb" udhcpd -f "$ROOT/udhcpd.conf" >>"$ROOT/dhcp.log" 2>&1 &
  elif command -v udhcpd >/dev/null 2>&1; then udhcpd -f "$ROOT/udhcpd.conf" >>"$ROOT/dhcp.log" 2>&1 &
  else echo "no udhcpd binary available"; return 1; fi
  echo $! > "$ROOT/udhcpd.pid"
  iptables -I INPUT 1 -i "$WLAN" -p udp --dport 67 -j ACCEPT 2>/dev/null
  printf '%s\n' "$ssid" > "$ROOT/ssid"; printf '%s\n' "$psk" > "$ROOT/psk"; printf '%s\n' "$ch" > "$ROOT/channel"
  echo "shared AP ready: $ssid channel=$ch bssid=$(tr 'A-F' 'a-f' < /sys/class/net/$WLAN/address 2>/dev/null) ip=$IP"
}

case "$1" in
  acquire)
    [ "$#" -ge 7 ] || usage
    owner=$2; opid=$3; ssid=$4; psk=$5; ch=$6; bb=$7; hidden=${8:-0}
    case "$owner" in aa|carplay) ;; *) usage;; esac
    case "$ch" in 36|40|44|48|149|153|157|161) ;; *) echo "unsupported shared AP channel: $ch"; exit 2;; esac
    [ ${#psk} -ge 8 ] || { echo "shared AP PSK is too short"; exit 2; }
    lock; mkdir -p "$ROOT/owners"
    if ap_up "$ssid" "$ch" "$psk"; then :
    else
      live_owners >/dev/null
      if [ -n "$(live_owners)" ]; then echo "AP already owned with different config; refusing to interrupt the other projection"; exit 1; fi
      [ -d "$ROOT" ] && ap_down >/dev/null 2>&1
      mkdir -p "$ROOT/owners"
      start_ap "$ssid" "$psk" "$ch" "$bb" "$hidden" || { ap_down >/dev/null 2>&1; exit 1; }
    fi
    echo "$opid" > "$ROOT/owners/$owner"; chmod 600 "$ROOT/owners/$owner"
    echo "AP acquired by $owner (pid $opid)";;
  release)
    [ "$#" -eq 2 ] || usage; owner=$2
    case "$owner" in aa|carplay) ;; *) usage;; esac
    lock; rm -f "$ROOT/owners/$owner"; live_owners >/dev/null
    if [ -n "$(live_owners)" ]; then echo "AP kept for active projection(s): $(ls "$ROOT"/owners 2>/dev/null | tr '\n' ' ')"
    elif [ -d "$ROOT" ]; then ap_down
    else echo "shared projection AP already stopped"; fi;;
  *) usage;;
esac
