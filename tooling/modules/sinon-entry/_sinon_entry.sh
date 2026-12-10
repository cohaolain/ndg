# Shared helper for 90/91 (sourced). PERSISTENT edit of the AppSetup "Software Information" screens, approved by the maintainer
# ("puts us closer to normal / identical to SINON"). Mirrors SINON's own installer/uninstaller exactly
# (extras/sinon/{installer,uninstaller}/src/settings_confirmation.rs): the row
#     { itemVisible: true, name1: "SINON", name2: "<ver>" }, // SINON UNINSTALLER MARKER
# is inserted just before the closing "]" of "property var modelData: [" in
#     /app/share/AppSetup/qml_*/general/Q_AppSettingSysInfoVersion.qml
# Safety: works on an UNSHADOWED view of / (our menu bind-mounts a RAM copy over qml_new2.0), saves every original to the
# stick first, refuses on any structural surprise, writes via temp file + rename on the same fs, sync, remounts / ro again.
. "$(dirname "$0")/../_common.sh"
MARK="// SINON UNINSTALLER MARKER"; REL=general/Q_AppSettingSysInfoVersion.qml
RV=/tmp/.ndg_rootview; BK="$OUT/originals"
ROOTRO=0
cleanup(){ sync; umount "$RV" 2>/dev/null; rmdir "$RV" 2>/dev/null; [ "$ROOTRO" = 1 ] && { mount -o remount,ro / 2>>"$L" && echo "/ back to read-only" >>"$L" || echo "WARN: could not remount / ro (reboot restores it)" >>"$L"; }; }
open_rw(){
  mkdir -p "$RV" "$BK" || return 1
  # on-car: "FAILED on ... (left untouched)" x3 - the bind of / was taken while / was still ro, and a bind
  # mount keeps its OWN ro flag (remounting / rw later does not change it). So: / rw FIRST, then bind, and make sure the
  # bind itself is rw too.
  if grep -q "^[^ ]* / [^ ]* ro[, ]" /proc/mounts; then mount -o remount,rw / 2>>"$L" && ROOTRO=1 || { echo "REFUSED: remount rw failed" >>"$L"; return 1; }; fi
  mount --bind / "$RV" 2>>"$L" || { echo "REFUSED: bind of / failed" >>"$L"; return 1; }
  grep -q " $RV [^ ]* ro[, ]" /proc/mounts && { mount -o remount,bind,rw "$RV" 2>>"$L" || mount -o remount,rw "$RV" 2>>"$L"; }
  [ -d "$RV/app/share/AppSetup" ] || { echo "REFUSED: $RV/app/share/AppSetup missing (is /app a separate mount?)" >>"$L"; return 1; }
  touch "$RV/app/share/AppSetup/.ndg_w" 2>>"$L" && rm -f "$RV/app/share/AppSetup/.ndg_w" || { echo "REFUSED: $RV/app is still not writable ($(grep " $RV " /proc/mounts | cut -d' ' -f4))" >>"$L"; return 1; }
  echo "/ writable for this edit (was ro: $ROOTRO)" >>"$L"; return 0; }
screens(){ for d in "$RV"/app/share/AppSetup/qml_*; do [ -f "$d/$REL" ] && echo "$d/$REL"; done; }
live_copy(){ # the same file as currently shown (RAM copy if our menu bind is active) -> keep it in sync for this boot
  p=${1#$RV}; [ -f "$p" ] && ! cmp -s "$1" "$p" && grep -q " ${p%/general/*} " /proc/mounts 2>/dev/null && cp "$1" "$p" 2>/dev/null && echo "  also updated the live (RAM) copy $p" >>"$L"; }
