#!/bin/sh
# Second Wi-Fi link engine (module ssh, developer tool): up | down | toggle | status | watch
#
# CONCURRENT AP + STA: the projection hotspot keeps wlan0 and a SECOND interface (wlan1) joins the home network as a
# client, so the unit has 10.10.0.1 (phone) and a home address at once: SSH over home Wi-Fi while Android Auto runs.
# The driver advertises it (`iw list`: AP <= 2, managed <= 2, total <= 4, #channels <= 2); the firmware still has to
# accept the extra interface while the AP is up, and `up` says so plainly when it does not.
#
# From Oldcustard's wifi-dual.sh (5f1edfd, e541f6a). On an IONIQ 6 it worked once and failed once (out of range?), and
# on a drive the client's channel switches dropped Android Auto: so it is OFF by default (WIFI_DUAL=0) and a developer
# tool. Adapted here: networks + SSH key from ndg-private.conf (as the plug-time client, via _home_wifi.sh) instead of his
# install's own wifi.conf; SSH = NDG's dropbear on :22 (a second one bound to wlan1's address if the plug's is not running);
# the failure dump goes through the privacy filter; the stop flag is wireless AA's own (_aa_state.sh).
#
#   watch   started by android-auto/wireless-start.sh when DEBUG_TOOLS=1 and WIFI_DUAL=1: waits for the hotspot, settles
#           20 s, brings wlan1 up and keeps it up while the hotspot lives; exits with the hotspot or on a stop; gives up
#           after 5 failures.
#   toggle  the Wi-Fi / SSH page's button (wifi-dual.sh): up if absent, else down.
# RAM-only: /tmp/.ndg_dual_*, one interface, iptables rules removed by `down`. Reboot = nothing left.
NDG_NO_SBUS=1; . "$(dirname "$0")/../_common.sh"
. "$NDG_MODS/_watcher.sh"
ndg_watcher_configure /tmp/.ndg_dual_watch "$0" 1 watch || exit 1
NDG_HW_LIB=1; . "$NDG_DIR/_home_wifi.sh"; NDG_HW_LIB=0
W=/tmp/.ndg; BIN="$NDG_CODE/bin"; [ -d "$BIN" ] || BIN="$NDG_CODE"; HERE="$USB_ROOT"; mkdir -p "$W"
AA_STOPF=/tmp/.ndg_aa_stop; [ -f "$NDG_MODS/android-auto/_aa_state.sh" ] && . "$NDG_MODS/android-auto/_aa_state.sh"
W0=wlan0; I=wlan1; PORT=22
LOGF=/tmp/.ndg_dual.log
WPACONF=/tmp/.ndg_dual_wpa.conf
WCTL=/run/wpa_supplicant_dual
DHCONF=/tmp/.ndg_dual_udhcpc.sh
SSHPID=/tmp/.ndg_dual_ssh.pid
IPT=""; for p in /usr/sbin/iptables /sbin/iptables /usr/bin/iptables; do [ -x "$p" ] && { IPT="$p"; break; }; done
# a DHCP client: the car's own, else a busybox that has the applet (the stick's static one, staged by wireless AA)
# ("$BIN/ndg_busybox" by that name never worked: busybox only runs `<self> udhcpc` when its own name starts with busybox)
[ -f "$BIN/ndg_busybox" ] && [ ! -x "$W/busybox" ] && cp "$BIN/ndg_busybox" "$W/busybox" 2>/dev/null && chmod 0755 "$W/busybox"
DHC=$(hw_dhc)

