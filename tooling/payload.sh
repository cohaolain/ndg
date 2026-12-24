#!/bin/sh
# NDG plug-in session (payload.sh): run by SINON (or ERIS) from the USB stick root at start-up / plug-in.
# NON-PERSISTENT: everything is /tmp, RAM, bind mounts or the USB stick. Nothing in /rw_data; nothing survives a reboot.
# The USB stick is the KILL-SWITCH: unplug it and the watchdog tears everything down.
# MODULAR (tooling/modules/MODULES.conf): every module-specific part sits between "# >>> mod:NAME" and "# <<< mod:NAME";
# tooling/builds/ndgbuild.py deletes the blocks of modules a build does not include, so a build carries only its own code.
# Order = deadline first: startup notice -> hub bind -> car identity -> CAN decoder -> Android Auto arming -> runner.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
set +e
HERE=$(pwd); CODE=$HERE
# RAM RUNTIME (the maintainer: "stop treating USB removal as kill switch"): after the start-up notice bind, this build
# (scripts, binaries, pages) is copied to RAM (/tmp/.ndg_rt) and payload.sh re-executes itself from there (NDG_RT=1).
# CODE = where scripts and binaries run from (RAM); HERE = this build's folder ON THE STICK (settings, private config, logs/*
# results). Pulling the stick only stops logging (and CAN transmit, which must log every frame to the stick); everything else
# keeps running. A head-unit reboot without the stick is the failsafe: nothing of ours survives it.
[ "${NDG_RT:-0}" = 1 ] && [ -d "${NDG_STICK:-/nonexistent}" ] && HERE=$NDG_STICK
# STICK_MNT = the stick's real mount point (HERE may be a sub-folder, e.g. NDG-release/ after a build switch: on-car
# the unplug watchdogs grepped /proc/mounts for " $HERE ", never found it and tore the session down ~60 s after plug).
# Computed ONCE: after an unplug a leftover mount dir would df to the parent filesystem.
STICK_MNT=$(df -P "$HERE" 2>/dev/null | tail -n 1 | sed 's/.* //'); [ -n "$STICK_MNT" ] || STICK_MNT="$HERE"
# BUILD SWITCH (core): a stick can carry several builds. The one in the root runs unless <root>/ndg-switch.conf
# says BUILD=<id> and <root>/NDG-<id>/payload.sh exists: then that build runs instead, from its own folder (its own settings,
# logs/* results). Switched from the hub (NDG Settings › Build, tap 47) or by editing the file; takes effect at the next plug.
if [ "${NDG_RT:-0}" != 1 ] && [ "${NDG_SWITCHED:-0}" != 1 ] && [ -f "$HERE/ndg-switch.conf" ]; then
  _sw=$(sed -n 's/^BUILD=\([a-z0-9-]*\).*$/\1/p' "$HERE/ndg-switch.conf" 2>/dev/null | head -n 1)
  _me=$(sed -n 's/^NDG_BUILD=\([a-z0-9-]*\).*$/\1/p' "$HERE/ndg-build.conf" 2>/dev/null | head -n 1)
  if [ -n "$_sw" ] && [ "$_sw" != "$_me" ] && [ -f "$HERE/NDG-$_sw/payload.sh" ]; then
    export NDG_SWITCHED=1 NDG_STICK_ROOT="$HERE"; cd "$HERE/NDG-$_sw" && exec sh ./payload.sh
  fi
