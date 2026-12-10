#!/bin/sh
# MENU-TITLE: Telemetry check: do upload-able logs mention our tools?
# MENU-DESC: READ-ONLY. Counts mentions of SINON / NDG / our tools in every log the car can upload (DLT -> Standard_Log.zip, VCRM spool, crash logs, audit). Result: hub Telemetry page + stick.
# Background (exploit/evidence/dataact-vs-actual-telemetry-diff.md): TmsVcrmApp builds Standard_Log.zip (DLT system log),
# Error_Log/AllDiag/ECU zips in /log_data/vcrm/..., MOF uploads crash backtraces, ramoops = kernel crashes, and the server
# can PULL a log bundle on demand. On-car: ApplicationManager's watchdog (DLT ECU MANG, app WTD) writes a
# top-style process list into DLT that names ndg_canrx / payload.sh / ndg_runner.sh / tcpdump / the AA hotspot tools.
# Nothing is changed or deleted on the car: this only reads and counts (cache/progress live in /tmp + on the stick).
#
# SPEED (rewritten; the old version took ~12 min per run): the old loop ran one `grep -c` per MARKER per FILE
# = 9 full passes over ~550 MB (526 x 1 MB DLT files + 37 MB audit) = ~5 GB of busybox grep on the eMMC, plus ~1,200
# stat forks, every plug, with overlapping runs corrupting each other's JSON. Now:
#  - ONE pass per file for all markers: busybox `grep -o -i -H -E 'a|b|c'` + one awk tally per batch of files.
#    (NOT `grep -F -e a -e b -o`: busybox 1.23 then prints only the first pattern's first hit per line.)
#  - per-file cache keyed by path|size|mtime (tmpfs + a copy on the stick): unchanged files are never re-read;
#    the DLT ring only adds a few new 1 MB files between runs.
#  - newest files first, wall-clock budget (TELEM_BUDGET, default 150 s) + per-batch watchdog; what's left is
#    reported as "pending" and picked up by the next run (the cache keeps the work already done).
#  - nice 19 + ionice idle; single instance (flock); progress in /tmp/.ndg_telemetry_prog.json for the page.
# Counts are OCCURRENCES (grep -o), not matching lines as before. "NDG" includes our CANService path (.ndg_cantx_bin).
NDG_NO_SBUS=1 . "$(dirname "$0")/../_common.sh"   # no D-Bus needed here
LR="${TELEM_ROOT:-}"                             # test hook: prefix for /log_data + /sys (host fixtures)
J=/tmp/.ndg_telemetry.json; PJ=/tmp/.ndg_telemetry_prog.json; R="$OUT/telemetry_report.txt"
# markers: JSON key / lower-case regex alternative (same order). "CANService" alone is NOT ours (vendor /navi2/Bin/CANService).
# Counts are case-insensitive substrings. Word-boundary brackets cost +48% scan time.
KEYS="SINON NDG NETDIAG payload.sh usb-stick dropbear tcpdump AA-hotspot our-CANService"
RE='sinon|ndg_|netdiag|payload\.sh|/media/usb|dropbear|tcpdump|insteraa|\.ndg_cantx_bin'
ML="sinon ndg_ netdiag payload.sh /media/usb dropbear tcpdump insteraa .ndg_cantx_bin"
# Extra private markers: <stick>/ndg-private.conf may add TELEMETRY_MARKERS=KEY:word KEY2:word2 (e.g. names of
# your own tools) and  TELEMETRY_ABSORB=word  (a longer word that contains a marker and must not count, e.g. a vendor
# log string). Only [a-z0-9._-] in words, [A-Za-z0-9.-] in keys. They never appear in the source.
_pc="$USB_ROOT/ndg-private.conf"; [ -f "$_pc" ] || _pc="$USB_ROOT/../ndg-private.conf"
for _m in $(sed -n 's/^TELEMETRY_MARKERS=//p' "$_pc" 2>/dev/null | head -n 1 | tr -d '"'); do
  _k=$(printf '%s' "${_m%%:*}" | tr -cd 'A-Za-z0-9.-'); _w=$(printf '%s' "${_m#*:}" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9._-')
  [ -n "$_k" ] && [ -n "$_w" ] && { KEYS="$KEYS $_k"; ML="$ML $_w"; RE="$RE|$(printf '%s' "$_w" | sed 's/\./\\./g')"; }; done
for _a in $(sed -n 's/^TELEMETRY_ABSORB=//p' "$_pc" 2>/dev/null | head -n 1 | tr -d '"'); do
  _a=$(printf '%s' "$_a" | tr 'A-Z' 'a-z' | tr -cd 'a-z0-9._-'); [ -n "$_a" ] && RE="$RE|$_a"; done
# the cache holds one count per marker: a different marker list = a different cache file
_ms=$(printf '%s' "$ML" | cksum 2>/dev/null | cut -d' ' -f1); C=/tmp/.ndg_telem3_${_ms:-x}.cache; CS="$USB_ROOT/.ndg_telem3_${_ms:-x}.cache"
W=/tmp/.ndg_telem.$$
BUDGET=${TELEM_BUDGET:-150}; BATCH_KB=${TELEM_BATCH_KB:-16384}; BATCH_T=${TELEM_BATCH_T:-60}

exec 9>/tmp/.ndg_telemetry.lock
if ! flock -n 9 2>/dev/null; then
  echo "another telemetry scan is already running (see $PJ) - not starting a second one" >>"$L"; finish 0; fi
mkdir -p "$W"; trap 'rm -rf "$W"' EXIT
command -v renice >/dev/null 2>&1 && renice -n 19 -p $$ >/dev/null 2>&1
command -v ionice >/dev/null 2>&1 && ionice -c 3 -p $$ >/dev/null 2>&1
T0=$(date +%s); NOW=$T0
[ -s "$C" ] || { [ -s "$CS" ] && cp "$CS" "$C" 2>/dev/null; }; [ -f "$C" ] || : > "$C"
: > "$W/newcache"; NSCAN=0; NCACHE=0; NPEND=0; SCANKB=0
prog(){ # <state> <category>
  printf '{"state":"%s","T0":%s,"T":%s,"cat":"%s","scanned":%d,"cached":%d,"pending":%d,"mb":%d,"budget":%s}\n' \
    "$1" "$T0" "$(date +%s)" "$2" $NSCAN $NCACHE $NPEND $((SCANKB/1024)) "$BUDGET" > "$PJ.tmp" 2>/dev/null && mv -f "$PJ.tmp" "$PJ"; }
# awk tally: argv1 = keys file (path|size|mtime per line), stdin = grep -o -H output "path:match".
# Prints one cache line per key: path|size|mtime|<count per marker in ML order>. (busybox awk: print only, no -v/printf)
TALLY='FILENAME==ARGV[1] { n++; k[n]=$0; split($0,a,"|"); ix[a[1]]=n; next }
{ i=match($0,/:[^:]*$/); if(!i) next; j=ix[substr($0,1,i-1)]; if(!j) next; c[j SUBSEP tolower(substr($0,i+1))]++ }
END { nm=split("'"$ML"'",M," "); for(j=1;j<=n;j++){ s=k[j]; for(q=1;q<=nm;q++) s=s "|" (c[j SUBSEP M[q]]+0); print s } }'
scan_batch(){ # files in "$@", their keys in $W/bk -> appends cache lines to $W/have + $W/newcache
  : > "$W/gout"; T "$BATCH_T" grep -o -i -H -E "$RE" "$@" > "$W/gout" 2>/dev/null 9>&-; _rc=$?
  [ $_rc -gt 2 ] && { echo "  batch of $# files cut by the ${BATCH_T}s watchdog (rc=$_rc) - left pending" >>"$L"; return 1; }
  awk "$TALLY" "$W/bk" - < "$W/gout" > "$W/bout" && cat "$W/bout" >> "$W/have" && cat "$W/bout" >> "$W/newcache" && cat "$W/bout" >> "$C"; }   # $C too: an unplug mid-scan keeps the work

flush(){ # scan the batch in "$@" unless the deadline ($DEAD) has passed -> updates _sc/_pd/_cut of cat_json
  if [ $_cut = 0 ] && [ "$(date +%s)" -lt "$DEAD" ] && scan_batch "$@"; then
    _sc=$((_sc+$#)); NSCAN=$((NSCAN+$#)); SCANKB=$((SCANKB+_bkb))
  else _pd=$((_pd+$#)); [ "$(date +%s)" -ge "$DEAD" ] && _cut=1; fi; }
cat_json(){ # <name> <where it goes> <files...>   (scans until $DEAD, epoch s)
  _n=$1; _u=$2; shift 2; prog running "$_n"
  : > "$W/cur"; : > "$W/have"; : > "$W/miss"
  for _f in "$@"; do [ -f "$_f" ] && echo "$_f"; done > "$W/list"
  [ -s "$W/list" ] && xargs stat -c '%n|%s|%Y' < "$W/list" > "$W/cur" 2>/dev/null
  # split into cached (key unchanged) and misses (new/changed), misses newest first
  awk 'FILENAME==ARGV[1] { split($0,a,"|"); c[a[1] "|" a[2] "|" a[3]]=$0; next }
       ($0 in c) { print c[$0] > "'"$W/have"'"; next } { print > "'"$W/miss0"'" }' "$C" "$W/cur" 2>/dev/null
  cat "$W/have" >> "$W/newcache"; _hc=$(wc -l < "$W/have"); NCACHE=$((NCACHE + _hc))
  [ -f "$W/miss0" ] && sort -t'|' -k3,3nr "$W/miss0" > "$W/miss"; rm -f "$W/miss0"
  # batches of ~BATCH_KB; the deadline is checked before each batch (one `date` per batch, not per file)
  _sc=0; _pd=0; _cut=0; set --; : > "$W/bk"; _bkb=0
  while IFS= read -r _k; do
    [ $_cut = 1 ] && { _pd=$((_pd+1)); continue; }
    _p=${_k%%|*}; _r=${_k#*|}; _s=${_r%%|*}
    set -- "$@" "$_p"; echo "$_k" >> "$W/bk"; _bkb=$((_bkb + _s/1024))
    if [ $_bkb -ge "$BATCH_KB" ]; then flush "$@"; set --; : > "$W/bk"; _bkb=0; prog running "$_n"; fi
  done < "$W/miss"
  [ $# -gt 0 ] && flush "$@"
  NPEND=$((NPEND+_pd))
  # one JSON object for the category: totals over every current file we have counts for (cache + fresh)
  _o=$(awk 'FILENAME==ARGV[1] { split($0,a,"|"); nf++; kb+=int(a[2]/1024); m=a[3]+0; if(old==""||m<old) old=m; if(new==""||m>new) new=m; next }
    { nm=split($0,a,"|"); for(q=4;q<=nm;q++) h[q]+=a[q] }
    END { nk=split("'"$KEYS"'",K," "); h[5]+=h[12]; s=""; sp=""; t=0
      for(q=1;q<=nk;q++){ v=h[q+3]+0; t+=v; s=s sp "\"" K[q] "\":" v; sp="," }
      nf+=0; kb+=0; if(old=="") old=0; if(new=="") new=0
      print nf "|" kb "|" old "|" new "|" t "|" s }' "$W/cur" "$W/have")
  _nf=${_o%%|*}; _o=${_o#*|}; _kb=${_o%%|*}; _o=${_o#*|}; _old=${_o%%|*}; _o=${_o#*|}; _new=${_o%%|*}; _o=${_o#*|}
  _tot=${_o%%|*}; _h=${_o#*|}
  echo "$_n | files $_nf ($_sc scanned now, $_hc unchanged, $_pd pending), $_kb KB, oldest $( [ "$_old" != 0 ] && date -d @$_old '+%Y-%m-%d %H:%M' 2>/dev/null) | $_h" >>"$R"
  printf '%s{"n":"%s","u":"%s","m":"%s","t":"%s","x":"%s","e":"%s","c":"%s","files":%d,"kb":%d,"oldest":%s,"newest":%s,"total":%d,"scanned":%d,"cached":%d,"pending":%d,"hits":{%s}}' \
    "$SEP" "$_n" "$_u" "$M_M" "$M_T" "$M_X" "$M_E" "$M_C" "${_nf:-0}" "${_kb:-0}" "${_old:-0}" "${_new:-0}" "${_tot:-0}" $_sc "${_hc:-0}" $_pd "$_h" >> "$W/json"; SEP=","; }

sec "telemetry scan (read-only, budget ${BUDGET}s)"
: > "$R"; : > "$W/json"; SEP=""
# the DLT ring is ~95% of the bytes: give it 2/3 of the budget so the small sources always get scanned too
DEAD=$((T0 + BUDGET * 2 / 3))
# Per source: how it leaves the car (RE of the 260128 TmsVcrmApp / MOFManager / libmofgen2 strings + scripts;
# full write-up: recon/README.md "Upload paths"). meta <m: pull|push|none> <trigger> <sent as / transport> <evidence> <confidence>
# Text must not contain double quotes or backslashes (goes into JSON as-is).
meta(){ M_M=$1; M_T=$2; M_X=$3; M_E=$4; M_C=$5; }
meta pull "only when the server asks: MQTT request /vcrm/avn/fulllogreq (with a TID)" \
  "sysLog.zip / System_Log.zip, password-zipped, newest N files only (makesystemzip.sh) -> MOFManager HTTPS, topic /vcrm/avn/fulllog" \
  "TmsVcrmApp vcrmSystemLog: ReceiveOrderSystemLog, MakeSystemDltLog, dirs /log_data/dltlog + /space/dltlog, zip -P; a 408 is retried at the next ACC-on. NOT Standard_Log.zip (old label was wrong)" \
  "medium-high: strings + script of this build; trigger not decompiled; never seen happen on the car"
cat_json "DLT system log" "server pull on request (sysLog.zip)" "$LR"/log_data/dltlog/*
DEAD=$((T0 + BUDGET))
meta pull "same server request as the DLT system log (tmslog + syslog)" \
  "tmsLog.zip inside the system-log upload -> MOFManager HTTPS, /vcrm/avn/fulllog" \
  "TmsVcrmApp vcrmSystemLog: /log_data/telematics, [sys] tmslog / tmslog + syslog, D_VCRM_FULLLOG_TMSLOG_ZIP_PATH" \
  "medium-high: strings of this build"
cat_json "Telematics DLT" "server pull on request (tmsLog.zip)" "$LR"/log_data/telematics/*
meta pull "only when the server asks: MQTT request /vcrm/avn/errlogreq (with a TID)" \
  "Error_Log.zip / Err<N>Log.zip (split zips) -> MOFManager HTTPS, topic /vcrm/avn/errlog" \
  "TmsVcrmApp vcrmErrorLog: ReceiveOrderErrorLog, MakeErrorLogData, /log_data/vcrm/err%1, zip -s; err1..err16 hold DLT captures + .summary (on only err6 had data, 3.8 MB)" \
  "medium-high: strings of this build; what fills errN (DLT trigger) not traced"
cat_json "VCRM error captures" "server pull on request (Error_Log.zip)" $(find "$LR/log_data/vcrm" -path '*/vcrm/err*' -type f 2>/dev/null)
meta push "periodic / per trip / per event (driving, charging, every-log, ECU, DTC, all-diag), only for services the car is provisioned for; offline -> *_retry.dat, flushed at the next ACC-on" \
  "the zips in vcrmservice_data/* -> MOFManager HTTPS, /vcrm/drv/* and /infobigdata/* topics" \
  "TmsVcrmApp categories D_VCRM_*_ZIP/_RETRY, startRetryTimer, Send is 408 fail(Next AccOn Retry Case); the car's spool dirs were all EMPTY on (spool_listing)" \
  "high that this is the outbound queue; which services are on is unknown (provisioning is encrypted)"
cat_json "VCRM outbound spool" "push queue (anything here is waiting to go)" $(find "$LR/log_data/vcrm/vcrmservice_data" -type f 2>/dev/null)
meta push "periodic timer while ACC/IGN is on and LTE is registered, only if the VCRMStdLog service is provisioned" \
  "Standard_Log.zip -> MOFManager HTTPS, topic /vcrm/avn/stdlog" \
  "TmsVcrmApp vcrmStandardLog: /log_data/standarddlt/*.dlt, makestdlog.sh, timerCnt, transmissionflag, vcrmStdLogProvStatus. Content = VCRM's own records (CCS-1 log start, CCS-13 LTE signal + lat/lon, SYS-1/SYS-35 state), NOT the system log" \
  "medium: strings only; dir not seen in our listings; provisioning value unknown"
cat_json "VCRM standard log" "periodic push if provisioned (Standard_Log.zip)" "$LR"/log_data/standarddlt/*
meta none "-" \
  "local only (engineering-mode Copy log to USB, AppLogExtractor, can copy /log_data)" \
  "each app's own signal handler writes these (AppManager_*, *_backtrace.log, MOFManager_backtrace.log). No reference in the TmsVcrmApp upload code, MOFManager or libmofgen2. The earlier MOF cate_exception crash category was a false match on __cxa_allocate_exception" \
  "medium: absence of evidence in the binaries"
cat_json "Crash backtraces" "no upload path found (local only)" "$LR"/log_data/MOFManager_backtrace.log "$LR"/log_data/backtrace/* "$LR"/log_data/backtrace/*/*
meta pull "with the error-log server request (/vcrm/avn/errlogreq)" \
  "ERR5 summary (count + time, makeErr5.sh) in /log_data/vcrm/err5, plus /log_data/ramoops, in Error_Log.zip" \
  "TmsVcrmApp: MakeErr5summaryFile, /app/share/TmsVcrmApp/script/makeErr5.sh, /log_data/ramoops in the [err] code" \
  "medium: strings + script"
cat_json "Kernel crash (ramoops)" "server pull with the error log" $(find "$LR/log_data/ramoops" "$LR/sys/fs/pstore" -type f 2>/dev/null)
meta none "-" "local only" \
  "/log_data/audit appears only in auditd.conf, the update script and AppLogExtractor (USB copy); not in TmsVcrmApp, MOFManager or libmofgen2. Our tools land here only as SMACK/exec records" \
  "medium: absence of evidence"
cat_json "Audit log" "no upload path found (local only)" "$LR"/log_data/audit/*
meta none "-" "local only (MOF's own debug log, mofgen2.N, 1 MB rolling)" \
  "MOFManager writes /log_data/mof; no upload topic for it. MOF provisioning has LOG.target / LOG.file values whose meaning we have not traced" \
  "low-medium"
cat_json "MOF debug logs" "no upload path found (local only)" "$LR"/log_data/mof/*
# new cache = exactly the files that exist now (rotated-away DLT files drop out); keep it on the stick across reboots
mv -f "$W/newcache" "$C"; cp "$C" "$CS.tmp" 2>/dev/null && mv -f "$CS.tmp" "$CS" 2>/dev/null
# online state: is there an uplink the car could upload over right now?
UP=$(ip -4 -o addr 2>/dev/null | sed -n 's/^[0-9]*: \([a-z0-9]*\) .*inet \([0-9.]*\).*/\1=\2/p' | grep -v '^lo=' | tr '\n' ' ')
RT=$(ip route 2>/dev/null | sed -n 's/^default via \([0-9.]*\) dev \([a-z0-9]*\).*/\2 via \1/p' | head -n 1)
DUR=$(( $(date +%s) - T0 ))
{ _kj=""; for _k in $KEYS; do _kj="${_kj:+$_kj,}\"$_k\""; done
  printf '{"T":%s,"T0":%s,"dur":%d,"scanned":%d,"cached":%d,"pending":%d,"mb":%d,"keys":[%s],"cats":[' "$(date +%s)" "$T0" $DUR $NSCAN $NCACHE $NPEND $((SCANKB/1024)) "$_kj"
  cat "$W/json"; printf '],"ifaces":"%s","route":"%s"}\n' "$UP" "${RT:-none}"; } > "$J.tmp.$$" && mv -f "$J.tmp.$$" "$J"
cp "$J" "$OUT/telemetry.json" 2>/dev/null
prog done ""
echo "scan took ${DUR}s: $NSCAN files ($((SCANKB/1024)) MB) read now, $NCACHE unchanged (cached), $NPEND left pending (budget ${BUDGET}s)" >>"$R"
echo "interfaces: $UP ; default route: ${RT:-none}" >>"$R"; cat "$R" >>"$L"
finish 0
