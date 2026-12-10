# N Sound: shared start/stop (sourced by 84/87/88/89; the underscore = no tap file). RAM-only, sound only, no CAN TX.
#   ns_start run            follow the car (ndg_canrx fast feed) until Stop / unplug
#   ns_start demo [secs]    scripted parked "drive" (start-up, revs, full-throttle run, crackle, paddle + braking downshifts)
#   ns_start tone [secs]    test chime: is the audio path audible over radio / Bluetooth / Android Auto?
#   ns_stop                 fade out + stop (also what an unplug does)
# Pipeline: /tmp/.ndg_nsound_bin/ndg_nsound <mode> | aplay -D <dev> (raw S16_LE 48 kHz stereo). Device: NSOUND_DEV 0 =
# main_mixer (the media dmix on hw:0,2, below the head unit's media volume step), 1 = media_mixer (through the vendor
# lge_sv media software volume; untested whether it is open when no source plays). The synth re-reads the settings every
# 1 s (profile, volume, pops, gearbox, paddles), so hub changes apply live.
# Files: /tmp/.ndg_nsound.pid (supervisor), /tmp/.ndg_nsound_status (one line for the hub), /tmp/.ndg_nsound.json (the
# synth's live state, 5 Hz), log logs/<time>/nsound/nsound_<time>.log on the stick. Nothing persistent.
NS_PIDF=/tmp/.ndg_nsound.pid; NS_STF=/tmp/.ndg_nsound_status; NS_STOPF=/tmp/.ndg_nsound_stop; NS_STG=/tmp/.ndg_nsound_bin
NS_USB="$(cd "$(dirname "$0")/../.." && pwd)"
ns_st(){ echo "$*" > "$NS_STF"; }
ns_setv(){ sed -n "s/^$1=\([0-9]*\).*/\1/p" /tmp/.ndg_settings.conf 2>/dev/null | head -n 1; }
# our synth only: argv[0] must be exactly the staged binary (a loose "*ndg_nsound*" would also hit e.g. a remote shell grepping for it)
# on-car: scanning every /proc/*/cmdline through tr took seconds per call (a replace took up to 20 s) -> pidof
ns_synth_pids(){ for p in $(pidof ndg_nsound 2>/dev/null); do case "$(tr '\0' ' ' 2>/dev/null < "/proc/$p/cmdline")" in "$NS_STG/ndg_nsound "*) echo "$p";; esac; done; }
ns_nap(){ usleep 200000 2>/dev/null || sleep 1; }                 # busybox sleep may not take fractions
# one start/stop at a time (on-car: a demo + a tone tapped together both started -> two engines). mkdir = atomic lock.
NS_LOCK=/tmp/.ndg_nsound.lock
ns_lock(){ i=0; while ! mkdir "$NS_LOCK" 2>/dev/null; do
    lp=$(cat "$NS_LOCK/pid" 2>/dev/null); { [ -n "$lp" ] && [ ! -d "/proc/$lp" ]; } && { rm -rf "$NS_LOCK"; continue; }   # stale
    i=$((i+1)); [ $i -gt 75 ] && { rm -rf "$NS_LOCK"; continue; }; ns_nap; done; echo $$ > "$NS_LOCK/pid"; }
ns_unlock(){ rm -rf "$NS_LOCK"; }
ns_log_open(){
  NS_SESS=$(cat /tmp/.ndg_session_dir 2>/dev/null); [ -d "$NS_SESS" ] || NS_SESS="$(cat /tmp/.ndg_stick_dir 2>/dev/null)"
  [ -d "$NS_SESS" ] || NS_SESS="$NS_USB"                    # no plug session (a run by hand)
  [ -f /tmp/.ndg_nousb ] && { mkdir -p /tmp/.ndg_nolog; NS_SESS=/tmp/.ndg_nolog; }   # stick pulled: RAM (4 MB tmpfs)
  mkdir -p "$NS_SESS/nsound" 2>/dev/null; NS_L="$NS_SESS/nsound/nsound_$(date +%H%M%S 2>/dev/null || cut -d. -f1 /proc/uptime).log"; }
ns_lg(){ echo "[$(date +%H:%M:%S 2>/dev/null)] $*" >> "${NS_L:-/dev/null}"; }