fi
ts(){ date +%H:%M:%S 2>/dev/null || cut -d. -f1 /proc/uptime; }
# ---- EARLY single-instance guard for a FRESH plug (before any expensive bring-up). On slower head units (e.g. fw 240710,
# issue #3) SINON fires payload.sh many times in quick succession; copying the build to RAM takes a few seconds, so the
# PID lock far below (it only guards the slow recon/Wi-Fi sections) is reached too late and 10+ runners/CAN decoders/hub
# binds pile up. This atomic mkdir lock stops that at the very top. It engages ONLY on a brand-new plug: the same session
# re-entering payload.sh (RAM stage NDG_RT=1 keeps the SAME pid across exec; build switch NDG_SWITCHED=1; recon sub-run
# NDG_RECON_ONLY=1) is NOT a new plug and passes straight through. A dead/stale holder is stolen so a reboot can't wedge it.
if [ "${NDG_RT:-0}" != 1 ] && [ "${NDG_SWITCHED:-0}" != 1 ] && [ "${NDG_RECON_ONLY:-0}" != 1 ]; then
  # mkdir is atomic but the holder pid is written in a SEPARATE step: a duplicate that catches the lock dir in that window
  # reads an EMPTY pid and must WAIT, not treat it as stale and steal (that let two full bring-ups through; found and fixed
  # by beckershoff in his fork, ee1c3be, reproduced 40/40 under load). ~5 s with no pid = the winner died -> steal.
  NDG_PLUGLOCK=/tmp/.ndg_plug.lock; _w=0
  while ! mkdir "$NDG_PLUGLOCK" 2>/dev/null; do
    _hp=$(cat "$NDG_PLUGLOCK/pid" 2>/dev/null)
    if [ -z "$_hp" ]; then
      _w=$((_w+1)); [ "$_w" -ge 50 ] && { rm -rf "$NDG_PLUGLOCK" 2>/dev/null; _w=0; }
      sleep 0.1 2>/dev/null || { sleep 1; _w=$((_w+9)); }; continue
    fi
    if [ "$_hp" != "$$" ] && [ -d "/proc/$_hp" ] && tr '\0' ' ' <"/proc/$_hp/cmdline" 2>/dev/null | grep -q payload.sh; then
      exit 0   # another fresh plug is already bringing the session up; this duplicate trigger does nothing
    fi
    rm -rf "$NDG_PLUGLOCK" 2>/dev/null   # stale (holder gone / not a payload.sh): steal it and retry
  done
  echo $$ > "$NDG_PLUGLOCK/pid"
  # ---- ONE SESSION PER PHYSICAL PLUG (issue #4: usb2root's AppLauncher re-fires VarUpgrade about every 60 s while the
  # stick stays in, and the lock above is released when payload.sh finishes, so each re-fire started a full new bring-up).
  # The kernel gives every USB enumeration a new devnum, so <bus>-<devnum> of the stick's USB device identifies THIS plug:
  # a later trigger with the same id is a re-fire, not a re-plug, and does nothing. A real re-plug gets a new devnum and
  # runs. If the id cannot be worked out (no sysfs path), there is no guard (old behaviour). NDG_FORCE=1 bypasses it.
  # (busybox awk: parameters via ENVIRON, not -v, which crashes the car's awk)
  _plugid(){ _d=$(NDG_M="$1" awk 'index(ENVIRON["NDG_M"] "/", $2 "/") == 1 && length($2) > length(b) { b = $2; d = $1 } END { print d }' /proc/mounts 2>/dev/null)
    _d=${_d##*/}; [ -n "$_d" ] || return 1
    _p=$(readlink -f "/sys/class/block/$_d" 2>/dev/null); [ -n "$_p" ] || return 1
    while [ -n "$_p" ] && [ "$_p" != / ]; do
      [ -f "$_p/devnum" ] && [ -f "$_p/busnum" ] && { echo "$(cat "$_p/busnum")-$(cat "$_p/devnum")"; return 0; }
      _p=${_p%/*}; done; return 1; }
  _pid_now=$(_plugid "$HERE") || _pid_now=""
  if [ -n "$_pid_now" ] && [ "${NDG_FORCE:-0}" != 1 ] && [ "$(cat /tmp/.ndg_plug.id 2>/dev/null)" = "$_pid_now" ]; then
    echo "$(cut -d' ' -f1 /proc/uptime) re-trigger ignored (same plug $_pid_now, launcher ${NDG_LAUNCHER:-?})" >> /tmp/.ndg_plug.retrigger 2>/dev/null
    rm -rf "$NDG_PLUGLOCK"; exit 0
  fi
  # FALLBACK when the plug id cannot be worked out (beckershoff 06861ad: on an IONIQ 5 usb2root re-ran payload.sh every few
  # seconds and each run tore the running session down ~every 2 min): the running session's unplug watcher only ends on a
  # real unplug, so while it lives this trigger is a re-fire. Only without an id: with one, a quick re-plug (new id) still
  # runs even if the old watcher has not noticed the unplug yet.
  if [ -z "$_pid_now" ] && [ "${NDG_FORCE:-0}" != 1 ]; then
    _lw=$(cat /tmp/.ndg_live_watcher 2>/dev/null)
    if [ -n "$_lw" ] && [ "$_lw" != "$$" ] && [ -d "/proc/$_lw" ] && { tr '\0' ' ' <"/proc/$_lw/cmdline"; } 2>/dev/null | grep -q payload.sh; then
      echo "$(cut -d' ' -f1 /proc/uptime) re-trigger ignored (no plug id; the session's unplug watcher $_lw still runs, launcher ${NDG_LAUNCHER:-?})" >> /tmp/.ndg_plug.retrigger 2>/dev/null
      rm -rf "$NDG_PLUGLOCK"; exit 0
    fi
  fi
  [ -n "$_pid_now" ] && echo "$_pid_now" > /tmp/.ndg_plug.id
  # The RAM stage runs under the SAME pid (exec), so the lock stays valid across the handoff. Release it when this
  # first-stage process actually exits (it does NOT exit on the exec into RAM); a reboot clears /tmp regardless.
  trap '[ "$(cat "$NDG_PLUGLOCK/pid" 2>/dev/null)" = "$$" ] && rm -rf "$NDG_PLUGLOCK"' EXIT
fi
if [ "${NDG_RT:-0}" = 1 ]; then   # second stage (from RAM): same session, same folder, nothing re-created
  TS=$NDG_TS; SUBRUN=0; W=/tmp/.ndg; OUT="$HERE/logs/$TS"; L="$OUT/session.log"; SYNCPID=${NDG_SYNCPID:-}
else
# The head unit's clock syncs a second or two after power-on, and we start very early (~5 s uptime), so we often race it
# and get a 1970 date -> an "up<N>s" folder name. It is not slow or broken, just later than us. Wait briefly (bounded) for
# a real time before naming the session, so almost every plug gets a proper timestamp. Only in the first ~20 s of boot (a
# later plug already has a clock) and capped at ~6 s; never blocks if the clock genuinely never comes.
TS=$(date +%Y%m%d-%H%M%S 2>/dev/null)
case "$TS" in 19700101*|"")
  _cw=0; while [ "$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 99)" -lt 20 ] && [ "$_cw" -lt 12 ]; do sleep 0.5; _cw=$((_cw+1))
    TS=$(date +%Y%m%d-%H%M%S 2>/dev/null); case "$TS" in 19700101*|"") ;; *) break;; esac; done
  case "$TS" in 19700101*|"") TS="up$(cut -d. -f1 /proc/uptime 2>/dev/null)s";; esac;;
esac
SUBRUN=0      # 1 = a module re-runs this script for its own section only (no hub, no decoder, no Android Auto)
# RECON-ONLY (Tools > Debug > "Full recon"): run only the recon sections into their own logs/<ts>_recon folder.
SUBRUN="${NDG_RECON_ONLY:-0}"; [ "$SUBRUN" = 1 ] && TS="${TS}_recon"
# OUTPUT LAYOUT (the maintainer: "tidy up the logs output into a single log folder"), in this build's folder:
#   logs/<ts>/                  one folder per plug: session.log, runner.log, module logs; button runs as <module>-<hhmmss>/
#   recordings/can/<ts>/        CAN recording (can_all.log + rotated parts)
#   recordings/screen/<ts>/     screen video / snapshots
# : the clock is often not set yet at an early boot -> "up5s", which the NEXT early boot would reuse
# (mixing two sessions' logs). Never reuse a folder: boot<N>_ prefix for clockless names, _<N> suffix otherwise.
case "$TS" in up*) _n=1; while [ -e "$HERE/logs/boot${_n}_$TS" ] || ls -d "$HERE"/logs/boot${_n}_* >/dev/null 2>&1; do _n=$((_n+1)); done; TS="boot${_n}_$TS";;
  *) [ -e "$HERE/logs/$TS" ] && { _n=2; while [ -e "$HERE/logs/${TS}_$_n" ]; do _n=$((_n+1)); done; TS="${TS}_$_n"; };; esac
W=/tmp/.ndg; [ "$SUBRUN" = 1 ] && W=/tmp/.ndg_sub   # never wipe the boot run's staged binaries
[ "${NDG_RT:-0}" = 1 ] || rm -rf "$W"; mkdir -p "$W"
OUT="$HERE/logs/$TS"; mkdir -p "$OUT"; L="$OUT/session.log"
echo "NDG SESSION $TS  id=$(id 2>/dev/null)  start=$(ts)  uptime=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)s" >"$L"
fi
# Publish the session paths as soon as the log directory exists. Early feature startup can now log
# into this plug's folder while the UI and CAN decoder finish in parallel.
echo "$OUT" > /tmp/.ndg_session_dir
echo "$TS" > /tmp/.ndg_session_ts
# TIMELINE: "@ <uptime s> <label>" lines (tooling/analysis/payload_timeline.py turns them into a table)
stamp(){ echo "@ $(cut -d' ' -f1 /proc/uptime 2>/dev/null) $*" >>"$L"; }
if [ "${NDG_RT:-0}" = 1 ]; then stamp "payload continues from RAM ($CODE)"
else
stamp "payload start (launcher: ${NDG_LAUNCHER:-sinon/eris?})"   # SCOURGE/usb2root set NDG_LAUNCHER; SINON and ERIS run payload.sh directly and do not (detected by footprint later, line ~438)
# Where the boot time goes BEFORE this line (read-only, once per plug, in the background): how the launcher's unit is
# ordered in the car's boot, and when the kernel saw and mounted the stick (seconds since boot; no serial lines).
if [ "${NDG_RT:-0}" != 1 ] && [ "${NDG_SWITCHED:-0}" != 1 ]; then
  ( { echo "launcher unit (ordering lines only):"
      for _u in sinon eris; do [ -f "/etc/systemd/system/$_u.service" ] && { echo "[$_u.service]"; grep -E '^(After|Before|Wants|Requires|RequiresMountsFor|DefaultDependencies|Type|WantedBy|Condition[A-Za-z]*)=' "/etc/systemd/system/$_u.service"; }; done
      echo "stick in the kernel log:"
      dmesg 2>/dev/null | grep -iE 'usb [0-9]+-[0-9.]+: new |usb-storage|Attached SCSI|sd[a-z]: sd[a-z][0-9]|FAT-fs' | grep -vi serial | head -n 12
      echo "this line: uptime $(cut -d' ' -f1 /proc/uptime 2>/dev/null) s"
    } > "$OUT/boot_entry.txt" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
fi
( while :; do sleep 5; sync 2>/dev/null; done ) & SYNCPID=$!   # flush USB every 5s so a pulled stick loses <=5s of output
# a new plug: the stick is back (logging on again); where modules find the stick and how to tell it is still there
rm -f /tmp/.ndg_nousb; echo "$HERE" > /tmp/.ndg_stick_dir; echo "$STICK_MNT" > /tmp/.ndg_stick_mnt
fi
# The car's busybox has NO `timeout` applet -> a no-op fallback would make EVERY T call un-capped, so one
# blocking command (e.g. dbus-send --print-reply to a non-answering dest) stalls the whole payload. Shell watchdog instead.
if command -v timeout >/dev/null 2>&1; then T(){ _t=$1; shift; timeout "$_t" "$@"; }
else T(){ _t=$1; shift; "$@" & _tp=$!; ( sleep "$_t"; kill -9 "$_tp" 2>/dev/null ) >/dev/null 2>&1 & _tw=$!; wait "$_tp" 2>/dev/null; _tr=$?; { kill "$_tw"; wait "$_tw"; } >/dev/null 2>&1; return "$_tr"; }; fi   # reap the killed watchdog under a redirect: no "Terminated (sleep ...; kill -9 ...)" job notice in the logs
sec(){ echo "" >>"$L"; echo "===== $1  [$(ts) up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)] =====" >>"$L"; [ "${2:-}" = nosync ] || sync 2>/dev/null; }   # sync = flush USB each section so an unplug can't truncate the log/outputs
# (nosync: a deadline section. sync flushes EVERY filesystem; at boot it blocked ~17 s before the hub bind on-car. The
# 5 s sync loop above still bounds what an unplug can lose.)
run(){ _t=$1; shift; echo "+ $*" >>"$L"; T "$_t" "$@" >>"$L" 2>&1; _rr=$?; echo "  rc=$_rr [$(ts)]" >>"$L"; return "$_rr"; }   # returns the command's rc (was always 0: `run ... || STOP` never fired)

# ---- BUILD IDENTITY (ndg-build.conf, written by tooling/builds/ndgbuild.py; parsed, never executed) ----
# NDG_FEATURES = the MODULES.conf modules in this build. A stick without the file (older deploy) = everything.
NDG_BUILD_DEFAULT=ndg
BCF="$CODE/ndg-build.conf"
NDG_BUILD=$(sed -n 's/^NDG_BUILD=\([a-z0-9]*\)$/\1/p' "$BCF" 2>/dev/null | head -n 1); NDG_BUILD=${NDG_BUILD:-$NDG_BUILD_DEFAULT}
NDG_NAME=$(sed -n 's/^NDG_NAME=\([A-Za-z0-9 ._-]*\)$/\1/p' "$BCF" 2>/dev/null | head -n 1)
NDG_VER=$(sed -n 's/^NDG_VER=\([0-9A-Za-z.:_-]*\)$/\1/p' "$BCF" 2>/dev/null | head -n 1)
NDG_BUILT=$(sed -n 's/^NDG_BUILT=\([0-9-]*\)$/\1/p' "$BCF" 2>/dev/null | head -n 1)   # assembly time (NDG_VER = git release string)
NDG_DEBUG=$(sed -n 's/^NDG_DEBUG=\([01]\)$/\1/p' "$BCF" 2>/dev/null | head -n 1); NDG_DEBUG=${NDG_DEBUG:-1}
NDG_FEATURES=$(sed -n 's/^NDG_FEATURES=\([a-z0-9 -]*\)$/\1/p' "$BCF" 2>/dev/null | head -n 1); [ -n "$NDG_FEATURES" ] || NDG_FEATURES=all
feat(){ case " $NDG_FEATURES " in *" $1 "*|*" all "*) return 0;; esac; return 1; }
echo "build: ${NDG_NAME:-?} ($NDG_BUILD) ver=${NDG_VER:-?} built=${NDG_BUILT:-?} debug_labels=$NDG_DEBUG modules: $NDG_FEATURES" >>"$L"
# ---- STICK CHECK: is every file of this build here? (ndg-files.lst, written by ndgbuild.py; names only, never executed.)
# An update that was cut short (stick pulled before the write finished) leaves scripts missing or empty: modules then
# fail one by one with odd errors. Say so once, here, and on the hub's Info page. Existence only: no file is read.
# Checked on the stick only: the RAM copy holds a part of the build and inherits the result.
_mfirst=; _mtot=0
if [ "${NDG_RT:-0}" = 1 ]; then NDG_MISSING=${NDG_MISSING:-0}
elif NDG_MISSING=0; [ -f "$CODE/ndg-files.lst" ]; then
  while read -r _mf; do
    case "$_mf" in ''|/*|*..*|*[!A-Za-z0-9._/-]*) continue;; esac
    _mtot=$((_mtot + 1)); [ -s "$CODE/$_mf" ] || { NDG_MISSING=$((NDG_MISSING + 1)); [ -n "$_mfirst" ] || _mfirst=$_mf; }
  done < "$CODE/ndg-files.lst"
elif [ ! -s "$BCF" ]; then NDG_MISSING=1; _mfirst=ndg-build.conf; _mtot=1
fi
export NDG_MISSING
if [ "$NDG_MISSING" -gt 0 ] && [ "${NDG_RT:-0}" != 1 ]; then
  echo "STICK INCOMPLETE: $NDG_MISSING of $_mtot files of this build are missing or empty (first: $_mfirst). The update was not written completely: install the build again and eject the stick safely. Modules may fail below." >>"$L"
fi

# USER SETTINGS: <stick>/ndg-settings.conf, edited from the hub. Created from ndg-settings.default.conf (generated per
# build) on first plug. KEY=digits only (never sourced). Copy in /tmp/.ndg_settings.conf.
SETC="$HERE/ndg-settings.conf"; [ -f "$SETC" ] || cp "$CODE/ndg-settings.default.conf" "$SETC" 2>/dev/null
grep -E '^[A-Z][A-Z0-9_]{1,40}=[0-9]+' "$SETC" 2>/dev/null | sed 's/[^A-Z_0-9=].*//' > /tmp/.ndg_settings.conf
# keys the stick's file does not have yet (a newer NDG) take this build's default, so a later save from the hub never
# picks an arbitrary value for them.
# One awk (was a grep per key: ~60 processes at boot).
grep -E '^[A-Z][A-Z0-9_]{1,40}=[0-9]+' "$CODE/ndg-settings.default.conf" 2>/dev/null | sed 's/[^A-Z_0-9=].*//' |
  awk -F= 'FILENAME != "-" { h[$1] = 1; next } !($1 in h) { h[$1] = 1; print }' /tmp/.ndg_settings.conf - > /tmp/.ndg_settings.add 2>/dev/null &&
  cat /tmp/.ndg_settings.add >> /tmp/.ndg_settings.conf; rm -f /tmp/.ndg_settings.add
# >>> mod:aa-cluster-tbt
# Maps preconditioning stopped for this route before a re-plug (aa-cluster-tbt/_pcstop.sh): keep its RAM-only override
[ -f /tmp/.ndg_pc_maps_stop ] && sed 's/^AA_PRECOND=[0-9]*/AA_PRECOND=0/' /tmp/.ndg_settings.conf > /tmp/.ndg_settings.pcs 2>/dev/null && mv -f /tmp/.ndg_settings.pcs /tmp/.ndg_settings.conf
# <<< mod:aa-cluster-tbt
# the first KEY= line's leading digits; the shell's own read (setv runs ~40x at plug: was sed + head each time)
setv(){ while IFS='=' read -r _sk _sv; do [ "$_sk" = "$1" ] && { echo "${_sv%%[!0-9]*}"; return 0; }; done 2>/dev/null < /tmp/.ndg_settings.conf; }
# PRIVACY (tooling/docs/PRIVACY.md): identifiers are scrubbed while they are written (ndg_scrub, one awk per stream);
# credentials are never copied. LOG_RAW=1 (Developer tools) keeps raw identifiers for the owner's own debugging.
. "$CODE/modules/_privacy.sh"; ndg_priv_init "$HERE"
echo "privacy: $(ndg_raw && echo "LOG_RAW=1 - identifiers kept RAW in this plug's logs (do not share them)" || echo "identifiers scrubbed while logging (LOG_RAW=0)")" >>"$L"
# DEVELOPER TOOLS (one build): modules marked `debug = 1` in MODULES.conf ship in the build but stay hidden in the
# hub and skip their plug-time actions unless DEBUG_TOOLS=1 (NDG Settings › Developer tools).
NDG_DEBUG_MODULES=$(sed -n 's/^NDG_DEBUG_MODULES=\([a-z0-9 -]*\)$/\1/p' "$BCF" 2>/dev/null | head -n 1)
# MODULES.conf `untested = 1`: hidden in the hub unless TRY_UNTESTED=1 (NDG Settings › Untested features)
NDG_UNTESTED_MODULES=$(sed -n 's/^NDG_UNTESTED_MODULES=\([a-z0-9 -]*\)$/\1/p' "$BCF" 2>/dev/null | head -n 1)
DBG=$(setv DEBUG_TOOLS); DBG=${DBG:-0}; dbg(){ [ "$DBG" = 1 ]; }
echo "developer tools: $(dbg && echo ON || echo off) (${NDG_DEBUG_MODULES:-none})" >>"$L"
# the hub's choices ("KEY=v  # [0,1] ..." / "[120-320/10]" in the defaults file) -> "KEY spec" lines, for the tap channel
sed -n 's/^\([A-Z][A-Z0-9_]*\)=[0-9]* *# \[\([0-9,/-]*\)\].*/\1 \2/p' "$CODE/ndg-settings.default.conf" 2>/dev/null > /tmp/.ndg_choices

# processes our modules may leave running (killed on replug and on unplug)
KILLP="ndg_runner NotifySpeedValueEvent"
KILLP="$KILLP CANService"
KILLP="$KILLP SetCANMicomRecv micom.audio',eavesdrop"
KILLP="$KILLP modules/screen/record.sh"
KILLP="$KILLP CANService"                              # SIGTERM -> a running preconditioning timer sends the factory cancel
KILLP="$KILLP modules/n-sound/ .ndg_nsound_bin/ndg_nsound"   # the n-sound supervisors + the synth (aplay then ends on EOF)
KILLP="$KILLP AppTestAgent"                           # N Sound audio overlay: SIGTERM -> it closes the mixing channel
# kill processes whose command line contains any pattern. pgrep -f when this busybox has it (one process per pattern);
# else a /proc walk, which forks `tr` per process and took 7-18 s at boot on-car - so callers skip it when nothing of
# ours can be running (killp_needed).
killp(){ if command -v pgrep >/dev/null 2>&1; then for k in "$@"; do for q in $(pgrep -f "$k" 2>/dev/null); do [ "$q" = $$ ] || kill "$q" 2>/dev/null; done; done; return; fi
  for p in /proc/[0-9]*; do c=$(tr '\0' ' ' 2>/dev/null <"$p/cmdline"); for k in "$@"; do case "$c" in *"$k"*) kill "${p#/proc/}" 2>/dev/null; break;; esac; done; done; }
# anything of a previous NDG session in this boot? (/tmp is RAM: a fresh boot has none of these)
killp_needed(){ [ -f /tmp/.ndg_menu.state ] || [ -f /tmp/.ndg_runner.pid ] || [ -f /tmp/.ndg_spdmon.pid ] || [ -d /tmp/.ndg_cantx_bus ] || [ -f /tmp/.ndg_hu_alive ]; }
BIN="$CODE/bin"; [ -d "$BIN" ] || BIN="$CODE"

# ============================================================ 0. STARTUP NOTICE (deadline: before the notice is first drawn) - FIRST
# press the start-up safety notice's Confirm as soon as the car enables it. The app compiles that screen when it first
# shows it, so the overlay must be bound before then (AppStandbyClock starts ~6 s after boot; SINON starts us ~5.8 s).
# : was behind the AA probe -> bound at ~14 s = always too late. Default ON.
if [ "$SUBRUN" != 1 ] && [ "${NDG_RT:-0}" != 1 ] && [ "$(setv STARTUP_CONFIRM)" != 0 ]; then
  NDG_LOG="$L" sh "$CODE/modules/startup-confirm/arm.sh" </dev/null; stamp "startup notice auto-press armed"
fi
# >>> mod:android-auto
# addioCable (LocalPaperAI's wireless CarPlay, a PERSISTENT install) shares wlan0, /run/iap2bt, the iap2bt name and the
# CarPlay library with our wireless projection: log it, and when our projection starts at plug, stop it for this boot
# with its own "off" BEFORE the CarPlay premount and our hotspot (android-auto/_addio.sh; nothing deleted).
if [ "$SUBRUN" != 1 ] && [ "${NDG_RT:-0}" != 1 ] && [ -f "$CODE/modules/android-auto/_addio.sh" ]; then
  ( . "$CODE/modules/android-auto/_addio.sh"
    addio_check
    if addio_installed && { [ "$(setv AA_WIRELESS_AUTO)" = 1 ] || [ "$(setv CP_WIRELESS_AUTO)" = 1 ]; }; then
      addio_off_before_ndg; fi ) </dev/null
  stamp "addioCable check done"
fi
# <<< mod:android-auto
# >>> mod:carplay
# CarPlay media audio shim BEFORE AppProjection first starts (~8-13 s): it then loads with the shim and needs no restart
# (otherwise the CarPlay worker restarts it once, before wireless AA loads its helper). Only when CarPlay starts at plug.
if [ "$SUBRUN" != 1 ] && [ "${NDG_RT:-0}" != 1 ] && [ "$(setv CP_WIRELESS_AUTO)" = 1 ] && [ "$(setv CP_AUDIO_SHIM)" != 0 ] && \
   [ -f "$CODE/modules/carplay/cpaac-premount.sh" ]; then
  L="$L" BIN="$BIN" sh "$CODE/modules/carplay/cpaac-premount.sh" </dev/null; stamp "CarPlay audio shim premount done"
fi
# <<< mod:carplay

# ============================================================ 0a. A NEW PLUG IN THE SAME BOOT: end the previous session's jobs
# On-car (second plug ~1 min after the first): the previous session's wireless AA kept running from the replaced RAM copy
# (getcwd errors, logging into the old folder) while the new session re-ran the EV-model / nav-receiver arms next to the
# old ones. Before the RAM copy is replaced: stop the old runner (its taps keep running), the old arm watchers, and ask a
# wireless AA instance WITHOUT a phone to stop (the early start below waits for its teardown and starts it fresh; one with
# a phone connected is left alone). The CAN TX follower gets its normal SIGTERM from the hub step (menu_down) as before.
if [ "$SUBRUN" != 1 ] && [ "${NDG_RT:-0}" != 1 ]; then
  _prev=""
  _rp=$(cat /tmp/.ndg_runner.pid 2>/dev/null); [ -n "$_rp" ] && [ -d "/proc/$_rp" ] && { kill "$_rp" 2>/dev/null; _prev="$_prev runner"; }
  [ -f /tmp/.ndg_spdmon.pid ] && kill "$(cat /tmp/.ndg_spdmon.pid)" 2>/dev/null
  _armp=""
  _armp="$_armp modules/ev-model/arm.sh"
  _armp="$_armp modules/aa-cluster-tbt/arm.sh"
  [ -n "$_armp" ] && killp_needed && for _q in $(pidof sh bash 2>/dev/null); do [ "$_q" = $$ ] && continue
    _c=$(tr '\0' ' ' 2>/dev/null <"/proc/$_q/cmdline"); for _a in $_armp; do case "$_c" in *"$_a"*) kill "$_q" 2>/dev/null; _prev="$_prev arm:$_q"; break;; esac; done; done
  if [ -f "$CODE/modules/android-auto/_aa_state.sh" ]; then
    _op=$( . "$CODE/modules/android-auto/_aa_state.sh"; aa_owner_pid )
    if [ -n "$_op" ]; then
      if ( . "$CODE/modules/android-auto/_aa_state.sh"; aa_connected ); then _prev="$_prev aa:$_op(phone connected, kept)"
      else touch /tmp/.ndg_aa_stop; _prev="$_prev aa:$_op(stop requested)"; fi
    fi
  fi
  [ -n "$_prev" ] && { echo "previous session in this boot: stopped/asked to stop:$_prev" >>"$L"; stamp "previous session's jobs stopped"; }
fi

# ============================================================ 0b. COPY THE BUILD TO RAM (after the deadline-critical bind)
# Runs in the background while the AA notice probe reads; the switch to RAM happens right after it. Into a NEW folder, then a
# rename: a previous plug's processes keep their open files. Not enough RAM / copy failed = keep running from the stick (logged).
RT=/tmp/.ndg_rt; RTCP=""
if [ "$SUBRUN" != 1 ] && [ "${NDG_RT:-0}" != 1 ] && [ "${NDG_NO_RT:-0}" != 1 ] && [ -f "$HERE/payload.sh" ]; then
  _need=$(cd "$HERE" && du -sk payload.sh ndg_runner.sh modules payloads bin homescreen-pages 2>/dev/null | awk '{k+=$1} END{print k+0}')
  _free=$(df -Pk /tmp 2>/dev/null | tail -n 1 | sed 's/  */ /g' | cut -d' ' -f4)
  if [ "${_free:-0}" -gt $(( ${_need:-0} * 3 + 8192 )) ] 2>/dev/null; then
    ( rm -rf "$RT.new"; mkdir -p "$RT.new" && cd "$HERE" && \
      mkdir -p payloads && cp -a payload.sh ndg_runner.sh modules payloads bin homescreen-pages "$RT.new"/ && \
      for _c in ndg-build.conf ndg-settings.default.conf ndg-support.conf; do [ -f "$_c" ] && cp "$_c" "$RT.new"/; done && \
      echo "$_need" > "$RT.new/.complete" ) </dev/null >/dev/null 2>&1 & RTCP=$!
    stamp "copy to RAM started (${_need} KB, /tmp free ${_free} KB)"
  else echo "RAM runtime: NOT copied (/tmp free ${_free:-?} KB, need ${_need:-?} KB x3) - running from the stick; pulling it will break taps" >>"$L"; fi
fi

# ============================================================ 0. AA NOTICE PROBE (read-only; before any bind/inject)
# reads the Android Auto first-use-notice state as the car left it, before anything of ours runs (capped at 5 s: the
# startup notice bind ran just before it; the probe reads AA state only). Log /tmp/.ndg_aa_notice.log, copied into this plug's folder at the end.
if [ "$SUBRUN" != 1 ] && [ "${NDG_RT:-0}" != 1 ] && [ -f "$CODE/modules/android-auto/_aa_notice_probe.sh" ]; then
  T 5 sh "$CODE/modules/android-auto/_aa_notice_probe.sh" plug </dev/null >/dev/null 2>&1; stamp "AA notice probe done"
fi
if [ -n "$RTCP" ]; then
  wait "$RTCP" 2>/dev/null
  if [ -f "$RT.new/.complete" ]; then
    rm -rf "$RT.old"; [ -d "$RT" ] && mv "$RT" "$RT.old"; mv "$RT.new" "$RT" && { rm -rf "$RT.old" & }
    stamp "build copied to RAM ($RT): continuing from there"
    export NDG_RT=1 NDG_STICK="$HERE" NDG_TS="$TS" NDG_SYNCPID="$SYNCPID"
    cd "$RT" && exec sh "$RT/payload.sh"
    echo "RAM runtime: exec FAILED - continuing from the stick" >>"$L"
  else echo "RAM runtime: copy incomplete - continuing from the stick" >>"$L"; rm -rf "$RT.new"; fi
fi
# ============================================================ 0c. START-UP SYSTEM LOG CAPTURE (SYSLOG_CAPTURE=1; read-only)
# Right after the RAM handoff so the first minutes of boot are covered (a vendor app restarted / crashed in the first ~60 s):
# the vendor apps' process timeline every 2 s for 5 min + snapshots of dmesg, DLT, crash files, ps at plug / +60 s / +180 s
# into logs/<ts>/system/. Detached, lowest CPU + I/O priority, never waited for (one fork here). modules/syslog/README.md.
if [ "$SUBRUN" != 1 ] && [ "$(setv SYSLOG_CAPTURE)" = 1 ] && [ -f "$CODE/modules/syslog/_capture.sh" ]; then
  ( sh "$CODE/modules/syslog/_capture.sh" "$OUT/system" plug ) </dev/null >/dev/null 2>&1 &
  stamp "system log capture started (background, 5 min) -> system/"
fi
# >>> mod:syslog
# load / I/O / stall sampler for the whole plug (SYSMON=1, module syslog): RAM log, appended to logs/<ts>/sysmon.log every 30 s
if [ "$SUBRUN" != 1 ] && [ "$(setv SYSMON)" = 1 ] && [ -f "$CODE/modules/syslog/_sysmon.sh" ]; then
  _smp=$(cat /tmp/.ndg_sysmon.pid 2>/dev/null); [ -n "$_smp" ] && kill "$_smp" 2>/dev/null   # replug: the old sampler
  ( sh "$CODE/modules/syslog/_sysmon.sh" "$BIN" "$OUT" ) </dev/null >/dev/null 2>&1 &
  stamp "load sampler started -> sysmon.log"
fi
# <<< mod:syslog
_d=$(setv AA_DPI); case "$_d" in ''|*[!0-9]*) _d=240;; esac   # 120-320 (AA page); 240 = factory, no patch
if [ "$_d" -ge 100 ] && [ "$_d" -le 400 ] && [ "$_d" != 240 ]; then echo "$_d" > /tmp/.ndg_aa_dpi; else rm -f /tmp/.ndg_aa_dpi; fi
# Wireless AA is the longest phone-critical startup chain. Start it immediately after the
# deadline-sensitive bind and RAM handoff, instead of waiting for the hub/CAN setup below.
# Its module has its own AppProjection wait and firmware guards. Later AA feature injectors run
# after this launch, giving the native receiver a head start.
AAEARLY=0
CP_EARLY=0
if [ "$SUBRUN" != 1 ] && { [ "$(setv AA_WIRELESS_AUTO)" = 1 ] || [ "$(setv CP_WIRELESS_AUTO)" = 1 ]; }; then
  _pcb0=$(tr -cd '0-9' < /sys/module/micom/parameters/pcb_version 2>/dev/null | head -c 4)
  _vbtd0=$(basename "$(readlink -f /tmp/vbtd 2>/dev/null)" 2>/dev/null)
  case "$_pcb0:$_vbtd0" in 11:*|12:*|*:vbtd-63) echo "wireless projection auto-start ignored: Bluetooth-only head unit ($_pcb0 $_vbtd0)" >>"$L";;
    *)
      _pf="$HERE/.ndg_aa_psk"; _psk=$(tr -cd 'A-Za-z0-9' 2>/dev/null < "$_pf" | head -c 32)
      if [ ${#_psk} -lt 12 ]; then _psk=$(tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c 16); [ ${#_psk} -ge 12 ] && printf '%s\n' "$_psk" >"$_pf"; fi
      if [ ${#_psk} -ge 12 ] && [ "$(setv AA_WIRELESS_AUTO)" = 1 ]; then
        ( PJ_PSK="$_psk" PJ_WAIT="${PJ_WAIT:-0}" AA_WAIT_APP=180 sh "$CODE/modules/android-auto/wireless-start.sh" ) >/dev/null 2>&1 </dev/null &
        AAEARLY=1; echo "AA_WIRELESS_AUTO=1: early wireless receiver startup launched" >>"$L"; stamp "wireless AA launched early (background)"
      elif [ ${#_psk} -lt 12 ]; then echo "wireless projection auto-start ignored: could not create the per-stick hotspot key" >>"$L"; fi
      ;;
  esac
fi
if [ "$SUBRUN" != 1 ] && [ "$(setv CP_WIRELESS_AUTO)" = 1 ]; then
  if [ "$WIFI_HW" = 0 ]; then echo "CP_WIRELESS_AUTO=1 ignored: this head unit has no Wi-Fi radio" >>"$L"
  elif [ -f "$CODE/modules/carplay/start.sh" ]; then
    # the worker may restart AppProjection once (audio shim): mark it busy now (uptime), so the EV model / nav arms launched
    # below wait for it (android-auto/_aa_pid.sh aa_cp_shim_wait; stale after 20 s if no worker shows up)
    cut -d. -f1 /proc/uptime > /tmp/.ndg_cp_shim_busy 2>/dev/null
    ( CP_AT_PLUG=1 sh "$CODE/modules/carplay/start.sh" ) >/dev/null 2>&1 </dev/null &
    CP_EARLY=1; echo "CP_WIRELESS_AUTO=1: CarPlay iAP2 worker launched early" >>"$L"; stamp "wireless CarPlay launched early (background)"
  else echo "CP_WIRELESS_AUTO=1 ignored: CarPlay module is not in this build" >>"$L"; fi
fi

# ============================================================ 2. HUB (deadline: before Settings is first opened)
# AppHomeScreen pages hub: ONE vendor file (Settings category grid) gets a small tile+Loader; the pages load from $HSD.
# RE-ENTRANT (on-car bug): a stick replug re-runs payload.sh while the previous run's binds are live; tear
# them down first, rebuild from the pristine /app file, never rm a live bind.
MSTATE=/tmp/.ndg_menu.state        # mountpoints WE created (one per line) - any run/watchdog can undo them
is_mnt(){ grep -q " $1 " /proc/mounts 2>/dev/null; }   # NOT `mountpoint` (may be absent on the car busybox)
HSQ=/app/share/AppHomeScreen/qml_new2.0/HomeScreen/Screen_HomeScreen_Submenu_Setup.qml; HSD=/tmp/.ndg_hs
HUB=0
menu_down(){   # idempotent; safe to call when nothing is up. NOT ndg_canrx: the CAN block owns it
  killp_needed && killp $KILLP
  [ -f /tmp/.ndg_spdmon.pid ] && { kill "$(cat /tmp/.ndg_spdmon.pid)" 2>/dev/null; rm -f /tmp/.ndg_spdmon.pid; }
  i=0; while is_mnt "$HSQ" && [ $i -lt 4 ]; do umount "$HSQ" 2>/dev/null || umount -l "$HSQ" 2>/dev/null; i=$((i+1)); done
  [ -f "$MSTATE" ] && while read -r m; do [ -n "$m" ] && { umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null; }; done < "$MSTATE"
  rm -f "$MSTATE"
}
[ "$SUBRUN" != 1 ] && HUB=1
if [ "$HUB" = 1 ]; then
  sec "HUB (Settings tile + pages; re-entrant)" nosync
  [ -f "$MSTATE" ] && echo "previous hub still bound (earlier run / stick replug) -> tearing it down first" >>"$L"
  menu_down
  # Lives in AppHomeScreen so pages can bind the vendor's live models (AppPHEVModel etc.).
  # SAFETY: only a ~25-line tile+Loader block is added to the vendor file, before its root's closing brace;
  # pages load from $HSD via Loader (a broken page = Loader error, not a broken home screen). RAM-only bind.
  stamp "hub bind start"
  # Which QML tree does this car's home screen use? AppHomeScreen's own launch args say: -gui:1 = qml_new2.0 (Inster and
  # the other NEW GUI EVs), -gui:3 = qml_eco3.0 (Ioniq 5/6, EV6), -gui:2 = qml_genesis. All three carry the same
  # Settings-grid file (same root, same closing brace). Not running yet (very early start) = patch every tree present:
  # a bind over a tree the car does not use changes nothing. Only qml_new2.0 is tested (Inster); the others are untested.
  HSGUI=$(for _p in $(pidof AppHomeScreen 2>/dev/null); do tr '\0' '\n' < /proc/$_p/cmdline 2>/dev/null | sed -n 's/^-gui:\([0-9]\)$/\1/p'; done | head -n 1)
  case "$HSGUI" in 1) HSTREES=qml_new2.0;; 2) HSTREES=qml_genesis;; 3) HSTREES=qml_eco3.0;; *) HSTREES="qml_new2.0 qml_eco3.0 qml_genesis";; esac
  echo "  home screen GUI type: ${HSGUI:-unknown (AppHomeScreen not running yet)} -> tree(s): $HSTREES" >>"$L"
  if [ -f "$CODE/homescreen-pages/hs_tile_inject.qml" ] && [ -f "$CODE/homescreen-pages/NdgHub.qml" ]; then
    rm -rf "$HSD"; mkdir -p "$HSD"; cp "$CODE"/homescreen-pages/Ndg*.qml "$CODE"/homescreen-pages/*.js "$CODE"/homescreen-pages/*.json "$HSD"/ 2>/dev/null
    cp "$CODE/homescreen-pages/hs_tile_inject.qml" /tmp/.ndg_hstile.qml   # literal path below: busybox awk fails on getline < variable
    for _t in $HSTREES; do
      _q=/app/share/AppHomeScreen/$_t/HomeScreen/Screen_HomeScreen_Submenu_Setup.qml; _c="$HSD/grid_$_t.qml"
      if [ ! -f "$_q" ] || is_mnt "$_q" || grep -q ndgHubTile "$_q" 2>/dev/null; then echo "  skip $_t: grid file missing / still bound / already patched" >>"$L"; continue; fi
      awk '/^}$/&&!d{while((getline l < "/tmp/.ndg_hstile.qml")>0)print l; close("/tmp/.ndg_hstile.qml"); d=1}{print}' "$_q" > "$_c"
      HSN=$(grep -c ndgHubTile "$_c"); HSL=$(wc -l < "$_c"); HSO=$(wc -l < "$_q")
      if [ "$HSN" -ge 1 ] && [ "$HSL" -gt "$HSO" ] && [ "$(tail -n1 "$_c")" = "}" ]; then
        if mount --bind "$_c" "$_q" 2>>"$L"; then echo "$_q" >> "$MSTATE"
          echo "  bound hub tile into the $_t Settings grid ($HSO -> $HSL lines)" >>"$L"
        else echo "  WARN: bind of the $_t hub tile failed - that home screen left stock" >>"$L"; fi
      else echo "  ABORT $_t: injected grid file looks wrong (tile=$HSN lines $HSO->$HSL) - left stock" >>"$L"; fi
    done
    echo "  pages in $HSD: $(ls "$HSD" | tr '\n' ' ')" >>"$L"
    echo "  Open Settings -> 'NDG >' (top-right) -> pages. (AppHomeScreen NOT restarted; grid re-reads its QML when Settings opens.)" >>"$L"
    stamp "hub bound"
  else echo "  skip: hub pages not on the stick" >>"$L"; fi
  if dbg; then   # developer tool (DEBUG_TOOLS=1)
  # Live kW graph in the COMPASS split-screen slot (dev widget), bound at plug: AppHomeScreen caches the compass screen
  # once shown, so a later bind is invisible until a restart (on-car).
  CQ=/app/plugins/CompassWidget/qml/QHMI_CompassWidget_ScreenMain_AW_NEW2_0.qml; CP="$CODE/modules/power-widget/roll_our_own_aw_panel.qml"
  if [ -f "$CQ" ] && [ -f "$CP" ] && ! is_mnt "$CQ"; then
    cp "$CP" /tmp/.ndg_aw_panel.qml
    if mount --bind /tmp/.ndg_aw_panel.qml "$CQ" 2>>"$L"; then echo "$CQ" >> "$MSTATE"
      echo "  compass split-screen -> our live kW graph (Settings > Theme/Layout > Split screen > Compass)" >>"$L"
      stamp "split-screen widget bound"
    else echo "  WARN: compass bind failed" >>"$L"; fi
  else echo "  compass graph: skip (target/panel missing or already bound)" >>"$L"; fi
  else echo "  compass graph: off (developer tools off)" >>"$L"; fi
fi

if [ "$SUBRUN" != 1 ]; then
# ============================================================ 3. CAR IDENTITY + BUILD JSON
# MICOM boot lines (dmesg; on-car): "Car Type : AX" (Inster) ... "optCanDB : Generation2". dmesg can have
# wrapped on a long uptime -> sysfs optCanDBGen first, and a replug in the same boot keeps the earlier detection.
stamp "car detection start"
_cdb=$(cat /sys/module/micom/parameters/optCanDBGen 2>/dev/null | head -c 24); _csrc=""; [ -n "$_cdb" ] && _csrc="sysfs"
_dm=$(dmesg 2>/dev/null | grep -i -e 'car type' -e 'optCanDB' | tail -n 4)
_ct=$(printf '%s\n' "$_dm" | sed -n 's/.*[Cc]ar [Tt]ype : \([A-Za-z0-9]*\).*/\1/p; s/.*CAR TYPE : \([A-Za-z0-9]*\).*/\1/p' | tail -n 1)
_eco=$(printf '%s\n' "$_dm" | sed -n 's/.*ECO Type : \([A-Za-z]*\).*/\1/p' | tail -n 1)
[ -z "$_cdb" ] && { _cdb=$(printf '%s\n' "$_dm" | sed -n 's/.*optCanDB : \([A-Za-z0-9]*\).*/\1/p' | tail -n 1); [ -n "$_cdb" ] && _csrc="dmesg"; }
_ctsrc="dmesg"
# AppHomeScreen's launch args (the launcher's per-car table, AppLauncher): -pvv:<vehicle code> -gui:<GUI type>. Present
# whatever the uptime (dmesg wraps), so the second source for the car type and the only one for the GUI type.
_ahs=$(for _p in $(pidof AppHomeScreen 2>/dev/null); do tr '\0' ' ' < /proc/$_p/cmdline 2>/dev/null; done | head -c 2000)
_pvv=$(printf '%s' "$_ahs" | sed -n 's/.* -pvv:\(0x[0-9A-Fa-f]*\).*/\1/p' | tr 'A-F' 'a-f')
_gui=$(printf '%s' "$_ahs" | sed -n 's/.* -gui:\([0-9]\).*/\1/p')
# vehicle codes (hidden-widgets/MODEL-SEGMENTATION.md, the launcher table of fw 260820/260128)
case "$_pvv" in 0x55) _pc=AX;; 0x26) _pc=NE;; 0x37) _pc=CE;; 0x1d) _pc=CV;; 0x0d) _pc=OS;; 0x24) _pc=OSPE;; 0x09) _pc=AEPE;;
  0x0a) _pc=CD;; 0x1c) _pc=SG2;; 0x56) _pc=SG2MY25;; 0x40) _pc=SK3;; 0x30) _pc=DE;; *) _pc="";; esac
