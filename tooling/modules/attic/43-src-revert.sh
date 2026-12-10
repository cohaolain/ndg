#!/bin/sh
# MENU-HIDE: 1   (driven from the NDG hub pages; still runnable by hand)
# MENU-TITLE: Sources: revert to old (can0)
# MENU-DESC: A/C + PTC power and speed back to can0 0x56A/0x56B/0x56E (the vendor decode, sent only on change). RAM-only.
# Rewrites /tmp/.ndg_src.conf (tmpfs) with the pre- sources. Re-apply the new ones with 42.
cat > /tmp/.ndg_src.conf.tmp <<'CONF'
CLIM_SRC=can0
SPD_SRC=can0
DTE_SRC=can0
ODO_SRC=can0
SOC_SRC=can0
KW_SRC=can0
CONF
mv -f /tmp/.ndg_src.conf.tmp /tmp/.ndg_src.conf && echo "sources: $(tr '\n' ' ' < /tmp/.ndg_src.conf)"
