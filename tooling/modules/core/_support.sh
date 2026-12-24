#!/bin/sh
# Support tiers for THIS car (core; run by payload.sh at plug and by core/settings-apply.sh after a settings change).
# Inputs : /tmp/.ndg_car.conf (payload.sh: CARTYPE, GUI, FW, INSTER), /tmp/.ndg_settings.conf (TRY_UNTESTED),
#          <stick>/ndg-support.conf (generated per build from MODULES.conf `support =` lines: MOD|inster|newgui|eco3|note).
# Output : /tmp/.ndg_support.json  {"car","name","class","gui","fw","fwok","fwt","fwn","try","t":{mod:tier},"n":{mod:note}}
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
# Electric or not, from MICOM's "ECO Type" boot line (ECO= in ndg_car.conf; "EV" on the Inster). 1 = a type with "EV" in it
# (EV, HEV, PHEV, FCEV), 0 = another type (a petrol / diesel car: i30 N, #18), -1 = not known (line gone from dmesg).
# The hub hides the battery-only pages when it is 0; nothing else depends on it. Untested on a non-electric car.
ECO=$(kv ECO $CC | tr -cd 'A-Za-z'); case "$ECO" in '') EVCAR=-1;; *EV*|*ev*) EVCAR=1;; *) EVCAR=0;; esac
case "$CT" in
  AX) CLASS=inster; NAME="Inster";;
  NE) CLASS=eco3; NAME="Ioniq 5";;  CE) CLASS=eco3; NAME="Ioniq 6";;  CV|CV1) CLASS=eco3; NAME="EV6";;
  OS) CLASS=newgui; NAME="Kona Electric";;  OSPE) CLASS=newgui; NAME="Kona Electric (facelift)";;
  AEPE) CLASS=newgui; NAME="Ioniq Electric";;  SG2) CLASS=newgui; NAME="Niro EV";;  SG2MY25) CLASS=newgui; NAME="Niro EV (25MY)";;
  SK3) CLASS=newgui; NAME="Soul EV";;  DE) CLASS=newgui; NAME="e-Niro";;
  CD) CLASS=newgui; NAME="Ceed";;   # Kia Ceed (pvv 0x0a, -gui:1, petrol): NEW GUI, the Inster's 260128 AA binaries (gschuurman 72da4af)
  '') CLASS=unknown; NAME="car (type not detected)";;
  *) CLASS=unknown; NAME="car type $CT";;
esac
# a car we have no name for: its GUI type still tells the family of its head-unit pages
[ "$CLASS" = unknown ] && [ -n "$CT" ] && case "$GUI" in 1) CLASS=newgui;; 3) CLASS=eco3;; esac
# Firmware tier (same words as the module tiers). It matters for the modules that patch vendor processes in memory
# (HOOKMODS): each refuses on any binary it has no fingerprint for, and on a "try" firmware they also need "Try it anyway".
#   ok  260128: what NDG is developed and tested on
#   exp 260319: every hook landmark identical to 260128 (disassembly + VM bench), not tried on a car
#   try 240710: community-tested (an Ioniq 5 AU owner): EV model + cluster turn-by-turn hooks validated and armed; the
#       Android Auto helper's start-up landmarks differ there, so it refuses (notice skip, auto-open, wireless AA)
#   no  anything else: the in-process hooks refuse themselves; everything else runs as usual
# fwok (hub): 1 = ok, 2 = exp/try (accepted with a caveat), 0 = no, -1 = unknown.
HOOKMODS=" ev-model aa-cluster-tbt android-auto carplay screen "
case "$FW" in
  *260128) FWOK=1; FWT=ok;  FWN="the build NDG is developed and tested on";;
  *260319) FWOK=2; FWT=exp; FWN="same hook landmarks as 260128 (checked by disassembly and in the VM); not tried on a car yet";;
  *260820) FWOK=2; FWT=try; FWN="community-tested S5W_L build (Inster, Ioniq 5, Sportage and Kona share one image): a contributor car-validated wireless Android Auto on it; EV model and cluster landmarks are byte-for-byte those of the validated builds";;
  *240710) FWOK=2; FWT=try; FWN="community-tested: EV model and cluster turn-by-turn hooks validated; the Android Auto helper refuses on this build (notice skip, auto-open, wireless Android Auto)";;
  '')      FWOK=-1; FWT=try; FWN="head-unit software version not read";;
  *)       FWOK=0; FWT=no;  FWN="not a validated build: the in-process patches switch themselves off";;