[ -z "$_ct" ] && [ -n "$_pc" ] && { _ct=$_pc; _ctsrc="AppHomeScreen -pvv:$_pvv"; }
[ -z "$_ct" ] && { _ct=$(sed -n 's/^CARTYPE=\([A-Za-z0-9]*\)$/\1/p' /tmp/.ndg_car.conf 2>/dev/null | head -n 1); _ctsrc="earlier plug this boot"; }
[ -z "$_gui" ] && _gui=$(sed -n 's/^GUI=\([0-9]\)$/\1/p' /tmp/.ndg_car.conf 2>/dev/null | head -n 1)
[ -z "$_eco" ] && _eco=$(sed -n 's/^ECO=\([A-Za-z]*\)$/\1/p' /tmp/.ndg_car.conf 2>/dev/null | head -n 1)   # dmesg wrapped: keep an earlier plug's value
_fw=$(head -n 1 /etc/version.txt 2>/dev/null | tr -cd 'A-Za-z0-9._-' | head -c 40)
# Inster = AX. 1 = Inster, 0 = another car (Inster-only parts refuse/hide), -1 = unknown.
case "$_ct" in AX) INSTER=1;; '') INSTER=-1; _ctsrc="not found";; *) INSTER=0;; esac
# WI-FI HARDWARE: head units with MICOM pcb_version 11 or 12 have a Bluetooth-only chip (BCM20703A1 /
# BCM20702A1, vbtd-63) and NO Wi-Fi chip; the firmware's own /etc/setup_bt_patchram.sh picks the BT firmware + daemon by it
# (anything else = BCM4349B1 Wi-Fi/BT combo + vbtd-51). Seen in the wild on an i30 N (pcb 12: PCI bus 01 empty, no
# 14e4:43ef, the HMI hides Wi-Fi). Signals, strongest first: the Wi-Fi chip on PCI (14e4:43ef) = Wi-Fi; pcb_version 11/12 =
# none (what the firmware itself goes by); a wlan0 = Wi-Fi; the vbtd-63 daemon / a BCM2070x BT patchram = none. WIFI_HW 1 / 0 / -1 unknown.
_pcb=$(tr -cd '0-9' < /sys/module/micom/parameters/pcb_version 2>/dev/null | head -c 4)
_vbtd=$(basename "$(readlink -f /tmp/vbtd 2>/dev/null)" 2>/dev/null); _hcd=$(basename "$(readlink -f /tmp/bt_patchram.hcd 2>/dev/null)" 2>/dev/null)
_wpci=0; for _d in /sys/bus/pci/devices/*; do [ "$(cat "$_d/vendor" 2>/dev/null)" = 0x14e4 ] && [ "$(cat "$_d/device" 2>/dev/null)" = 0x43ef ] && _wpci=1; done
WIFI_HW=-1; _wsrc="no signal"
if [ "$_wpci" = 1 ]; then WIFI_HW=1; _wsrc="PCI 14e4:43ef"
else case "$_pcb" in 11|12) WIFI_HW=0; _wsrc="pcb_version $_pcb";; esac
  [ "$WIFI_HW" = -1 ] && [ -d /sys/class/net/wlan0 ] && { WIFI_HW=1; _wsrc="wlan0"; }
  [ "$WIFI_HW" = -1 ] && case "$_vbtd$_hcd" in *vbtd-63*|*BCM2070*) WIFI_HW=0; _wsrc="BT-only chip ($_hcd, $_vbtd)";; *vbtd-51*|*BCM4349*) WIFI_HW=1; _wsrc="Wi-Fi/BT combo firmware ($_hcd) but no wlan0 yet";; esac; fi
# JAILBREAK: SINON installs /etc/systemd/system/sinon.service + /app/share/sinon/sinon (its own installer); the
# sinon-entry tweak (its row in Software information) only means something there. ERIS (SINON's legacy-updater sister)
# installs /etc/systemd/system/eris.service + /app/share/eris/eris and also runs payload.sh from the stick root directly.
# Neither SINON nor ERIS sets NDG_LAUNCHER, so they are detected by that footprint; our run_stuff.sh (SCOURGE) and the
# usb2root launcher do set NDG_LAUNCHER. Order: NDG_LAUNCHER if set; else ERIS; else SINON; else unknown.
SINON_HW=0; { [ -f /etc/systemd/system/sinon.service ] || [ -f /app/share/sinon/sinon ]; } && SINON_HW=1
ERIS_HW=0;  { [ -f /etc/systemd/system/eris.service ]  || [ -f /app/share/eris/eris ];   } && ERIS_HW=1
LAUNCHER=${NDG_LAUNCHER:-}; [ -n "$LAUNCHER" ] || { [ "$ERIS_HW" = 1 ] && LAUNCHER=eris || { [ "$SINON_HW" = 1 ] && LAUNCHER=sinon || LAUNCHER=unknown; }; }
printf 'CARTYPE=%s\nOPTCANDB=%s\nECO=%s\nCARSRC=%s\nINSTER=%s\nPVV=%s\nGUI=%s\nFW=%s\nWIFI_HW=%s\nPCB=%s\nBTCHIP=%s\nSINON=%s\nERIS=%s\nLAUNCHER=%s\n' "$_ct" "$_cdb" "$_eco" "${_csrc:-none} cartype:$_ctsrc" "$INSTER" "$_pvv" "$_gui" "$_fw" "$WIFI_HW" "$_pcb" "${_hcd%%_*}" "$SINON_HW" "$ERIS_HW" "$LAUNCHER" > /tmp/.ndg_car.conf
echo "launcher: $LAUNCHER (SINON=$SINON_HW ERIS=$ERIS_HW)" >>"$L"
echo "car: type=${_ct:-?} ($_ctsrc) pvv=${_pvv:-?} gui=${_gui:-?} fw=${_fw:-?} optCanDB=${_cdb:-?} (${_csrc:-not found}) eco=${_eco:-?} inster=$INSTER -> /tmp/.ndg_car.conf" >>"$L"
echo "wi-fi: WIFI_HW=$WIFI_HW ($_wsrc) pcb_version=${_pcb:-?} bt=${_hcd:-?} vbtd=${_vbtd:-?} pci14e4:43ef=$_wpci" >>"$L"
# Support tiers (ndg-support.conf, generated from MODULES.conf `support =` lines): tested / expected / untested / locked
# per car class. Untested features stay VISIBLE (the hub shows a warning first; TRY_UNTESTED=1 lets them run), locked ones
# (CAN transmit on anything but an Inster) are shown but refused. -> /tmp/.ndg_support.json + EV_MODEL_OK in ndg_car.conf.
sh "$CODE/modules/core/_support.sh" >>"$L" 2>&1
_drop=""          # modules whose pages/cards the hub hides on this car (none now: see the support tiers)
EVOK=$(sed -n 's/^EV_MODEL_OK=\([01]\)$/\1/p' /tmp/.ndg_car.conf 2>/dev/null | tail -n 1); EVOK=${EVOK:-0}
# >>> mod:carplay
# shared CarPlay shim (carplay/_cpaac.sh cp_stage_preload): the premount ran before the car was known; list the Android Auto
# helpers again now, while the shim has not loaded them yet (it reads the list once, when AppProjection's libraries are up)
if [ -f /run/.ndg_cp_fw/also.list ] && [ ! -f /run/iap2bt/also.done ] && [ -f "$CODE/modules/carplay/_cpaac.sh" ]; then
  ( . "$CODE/modules/carplay/_cpaac.sh"; fw_bound && cp_stage_preload ); fi
# <<< mod:carplay
# /tmp/.ndg_build.json: the hub hides what this build/car does not have (format: tooling/modules/MODULES.conf header)
_fj=""; for _f in $NDG_FEATURES; do case " $_drop " in *" $_f "*) continue;; esac; _fj="${_fj:+$_fj,}\"$_f\""; done
_dj=""; for _f in $NDG_DEBUG_MODULES; do _dj="${_dj:+$_dj,}\"$_f\""; done
_uj=""; for _f in $NDG_UNTESTED_MODULES; do _uj="${_uj:+$_uj,}\"$_f\""; done
printf '{"build":"%s","name":"%s","ver":"%s","built":"%s","debug":%s,"features":[%s],"dbgmods":[%s],"untmods":[%s],"car":"%s","inster":%s,"missing":%s}\n' "$NDG_BUILD" "$NDG_NAME" "$NDG_VER" "$NDG_BUILT" "$NDG_DEBUG" "$_fj" "$_dj" "$_uj" "$_ct" "$INSTER" "${NDG_MISSING:-0}" > /tmp/.ndg_build.json.tmp && mv -f /tmp/.ndg_build.json.tmp /tmp/.ndg_build.json
stamp "car identity + build json written"
[ -f "$CODE/modules/core/switch-build.sh" ] && sh "$CODE/modules/core/switch-build.sh" status >>"$L" 2>&1   # builds on this stick -> /tmp/.ndg_builds.json
echo "$HERE/recordings" > /tmp/.ndg_rec_dir   # recordings/can|screen/<ts>/

# ============================================================ 4. CAN DECODER (receive-only; never transmits, never touches link state)
# Same frames AppHomeScreen's QCANControllerListener reads. Listens on EVERY /sys/class/net/canN; decodes live values into
# /tmp/.ndg_can.json (dash pages) + /tmp/.ndg_fast.json, and - CAN_RECORD=1 - records every frame of every bus to
# $OUT/can_all.log from plug until unplug (rotates at 50 MB). Killed on unplug by the watchdog.
killp_needed && killp ndg_canrx   # replug: old instance (fresh boot: nothing to kill, skip the slow scan)
cp "$BIN/ndg_canrx" "$W/ndg_canrx" 2>/dev/null && chmod 0755 "$W/ndg_canrx"   # the stick is noexec: run it from tmpfs
rm -f /tmp/.ndg_canrec.pause
# can1 sources are permanent. Read by ndg_canrx + runner.
printf 'CLIM_SRC=can1\nSPD_SRC=can1\nDTE_SRC=can0\nODO_SRC=can0\nSOC_SRC=can0\nKW_SRC=can0\n' > /tmp/.ndg_src.conf
# CAN recording = a developer tool (DEBUG_TOOLS=1, then CAN_RECORD=1, its default): receive-only, into recordings/can/<ts>/. The recorder
# auto-pauses if the stick runs low on space (NDG_RECMIN_MB) so it can never crowd out the session log/outputs.
CANREC=$(setv CAN_RECORD); case "$CANREC" in 0|1) ;; *) CANREC=1;; esac
# ... but only with Developer tools on: the hub hides the switch (and the recorder page) when they are off, so a CAN_RECORD=1
# left over from a test kept recording, unseen, on every plug (and the stick writes slowed everything else down)
dbg || { [ "$CANREC" = 1 ] && CANREC_OFF="off (developer tools off; CAN_RECORD=1 waits for them)"; CANREC=0; }
CANRECF="$HERE/recordings/can/$TS/can_all.log"
if [ "$CANREC" = 1 ]; then mkdir -p "${CANRECF%/*}"; printf '%s\n' "$CANRECF" > /tmp/.ndg_canrec.tmp && mv -f /tmp/.ndg_canrec.tmp /tmp/.ndg_canrec
else rm -f /tmp/.ndg_canrec; fi
if [ -x "$W/ndg_canrx" ]; then
  NDG_LOG_RAW=$(setv LOG_RAW) "$W/ndg_canrx" /tmp/.ndg_can.json - 0 >>"$OUT/canrx.log" 2>&1 </dev/null &   # LOG_RAW=0: 0x515-0x517 + VIN-shaped frames zeroed
  echo "CAN decoder (receive-only) pid=$! (all canN -> /tmp/.ndg_can.json); recording $([ "$CANREC" = 1 ] && echo "ON -> $CANRECF" || echo "${CANREC_OFF:-off (CAN_RECORD=0)}")" >>"$L"
  if [ "$CANREC" = 1 ]; then _fk=$(df -Pk "$HERE" 2>/dev/null | tail -n 1 | sed 's/  */ /g' | cut -d' ' -f4)
    # estimate from the parked capture: 1.20 MB in 90 s = 13.0 KB/s ~ 48 MB/h (98 % of it is can1)
    echo "  recording: expect ~48 MB/h; stick free ${_fk:-?} KB -> ~$(( ${_fk:-0} / 1024 / 48 )) h; ndg_canrx logs the measured rate to canrx.log every 10 min" >>"$L"; fi
  stamp "CAN decoder started"
