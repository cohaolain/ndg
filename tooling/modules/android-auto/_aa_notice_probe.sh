#!/bin/sh
# android-auto/_aa_notice_probe.sh STAGE -- READ-ONLY evidence for the Android Auto first-use notice (night).
# Logs what the car itself has stored for APP_PROJECTION_AA_INITPOPUP_SHOW (AppProjection shows the notice when it
# reads exactly "1"; a button on the notice writes "0"), straight from the persistence files under /Data, so it can
# run BEFORE anything is injected/patched/bound (no AppProjection, no PCL library, no D-Bus; only grep/dd/od reads).
# One block per call is appended to /tmp/.ndg_aa_notice.log (tmpfs); callers copy that file to their USB result dir.
# Line format:  NOTICE_PROBE <stage> up=<s> file=<path> size=<B> mtime=<...> md5=<...> hits=<n>
#               NOTICE_PROBE <stage>   @<offset>: <hex of the 96 bytes from the key's first byte>  guess=<0|1|?>
# The record layout of the .itz store is not documented here: the hex is the evidence; "guess" = first ASCII 0/1
# found after the key name (treat it as a hint). md5/mtime changing between stages = the store was written.
STAGE=${1:-unnamed}; OUTF=/tmp/.ndg_aa_notice.log; KEY=APP_PROJECTION_AA_INITPOPUP_SHOW
LST=/tmp/.ndg_aa_notice.files
up(){ cut -d' ' -f1 /proc/uptime 2>/dev/null; }
{
  if [ ! -s "$LST" ]; then   # find the backing file(s) once per boot (small partitions; grep -l stops at the first hit)
    for d in /Data/mnt-wt /Data/mnt-c /Data/mnt-backup; do [ -d "$d" ] && grep -rl "$KEY" "$d" 2>/dev/null; done > "$LST"
  fi
  n=0
  while read -r f; do
    [ -f "$f" ] || continue; n=$((n+1))
    # byte offsets of the key (busybox grep has no -b): strings -t d (fallback -o = octal), + any printable prefix
    offs=$( { strings -t d "$f" 2>/dev/null || strings -o "$f" 2>/dev/null | sed 's/^ *\([0-7]*\)/ 0\1/'; } | grep "$KEY" | head -n 6 |
      while read -r o s; do pre=${s%%"$KEY"*}; echo $(( o + ${#pre} )); done )
    set -- $offs
    echo "NOTICE_PROBE $STAGE up=$(up) file=$f size=$(wc -c < "$f" 2>/dev/null) mtime=$(date -r "$f" '+%Y-%m-%d_%H:%M:%S' 2>/dev/null) md5=$(md5sum "$f" 2>/dev/null | cut -c1-32) hits=$#"
    for o in $offs; do
      hx=$(dd if="$f" bs=1 skip="$o" count=96 2>/dev/null | od -An -tx1 | tr -d '\n' | tr -s ' ')
      g=$(dd if="$f" bs=1 skip=$((o + 32)) count=64 2>/dev/null | tr -c '01' '.' | sed 's/^\.*//' | cut -c1)
      echo "NOTICE_PROBE $STAGE   @$o:$hx  guess=${g:-?}"
    done
  done < "$LST"
  [ "$n" = 0 ] && echo "NOTICE_PROBE $STAGE up=$(up) NO persistence file under /Data/mnt-wt|mnt-c|mnt-backup holds $KEY (key never written -> read error -> no notice)"
} >> "$OUTF" 2>&1
tail -n 8 "$OUTF" 2>/dev/null | grep "NOTICE_PROBE $STAGE " | head -n 3
exit 0
