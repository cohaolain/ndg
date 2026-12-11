#!/bin/sh
# Wireless CarPlay on the factory AppProjection receiver. RAM-only: vbtd handler patch, FIFOs,
# worker config, AP, DHCP and firewall are all in process memory or /run.
. "$(dirname "$0")/../_common.sh"
. "$NDG_MODS/android-auto/projection-config.sh"

BIN="$NDG_CODE/bin"
CPBIN="$BIN/iap2bt"
STOP=/tmp/.ndg_carplay_stop
PIDF=/tmp/.ndg_carplay.pid
STATE=/run/iap2bt/state
LOG=/run/iap2bt/iap2bt.log
CONF=/run/iap2bt/ndg.conf
STG=""
CHILD=""
AP_OWNED=0
FINISHED=0
mark(){ echo "### up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null) $*" >>"$L"; printf '%s %s\n' "$(ts)" "$*" >/tmp/.ndg_carplay_status; }
stop_listeners(){
  for spec in "00000000-DECA-FADE-DECA-DEAFDECACAFF iAP2" "EC884348-CD41-40A2-9727-575D50BF1FD3 CarPlay"; do
    set -- $spec
    T 4 dbus-send --session --type=method_call --print-reply --reply-timeout=2000 \
      --dest=org.bluez.Adapter.Adapter.v2_0_lge1 /lge1 org.bluez.Adapter.Adapter.v2_0.StopListenSPP \
      string:"$1" string:"$2" >>"$L" 2>&1
  done
}
cleanup(){
  [ "$FINISHED" = 1 ] && return
  FINISHED=1
  rm -f "$STOP"
  if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then kill "$CHILD" 2>/dev/null; wait "$CHILD" 2>/dev/null; fi
  stop_listeners
  _aa_pid=$(cat /tmp/.ndg_aa76.pid 2>/dev/null)
  [ -n "$_aa_pid" ] && kill -0 "$_aa_pid" 2>/dev/null && echo "Android Auto still owns the shared vbtd bridge (pid $_aa_pid)" >>"$L"
  [ "$AP_OWNED" = 1 ] && sh "$NDG_MODS/android-auto/projection-ap.sh" release carplay >>"$L" 2>&1
  [ -f "$LOG" ] && cp "$LOG" "$OUT/carplay.log" 2>/dev/null
  rm -f "$PIDF"
  ( sh "$NDG_MODS/android-auto/bridge-reconcile.sh" ) >/dev/null 2>&1 </dev/null &
  mark "CarPlay stopped; shared AP released if no other projection owns it"
}
trap cleanup EXIT
trap 'exit 0' HUP INT TERM

_old=$(cat "$PIDF" 2>/dev/null)
if [ -n "$_old" ] && [ "$_old" != "$$" ] && [ -d "/proc/$_old" ] && \
   tr '\000' ' ' <"/proc/$_old/cmdline" 2>/dev/null | grep -q 'carplay/worker.sh'; then
  echo "CarPlay already running (pid $_old)" >>"$L"; exit 0
fi
echo $$ > "$PIDF"; chmod 600 "$PIDF"; rm -f "$STOP"

sec "CarPlay wireless start: runtime guards"
[ -x "$CPBIN" ] || { mark "REFUSED: iap2bt binary missing; this build was not assembled with CarPlay"; exit 2; }
if grep -q '^AA_WIRELESS_OK=0' /tmp/.ndg_car.conf 2>/dev/null; then
  mark "REFUSED: this head unit has no Wi-Fi radio; CarPlay wireless is unavailable"; exit 3
fi
VHASH=$(sha256sum /app/bin/vbtd-51 2>/dev/null | cut -c1-64)
case ",$PROJ_VBT_HASHES," in *",${VHASH:-none},"*) ;; *)
  mark "REFUSED: vbtd-51 fingerprint mismatch ($VHASH)"; exit 4;; esac