else echo "CAN decoder: bin/ndg_canrx missing" >>"$L"; fi
rm -f /tmp/.ndg_cantx.logpath   # every plug: a new CAN TX log in this plug's folder

# ============================================================ 5. ANDROID AUTO ARMING (deadline: before the phone connects)
# The phone reads services / density once per connection, so the AppProjection patches go in as early as possible.
if [ "$(setv AA_EV_MODEL)" = 1 ]; then
  if [ "$EVOK" = 1 ]; then
    ( EV_AA_WAIT=240 EV_AA_WATCH=900 sh "$CODE/modules/ev-model/arm.sh" ) >/dev/null 2>&1 </dev/null &
    echo "EV model: launched in background (waits <=240 s for AppProjection)" >>"$L"; stamp "EV model launched (background)"
  else echo "EV model: REFUSED - car is $([ "$INSTER" = 0 ] && echo "not an Inster (type $_ct)" || echo "of unknown type (start the car with the stick in)"); its range model is the Inster's" >>"$L"; fi
fi
# AA turn-by-turn -> cluster (AA_CLUSTER_TBT=1), Maps -> preconditioning (AA_PRECOND=1/2), and the AA connection version
# (AA_NAV_MODE=1/2, default 2 = latest): 86 injects the nav receiver into AppProjection BEFORE the phone connects and
# starts the follower (CANService nav-follow, idle = no TX). A non-stock version (1.6 / latest) needs the receiver armed to
# patch the version byte and, at latest, to log+discard the messages the 1.5 receiver cannot handle (parked video).
# Unplug: the watchdog SIGTERMs CANService -> it clears the cluster and exits.
_pc=$(setv AA_PRECOND); _nm=$(setv AA_NAV_MODE); _nm=${_nm:-2}
if [ "$(setv AA_CLUSTER_TBT)" = 1 ] || [ "$_pc" = 1 ] || [ "$_pc" = 2 ] || [ "$_nm" = 1 ] || [ "$_nm" = 2 ]; then
  ( AA_NAV_WAIT=240 sh "$CODE/modules/aa-cluster-tbt/arm.sh" ) >/dev/null 2>&1 </dev/null &
  echo "AA_CLUSTER_TBT=$(setv AA_CLUSTER_TBT) AA_PRECOND=${_pc:-0} AA_NAV_MODE=$_nm: launched in background (nav receiver -> AppProjection, CANService follower)" >>"$L"