# RAM log (wpa_supplicant's own lines, may name the network) + this run's scrubbed log on the stick + stdout (tap log)
say(){ echo "$(cut -d' ' -f1 /proc/uptime 2>/dev/null) $*" >>"$LOGF" 2>/dev/null; echo "$*" | ndg_scrub >>"$L"; echo "$*" | ndg_scrub; }
type_of(){ iw dev "$1" info 2>/dev/null | sed -n 's/.*type \([A-Za-z_]*\).*/\1/p'; }
ip4(){ ip -4 -o addr show dev "$1" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/[0-9]*.*/\1/p' | head -n 1; }
wstate(){ wpa_cli -p "$WCTL" -i "$I" status 2>/dev/null | sed -n "s/^$1=//p" | head -n 1; }
creds(){ hw_conf >/dev/null 2>&1
  [ -n "$SSID0$SSID$SSID2" ] || { say "REFUSED: no networks in ndg-private.conf (the home-Wi-Fi client is not set up)"; return 1; }; }
if_add(){
  iw dev "$W0" interface add "$I" type managed 2>>"$LOGF" && return 0
  say "adding $I on $W0 failed, retrying on the phy"
  iw phy phy0 interface add "$I" type managed 2>>"$LOGF" && return 0
  return 1
}
stop_client(){ # only OUR supplicant / DHCP client on the second interface
  for _q in $(pidof wpa_supplicant 2>/dev/null) $(pidof udhcpc 2>/dev/null) $(pidof busybox 2>/dev/null) $(pidof ndg_busybox 2>/dev/null); do
    case "$({ tr '\0' ' ' <"/proc/$_q/cmdline"; } 2>/dev/null)" in *"$WPACONF"*|*"udhcpc -i $I "*) kill "$_q" 2>/dev/null;; esac
  done; }
# the RAM log (supplicant errors) is lost at power-off: on a failure put it, with the radio state, into this run's folder on
# the stick, through the privacy filter (MACs, network names, addresses hashed; LOG_RAW=1 keeps them)
fail_dump(){
  { echo "### wifi-dual failure dump  uptime $(cut -d' ' -f1 /proc/uptime 2>/dev/null) s"
    echo "--- $LOGF"; tail -n 60 "$LOGF" 2>/dev/null
    echo "--- iw dev"; iw dev 2>&1
    echo "--- iw phy (first lines)"; iw phy 2>&1 | sed -n '1,40p'
    echo "--- ip -o addr"; ip -o addr 2>&1
    echo "--- wpa_cli status ($I)"; wpa_cli -p "$WCTL" -i "$I" status 2>&1
    echo "--- wpa_supplicant processes"; for _q in $(pidof wpa_supplicant 2>/dev/null); do echo "$_q $({ tr '\0' ' ' <"/proc/$_q/cmdline"; } 2>/dev/null)"; done
    echo "--- dmesg tail"; dmesg 2>/dev/null | tail -n 40
  } 2>&1 | ndg_scrub > "$OUT/wifi-dual-fail.log"; sync 2>/dev/null
  say "details: $OUT/wifi-dual-fail.log"; }

up(){
  creds || return 1
  # already serving? (the supervisor calls this every few seconds)
  if [ -d "/sys/class/net/$I" ] && [ -n "$(ip4 $I)" ] && [ "$(wstate wpa_state)" = COMPLETED ]; then
    say "already up: $I $(ip4 $I)"; return 0; fi
  if [ "$(type_of $W0)" != AP ]; then say "REFUSED: $W0 is not the projection hotspot (start wireless Android Auto first; without it use Home Wi-Fi + SSH)"; return 1; fi
  if [ -d "/sys/class/net/$I" ]; then say "$I already exists (type $(type_of $I))"
  else if_add || { say "REFUSED: the driver will not create $I while $W0 is '$(type_of $W0)' - AP+STA is not usable here"; return 1; }
       say "$I created (type $(type_of $I))"; fi
  ip link set "$I" up 2>>"$LOGF"
  mkdir -p "$WCTL"; chmod 700 "$WCTL"
  hw_wpa_conf "$WPACONF" "$WCTL"     # the networks of ndg-private.conf, 2.4 GHz only, as at plug
  stop_client
  wpa_supplicant -B -i "$I" -c "$WPACONF" -P /tmp/.ndg_dual_wpa.pid >>"$LOGF" 2>&1; wrc=$?
  say "wpa_supplicant on $I started (rc=$wrc); associating"
  i=0; st=""
  while [ $i -lt 25 ]; do st=$(wstate wpa_state); [ "$st" = COMPLETED ] && break; sleep 1; i=$((i+1)); done
  say "assoc after ${i}s: wpa_state=${st:-NO-ANSWER (no control socket on $I)} network=$(ndg_hash "$(wstate ssid)" ssid)"
  [ "$st" = COMPLETED ] || { say "FAILED: no home network associated on $I"; fail_dump; stop_client; return 1; }
  # DHCP WITHOUT a default route: SSH needs the connected route only, and a second default would steal the unit's own
  # traffic from the hotspot side. Static fallback: the address ndg-private.conf gives that network (no route either).
  cat > "$DHCONF" <<EOF
#!/bin/sh
case "\$1" in
  deconfig) ip addr flush dev "\$interface" 2>/dev/null ;;
  bound|renew) ip addr flush dev "\$interface" 2>/dev/null
    p=24; [ -n "\$subnet" ] && { p=0; for o in \$(echo "\$subnet" | tr . ' '); do case \$o in 255)p=\$((p+8));;254)p=\$((p+7));;252)p=\$((p+6));;248)p=\$((p+5));;240)p=\$((p+4));;224)p=\$((p+3));;192)p=\$((p+2));;128)p=\$((p+1));;esac; done; }
    ip addr add "\$ip/\$p" dev "\$interface" ;;
