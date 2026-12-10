#!/bin/sh
# Support tiers for THIS car (core; run by payload.sh at plug and by core/settings-apply.sh after a settings change).
# Inputs : /tmp/.ndg_car.conf (payload.sh: CARTYPE, GUI, FW, INSTER), /tmp/.ndg_settings.conf (TRY_UNTESTED),
#          <stick>/ndg-support.conf (generated per build from MODULES.conf `support =` lines: MOD|inster|newgui|eco3|note).
# Output : /tmp/.ndg_support.json  {"car","name","class","gui","fw","fwok","try","t":{mod:tier},"n":{mod:note}}
#          + CLASS=, TRY_UNTESTED=, RUN_<mod>=0|1, EV_MODEL_OK= and AA_WIRELESS_OK= lines in /tmp/.ndg_car.conf (scripts grep these).
# Hardware: WIFI_HW=0 in ndg_car.conf (pcb_version 11/12: Bluetooth-only chip, no Wi-Fi) locks what needs Wi-Fi:
#          the Wi-Fi client / SSH (ssh), tcpdump on Wi-Fi (pcap) and wireless Android Auto (AA_WIRELESS_OK=0; the rest of the
#          android-auto module: DPI, notice, auto-open, re-arm, works over the USB cable).
# Tiers  : ok = tested on this kind of car · exp = expected to work (same firmware binaries, self-checking), not tried ·
#          try = untested: the hub shows the page behind a warning; it runs only after "Try it anyway" (TRY_UNTESTED=1) ·
#          theory = built from reverse engineering only (3D-High transmit): runs only with TRY_UNTESTED=1 AND TRY_3D_CAN=1 ·
#          no = locked: shown, always refused.
# Car classes: inster (AX) · newgui (the other NEW GUI EVs: Kona, Niro, Soul, Ioniq Electric, e-Niro) · eco3 (E-GMP:
#          Ioniq 5 NE, Ioniq 6 CE, EV6 CV) · unknown (worst of newgui/eco3, and ok/exp drop to try).
# Writes only /tmp. Never touches the car.
HERE=$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd); CONF="$HERE/ndg-support.conf"; CC=${NDG_TEST_CC:-/tmp/.ndg_car.conf}; OUT=${NDG_TEST_OUT:-/tmp/.ndg_support.json}
kv(){ sed -n "s/^$1=\(.*\)$/\1/p" "$2" 2>/dev/null | tail -n 1; }
CT=$(kv CARTYPE $CC); GUI=$(kv GUI $CC); FW=$(kv FW $CC); WIFI=$(kv WIFI_HW $CC); WIFI=${WIFI:--1}; PCB=$(kv PCB $CC); SINON=$(kv SINON $CC); SINON=${SINON:--1}; LAUNCHER=$(kv LAUNCHER $CC); TRY=$(kv TRY_UNTESTED /tmp/.ndg_settings.conf | tr -cd 0-9); TRY=${TRY:-0}
TRY3=$(kv TRY_3D_CAN /tmp/.ndg_settings.conf | tr -cd 0-9); TRY3=${TRY3:-0}
case "$CT" in
  AX) CLASS=inster; NAME="Inster";;
  NE) CLASS=eco3; NAME="Ioniq 5";;  CE) CLASS=eco3; NAME="Ioniq 6";;  CV) CLASS=eco3; NAME="EV6";;
  OS) CLASS=newgui; NAME="Kona Electric";;  OSPE) CLASS=newgui; NAME="Kona Electric (facelift)";;
  AEPE) CLASS=newgui; NAME="Ioniq Electric";;  SG2) CLASS=newgui; NAME="Niro EV";;  SG2MY25) CLASS=newgui; NAME="Niro EV (25MY)";;
  SK3) CLASS=newgui; NAME="Soul EV";;  DE) CLASS=newgui; NAME="e-Niro";;
  '') CLASS=unknown; NAME="car (type not detected)";;
  *) CLASS=unknown; NAME="car type $CT";;