fi
# AA_NAVI_MUTE=1: navi_mute.so -> AppNavi, so the factory nav's own cluster frames (free-drive lane strips, no-route arrows)
# stop fighting ours while AA or CarPlay guides; it mutes only while CANService keeps /tmp/.ndg_navi_mute fresh, and
# refuses any AppNavi build / car family it has no landmarks for (Oldcustard e9a83a9; 2D landmarks added here).
if [ "$(setv AA_NAVI_MUTE)" = 1 ] && { [ "$(setv AA_CLUSTER_TBT)" = 1 ] || [ "$(setv CP_CLUSTER_TBT)" = 1 ]; }; then
  if [ -f "$CODE/modules/aa-cluster-tbt/navi_mute.sh" ]; then
    ( NAVI_MUTE_WAIT=240 sh "$CODE/modules/aa-cluster-tbt/navi_mute.sh" ) >/dev/null 2>&1 </dev/null &
    echo "AA_NAVI_MUTE=1: launched in background (navi_mute.so -> AppNavi; waits for AppNavi if it is not running)" >>"$L"
  else echo "AA_NAVI_MUTE=1: NOT launched - modules/aa-cluster-tbt/navi_mute.sh missing from this build" >>"$L"; fi
fi
# Profile (vehicle settings): applied ON COMMAND only (Profile page › Apply now), never at plug (2026-12-17).
# Wireless AA hotspot password is staged before the early launch; manual starts still generate
# their own fallback inside wireless.sh.
# session watcher (wired / wireless / none -> /tmp/.ndg_aa_session) for the Android Auto page and re-arming
[ -f "$CODE/modules/android-auto/_aa_session_watch.sh" ] && { ( sh "$CODE/modules/android-auto/_aa_session_watch.sh" "$HERE" ) </dev/null >/dev/null 2>&1 & }
# wireless Android Auto at plug (AA_WIRELESS_AUTO=1). 77 waits for AppProjection itself and keeps ONE instance.
if [ "$AAEARLY" = 1 ]; then
  echo "AA_WIRELESS_AUTO=1: early receiver/AP startup is running alongside UI and CAN setup" >>"$L"
  # the early start died (e.g. AppProjection restarted under it): start it once more here (Oldcustard 59baa46)
  _aast=$(sed 's/^[^ ]* //' /tmp/.ndg_aa_status 2>/dev/null | head -n 1)
  if ! ( . "$CODE/modules/android-auto/_aa_state.sh"; aa_owner_pid >/dev/null ); then
    case "$_aast" in STOP:*)   # only a start that reported its stop; "no status yet" may still be starting (never race it)
      ( AA_IF_RUNNING=keep PJ_PSK="$_psk" PJ_WAIT="${PJ_WAIT:-0}" AA_WAIT_APP=180 sh "$CODE/modules/android-auto/wireless-start.sh" ) >/dev/null 2>&1 </dev/null &
      echo "AA_WIRELESS_AUTO=1: the early start is gone ($_aast) - starting it again here" >>"$L";; esac
  fi
else
  # the USB cable: the helper in AppProjection for a size / notice / auto-open / navigation-priority choice (76 wired mode; no hotspot, no vbtd)
  _d=$(setv AA_DPI); _nf=$(setv AA_NAV_FOCUS); if { [ -n "$_d" ] && [ "$_d" != 240 ]; } || [ "$(setv AA_NOTICE_SKIP)" = 1 ] || [ "$(setv AA_AUTO_OPEN)" = 1 ] || { [ -n "$_nf" ] && [ "$_nf" != 0 ]; }; then
    ( NDG_AA_MODE=wired AA_WAIT_APP=180 sh "$CODE/modules/android-auto/wireless.sh" ) >/dev/null 2>&1 </dev/null &
    echo "Android Auto helper for the USB cable started at plug (AA_DPI=${_d:-240} AA_NOTICE_SKIP=$(setv AA_NOTICE_SKIP) AA_AUTO_OPEN=$(setv AA_AUTO_OPEN) AA_NAV_FOCUS=${_nf:-0})" >>"$L"
    stamp "wired AA helper launched (background)"; fi
fi
# N Sound (virtual engine through the media audio): at plug ONLY with NSOUND_AUTO=1 (default 0). 87 waits up to 120 s for the
# audio stack (mediamanager + sound card) and follows the CAN decoder's fast feed; silent while there is no data. Unplug = stop.
if [ "$(setv NSOUND_AUTO)" = 1 ] && [ -f "$CODE/modules/n-sound/start.sh" ]; then
  ( NS_WAIT=120 sh "$CODE/modules/n-sound/start.sh" ) >/dev/null 2>&1 </dev/null &
  echo "NSOUND_AUTO=1: N Sound (virtual engine) started at plug; waits for the audio stack; Stop on its page / unplug = stop" >>"$L"
  stamp "N Sound launched (background)"
fi
fi   # SUBRUN != 1

# ============================================================ 6. TAP CHANNEL + RUNNER (hub actions)
# TAP CHANNEL (hub -> runner), NO writes by AppHomeScreen: each script gets a file in our OWN strictatime tmpfs; a tap =
# the page READS that file via async XHR (file://), which bumps its atime; the runner polls `stat -c %X`.
# Tap names: "<module>.<action>" = modules/<module>/<action>.sh (helpers _*.sh have none); the user's own
# scripts in payloads/*.sh get "u_<file>" from the runner itself.
if [ "$HUB" = 1 ]; then
  TAPDIR=/tmp/.ndg_tap; mkdir -p "$TAPDIR"
  if ! is_mnt "$TAPDIR"; then mount -t tmpfs -o strictatime,size=8m,nr_inodes=4096,mode=0755 ndgtap "$TAPDIR" 2>>"$L" && echo "$TAPDIR" >> "$MSTATE"; fi
  for f in "$TAPDIR"/*; do [ -f "$f" ] && case "${f##*/}" in u_*) ;; *.sh) rm -f "$f";; esac; done # pre- tap names
  # names by parameter expansion (was basename x2 + dirname per script: ~250 processes at boot)
  for f in "$CODE"/modules/*/*.sh; do _a=${f##*/}; _a=${_a%.sh}; case "$_a" in _*) continue;; esac
    _m=${f%/*}; _m=${_m##*/}; echo tap > "$TAPDIR/$_m.$_a"; done
  # settings choices: the page READS $TAPDIR/aa/<KEY>_<value>; the settings-apply tap saves the newest per key.
  # Keys + values = this build's defaults file ("# [0,1]" / "# [120-320/10]"). Seed so the newest atime = the current value.
  mkdir -p "$TAPDIR/aa"
  while read -r k ch; do case "$ch" in
      *-*/*) v=${ch%%-*}; r=${ch#*-}; hi=${r%/*}; st=${r#*/}; while [ "$v" -le "$hi" ]; do echo p > "$TAPDIR/aa/${k}_$v"; v=$((v+st)); done;;
      *) _IFS=$IFS; IFS=,; for v in $ch; do echo p > "$TAPDIR/aa/${k}_$v"; done; IFS=$_IFS;; esac; done < /tmp/.ndg_choices
  # mark the current value of each key: a READ moves its atime (the shell's own read, no cat/sed per key)
  _seed=/tmp/.ndg_settings.conf
  # >>> mod:aa-cluster-tbt
  # Maps preconditioning stopped for this route: seed the stick's AA_PRECOND, not the RAM override (a 0 there would read as a pick)
  _pcr=$(sed -n 's/^PC=\([0-9]*\).*/\1/p' /tmp/.ndg_pc_maps_stop 2>/dev/null | head -n 1)
  [ -n "$_pcr" ] && sed "s/^AA_PRECOND=[0-9]*/AA_PRECOND=$_pcr/" /tmp/.ndg_settings.conf > /tmp/.ndg_settings.seed 2>/dev/null && _seed=/tmp/.ndg_settings.seed
  # <<< mod:aa-cluster-tbt
  sleep 1; _seen=" "; while IFS='=' read -r k v; do case "$_seen" in *" $k "*) continue;; esac; _seen="$_seen$k "   # first line wins (= setv)
    v=${v%%[!0-9]*}; [ -f "$TAPDIR/aa/${k}_$v" ] && read -r _x < "$TAPDIR/aa/${k}_$v"; done < "$_seed"; rm -f /tmp/.ndg_settings.seed
  echo "tap channel: $TAPDIR ($(grep " $TAPDIR " /proc/mounts | cut -d' ' -f4)) files=$(ls "$TAPDIR" | wc -l) choices=$(ls "$TAPDIR/aa" | wc -l)" >>"$L"
  : > /tmp/.ndg_ui.json
  JSON=/tmp/.ndg_ui.json PAYDIR="$CODE/payloads" MODDIR="$CODE/modules" TAPDIR="$TAPDIR" RUNLOGDIR="$OUT" sh "$CODE/ndg_runner.sh" >>"$OUT/runner.log" 2>&1 </dev/null &
  echo "runner pid=$! (log -> $OUT/runner.log)" >>"$L"; stamp "runner started"
