#!/bin/sh
# MENU-TITLE: Hide SINON from Software Information (PERSISTENT)
# MENU-DESC: Removes the "SINON" row that SINON's installer added to Settings > Software information - exactly like SINON's uninstaller (marker line only). Originals saved to the stick. SINON itself stays installed. Undo: 91.
. "$(dirname "$0")/_sinon_entry.sh"
sec "remove the SINON row (persistent)"
open_rw || { cleanup; finish 2; }
n=0; for f in $(screens); do
  c=$(grep -c "$MARK" "$f")
  if [ "$c" = 0 ]; then echo "  $f: no SINON row (nothing to do)" >>"$L"; continue; fi
  [ "$c" = 1 ] || { echo "  REFUSED $f: $c marker lines (expected 1)" >>"$L"; continue; }
  grep "$MARK" "$f" | grep -q 'name1: "SINON"' || { echo "  REFUSED $f: marker line is not the SINON row" >>"$L"; continue; }
  b="$BK/$(echo "${f#$RV/}" | tr '/' '_')"; cp -p "$f" "$b" && echo "  saved original -> $b" >>"$L" || { echo "  REFUSED: backup failed" >>"$L"; continue; }
  grep -v "$MARK" "$f" > "$f.ndgtmp" && [ $(($(wc -l < "$f") - 1)) = "$(wc -l < "$f.ndgtmp")" ] && grep -q "property var modelData: \[" "$f.ndgtmp" \
    && mv -f "$f.ndgtmp" "$f" && n=$((n+1)) && echo "  removed SINON row from $f" >>"$L" && live_copy "$f" || { rm -f "$f.ndgtmp"; echo "  FAILED on $f (left untouched)" >>"$L"; }
done
cleanup; echo "RESULT: $n screen(s) changed" >>"$L"; finish 0
