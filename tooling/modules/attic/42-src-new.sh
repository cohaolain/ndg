#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Sources: use new can1 values
# MENU-DESC: A/C + PTC power (can1 0x5F5/0x5F6) and speed (can1 0x4F1), all 10 Hz. Falls back to can0 if can1 goes quiet. RAM-only.
# Rewrites /tmp/.ndg_src.conf (tmpfs). ndg_canrx + the runner re-read it every second. Revert = 43.
cat > /tmp/.ndg_src.conf.tmp <<'CONF'
CLIM_SRC=can1
SPD_SRC=can1
DTE_SRC=can0
ODO_SRC=can0
SOC_SRC=can0
KW_SRC=can0
CONF
mv -f /tmp/.ndg_src.conf.tmp /tmp/.ndg_src.conf && echo "sources: $(tr '\n' ' ' < /tmp/.ndg_src.conf)"