fi
# STICK PULLED (the maintainer: the stick is no longer a kill switch; a reboot without it is the failsafe): everything keeps
# running from RAM. Only what needs the stick stops: (1) logging: the eavesdrop captures, CAN recording, the sync loop; every
# later log goes to /tmp/.ndg_nolog, a 4 MB tmpfs (a re-created mount dir can never fill RAM); /tmp/.ndg_nousb tells modules
# and the runner. (2) CAN transmit: dev/AGENTS.md requires every frame to be logged to the stick, so CANService gets its normal
# SIGTERM (it sends the vendor cancel / clears the cluster). A new plug runs payload.sh again (logging back on).
if [ "$SUBRUN" != 1 ]; then
  ( while grep -q " $STICK_MNT " /proc/mounts 2>/dev/null; do sleep 2; done
    touch /tmp/.ndg_nousb; mkdir -p /tmp/.ndg_nolog; is_mnt /tmp/.ndg_nolog || mount -t tmpfs -o size=4m,mode=0755 ndgnolog /tmp/.ndg_nolog
    mkdir -p "/tmp/.ndg_nolog/logs/$TS"; echo "/tmp/.ndg_nolog/logs/$TS" > /tmp/.ndg_session_dir; echo /tmp/.ndg_nolog/recordings > /tmp/.ndg_rec_dir
    kill "$SYNCPID" 2>/dev/null
    killp SetCANMicomRecv "micom.audio',eavesdrop" CANService
    [ -f /tmp/.ndg_canrec ] && : > /tmp/.ndg_canrec.pause
    echo "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null) uptime $(cut -d' ' -f1 /proc/uptime): stick removed - logging stopped, CAN transmit stopped, everything else keeps running (reboot without the stick = factory)" > /tmp/.ndg_nolog/unplugged.txt
  ) >/dev/null 2>&1 </dev/null &
  echo $! > /tmp/.ndg_live_watcher   # the re-fire fallback at the top: alive = the stick never left
  echo "unplug watcher pid=$! (stick pulled => logging + CAN transmit stop; the rest keeps running from RAM)" >>"$L"
cat > "$OUT/INDEX.txt" <<NDGIDX
NDG plug session $TS  (${NDG_NAME:-NDG}, build $NDG_BUILD; one folder per plug in logs/; recordings in ../../recordings/)
  session.log               payload.sh main log (sections, car identity, "@ <uptime>" timeline stamps)
  INDEX.txt                 this file
  canrx.log                 CAN decoder (receive-only) messages: buses found, per-bus summary, rate
  ../../recordings/can/$TS/can_all.log[.1 .2 ...]   CAN recording (Developer tools + CAN_RECORD=1): every CAN frame,
                            plug to unplug ("<t_ms> <if> <ID> <dlc|F<len>=CAN FD> <bytes>", '#' = comments). 50 MB per part. Replay: ndg_canrx --replay
  runner.log, <script>.log  hub buttons + their output
  system/                   start-up system logs (SYSLOG_CAPTURE=1): SUMMARY.txt first, timeline.txt = vendor app restarts
  sysmon.log                load sampler (SYSMON=1): CPU / busiest processes every 10 s, USB-stick writes, HOT = a stall + the tasks blocked
  startup/                  what the start-up notice waited for (copied ~100 s after start)
  <module>-<hhmmss>/        single runs of a module that has its own log (hub buttons)
  ../../recordings/screen/$TS/   screen video / snapshots (Developer tools › Screen)
car identity: type=${_ct:-?} optCanDB=${_cdb:-?} inster=$INSTER
NDGIDX
stamp "INDEX written"
fi

# ============================================================ 7. HU CAN-TX EAVESDROP (listen-only)
if [ "$SUBRUN" != 1 ]; then
# HU CAN-TX CAPTURE (c, LISTEN-ONLY): every SetCANMicomRecv call ANY app makes = exactly the frames the head unit
# asks MICOM to put on CAN (AppNavi nav-to-cluster + preconditioning 0x227/0x558, AppSetup settings, ...). These frames are
# NOT mirrored onto can0/can1/can2 (none of the nav or preconditioning frames in 14 recordings), so this is the only way to see them.
# WHY IT ONLY EVER LOGGED NameAcquired (fixed night): the car runs dbus 1.8.20 (no BecomeMonitor, which came in
# 1.9.10) and its stock /etc/dbus-1/system.conf has NO eavesdrop="true" rule, so the bus silently drops every eavesdropped
# copy: (a) the monitor's own receive rules skip allow-rules without eavesdrop="true" (bus/policy.c:1097), (b) the SENDER's
# send rules are checked against the monitor too, and the root rule <allow send_destination="com.lge.car.micom"/> does not
# match a monitor that does not own that name -> default <deny send_type="method_call"/> (policy.c:990-1030). Even our own
# CANService calls (1269 frames on) never showed up. AppNavi does use the SYSTEM bus (QDBusConnection::systemBus,
# CNaviCanComm::SetCANMicomRecv file 0x2ba0f50), same as CANService.
# FIX (RAM-only, listen-only; verified in the VM on a test bus running the car's own system.conf + dbus 1.8.20): load ONE
# extra root-only policy: root may also deliver the members in NDG_DBM to an eavesdropper, and root may eavesdrop
# exactly those members. How: bind a /tmp copy of system.conf (+ that policy) over the RO file, ReloadConfig (as
# dbus.service's ExecReload; SIGHUP fallback), unmount at once. The loaded policy stays until reboot or the next reload; nothing persists,
# no other user/member is widened, nothing is ever sent by us. Skipped (and logged) if anything looks wrong.
# (precond): also SetCANFixedMicomRecv / SetBCANMicomRecv / SetCCANMicomRecv (AppSetup's charge/conditioning
# settings likely use them). Same rule shape per member: root-only send-to-eavesdropper + root-only eavesdrop.
NDG_DBM="SetCANMicomRecv SetCANTPMicomRecv SetCANFixedMicomRecv SetBCANMicomRecv SetCCANMicomRecv"
NDG_DBC=/etc/dbus-1/system.conf; NDG_DBT=/tmp/.ndg_dbus; NDG_DBPOL='<policy user="root">'
for m in $NDG_DBM; do NDG_DBPOL="$NDG_DBPOL<allow send_type=\"method_call\" send_interface=\"com.lge.car.micom.can\" send_member=\"$m\"/><allow receive_type=\"method_call\" receive_interface=\"com.lge.car.micom.can\" receive_member=\"$m\" eavesdrop=\"true\"/>"; done
# (N Sound "over any source" only audible once Android Auto music played): also listen to the head unit's AUDIO channel
# calls (com.lge.car.micom.audio: SetAudioMixingCHChange / SetAudioMainCHChange / ... and their Notify* replies), so a real nav
# prompt over the radio shows which calls open the speakers. Same root-only shape, the whole interface; still listen-only.
NDG_DBPOL="$NDG_DBPOL<allow send_type=\"method_call\" send_interface=\"com.lge.car.micom.audio\"/><allow receive_type=\"method_call\" receive_interface=\"com.lge.car.micom.audio\" eavesdrop=\"true\"/>"
NDG_DBPOL="$NDG_DBPOL</policy>"
NDG_DBP=""; for p in $(pidof dbus-daemon 2>/dev/null); do case "$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null)" in *--system*) NDG_DBP=$p; break;; esac; done   # systemd: --nopidfile (only the dbus-daemons, not a /proc walk)
if grep -q 'eavesdrop="true"' "$NDG_DBC" 2>/dev/null; then echo "hu_can_tx: system.conf already allows eavesdropping" >>"$L"
elif [ -z "$NDG_DBP" ]; then echo "hu_can_tx: system dbus-daemon pid not found - eavesdrop policy NOT loaded (capture will stay empty)" >>"$L"
else mkdir -p "$NDG_DBT" && sed "s#</busconfig>#<!-- NDG hu_can_tx (RAM-only, listen-only) -->$NDG_DBPOL</busconfig>#" "$NDG_DBC" > "$NDG_DBT/system.conf" 2>/dev/null
  if grep -q 'NDG hu_can_tx' "$NDG_DBT/system.conf" 2>/dev/null && [ "$(grep -c '' "$NDG_DBT/system.conf")" = "$(grep -c '' "$NDG_DBC")" ] && mount --bind "$NDG_DBT/system.conf" "$NDG_DBC" 2>>"$L"; then
    # reload exactly as dbus.service's ExecReload does (a bus call, no signal); SIGHUP only as a fallback
    NDG_DBR=SIGHUP; dbus-send --system --print-reply --reply-timeout=3000 --type=method_call --dest=org.freedesktop.DBus / org.freedesktop.DBus.ReloadConfig >/dev/null 2>>"$L" && NDG_DBR=ReloadConfig || kill -HUP "$NDG_DBP" 2>/dev/null
    sleep 1; umount "$NDG_DBC" 2>>"$L" || umount -l "$NDG_DBC" 2>>"$L"
    grep -q 'NDG hu_can_tx' "$NDG_DBC" && echo "hu_can_tx: WARNING system.conf still shadowed" >>"$L"
    echo "hu_can_tx: eavesdrop policy loaded into the system bus (pid $NDG_DBP, $NDG_DBR; bind removed again; RAM-only until reboot)" >>"$L"
  else echo "hu_can_tx: could not prepare/bind the policy copy - eavesdrop policy NOT loaded" >>"$L"; fi
  rm -rf "$NDG_DBT"
fi
# a previous session's monitors (pgrep, not a /proc walk with a `tr` per process: that took ~10-17 s at boot on-car)
killp_needed && killp SetCANMicomRecv "micom.audio',eavesdrop"
( dbus-monitor --system "type='method_call',interface='com.lge.car.micom.audio',eavesdrop='true'" "type='signal',interface='com.lge.car.micom.audio'" 2>&1 |
  awk '{ getline u < "/proc/uptime"; close("/proc/uptime"); split(u, w, " "); print w[1] " " $0; fflush() }' >> "$OUT/hu_audio.log" ) </dev/null &