esac
# a car we have no name for: its GUI type still tells the family of its head-unit pages
[ "$CLASS" = unknown ] && [ -n "$CT" ] && case "$GUI" in 1) CLASS=newgui;; 3) CLASS=eco3;; esac
case "$FW" in *260128) FWOK=1;; '') FWOK=-1;; *) FWOK=0;; esac
js(){ printf '%s' "$1" | tr -d '"\\' | tr -d '[:cntrl:]'; }
T=""; N=""; RUNS=""
if [ -f "$CONF" ]; then
  while IFS='|' read -r m ti tn te note; do
    case "$m" in ''|\#*) continue;; esac
    case "$CLASS" in
      inster) t=$ti;; newgui) t=$tn;; eco3) t=$te;;
      *) t=try; { [ "$tn" = theory ] || [ "$te" = theory ]; } && t=theory; { [ "$tn" = no ] || [ "$te" = no ]; } && t=no;;
    esac
    case "$t" in ok|exp|try|theory|no) ;; *) t=try;; esac
    # no Wi-Fi chip on this head unit: the Wi-Fi-only modules are locked whatever the car
    # SINON not installed: its Software-information row does not exist -> the sinon-entry tweak is locked (and hidden)
    [ "$m" = sinon-entry ] && [ "$SINON" = 0 ] && { t=no; note="SINON is not installed on this head unit (started by ${LAUNCHER:-another launcher}); this tweak edits SINON's own row"; }
    case "$m" in ssh|pcap) [ "$WIFI" = 0 ] && { t=no; note="this head unit has no Wi-Fi chip (PCB version ${PCB:-?}: Bluetooth-only); Wi-Fi features cannot run"; };; esac
    r=0; case "$t" in ok|exp) r=1;; try) [ "$TRY" = 1 ] && r=1;; theory) [ "$TRY" = 1 ] && [ "$TRY3" = 1 ] && r=1;; esac
    T="${T:+$T,}\"$m\":\"$t\""; N="${N:+$N,}\"$m\":\"$(js "$note")\""
    RUNS="${RUNS}RUN_$(printf '%s' "$m" | tr -- '-' '_')=$r
"
  done < "$CONF"
else echo "support: $CONF missing - every module treated as tested (older stick layout)"; fi
printf '{"car":"%s","name":"%s","class":"%s","gui":"%s","fw":"%s","fwok":%s,"try":%s,"try3d":%s,"wifi":%s,"pcb":"%s","sinon":%s,"t":{%s},"n":{%s}}\n' \
  "$(js "$CT")" "$(js "$NAME")" "$CLASS" "$(js "$GUI")" "$(js "$FW")" "$FWOK" "$TRY" "$TRY3" "$WIFI" "$(js "$PCB")" "$SINON" "$T" "$N" > "$OUT.tmp" && mv -f "$OUT.tmp" "$OUT"
EV=$(printf '%s' "$RUNS" | sed -n 's/^RUN_ev_model=\([01]\)$/\1/p'); [ -z "$EV" ] && EV=0
if [ -f "$CC" ]; then
  AW=1; [ "$WIFI" = 0 ] && AW=0
  grep -v -e '^CLASS=' -e '^TRY_UNTESTED=' -e '^RUN_' -e '^EV_MODEL_OK=' -e '^AA_WIRELESS_OK=' "$CC" > "$CC.tmp" 2>/dev/null
  { printf 'CLASS=%s\nTRY_UNTESTED=%s\n' "$CLASS" "$TRY"; printf '%s' "$RUNS"; echo "EV_MODEL_OK=$EV"; echo "AA_WIRELESS_OK=$AW"; } >> "$CC.tmp" && mv -f "$CC.tmp" "$CC"
fi
[ "$WIFI" = 0 ] && echo "support: NO Wi-Fi chip on this head unit (pcb_version ${PCB:-?}) -> wireless Android Auto, Wi-Fi/SSH and pcap locked; wired Android Auto features stay on"
echo "support: $NAME (class $CLASS, gui ${GUI:-?}, fw ${FW:-?}$([ "$FWOK" = 0 ] && echo ' = NOT 260128: the in-process hooks refuse themselves')) try-untested=$TRY -> $OUT"
printf '%s' "$RUNS" | tr '\n' ' ' | sed 's/^/support: /; s/$/\n/'
