#!/bin/sh
# Read shared projection AP identity from USB-only config without sourcing/evaluating it.
# Optional <stick>/ndg-projection.conf: SSID=InsterAA, CHANNEL=149, HIDDEN=0, NAME=<HU name>
PROJ_SSID=InsterAA; PROJ_CH=$(sed -n 's/^PROJ_AP_CH=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1); PROJ_HIDDEN=$(sed -n 's/^AA_AP_HIDDEN=\([0-9]*\).*/\1/p' /tmp/.ndg_settings.conf 2>/dev/null | head -n 1); PROJ_NAME=
[ -n "$PROJ_CH" ] || PROJ_CH=149
[ -n "$PROJ_HIDDEN" ] || PROJ_HIDDEN=0
PROJ_FILE="${USB_ROOT:-}/ndg-projection.conf"
if [ -f "$PROJ_FILE" ]; then
  while IFS='=' read -r k v; do
    case "$k" in SSID) PROJ_SSID=$v;; CHANNEL) PROJ_CH=$v;; HIDDEN) PROJ_HIDDEN=$v;; NAME) PROJ_NAME=$v;; esac
  done < "$PROJ_FILE"
fi
case "$PROJ_SSID" in ''|*[!A-Za-z0-9._-]*) PROJ_SSID=InsterAA;; esac
[ "${#PROJ_SSID}" -le 32 ] || PROJ_SSID=InsterAA
case "$PROJ_CH" in 36|40|44|48|149|153|157|161) ;; *) PROJ_CH=149;; esac
case "$PROJ_HIDDEN" in 1) ;; *) PROJ_HIDDEN=0;; esac
case "$PROJ_NAME" in *[!A-Za-z0-9._\ -]*|'') PROJ_NAME=;; esac
PROJ_NAME=$(printf '%s' "$PROJ_NAME" | cut -c1-32)
# Validated vbtd-51 fingerprints (comma list, same set as wireless.sh EXP_VBT): 260128, 260319.
# The shared bridge and the CarPlay worker both accept any of these and refuse anything else.
PROJ_VBT_HASHES=55e21d077082e97f56fb113a1d3b216c0f2e63aa02fc4cd754a6593bc6cec9e0,e3347501b573d90e533ee915268d9cbe0a00931d8063d082e427c2af3061a387