esac
js(){ printf '%s' "$1" | tr -d '"\\' | tr -d '[:cntrl:]'; }
T=""; N=""; RUNS=""
if [ -f "$CONF" ]; then
  # one awk for every module (was ~8 forks per module in a shell loop: ~190 forks, seconds at boot on the car).
  # Parameters via ENVIRON (busybox awk -v crashes on the car). The car's busybox awk is 1.23.2: it reads a NAME
  # followed by "(" -- even with spaces between, e.g. the concatenation T = T (x ? a : b) -- as a call to function
  # NAME ("Call to undefined function"; EV model refused on every plug 12-14..12-16). Never put "(" right after a
  # variable here; no printf either (crashes). Output: line 1 = T, line 2 = N, then RUN_ lines.
  _o=$(CLASS="$CLASS" FWT="$FWT" FW="$FW" FWN="$FWN" SINON="$SINON" LAUNCHER="$LAUNCHER" WIFI="$WIFI" PCB="$PCB" TRY="$TRY" TRY3="$TRY3" HOOKMODS="$HOOKMODS" awk -F'|' '
    BEGIN { cl = ENVIRON["CLASS"]; fwt = ENVIRON["FWT"]; fw = ENVIRON["FW"]; fwn = ENVIRON["FWN"]; hm = ENVIRON["HOOKMODS"]
            fwshort = fw; sub(/.*[.]/, "", fwshort) }
    { m = $1; ti = $2; tn = $3; te = $4; note = $5; for (i = 6; i <= NF; i++) note = note "|" $i
      if (m == "" || substr(m, 1, 1) == "#") next
      if (cl == "inster") t = ti; else if (cl == "newgui") t = tn; else if (cl == "eco3") t = te
      else { t = "try"; if (tn == "theory" || te == "theory") t = "theory"; if (tn == "no" || te == "no") t = "no" }
      if (t !~ /^(ok|exp|try|theory|no)$/) t = "try"
      if (index(hm, " " m " ") && fwt == "try" && fw != "" && (t == "ok" || t == "exp")) { t = "try"; note = "firmware " fwshort ": " fwn }
      if (m == "sinon-entry" && ENVIRON["SINON"] == "0") { t = "no"; l = ENVIRON["LAUNCHER"]; if (l == "") l = "another launcher"
        note = "SINON is not installed on this head unit (started by " l "); this tweak edits SINON'"'"'s own row" }
      if ((m == "ssh" || m == "pcap") && ENVIRON["WIFI"] == "0") { p = ENVIRON["PCB"]; if (p == "") p = "?"
        t = "no"; note = "this head unit has no Wi-Fi chip (PCB version " p ": Bluetooth-only); Wi-Fi features cannot run" }
      r = 0; if (t == "ok" || t == "exp") r = 1; else if (t == "try" && ENVIRON["TRY"] == "1") r = 1
      else if (t == "theory" && ENVIRON["TRY"] == "1" && ENVIRON["TRY3"] == "1") r = 1
      gsub(/["\\]/, "", note); gsub(/[[:cntrl:]]/, "", note)
      if (T != "") { T = T ","; N = N ","; R = R "\n" }
      T = T "\"" m "\":\"" t "\""; N = N "\"" m "\":\"" note "\""
      rm = m; gsub(/-/, "_", rm); R = R "RUN_" rm "=" r }
    END { print T; print N; print R }' "$CONF")
  { IFS= read -r T; IFS= read -r N; while IFS= read -r _l; do RUNS="$RUNS$_l
"; done; } <<SUPEOF
$_o
SUPEOF
else echo "support: $CONF missing - every module treated as tested (older stick layout)"; fi
printf '{"car":"%s","name":"%s","class":"%s","gui":"%s","fw":"%s","fwok":%s,"fwt":"%s","fwn":"%s","try":%s,"try3d":%s,"wifi":%s,"pcb":"%s","sinon":%s,"ev":%s,"t":{%s},"n":{%s}}\n' \
  "$(js "$CT")" "$(js "$NAME")" "$CLASS" "$(js "$GUI")" "$(js "$FW")" "$FWOK" "$FWT" "$(js "$FWN")" "$TRY" "$TRY3" "$WIFI" "$(js "$PCB")" "$SINON" "$EVCAR" "$T" "$N" > "$OUT.tmp" && mv -f "$OUT.tmp" "$OUT"
EV=$(printf '%s' "$RUNS" | sed -n 's/^RUN_ev_model=\([01]\)$/\1/p'); [ -z "$EV" ] && EV=0
if [ -f "$CC" ]; then
  AW=1; [ "$WIFI" = 0 ] && AW=0
  grep -v -e '^CLASS=' -e '^TRY_UNTESTED=' -e '^RUN_' -e '^EV_MODEL_OK=' -e '^AA_WIRELESS_OK=' "$CC" > "$CC.tmp" 2>/dev/null
  { printf 'CLASS=%s\nTRY_UNTESTED=%s\n' "$CLASS" "$TRY"; printf '%s' "$RUNS"; echo "EV_MODEL_OK=$EV"; echo "AA_WIRELESS_OK=$AW"; } >> "$CC.tmp" && mv -f "$CC.tmp" "$CC"
fi
[ "$WIFI" = 0 ] && echo "support: NO Wi-Fi chip on this head unit (pcb_version ${PCB:-?}) -> wireless Android Auto, Wi-Fi/SSH and pcap locked; wired Android Auto features stay on"
[ "$EVCAR" = 0 ] && echo "support: not an electric car (ECO type $ECO) -> the hub hides Battery / Power, Preconditioning and N Sound"
echo "support: $NAME (class $CLASS, gui ${GUI:-?}, fw ${FW:-?} = firmware tier $FWT: $FWN) try-untested=$TRY -> $OUT"
printf '%s' "$RUNS" | tr '\n' ' ' | sed 's/^/support: /; s/$/\n/'
