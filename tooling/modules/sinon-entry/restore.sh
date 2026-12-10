#!/bin/sh
# MENU-TITLE: Show SINON in Software Information again (PERSISTENT)
# MENU-DESC: Re-adds the "SINON" row to Settings > Software information exactly as SINON's installer does (version from SINON.log). Undo: 90.
. "$(dirname "$0")/_sinon_entry.sh"
VER=$(sed -n 's/^SINON \([0-9][0-9.]*\).*/\1/p' "$USB_ROOT/SINON.log" 2>/dev/null | head -n 1); [ -n "$VER" ] || VER=1.0.0
ROW="    { itemVisible: true, name1: \"SINON\", name2: \"$VER\" }, $MARK"
sec "re-add the SINON row (persistent), version $VER"
open_rw || { cleanup; finish 2; }
n=0; for f in $(screens); do
  grep -q "$MARK" "$f" && { echo "  $f: already has a SINON row" >>"$L"; continue; }
  [ "$(grep -c '^ *property var modelData: \[$' "$f")" = 1 ] || { echo "  REFUSED $f: modelData array not found exactly once" >>"$L"; continue; }
  b="$BK/$(echo "${f#$RV/}" | tr '/' '_')"; cp -p "$f" "$b" && echo "  saved original -> $b" >>"$L" || { echo "  REFUSED: backup failed" >>"$L"; continue; }
  # insert before the first line that is exactly "]" (trimmed) after the modelData line (same rule as SINON's model_end).
  # Plain shell loop: no awk -v (crashes the car's busybox).
  inm=0; done=0
  while IFS= read -r line || [ -n "$line" ]; do
    t=$(printf '%s' "$line" | tr -d ' \t\r')
    case "$t" in "propertyvarmodelData:[") inm=1;; "]") [ $inm = 1 ] && [ $done = 0 ] && { printf '%s\n' "$ROW"; done=1; inm=0; };; esac
    printf '%s\n' "$line"
  done < "$f" > "$f.ndgtmp"
  [ $done = 1 ] \
    && [ $(($(wc -l < "$f") + 1)) = "$(wc -l < "$f.ndgtmp")" ] && mv -f "$f.ndgtmp" "$f" && n=$((n+1)) && echo "  added SINON row to $f" >>"$L" && live_copy "$f" \
    || { rm -f "$f.ndgtmp"; echo "  FAILED on $f (left untouched)" >>"$L"; }
done
cleanup; echo "RESULT: $n screen(s) changed" >>"$L"; finish 0