# AUDIO PATH (on-car): the head unit only opens its own audio output to the amplifier while one of ITS sources
# plays (FM radio is in the tuner/amp, so our mix was muted; Sounds of Nature made it audible). NSOUND_SON=1 (default): while
# N Sound runs, the 11 Sounds of Nature tracks are bind-mounted over by a silent OGG (RAM-only, /app stays untouched), so
# Media > Sounds of Nature = an open output carrying only the engine; the volume knob scales it. Undone on stop/unplug.
NS_SON_DIR=/app/share/AppMediaPlayer/SoundOfNature; NS_BINDS=/tmp/.ndg_nsound_binds; NS_SIL=/tmp/.ndg_nsound_silence.ogg
ns_son_on(){
  [ "$(ns_setv NSOUND_SON)" = 0 ] && return 0
  [ -d "$NS_SON_DIR" ] && [ -f "$NS_USB/bin/ndg_silence.ogg" ] || { ns_lg "quiet Sounds of Nature: skipped (no tracks dir or no bin/ndg_silence.ogg)"; return 0; }
  cp "$NS_USB/bin/ndg_silence.ogg" "$NS_SIL" 2>/dev/null || return 0
  n=0; for f in "$NS_SON_DIR"/*.ogg; do [ -f "$f" ] || continue; grep -q " $f " /proc/mounts && continue
    if mount --bind "$NS_SIL" "$f" 2>/dev/null; then echo "$f" >> "$NS_BINDS"; n=$((n+1)); [ -f /tmp/.ndg_menu.state ] && echo "$f" >> /tmp/.ndg_menu.state; fi; done
  ns_lg "quiet Sounds of Nature: $n tracks now silent (pick Media > Sounds of Nature so the head unit opens its audio output)"; }
ns_son_off(){ [ -f "$NS_BINDS" ] || return 0
  while read -r f; do [ -n "$f" ] && { umount "$f" 2>/dev/null || umount -l "$f" 2>/dev/null; }; done < "$NS_BINDS"; rm -f "$NS_BINDS" "$NS_SIL"; }

# AUDIO OVERLAY (the maintainer approved late; dev/AGENTS.md): NSOUND_MIX 1 = the navigation overlay channel (0x01: plays over
# any source, like nav prompts; output navi_mixer = the car's navigation volume), 2 = the Android Auto media-mixing channel (0x40;
# output main_mixer). bin/AppTestAgent holds the channel (MICOM com.lge.car.micom.audio.SetAudioMixingCHChange [ch,1], re-asserted
# every 5 s because the AudioManager closes the nav channel after each real prompt) and sends [ch,0] when stopped. 0 = off (Sounds of Nature).
NS_ATPID=/tmp/.ndg_nsound_at.pid
ns_mix_on(){
  # on-car: both channels behave like the voice-prompt channel (duck/mute what is under; AA media stayed dead after a
  # Stop). 2 (AA mix) is retired; 1 stays as an experimental option; 0 (media mix + silent Sounds of Nature) is the default.
  case "$(ns_setv NSOUND_MIX)" in 1) NS_MCH=0x01; NS_DEV=navi_mixer;; *) return 1;; esac
  [ -f "$NS_USB/bin/AppTestAgent" ] || { ns_lg "overlay: bin/AppTestAgent missing on the stick -> Sounds of Nature method"; return 1; }
  cp "$NS_USB/bin/AppTestAgent" "$NS_STG/AppTestAgent" && chmod 700 "$NS_STG/AppTestAgent" || return 1   # basename must stay AppTestAgent
  ( "$NS_STG/AppTestAgent" --log "$NS_SESS/nsound/audioch.log" hold "$NS_MCH" 5 </dev/null >/dev/null 2>&1 & echo $! > "$NS_ATPID" )
  ns_lg "overlay channel $NS_MCH on (AppTestAgent pid $(cat "$NS_ATPID" 2>/dev/null)), output $NS_DEV"; return 0; }
ns_mix_off(){ p=$(cat "$NS_ATPID" 2>/dev/null); [ -n "$p" ] || return 0
  case "$(tr '\0' ' ' 2>/dev/null < "/proc/$p/cmdline")" in *AppTestAgent*hold*) kill -TERM "$p" 2>/dev/null
    i=0; while [ $i -lt 15 ] && [ -d "/proc/$p" ]; do ns_nap; i=$((i+1)); done; [ -d "/proc/$p" ] && kill -9 "$p" 2>/dev/null; ns_lg "overlay channel closed";; esac
  rm -f "$NS_ATPID"; }

ns_stop(){   # fade out (SIGTERM -> the synth fades 0.3 s and exits; aplay drains and exits), then make sure
  touch "$NS_STOPF"
  for p in $(ns_synth_pids); do kill -TERM "$p" 2>/dev/null; done
  i=0; while [ $i -lt 16 ] && [ -n "$(ns_synth_pids)" ]; do ns_nap; i=$((i+1)); done   # the engine winds down ~1.3 s + reverb tail
  for p in $(ns_synth_pids); do kill -9 "$p" 2>/dev/null; done
  sp=$(cat "$NS_PIDF" 2>/dev/null); [ -n "$sp" ] && [ -d "/proc/$sp" ] && kill "$sp" 2>/dev/null
  rm -f "$NS_PIDF"; ns_son_off; ns_mix_off; ns_st "off: stopped $(date +%H:%M:%S 2>/dev/null)"; }

ns_start(){
  NS_MODE=${1:-run}; NS_SECS=${2:-}
  case "$NS_MODE" in run|demo|tone) ;; *) echo "bad mode $NS_MODE"; return 2;; esac
  ns_log_open
  # one at a time: a new start replaces whatever plays now (a demo, the tone or a previous run)
  if [ -n "$(ns_synth_pids)" ] || [ -f "$NS_PIDF" ]; then ns_lg "replacing the running instance"; ns_stop; fi
  rm -f "$NS_STOPF"
  # another car: untested (the engine follows the Inster's CAN decodes) -> runs only after "Try it anyway" (RUN_n_sound=1,
  # written by core/_support.sh). Older car.conf without RUN_ lines: INSTER=0 refuses as before.
  if [ "$NS_MODE" = run ] && ! grep -q '^RUN_n_sound=1' /tmp/.ndg_car.conf 2>/dev/null && { grep -q '^RUN_n_sound=0' /tmp/.ndg_car.conf 2>/dev/null || grep -q '^INSTER=0' /tmp/.ndg_car.conf 2>/dev/null; }; then
    ns_st "error: not an Inster (the virtual engine follows Inster CAN decodes; untested here - NDG Settings › Untested features); demo + tone still work"; ns_lg "REFUSED run: not an Inster, untested features off"; return 3; fi
  [ -f "$NS_USB/bin/ndg_nsound" ] || { ns_st "error: bin/ndg_nsound missing on the stick"; return 3; }
  command -v aplay >/dev/null 2>&1 || { ns_st "error: aplay not found"; return 3; }
  mkdir -p "$NS_STG" && cp "$NS_USB/bin/ndg_nsound" "$NS_STG/ndg_nsound" && chmod 0755 "$NS_STG/ndg_nsound" || { ns_st "error: cannot stage the binary in /tmp"; return 3; }
  case "$(ns_setv NSOUND_DEV)" in 1) NS_DEV=media_mixer;; *) NS_DEV=main_mixer;; esac
  NS_BUF=$(ns_setv NSOUND_BUF); case "$NS_BUF" in ''|*[!0-9]*) NS_BUF=80;; esac; [ "$NS_BUF" -ge 20 ] && [ "$NS_BUF" -le 200 ] || NS_BUF=80 # 80 ms (40 stuttered) # audio buffer ms (latency vs dropouts)
  ns_lg "== N Sound start: mode=$NS_MODE secs=${NS_SECS:-default} dev=$NS_DEV buf=${NS_BUF}ms profile=$(ns_setv NSOUND_PROFILE) vol=$(ns_setv NSOUND_VOL) pops=$(ns_setv NSOUND_POPS) sha=$(sha256sum "$NS_STG/ndg_nsound" 2>/dev/null | cut -c1-16)"
  # at plug (NS_WAIT=secs): the audio stack may not be up yet -> wait for the media manager + the sound card
  if [ -n "${NS_WAIT:-}" ]; then i=0; while [ $i -lt "$NS_WAIT" ] && { [ -z "$(pidof mediamanager 2>/dev/null)" ] || [ ! -e /proc/asound/card0 ]; }; do sleep 2; i=$((i+2)); done
    ns_lg "audio stack wait: ${i}s (mediamanager=$(pidof mediamanager 2>/dev/null | cut -d' ' -f1))"; fi
  # overlay channel if chosen; Sounds of Nature is made silent in every mode (on-car: the overlay was only heard once a
  # source played, so with nothing on, Media > Sounds of Nature still opens the output for the engine)
  ns_mix_on; ns_son_on
  ns_st "starting: $NS_MODE"
  (
    n=0; max=1; [ "$NS_MODE" = run ] && max=30           # run: aplay can fail while the audio stack starts -> retry ~90 s
    while [ $n -lt $max ] && [ ! -f "$NS_STOPF" ]; do
      ns_st "on: $NS_MODE (dev $NS_DEV)"
      "$NS_STG/ndg_nsound" "$NS_MODE" $NS_SECS 2>>"$NS_L" | aplay -q -D "$NS_DEV" -t raw -f S16_LE -r 48000 -c 2 -B $((NS_BUF*1000)) -F 10000 >>"$NS_L" 2>&1
      rc=$?; ns_lg "pipeline ended (aplay rc=$rc, try $((n+1))/$max)"
      [ "$NS_MODE" = run ] || { [ $rc != 0 ] && [ ! -f "$NS_STOPF" ] && NS_AERR=$rc; break; }
      [ -f "$NS_STOPF" ] && break
      n=$((n+1)); ns_st "retrying: aplay rc=$rc (try $n/$max)"; sleep 3
    done
    if [ -n "${NS_AERR:-}" ]; then ns_st "error: audio device would not open ($NS_DEV, aplay rc=$NS_AERR); see nsound log"
    elif [ -f "$NS_STOPF" ] || [ "$NS_MODE" != run ]; then ns_st "off: $NS_MODE finished $(date +%H:%M:%S 2>/dev/null)"
    else ns_st "error: audio device would not open ($NS_DEV); see nsound log"; fi
    [ -f "$NS_STOPF" ] || { ns_son_off; ns_mix_off; }   # demo / tone finished (a Stop / a new start handles its own)
    rm -f "$NS_PIDF"
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$NS_PIDF"
  # : pulling the stick no longer stops N Sound (Stop on its page, "Revert features" or a reboot do)
  ns_lg "supervisor pid=$(cat "$NS_PIDF") (status: $NS_STF, live: /tmp/.ndg_nsound.json)"
  return 0; }