esac
EOF
  chmod 755 "$DHCONF"
  if [ -n "$DHC" ]; then $DHC -i "$I" -s "$DHCONF" -b -t 8 -T 2 >>"$LOGF" 2>&1
  else say "no DHCP client on this unit"; fi
  i=0; a=""
  while [ $i -lt 25 ]; do a=$(ip4 $I); [ -n "$a" ] && break; sleep 1; i=$((i+1)); done
  if [ -z "$a" ]; then
    case "$(wstate ssid)" in "$SSID0") _s="$IP0";; "$SSID") _s="$IP/$CIDR";; *) _s="${STATIC_IP:-}";; esac
    [ -n "${_s%/}" ] && [ "$_s" != "/$CIDR" ] && ip addr add "$_s" dev "$I" 2>>"$LOGF" && a=$(ip4 $I) && say "no DHCP lease: static address from ndg-private.conf"
  fi
  if [ -z "$a" ]; then say "FAILED: associated but no IPv4 on $I"; fail_dump; stop_client; return 1; fi
  if [ -n "$IPT" ]; then
    "$IPT" -C INPUT -i "$I" -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null || "$IPT" -I INPUT 1 -i "$I" -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null
    "$IPT" -C INPUT -i "$I" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || "$IPT" -I INPUT 1 -i "$I" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null
    "$IPT" -C INPUT -i "$I" -p icmp --icmp-type echo-request -j ACCEPT 2>/dev/null || "$IPT" -I INPUT 1 -i "$I" -p icmp --icmp-type echo-request -j ACCEPT 2>/dev/null
  fi
  # SSH: the plug's dropbear (0.0.0.0:22) already answers on wlan1; else a second one bound to wlan1's address only
  _d=$(cat "$W/ssh.pid" 2>/dev/null)
  if [ -n "$_d" ] && [ -d "/proc/$_d" ]; then :
  elif [ -z "$PUBKEY" ] || [ ! -x "$W/dropbear" ]; then say "no SSH: no SSH_PUBKEY in ndg-private.conf or no dropbear staged"
  else _o=$(cat "$SSHPID" 2>/dev/null); [ -n "$_o" ] && kill "$_o" 2>/dev/null; hw_sshd "$a" "$SSHPID" || say "dropbear on $a:22 did not start"; fi
  say "DUAL UP: $W0=$(type_of $W0) $(ip4 $W0)   $I=managed $a   SSH -> ssh root@$a"
  return 0
}

down(){
  stop_client
  [ -f /tmp/.ndg_dual_wpa.pid ] && kill "$(cat /tmp/.ndg_dual_wpa.pid)" 2>/dev/null
  [ -f "$SSHPID" ] && kill "$(cat "$SSHPID")" 2>/dev/null
  if [ -n "$IPT" ]; then
    while "$IPT" -D INPUT -i "$I" -p tcp --dport "$PORT" -j ACCEPT 2>/dev/null; do :; done
    while "$IPT" -D INPUT -i "$I" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null; do :; done
    while "$IPT" -D INPUT -i "$I" -p icmp --icmp-type echo-request -j ACCEPT 2>/dev/null; do :; done
  fi
  [ -d "/sys/class/net/$I" ] && { ip addr flush dev "$I" 2>/dev/null; ip link set "$I" down 2>/dev/null; iw dev "$I" del 2>>"$LOGF"; }
  rm -f "$WPACONF" "$DHCONF" /tmp/.ndg_dual_wpa.pid "$SSHPID"
  say "second link down ($I removed)"
}