set --; for m in $NDG_DBM; do set -- "$@" "type='method_call',interface='com.lge.car.micom.can',member='$m',eavesdrop='true'"; done
# + the last 0x115 / 0x123 / 0x1E7 (and route state 0x227 / 0x0C7, 3D-High 0x4CC / 0x640 / 0x4E8; TP lane strips 0x4E1 /
#   0x680, first 8 payload bytes) payload ANOTHER app asked MICOM to send -> /tmp/.ndg_hu_<lo byte> (RAM):
#   "<8 hex bytes> <sender> <uptime>". AppNavi keeps sending its own no-route 0x115 (type 08 = compass, on every heading
#   change) and 0x1E7 while Android Auto guides, which overwrites our arrow until our next frame. CANService nav-follow reads
#   these files and re-sends its current frame when another app's differs. Listen-only like the rest of this capture.
# SELF-ECHO FIX (on-car: our own frames came back as "another app" 76-137 s late): (1) CANService's own calls are NOT
#   written to /tmp/.ndg_hu_<id> (every CANService publishes its unique bus name as a file in /tmp/.ndg_cantx_bus/; only its
#   last own 0x115 goes to /tmp/.ndg_hu_self, for a listener-lag estimate); (2) no process per line any more (the old
#   `cut` per line + an open/close of the stick log per line fell behind the bus): the uptime comes from the shell builtin
#   `read`, the log is one open stream; (3) the RAM files are written BEFORE the stick append. /tmp/.ndg_hu_alive is touched
#   once per second of traffic (CANService: listener running = no keep-alive needed).
# PRIVACY: the street / destination-name text the head unit sends to the cluster (ISO-TP 0x49B, 3D-High 0x6E7) is
#   replaced by "(text hidden)" in the log (header bytes kept: ID, length, type); LOG_RAW=1 keeps it. Inline, no fork.
_hr=$(setv LOG_RAW); mkdir -p /tmp/.ndg_cantx_bus 2>/dev/null
# TIMING FIX (2026-12-17): this was a `while read` loop. busybox ash reads a pipe one byte per syscall, so on a busy bus
#   (~300k lines a plug) it fell up to ~35 s behind: the log's uptimes were late (settings-capture diffs failed) and so were
#   the /tmp/.ndg_hu_<id> files CANService re-asserts from. One buffered awk does the same work. busybox 1.23 awk rules
#   (DEV-GUIDE): no printf, no -v (ENVIRON), never `name (` in an expression.
( NDG_HR="$_hr" dbus-monitor --system "$@" 2>&1 | NDG_HR="$_hr" awk '
  { getline u < "/proc/uptime"; close("/proc/uptime"); split(u, w, " "); up = w[1]; sec = int(up)
    if (sec != hs){ hs = sec; al = "/tmp/.ndg_hu_alive"; print "" > al; close(al); fflush() }
    l = $0
    if (index(l, "member=SetCANMicomRecv") > 0){ nx = 1; tp = 0; tx = 0
      snd = substr(l, index(l, "sender=") + 7); sp = index(snd, " "); if (sp > 0) snd = substr(snd, 1, sp - 1)
      bf = "/tmp/.ndg_cantx_bus/" snd; if ((getline junk < bf) >= 0) nx = 2; close(bf) }
    else if (index(l, "member=SetCANTPMicomRecv") > 0){ nx = 0; tp = 1; tx = 0; tpo = 0
      snd = substr(l, index(l, "sender=") + 7); sp = index(snd, " "); if (sp > 0) snd = substr(snd, 1, sp - 1)
      bf = "/tmp/.ndg_cantx_bus/" snd; if ((getline junk < bf) >= 0) tpo = 1; close(bf) }
    else if (l ~ /^(method |signal |error )/){ nx = 0; tp = 0; tx = 0 }
    else if (l ~ /[0-9a-f][0-9a-f] [0-9a-f][0-9a-f] [0-9a-f][0-9a-f]/){
      if (tx == 1) l = "      (text hidden)"
      else if (tp == 1){ tp = 0
        if (tpo == 0 && $3 == "51" && (($1 == "04" && $2 == "e1") || ($1 == "06" && $2 == "80"))){   # lane strips (2D 0x4E1,
          f = "/tmp/.ndg_hu_" $2; print $4 " " $5 " " $6 " " $7 " " $8 " " $9 " " $10 " " $11 " " snd " " up > f; close(f) }   # 3DH 0x680)
        if (ENVIRON["NDG_HR"] != "1" && (($1 == "04" && $2 == "9b") || ($1 == "06" && $2 == "e7"))){
          k = $1 " " $2 " " $3 " " $4; if ($4 == "f4") k = k " " $5
          l = "      " k " (text hidden; LOG_RAW=1 keeps it)"; tx = 1 } }
      else if (nx != 0){
        if ($3 == "08" && (($1 == "01" && ($2 == "15" || $2 == "23" || $2 == "e7")) || ($1 == "02" && $2 == "27") || ($1 == "00" && $2 == "c7") ||
            ($1 == "04" && ($2 == "cc" || $2 == "e8")) || ($1 == "06" && $2 == "40"))){
          v = $4 " " $5 " " $6 " " $7 " " $8 " " $9 " " $10 " " $11 " " snd " " up
          if (nx == 1){ f = "/tmp/.ndg_hu_" $2; print v > f; close(f) }
          else if ($2 == "15"){ f = "/tmp/.ndg_hu_self"; print v > f; close(f) } }
        nx = 0 } }
    else if (tx == 1){ if (index(l, "]") > 0) tx = 0; else l = "      (text hidden)" }
    print up " " l }' >> "$OUT/hu_can_tx.log" ) </dev/null &
( : > "$OUT/hu_can_tx.senders"
  while grep -q " $STICK_MNT " /proc/mounts 2>/dev/null; do
    for u in $(grep -o 'sender=:[0-9.]*' "$OUT/hu_can_tx.log" 2>/dev/null | sort -u | cut -d= -f2); do
      grep -q "^$u " "$OUT/hu_can_tx.senders" 2>/dev/null && continue
      pid=$(dbus-send --system --print-reply --reply-timeout=2000 --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.GetConnectionUnixProcessID string:"$u" 2>/dev/null | sed -n 's/.*uint32 //p')
      [ -n "$pid" ] && echo "$u pid=$pid exe=$(readlink /proc/$pid/exe 2>/dev/null) cmd=$(tr '\0' ' ' </proc/$pid/cmdline 2>/dev/null | cut -c1-80)" >> "$OUT/hu_can_tx.senders"
    done; sleep 30; done ) </dev/null >/dev/null 2>&1 &
echo "HU CAN-TX capture (listen-only eavesdrop on $NDG_DBM) -> $OUT/hu_can_tx.log (+ .senders); audio channel calls -> $OUT/hu_audio.log" >>"$L"; stamp "HU CAN-TX eavesdrop started"
fi


# >>> mod:ssh
# HOME WI-FI + SSH (module ssh): modules/ssh/_home_wifi.sh, sourced so it runs exactly here, in this shell (same log, same
# variables). hw_conf reads <stick>/ndg-private.conf (the maintainer's networks, LAN addresses and SSH key; never in a
# build) and stages dropbear; section 2 below calls hw_up. The Wi-Fi switch / second link run the same file on demand.
# (ash: a failed `.` would end payload.sh, so only with the file there; without it the networks stay empty = section skipped)
[ -f "$CODE/modules/ssh/_home_wifi.sh" ] && { NDG_HW_LIB=1; . "$CODE/modules/ssh/_home_wifi.sh"; NDG_HW_LIB=0; hw_conf; }
# <<< mod:ssh

# ---- single instance for the REST (the slow sections below). A stick replug starts a 2nd payload.sh while the 1st is
# still running; the hub above is re-entrant, but two concurrent slow passes just fight. Wait, then go.
PIDF=/tmp/.ndg_payload.pid; OLD=$(cat "$PIDF" 2>/dev/null)
if [ -n "$OLD" ] && [ "$OLD" != $$ ] && [ -d "/proc/$OLD" ] && tr '\0' ' ' <"/proc/$OLD/cmdline" 2>/dev/null | grep -q payload.sh; then
  echo "another payload.sh (pid=$OLD) still running - waiting up to 150s" >>"$L"
  i=0; while [ -d "/proc/$OLD" ] && [ $i -lt 150 ]; do sleep 1; i=$((i+1)); done
  [ -d "/proc/$OLD" ] && { echo "still running after 150s - skipping the slow sections in this run (hub is up)" >>"$L"; exit 0; }
fi
echo $$ > "$PIDF"

# ============================================================ 1. FAST RECON
sec "PROVISIONING (can the car even flush to Hyundai?)"
# PRIVACY: presence + size only. The activation code, the provisioning files and provision.db are credentials / per-car
# data: never dumped, never copied to the stick (not even with LOG_RAW=1). Owner-only recon: tooling/private/.
for f in /app/data/TmsVcrmApp/sysLogStatus.dat /app/data/TmsVcrmApp/errLogStatus.dat \
         /rw_data/app_data/provisionFlag.txt /rw_data/app_data/provisionInformation.dat \
         /rw_data/app_data/provisionInformation.dat.bak /rw_data/app_data/provisionTable.dat \
         /rw_data/app_data/provActivationCode.dat /rw_data/app_data/provision.db; do
  [ -e "$f" ] && echo "  present: $f ($(wc -c <"$f" 2>/dev/null) B; content not logged)" >>"$L" || echo "  absent:  $f" >>"$L"
done


sec "SMACK + IPTABLES state (vendor rules saved; we will NOT flush)"
echo "onlycap=[$(cat /sys/fs/smackfs/onlycap 2>/dev/null)] attr=[$(cat /proc/self/attr/current 2>/dev/null)]" >>"$L"
iptables-save > "$OUT/iptables.before" 2>>"$L" && echo "vendor iptables saved ($(wc -l <"$OUT/iptables.before") lines)" >>"$L"

# >>> mod:ssh
# ============================================================ 2. WIFI (driver + free the vendor supplicant)
# : with AA_WIRELESS_AUTO=1 the AA hotspot owns wlan0 for this plug. Start it NOW (was: at the very end, ~3 min
# after plug) and skip the home-Wi-Fi/SSH section entirely (it pkills wpa_supplicant and re-assigns wlan0 = would kill the
# AP). 76 keeps one instance only; the menu and 76 have their own unplug teardown.
# : SSH never starts by default: it needs DEBUG_TOOLS=1 AND SSH_AUTO=1 (NDG Settings / Wi-Fi page) + ndg-private.conf.
if [ "$AAEARLY" = 1 ] || [ "$CP_EARLY" = 1 ] || [ "$SUBRUN" = 1 ] || [ "$WIFI_HW" = 0 ] || [ -z "$SSID0$SSID$SSID2" ] || ! dbg || [ "$(setv SSH_AUTO)" != 1 ]; then
  sec "WIFI: home Wi-Fi + SSH SKIPPED this run ($( [ "$SUBRUN" = 1 ] && echo "recon-only run" || { [ "$WIFI_HW" = 0 ] && echo "no Wi-Fi chip on this head unit (pcb_version ${_pcb:-?})"; } || { { [ "$AAEARLY" = 1 ] || [ "$CP_EARLY" = 1 ]; } && echo "wireless projection owns wlan0"; } || { ! dbg && echo "developer tools off"; } || { [ "$(setv SSH_AUTO)" != 1 ] && echo "SSH_AUTO=0 (off by default)"; } || echo "no networks in ndg-private.conf"))"
else
  hw_up
fi   # AAEARLY
# <<< mod:ssh

# ---- HEAVY RECON (sections 6-8): no longer on the boot path (~90 s of blocking probes delayed everything).
# Runs with RECON_AUTO=1 in ndg-settings.conf, or on demand: tap 69 "Full recon" (recon-only run, own logs/<ts>_recon folder).
# find the app/session D-Bus address (CryptoService, appphev, vbtd live there). /tmp/session_appmgr*
# is often absent in our context, so fall back to reading it from a running session-bus app's /proc environ.
# Does the CURRENT $DBUS_SESSION_BUS_ADDRESS actually connect? (ListNames is a cheap round-trip.)
sbus_ok(){ T 4 dbus-send --session --print-reply --reply-timeout=2000 --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames >/dev/null 2>&1; }
# Collect candidate session-bus addresses (file + every live session-bus app's environ) and pick the
# FIRST THAT ACTUALLY CONNECTS. : /tmp/session_appmgr held a STALE address — it was 'found'
# (printed in the log) but connect() failed ("Failed to open connection to session bus"), silently
# killing appphev/CryptoService/EV-live-data. So verify, and fall through to a live app's environ.
find_sbus(){
  _cf=/tmp/.ndg_sbus_cands; : > "$_cf" 2>/dev/null
  [ -n "$DBUS_SESSION_BUS_ADDRESS" ] && echo "preset|$DBUS_SESSION_BUS_ADDRESS" >>"$_cf"
  [ -f /tmp/session_appmgr.env ] && { a=$(. /tmp/session_appmgr.env 2>/dev/null; printf '%s' "$DBUS_SESSION_BUS_ADDRESS"); [ -n "$a" ] && echo "session_appmgr.env|$a" >>"$_cf"; }
  [ -f /tmp/session_appmgr ] && { a=$(cat /tmp/session_appmgr 2>/dev/null); [ -n "$a" ] && echo "session_appmgr|$a" >>"$_cf"; }
  for pn in AppHomeScreen AppSetup ApplicationManager AppLauncher mediamanager AppProjection appphev CryptoService; do
    for pid in $(pidof "$pn" 2>/dev/null); do
      a=$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p' | head -1)
      [ -n "$a" ] && echo "$pn($pid)environ|$a" >>"$_cf"
    done
  done
  SBUS_SRC=""; DBUS_SESSION_BUS_ADDRESS=""
  while IFS='|' read -r _src _addr; do
    [ -z "$_addr" ] && continue
    export DBUS_SESSION_BUS_ADDRESS="$_addr"
    if sbus_ok; then SBUS_SRC="$_src (verified)"; return 0; fi
  done < "$_cf"
  # none connected: keep the last address but flag it so the log makes the failure obvious
  SBUS_SRC="UNVERIFIED — no candidate connected (ListNames failed on all $(wc -l <"$_cf" 2>/dev/null))"
}
RECON_RUN=0; { { dbg && [ "$(setv RECON_AUTO)" = 1 ]; } || [ "$SUBRUN" = 1 ]; } && RECON_RUN=1
if [ "$RECON_RUN" = 1 ]; then
# ============================================================ 6. USB-SERIAL RECON (non-destructive)
sec "USB-SERIAL feasibility (read + core modules only; does NOT switch the port / touch CarPlay)"
grep -iE 'dwc3|udc|gadget|usb_f|g_iap2|g_serial|extcon|composite' /proc/modules >>"$L" 2>&1
ls -la /sys/class/udc >>"$L" 2>&1
for m in dwc3_pci dwc3 udc-core libcomposite; do run 8 modprobe "$m"; done
ls -la /sys/class/udc >>"$L" 2>&1
for e in /sys/class/extcon/*/name /sys/class/extcon/*/state; do [ -e "$e" ] && echo "$e=$(cat "$e" 2>/dev/null)" >>"$L"; done
echo "-- the DESTRUCTIVE switch (rmmod g_iap2 + extcon flip) is NOT run here; do it over SSH, where a reboot can recover it --" >>"$L"

# ============================================================ 6b. MICOM / CRASH FORENSICS (did anything crash ~ the key-fob glitch?)
sec "MICOM + CRASH FORENSICS (looking for a crash/reset/activity-gap that could explain the key dropout)"
MD="$OUT/forensics"; mkdir -p "$MD"
# PRIVACY: the car's text logs are copied THROUGH the filter (ndg_scrub_tree); process core dumps hold whole process
# memory (keys, tokens, names) and are only listed, copied with LOG_RAW=1 alone.
ndg_scrub_tree /log_data/micommanager_userspace "$MD/micommanager_userspace"
echo "-- process crash cores (/var/core, /rw_data/var/core) with times --" >>"$L"
ls -lat /var/core /rw_data/var/core 2>/dev/null >>"$L"; ls -lat /var/core/*.gz /rw_data/var/core/*.gz 2>/dev/null | head >>"$L"
if ndg_raw; then cp -a /rw_data/var/core "$MD/var_core" 2>/dev/null; else echo "  (core dumps listed only; LOG_RAW=1 copies them)" >>"$L"; fi
ndg_scrub_tree /log_data/MOFManager_backtrace.log "$MD/MOFManager_backtrace.log"; ndg_scrub_tree /log_data/backtrace "$MD/backtrace"
echo "-- ramoops (KERNEL crash/panic; any presence = a kernel oops happened) --" >>"$L"; ls -la /log_data/ramoops /sys/fs/pstore 2>/dev/null >>"$L"
ndg_scrub_tree /log_data/ramoops "$MD/ramoops"
T 10 dmesg 2>/dev/null | ndg_scrub > "$MD/dmesg.full"
grep -inE "micom|didn.t sent SPI|spi.*(err|timeout|fail)|lge_lcd|reset|watchdog|panic|oops|segfault|BUG:|SMK|smart.?key|immobil|wakeup|went to sleep|resume" "$MD/dmesg.full" 2>/dev/null | tail -150 > "$MD/dmesg.micom_crash.txt"
ls -t /log_data/kernel/* 2>/dev/null | head -2 | while read f; do ndg_scrub_tree "$f" "$MD/$(basename "$f")"; done
echo "micom/crash forensics -> $MD (review dmesg.micom_crash.txt + core/backtrace times vs the key-fob minutes)" >>"$L"

# ============================================================ 6c. CAN bus inventory (READ-ONLY; socketcan is unconfigured - real buses are MICOM-bridged over SPI)
sec "CAN bus inventory (read-only; smart-key/CAN NOT touched)"
echo "-- socketcan ifaces + bittiming (clock 0 / no bitrate = Linux does NOT drive these; MICOM owns the real M/B/I-CAN over SPI) --" >>"$L"
ip -br link 2>/dev/null | grep -i can >>"$L"; T 5 ip -d link show type can 2>/dev/null >>"$L"
for i in /sys/class/net/can*; do [ -e "$i" ] || continue; n=$(basename "$i"); echo "  $n: oper=$(cat $i/operstate 2>/dev/null) bitrate=$(cat $i/can_bittiming/bitrate 2>/dev/null || echo UNSET) clock=$(cat $i/can_clock/freq 2>/dev/null || echo 0)" >>"$L"; done
echo "-- /proc/net/can (registered protocols/ports) --" >>"$L"; cat /proc/net/can/* 2>/dev/null >>"$L"; ls -la /proc/net/can 2>/dev/null >>"$L"
echo "-- CAN tools/modules --" >>"$L"; for t in candump cansend procan; do echo "  $t: $(command -v $t 2>/dev/null || echo absent)" >>"$L"; done
grep -iE '^(can|vcan|can_raw|can_bcm|can_dev|slcan|peak|kvaser)' /proc/modules >>"$L" 2>&1
echo "(not brought up; nothing sent)" >>"$L"

# ============================================================ 7a. DBUS INTROSPECTION (both buses: system + app/session)
sec "DBUS introspection (names + method/signal maps; system AND session bus)"
find_sbus; echo "session bus = ${DBUS_SESSION_BUS_ADDRESS:-NOT FOUND} (src: ${SBUS_SRC:-none})" >>"$L"
# --reply-timeout is dbus-send's OWN per-call cap (ms) — works even if the car has no `timeout` binary
# (in which case the T wrapper is a no-op and an un-capped dbus-send --print-reply blocks the whole payload,
# which is exactly what stalled a prior run before the MENU section). Belt-and-braces with T.
T 8 dbus-send --reply-timeout=2000 --system --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListNames 2>/dev/null | tr -d '" ' | grep '\.' | sort -u > "$OUT/dbus_names.txt"
echo "--- activatable ---" >> "$OUT/dbus_names.txt"
T 8 dbus-send --reply-timeout=2000 --system --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.ListActivatableNames 2>/dev/null | tr -d '" ' | grep '\.' | sort -u >> "$OUT/dbus_names.txt"
# try system bus first, fall back to the app/session bus (appphev, CryptoService live there)
intro(){ x=$(T 4 dbus-send --reply-timeout=1500 --system --print-reply --dest="$1" "$2" org.freedesktop.DBus.Introspectable.Introspect 2>/dev/null); [ -z "$x" ] && x=$(T 4 dbus-send --reply-timeout=1500 --session --print-reply --dest="$1" "$2" org.freedesktop.DBus.Introspectable.Introspect 2>/dev/null); printf '%s' "$x"; }
for s in com.lge.car.micom com.lge.car.credman com.lge.car.automount com.lge.hkmc.avn.appfunc.appphev com.lge.hkmc.avn.appfunc.appInterface com.lge.hkmc.avn.locationmanager com.lge.hkmc.tms.vcrmapp net.connman org.ofono; do
  of="$OUT/introspect.$s.txt"; echo "### $s ###" > "$of"
  for o in / /Ihu /Can /Eng /Hdr /Radio /Tmc /Tmu /Audio /PhevInterface /CryptoService /com/lge/car/credman /com/lge/car/credman/service; do
    x=$(intro "$s" "$o"); [ -n "$x" ] && printf '\n== OBJ %s ==\n%s\n' "$o" "$x" >>"$of"
  done
done
echo "introspection (system+session) -> $OUT/introspect.*.txt ; names -> dbus_names.txt" >>"$L"

# ============================================================ 7b. SESSION BUS + MICOM LIVE DATA (PASSIVE; NO CAN TX; smart-key untouched)
sec "MICOM live data + app/session bus (PASSIVE; nothing transmitted on CAN)"
# The APP/SESSION bus (CryptoService, appphev, vbtd, mof...) is separate from --system.
find_sbus; echo "session bus = ${DBUS_SESSION_BUS_ADDRESS:-NOT FOUND} (src: ${SBUS_SRC:-none})" >>"$L"
( T 22 dbus-monitor --system "type='signal',interface='com.lge.car.micom.ihu'" "type='signal',interface='com.lge.car.micom.can'" 2>&1 | ndg_scrub > "$OUT/micom_monitor.txt" ) & MON=$!
# EAVESDROP (still listen-only, nothing sent): MICOM delivers CAN frames to AppHomeScreen as signals ADDRESSED to it
# (NotifyM/I/BCANEachMsg); the plain monitor above only sees broadcasts -> it saw no power frames. This is
# where AppHomeScreen's live kW/climate/etc come from; capture the raw frames so we can decode them ourselves.
( T 25 dbus-monitor --system "type='signal',interface='com.lge.car.micom.can',eavesdrop='true'" "type='method_call',interface='com.lge.car.micom.can',eavesdrop='true'" 2>&1 | ndg_scrub > "$OUT/micom_can_eavesdrop.txt" ) & MON3=$!
( T 22 dbus-monitor --session "type='signal',interface='com.lge.hkmc.avn.appfunc.appphev.phevinterface'" 2>&1 | ndg_scrub > "$OUT/appphev_signals.txt" ) & MON2=$!
# MICOM READ-ONLY queries (approved). micommanager only answers callers whose /proc/<pid>/exe basename is
# on its allowlist (plain dbus-send -> "Dose not listed in binary_list" -> NoReply). So run them from a real COPY of
# dbus-send named AppEngineerMode (a symlink would NOT pass). ONLY no-argument Ask* methods, from the car's own
# introspection; EXCLUDED: all of /Can (AskDTCClearRequest clears fault codes; AskDTCReadRequest; the CAN-request
# "fire" calls), /Tmu + /Tmc (telematics), and anything taking arguments. Never any Set*/Request*.
# PRIVACY: the per-unit identity getters (Bluetooth MAC, serial number, car information, UPM / CAS ids) only with LOG_RAW=1
NDG_IDQ=""; ndg_raw && NDG_IDQ="Ihu:ihu:AskBTMACAddr Ihu:ihu:AskSerialNumber Ihu:ihu:AskEtcCarInformationRead Ihu:ihu:AskSysUpmID Ihu:ihu:AskDMBCASID"
MQ="$W/mq/AppEngineerMode"; mkdir -p "$W/mq"; cp /usr/bin/dbus-send "$MQ" 2>/dev/null && chmod 755 "$MQ"
{ [ -x "$MQ" ] || echo "!! could not stage dbus-send copy; queries will be refused"
  for q in \
    Ihu:ihu:AskSysVersion Ihu:ihu:AskSysBootinfo Ihu:ihu:AskValetMode Ihu:ihu:AskHDRVersion Ihu:ihu:AskExternalSPDIFAMPVersion \
    Ihu:ihu:AskPartNumberInfo Ihu:ihu:AskLCDSetInfoValue Ihu:ihu:AskNaviOutermostRegion Ihu:ihu:AskLanguageInfoValue \
    Ihu:ihu:AskSettingInfoValue Ihu:ihu:AskCPUBIOSCountInfo Ihu:ihu:AskTuningVersion \
    Ihu:ihu:AskVolumeTuneKeySwap Ihu:ihu:AskCPUECALLSTATUS Ihu:ihu:AskCameraBrightness Ihu:ihu:AskSocLevel \
    Ihu:ihu:AskRearMonitorStatus Ihu:ihu:AskSecureMode Ihu:ihu:AskTraceDate Ihu:ihu:AskEtcAdmSettingValue \
    Ihu:ihu:AskFactoryModeInfo Ihu:ihu:AskETCEcallStatus Ihu:ihu:AskVehicleTypeAndEnergySource \
    Ihu:ihu:AskUSMMessageTimeout Ihu:ihu:AskVariantCoding Ihu:ihu:AskHUDAbsentStatus \
    Ihu:ihu:AskDebuggingMode Ihu:ihu:AskMicomCRC Ihu:ihu:AskRxswinInfo $NDG_IDQ \
    Eng:eng:AskMPModeInfo Hdr:hdr:AskHDRSetValue Hdr:hdr:AskHDRCurStatus Hdr:hdr:AskHWRTCInfo \
    Radio:radio:AskSeekStopLevel Radio:radio:AskRadioOffMode; do
    o=${q%%:*}; r=${q#*:}; i=${r%%:*}; m=${r#*:}
    case "$m" in Ask*) ;; *) continue;; esac; case "$m" in *DTC*) continue;; esac   # belt-and-braces
    echo "== [system] /$o .$m =="; T 5 "$MQ" --system --print-reply --reply-timeout=4000 --dest=com.lge.car.micom "/$o" "com.lge.car.micom.$i.$m" 2>&1; done
  echo "== [session] appphev get_bat_state ==";        T 5 dbus-send --session --print-reply --reply-timeout=4000 --dest=com.lge.hkmc.avn.appfunc.appphev /PhevInterface com.lge.hkmc.avn.appfunc.appphev.phevinterface.get_bat_state 2>&1
  echo "== [session] appphev get_distance_to_empty =="; T 5 dbus-send --session --print-reply --reply-timeout=4000 --dest=com.lge.hkmc.avn.appfunc.appphev /PhevInterface com.lge.hkmc.avn.appfunc.appphev.phevinterface.get_distance_to_empty 2>&1
} 2>&1 | ndg_scrub > "$OUT/micom_getters.txt"
wait $MON 2>/dev/null; wait $MON2 2>/dev/null; sync 2>/dev/null
echo "micom: monitor($(wc -l <"$OUT/micom_monitor.txt" 2>/dev/null) lines) + appphev($(wc -l <"$OUT/appphev_signals.txt" 2>/dev/null) lines) + getters -> $OUT/{micom_*,appphev_signals}.txt" >>"$L"
# DO NOT CALL (these make MICOM TRANSMIT on CAN): Set*InitialRequest, SetCANFixedMicomRecv, SetDTCRequest, AskDTCReadRequest, .tmu/.tmc