sec "CarPlay: choose per-stick projection identity"
PSK=$(tr -cd 'A-Za-z0-9' <"$USB_ROOT/.ndg_aa_psk" 2>/dev/null | head -c 32)
if [ ${#PSK} -lt 12 ]; then
  PSK=$(tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 16)
  [ ${#PSK} -ge 12 ] || PSK="ndg$(cat /proc/sys/kernel/random/uuid 2>/dev/null | tr -d '-' | head -c 13)"
  ndg_stick_in && printf '%s\n' "$PSK" >"$USB_ROOT/.ndg_aa_psk"
fi
[ ${#PSK} -ge 8 ] || { mark "REFUSED: could not create a WPA2 key"; exit 5; }
mkdir -p /run/iap2bt; chmod 700 /run/iap2bt
rm -f "$STATE" "$LOG" /run/iap2bt/rx /run/iap2bt/tx
mkfifo /run/iap2bt/rx /run/iap2bt/tx || { mark "REFUSED: could not create iAP2 FIFOs"; exit 6; }
chmod 600 /run/iap2bt/rx /run/iap2bt/tx

sec "CarPlay: stage shared bridge on exec-capable tmpfs"
for c in /run /tmp; do
  fs=""; opts=""; while read -r _d mp t o _r; do [ "$mp" = "$c" ] && { fs=$t; opts=$o; }; done < /proc/mounts
  [ "$fs" = tmpfs ] || continue
  case ",$opts," in *,noexec,*) continue;; esac
  STG="$c/.ndg_aa_bin"; break
done
[ -n "$STG" ] || { mark "REFUSED: no exec-capable tmpfs for the shared bridge"; exit 7; }
mkdir -p "$STG"; chmod 755 "$STG"
for f in ndg_inject ndg_vbtd_bridge.so ndg_busybox; do
  [ -f "$BIN/$f" ] || { mark "REFUSED: missing $f"; exit 8; }
  cp "$BIN/$f" "$STG/$f.ndgnew" && mv -f "$STG/$f.ndgnew" "$STG/$f" || { mark "REFUSED: staging $f failed"; exit 8; }
done
chmod 755 "$STG/ndg_inject" "$STG/ndg_busybox"; chmod 644 "$STG/ndg_vbtd_bridge.so"
run 30 sh "$NDG_MODS/android-auto/bridge-ensure.sh" "$STG" "$L" "$PROJ_VBT_HASHES"
grep -q "bridge: armed for Android Auto + CarPlay" "$L" || { mark "REFUSED: shared vbtd bridge did not validate and arm"; exit 9; }

sec "CarPlay: claim shared SoftAP"
run 45 sh "$NDG_MODS/android-auto/projection-ap.sh" acquire carplay "$$" "$PROJ_SSID" "$PSK" "$PROJ_CH" "$STG/ndg_busybox" "$PROJ_HIDDEN" || {
  mark "REFUSED: shared projection AP could not be claimed"; exit 10; }
AP_OWNED=1

sec "CarPlay: launch iAP2 accessory worker"
{
  echo "wifi_iface=wlan0"
  echo "ssid=$PROJ_SSID"
  echo "passphrase=$PSK"
  echo "channel=$PROJ_CH"
  [ -n "$PROJ_NAME" ] && echo "name=$PROJ_NAME"
  echo "fifo=/run/iap2bt/rx"
  echo "tx_fifo=/run/iap2bt/tx"
  echo "mfi_dev=/dev/i2c-1"
  echo "mfi_addr=0x10"
  echo "airplay_ports=7000"
  echo "ev=0"
  echo "hud_tty="
  echo "hud_own="
  echo "state_file=$STATE"
  echo "source_version="
  echo "listen=00000000-DECA-FADE-DECA-DEAFDECACAFF:iAP2,EC884348-CD41-40A2-9727-575D50BF1FD3:CarPlay"
} > "$CONF"
chmod 600 "$CONF"
"$CPBIN" run "$CONF" >>"$LOG" 2>&1 & CHILD=$!
mark "CarPlay iAP2 worker running (pid $CHILD); advertising starts when vbtd accepts both SPP registrations"

while kill -0 "$CHILD" 2>/dev/null; do
  [ -f "$STOP" ] && { mark "CarPlay stop requested"; break; }
  sleep 1
done
if [ -f "$STOP" ]; then exit 0; fi
wait "$CHILD" 2>/dev/null; rc=$?; CHILD=""
mark "CarPlay worker exited rc=$rc; see $LOG"
exit "$rc"