# An explicit off must join the supervisor first; otherwise its next five-second
# pass recreates the interface we just removed. Internal watch cleanup uses down
# directly, and never sends a signal to itself or changes the projection AP.
wifi_dual_stop(){
  ndg_watcher_stop || { say "REFUSED: second-link supervisor has not stopped; try again"; return 1; }
  down
}

status(){
  echo "wlan0 : $(type_of $W0) $(ip4 $W0)"
  echo "wlan1 : $( [ -d /sys/class/net/$I ] && echo "$(type_of $I) $(ip4 $I) wpa_state=$(wstate wpa_state)" || echo absent)"
  echo "watch : $(_w=""; read -r _w _v 2>/dev/null < /tmp/.ndg_dual_watch.pid; ndg_watcher_pid_matches "$_w" && echo "supervisor running (pid $_w)" || echo "not running")"
  echo "ssh   : $( [ -n "$(ip4 $I)" ] && echo "ssh root@$(ip4 $I)" || echo "only with the second link up, or on Home Wi-Fi + SSH")"
}

# Keep the home link while the hotspot is up. Exits when the hotspot goes, on wireless AA's stop flag, or after 5 failures,
# so the Wi-Fi switch (home) is never fought.
watch(){
  trap 'ndg_watcher_release' EXIT
  trap 'exit 0' HUP INT TERM
  ndg_watcher_claim; _rc=$?
  case "$_rc" in 0) ;; 1) say "supervisor already running"; return 0;; *) say "REFUSED: cannot safely claim supervisor ownership"; return 1;; esac
  say "supervisor start (pid $$): keep $I on the home network while $W0 is the hotspot"
  fails=0; seen=0; waited=0; settle=-1
  while :; do
    if [ -f "$AA_STOPF" ] && [ $seen = 1 ]; then
      [ -d "/sys/class/net/$I" ] && down
      say "wireless AA stop requested; supervisor exit"; break
    fi
    # type_of needs the interface name (Oldcustard: without it the AP branch was never taken). The loop starts BEFORE
    # the hotspot exists.
    case "$(type_of $W0)" in
      AP) if [ $seen = 0 ]; then seen=1; settle=20; say "$W0 is the hotspot: settling ${settle}s before the first attempt"; fi
        if [ $settle -gt 0 ]; then settle=$((settle-5))
        elif [ -d "/sys/class/net/$I" ] && [ -n "$(ip4 $I)" ]; then :
        else
          if up; then fails=0
          else
            fails=$((fails+1))
            [ $fails -ge 5 ] && { say "giving up after 5 failed attempts (home network out of range, or the driver refuses $I); Home Wi-Fi + SSH still works"; break; }
            say "attempt $fails failed; retrying in 25 s"; sleep 25
          fi
        fi ;;
      *)  if [ $seen = 1 ]; then down; say "hotspot gone; supervisor exit"; break; fi
          waited=$((waited+5))
          [ $waited -ge 600 ] && { say "no hotspot after ${waited}s; supervisor exit"; break; } ;;
    esac
    sleep 5
  done
  ndg_watcher_release
}

[ "${WIFI_DUAL_LIB:-0}" = 1 ] && return 0   # sourced by a host test: functions only
case "${1:-status}" in
  status) status ;;
  up|down|watch|toggle) [ "$(sed -n 's/^DEBUG_TOOLS=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1)" = 1 ] || [ "$1" = down ] || {
            say "REFUSED: developer tools are off (NDG Settings > Developer tools)"; finish 2; }
          case "$1" in up) up;; down) wifi_dual_stop;; watch) watch;; toggle) if [ -d "/sys/class/net/$I" ]; then wifi_dual_stop; else up; fi;; esac
          finish $? ;;
  *) echo "usage: _wifi_dual.sh up|down|watch|toggle|status"; exit 2 ;;
esac