# ============================================================ 7c. (private, optional) owner's own recon additions
# Not part of NDG: if the owner put <stick>/private-recon.sh on their own stick, it is sourced here (full recon only).
[ -f "$HERE/private-recon.sh" ] && . "$HERE/private-recon.sh"

# ============================================================ 7d. PROJECTION READINESS (READ-ONLY: which vbtd, 5GHz/ch149, connman tether, AppSetup nop byte)
sec "PROJECTION readiness (read-only; nothing enabled - just confirms the wireless CP/AA preconditions)"
echo "pcb_version = $(cat /sys/module/micom/parameters/pcb_version 2>/dev/null) (11/12 => vbtd-63, else vbtd-51)" >>"$L"
echo "active vbtd = $(readlink -f /tmp/vbtd 2>/dev/null)" >>"$L"
echo "-- iw reg (is 5GHz ch149/5745MHz allowed for SoftAP?) --" >>"$L"; T 4 iw reg get 2>/dev/null | grep -iE 'country|57[0-9]{2}|53[0-9]{2}|DFS|5[0-9]{3} MHz' | head >>"$L"
echo "-- connman technologies (wifi present/powered/tethering) --" >>"$L"; T 5 connmanctl technologies 2>/dev/null >>"$L"
echo "-- AppSetup wifi-off-on-tether nop site: expect 'e8 50 c0 48 00' at base+0x3B021B (MurzzZ original) --" >>"$L"
AP=$(pidof AppSetup 2>/dev/null | tr ' ' '\n' | head -1)
if [ -n "$AP" ]; then
  base=$(grep -m1 '/app/bin/AppSetup' /proc/$AP/maps 2>/dev/null | cut -d- -f1)
  echo "AppSetup pid=$AP base=0x${base:-?}" >>"$L"
  [ -n "$base" ] && { va=$((0x$base + 0x3B021B)); echo -n "  bytes@0x$(printf %x $va): " >>"$L"; dd if=/proc/$AP/mem bs=1 skip=$va count=5 2>/dev/null | od -An -tx1 >>"$L"; }
else echo "AppSetup not running (HMI up?)" >>"$L"; fi
echo "-- projection services + libs present --" >>"$L"
for f in /app/bin/AppProjection /app/bin/iAP2Service-2.0 /app/bin/mdnsd /app/lib/liblinux-head-unit.so /app/lib/libCarPlayAppFramework.so; do echo "  $f: $([ -e "$f" ] && echo present || echo MISSING)" >>"$L"; done
echo "-- UI-bridge readiness (for the QML runner/power menus) --" >>"$L"
echo "  qml plugins: folderlistmodel=$([ -e /usr/lib/qt5/qml/Qt/labs/folderlistmodel/qmldir ] && echo y || echo n) localstorage=$([ -e /usr/lib/qt5/qml/QtQuick/LocalStorage/qmldir ] && echo y || echo n)" >>"$L"
echo "  LocalStorage DB dirs (where the runner trigger lands):" >>"$L"; find /rw_data /home -path '*OfflineStorage*' 2>/dev/null | head >>"$L"
command -v strace >/dev/null 2>&1 && echo "  strace present -> can trace getUIDFromFile() path" >>"$L" || echo "  no strace (confirm getUIDFromFile path via Ghidra)" >>"$L"

# ============================================================ 8. POST-SESSION TELEMETRY SNAPSHOT (LAST data step)
sec "POST-SESSION TELEMETRY SNAPSHOT (did any step above leave a trace?)"
TD="$OUT/telemetry_after"; mkdir -p "$TD"
find /log_data -type f -mmin -6 2>/dev/null > "$TD/recently_modified.txt"
echo "recently-modified /log_data files: $(wc -l <"$TD/recently_modified.txt" 2>/dev/null)" >>"$L"
tail -c 300000 /log_data/audit/audit.log 2>/dev/null | ndg_scrub > "$TD/audit.log.tail"
T 10 dmesg 2>/dev/null | tail -500 | ndg_scrub > "$TD/dmesg.tail"
echo "WLAN-PHONEHOME blocked attempts this session: $(grep -c WLAN-PHONEHOME "$TD/dmesg.tail" 2>/dev/null)" >>"$L"
# PRIVACY: DLT is binary (the filter cannot read it) and carries VCRM's position records: raw tails only with LOG_RAW=1
if ndg_raw; then ls -t /log_data/dltlog/* 2>/dev/null | head -3 | while read f; do tail -c 200000 "$f" > "$TD/$(basename "$f").tail" 2>/dev/null; done
else echo "DLT tails not copied (binary, may hold position records; LOG_RAW=1 copies them)" >>"$L"; fi
ls -laR /log_data/vcrm /log_data/mof /log_data/backtrace 2>/dev/null > "$TD/spool_listing.txt"
sync; echo "telemetry snapshot -> $TD" >>"$L"

else echo "heavy recon skipped (RECON_AUTO=0) - tap 69 'Full recon' to run it" >>"$L"
fi   # RECON_RUN

# ============================================================ 8b. TELEMETRY CHECK (read-only; hub Telemetry page)
# Counts mentions of SINON/NDG/our tools in every log the car can upload (DLT -> Standard_Log.zip, VCRM spool, crash, audit).
# ON DEMAND ONLY: tap the hub Telemetry page to run it. It greps ~500 MB of DLT on the eMMC and, even niced, its first run
# spent its whole 150 s budget pegging a core on this 2-CPU unit during a drive (sysmon 2026-12-22). It is NOT worth running
# at every plug: set TELEMETRY_AUTO=1 (needs DEBUG_TOOLS=1) to opt back into the old 60-s-after-plug background run.
[ "$SUBRUN" != 1 ] && dbg && [ "$(setv TELEMETRY_AUTO)" = 1 ] && { ( sleep 60; sh "$CODE/modules/recon/telemetry-scan.sh" ) >/dev/null 2>&1 </dev/null & echo "telemetry scan scheduled in 60 s (TELEMETRY_AUTO=1) -> /tmp/.ndg_telemetry.json" >>"$L"; }
[ "$SUBRUN" != 1 ] && dbg && [ "$(setv TELEMETRY_AUTO)" != 1 ] && echo "telemetry scan: on-demand only (TELEMETRY_AUTO=0) - tap the Telemetry page to run it" >>"$L"

# ============================================================ STATUS
stamp "all sections done"
sec "STATUS  end=$(ts)"
# >>> mod:ssh
[ -n "$CARIP" ] && echo "SSH: ssh root@$CARIP  (mode=$MODE; egress=$EGRESS)" >>"$L"
# <<< mod:ssh
[ -f /tmp/.ndg_aa_notice.log ] && ndg_scrub_cp /tmp/.ndg_aa_notice.log "$OUT/aa_notice.log"
echo "UNPLUG STICK = full teardown." >>"$L"
sync; kill "$SYNCPID" 2>/dev/null
echo "SESSION DONE. Results in $OUT . Unplug to tear down."
