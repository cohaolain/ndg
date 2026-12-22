# N Sound: a virtual engine for the Inster (proof of concept)

Status: 🧪 **built and host-tested, not yet heard on the car.**
- `test_nsound.sh`: 29/29.
- `ndg_canrx` with the new `ap`/`brk` keys: `test_canrx.sh` 48/48, receive-only audit PASS.
- The full build assembles clean.
- The page renders with no QML errors in a Qt 6 offscreen mock (the shared VM was busy).
- Not tested: the car's audio path (does `main_mixer` mix over radio, Bluetooth and Android Auto?) and the page on the car's Qt 5.4.

Background and the firmware RE (why the head unit can only do *sound*): [`features/n-mode/README.md`](../../../features/n-mode/README.md).

## v3 (late)
- **Audio over any source (approved by the maintainer; `dev/AGENTS.md`):** `NSOUND_MIX` 1 opens the car's **navigation overlay channel**, the one nav prompts use
  to speak over the radio, while N Sound plays. The call is MICOM `com.lge.car.micom.audio.SetAudioMixingCHChange(ay)` `[ch, 1]` to open and `[ch, 0]` to close.
  The layout was decoded from the AudioManager routing plugin: `asyncConnect`/`asyncDisconnect`; the source table puts `Navi` = 0x101 → channel 0x01 and
  `Android_Auto_Media_Mixing` = 0x140 → 0x40 (full table in `dev/tmp/ghidra_nsound/out/`).
  `bin/AppTestAgent` (source `ndg_audioch.c`) holds the channel. It re-sends the open every 5 s, because the AudioManager closes the nav channel
  after each real prompt, and it closes the channel on Stop, unplug or demo end. It can only send that one method for channels 0x01/0x40 with values 0/1, under
  a name on micommanager's allow-list that no car program uses. Output: `navi_mixer` (so the nav volume applies) for 1, `main_mixer` for 2.
  Page: "Audio" chips Sounds of Nature / Over any source / AA mix. **Not tried on the car yet:** does it dip the radio the way a nav prompt does?
- **Wind-down:** auto-stop and Stop now wind the engine down: revs fall, the last firings weaken unevenly, and the volume ramps over 1.3 s; then the reverb tail ends.
- **Reverb** `NSOUND_REVERB` 0 off / 1 Cabin (default) / 2 Room / 3 Hall (Freeverb-style, subtle; loudness recalibrated with it on).
- **Wakes on** creep torque > 5 Nm (D with the brake released) and on a brake press, as well as on movement, the pedal and the paddles.
  Explained from the car log: the drive replay showed no movement before the roll.
- Starts/stops are serialised (a lock; `pidof` instead of a `/proc` scan): two taps at once gave two engines and a replace took 20 s on-car.
- Tests 44/44; the script tests now run in a private `/tmp` (unshare) so they never touch other agents' files.

## v2 (evening, after the first on-car listen)
| On-car finding | Cause | Change |
|---|---|---|
| No sound in any mode at 100 %, even with the radio on; audible only with **Sounds of Nature** | the head unit only routes its own audio output to the amp while one of ITS media sources plays (FM radio isn't one) | **`NSOUND_SON=1` (default):** while N Sound runs, the Sounds of Nature tracks are bind-mounted over by a silent OGG (`bin/ndg_silence.ogg`, RAM-only, undone on stop/unplug). Pick **Media › Sounds of Nature**: the output is open and carries only the engine, scaled by the volume knob. Bluetooth / Android Auto music should also open it (the engine mixes over the music). VM-checked: the binds apply and come off cleanly |
| Engines sound "wave-generated", thin, buzzy, high-pitched | sharp click pulses through 3 band-pass resonators = near-pure harmonic stacks; loud whistles | smooth blowdown pulses with scatter and combustion noise; a delay-line **exhaust pipe** resonator; a muffler low-pass that opens with load; a +8 dB low shelf; firing-order "weight" and a half-order burble (V8, I5, V-twin); a 2nd-order crank tone (5+ cylinders). Turbo, intake and whine are cut way back. Energy below 150 Hz: I4 9 → 55 %, V-twin 66 → 77 %; centroid of the V12 779 → ~500 Hz |
| Revving at standstill needs inertia | the rpm jumped to the pedal | **`NSOUND_FLY`** 1 light / 2 medium / 3 heavy (time constants up 0.07/0.16/0.32 s, down 0.3/0.7/1.4 s). Page chips |
| Crackle didn't seem to do anything | lift-off needed > 60 % load (rare on the Inster); bangs were quiet | lift-off from > 35 % load above 2,300 rpm (also releasing a rev at standstill); overrun pops from 1,500 rpm; bangs louder and bassier (38-70 Hz boom + crack) |
| Engine stayed "off" from P → D and rolling, until the brake | not reproduced from the code; inputs unknown (no logs yet) | wakes on rolling (raw speed > 0.5 km/h), accelerator, **brake press** or a regen/paddle change; every event + a 10 s summary line (speed, pedal, brake, regen, rpm, state) now go to `nsound_*.log` on the stick |
| Switching engine is slow and flicks back | the page dropped its pick after 4 s while the save tap was still running; the synth waited for the saved file | the synth reads the hub's pick files directly (applies in ≤ 0.5 s); the page keeps the pick until the settings file confirms it (≤ 15 s) |

## What it is
The Inster's firmware has the petrol N cars' N Mode screens, but no engine-sound generator. Those sounds come from separate
sound units, and the e-shift feel comes from the drive controller. So the head unit synthesises the sound itself:
- **8 engines**, each built from scratch rather than from samples:
  - N 2.0T (inline-4 turbo)
  - V8 crossplane, with supercharger whine
  - Flat-6
  - I5 turbo
  - V12
  - 2-rotor rotary
  - 90° V-twin
  - Electric+: not an engine; a synth voice on the real motor speed
- **How a sound is made:** a virtual crank fires pulses in each layout's firing order and spacing. The pulses drive exhaust
  resonators, an rpm-and-load tone filter and an intake roar. On top: turbo whistle and blow-off on lift, or supercharger
  whine, and a starter whirr when the engine starts.
- **Virtual gearbox (DCT-like, 6-7 speeds):** road speed × gear ratio gives the rpm, with clutch slip at launch.
  - It upshifts at a point that depends on load, with an ignition cut, and a "bap" under hard load.
  - It holds the gear on the overrun.
  - It downshifts under braking with a rev-matched blip.
  - Kickdown, and a rev-limiter bounce.
- **Crackle:** pops and bangs on lift-off and on the overrun (regen torque), and after downshifts. Settings: Off / Mild / Wild.
- **Paddles:** a regen-level step up (left paddle) is a downshift; a step down (right paddle) is an upshift. After a paddle shift the gear
  is held for 6 s. Holding the left paddle (regen 1→2→3→4 in 200 ms steps) gives a triple downshift.
  - The head unit never sees the paddle press itself, only the regen level it sets (can1 0x202).
  - A paddle downshift that would over-rev is refused.
- **Auto stop:** after 20 s standing still (`NSOUND_IDLE_S`) the engine goes silent. It restarts with the starter sound when
  you press the accelerator or roll.
- **Sound only:** the car drives exactly as before. No CAN TX, no D-Bus/MICOM calls, no persistent writes. The exterior
  pedestrian sound (AVAS, its own ECU) is not touched.

![page](img/page_run_qt6mock.png)
*(Qt 6 offscreen render with a mock hub and status file; the car's fonts are HKMC_FONT_*.)*

![spectrograms](img/spectrogram_demo_and_drive.png)
*Top: N 2.0T demo. Middle: V8 demo. Bottom: N 2.0T on a real drive (g3, 395-465 s; the left paddle was held
at 32.5 s → 5→4→3→2). Harmonic stacks follow rpm; each shift is a sawtooth; the vertical lines are crackle.*

## Inputs (all receive-only, from ndg_canrx's fast feed `/tmp/.ndg_fast.json`, 100 ms)
| Input | Source | Used for |
|---|---|---|
| speed `spd` | can1 0x4F1 CLU11 | rpm = speed × virtual gear ratio |
| torque `p.tq` | can1 0x201 B3B4 ×0.1 Nm (signed) | load (`TQMAX` 140 Nm); negative = overrun (crackle amount) |
| accelerator `p.ap` (**new **) | can1 0x200 B4 raw, 0 … ~127 (`AP_FULL` 120) | throttle: leads torque, so revs react to the pedal |
| brake `p.brk` (**new **) | can1 0x394 TCS13 B6 bit 7 `DriverBraking` | braking downshifts (blips + bangs). Fallback: ESP12 long accel < −3 m/s² |
| regen level `p.rgl` | can1 0x202 B2>>4 (0-3, 4 = i-PEDAL; 15 / −1 ignored) | paddle shifts |

The pedal value only reached the head unit when actually moving off (drive: 84 stationary samples > 8, all at launches). So
**parked revving probably does nothing on the car**. The demo covers parked listening.

## How it plays
`87` stages `bin/ndg_nsound` to `/tmp/.ndg_nsound_bin/` (the stick is noexec) and runs this pipeline:
`ndg_nsound run | aplay -D main_mixer -t raw -f S16_LE -r 48000 -c 2 -B 80000 -F 20000`.
- `main_mixer` → `main_48k` is the **media dmix on hw:0,2** (`/etc/asound.conf`), shared with radio, Bluetooth and Android Auto.
- `NSOUND_DEV=1` uses `media_mixer` instead, through the vendor `lge_sv` media software volume. That is untested.
- Latency is about 0.1 s (feed) + 0.08 s (aplay) + 0.02 s (the pipe is shrunk to 4 KB).
- The synth paces itself in real time. It fades out on SIGTERM, when the feed stalls for more than 1.5 s ("no-data", silent), above
  `NSOUND_MAXKMH`, or when you pull the stick.
- **Loudness:** the output is soft-limited to about −3 dBFS × `NSOUND_VOL`. Each profile is calibrated, and the demo RMS is 0.085 ± 0.003 for all 8.
- **CPU:** a few Mflop/s. Static binary, 1.0 MB.

## Files
| File | What |
|---|---|
| `ndg_nsound.c` → `bin/ndg_nsound` | the synth. `run` (live), `demo [s]`, `tone [s]`, `render <trace.tsv\|demo> <out.wav> [profile]`, `list` |
| `n-sound/_nsound.sh` | shared start/stop: staging, one instance at a time, the aplay supervisor (in run mode it retries for ~90 s while the audio stack starts), the stick kill-switch, logs |
| `n-sound/start.sh` | follow the car (refuses on a car known not to be an Inster) |
| `n-sound/stop.sh` | fade out + stop |
| `n-sound/demo.sh` | 40 s parked demo: start-up, two revs, a full-throttle run through the gears, lift-off crackle, a held left paddle, braking downshifts, pull away |
| `n-sound/tone.sh` | soft chime once a second for up to 5 min (the audio-path test) |
| `../homescreen-pages/NdgNSound.qml` | hub page DRIVE › **N Sound**: tach + gear (amber while a paddle hold is on), load/overrun, the car's values, last event. Buttons: Start / Stop / Demo / Test tone. Settings: auto-start at plug, 8 engine chips, volume −/+, crackle Off/Mild/Wild, gearbox and paddle toggles |
| `trace_from_canlog.py` | `can_all.log` → 20 Hz input trace, decoded exactly as ndg_canrx does. Use it to render any recorded drive offline |
| `build_nsound.sh` | builds + audit (no socket/ioctl/exec/fork/dlopen) + runs `test_nsound.sh` |
| `test/drive_g3_395_465.tsv` | 70 s of the drive, including the held paddle |

Status files: `/tmp/.ndg_nsound.json` (synth, 5 Hz), `/tmp/.ndg_nsound_status` (supervisor line). The log is `logs/<time>/nsound/nsound_<time>.log`.

## Settings (`ndg-settings.conf`; the synth re-reads them every 1 s, so hub changes apply live)
| Key | Default | Hub | Meaning |
|---|---|---|---|
| `NSOUND_AUTO` | 0 | toggle | 1 = start at plug (`payload.sh` waits up to 120 s for mediamanager + the sound card) |
| `NSOUND_PROFILE` | 0 | 8 chips | 0 N 2.0T · 1 V8 · 2 Flat-6 · 3 I5 turbo · 4 V12 · 5 Rotary · 6 V-twin · 7 Electric+ |
| `NSOUND_VOL` | 50 | −/+ 10-100 | *before* the car's volume knob. Stretched above 50 %: 75 = the old 100 (see v3.4) |
| `NSOUND_POPS` | 1 | Off/Mild/Wild | crackle and bangs |
| `NSOUND_SHIFTS` | 1 | toggle | 0 = one long gear |
| `NSOUND_PADDLE` | 1 | toggle | 0 = the paddles only change regen |
| `NSOUND_IDLE_S` | 20 | – | auto stop after N s still; 0 = never |
| `NSOUND_MAXKMH` | 0 | – | fade out above this speed; 0 = no limit |
| `NSOUND_DEV` | 0 | – | 0 `main_mixer`, 1 `media_mixer` |

## Build / test (host)
```
bash tooling/modules/n-sound/build_nsound.sh            # bin/ndg_nsound + audit + 29 tests
python3 -I tooling/modules/n-sound/trace_from_canlog.py <can_all.log[.gz]> [t0_s] [t1_s] > t.tsv
tooling/bin/ndg_nsound render t.tsv out.wav 1           # any drive, any engine (NS_RENDER_LOG=file: rpm/gear/event log)
tooling/bin/ndg_nsound render demo out.wav 5            # the demo
```

## On-car test plan (parked first)
1. **Audio path** (5 min): Hub › N Sound › **Test tone**. Try it with the radio playing, Bluetooth music, Android Auto music, and
   media paused or off. Note when it is audible and whether the car's volume knob scales it. If it is silent with media paused, MICOM's amp
   may mute the SoC main channel; try `NSOUND_DEV=1`.
   The log `nsound/*.log` shows any aplay error.
2. **Demo**: tap Demo 40 s with each engine; set the volume.
3. **Drive** (`NSOUND_POPS=1`, volume low first): Start, then drive. Check the latency (pedal → sound), that the shift points feel right,
   paddle downshifts, braking downshifts and lift-off crackle. The drive's `can_all.log` can be re-rendered on the host for tuning.

## Open / next
- Unknown: does the HU duck or mute `main_mixer` during navigation prompts or calls? If not, add a duck on the AA/nav guidance
  state (we already see AA guidance via `aa_nav.so`) and on calls.
- Tuning after the first drive: `AP_FULL` (the accelerator scale is Low-Med confidence), shift points, overrun behaviour in
  i-PEDAL (strong regen = lots of crackle at `Mild`).
- Optional: show the virtual rpm and gear on the vendor N Mode screens (`HighPerformanceCar` shm bit, n-mode §5a). Display only;
  their engine gauges would still read zero.

## v3.4 (on-car 2026-12-21)
On-car: punch "completely destroys" Electric+; "100 % is still not loud enough, especially with punch off; 20-40 % more needed".
- **Electric+ never gets punch.** The high-pass removed its hover hum and root, and the saturator turned the chord pad into
  intermodulation. `NSOUND_PUNCH` now applies to the engines only.
- **More from the same ceiling; the volume range stays 10-100 %.** At 100 % the output was already at the digital ceiling
  (`main_mixer` has no gain stage after us; the demo measured −4 LKFS with punch 2, hotter than any music). It still sounded
  quiet because that ceiling was spent on what is not heard in the car. Two changes:
  - a high-pass at 50 Hz is always on, in front of the limiter. On its own this frees no measurable loudness: below 80 Hz was
    only about a quarter of the level, and a cut at 80 Hz took 3 dB off the idle for no gain at the top. Most of the level sits
    at 80-400 Hz, audible in a quiet car, covered by road noise.
  - the volume scale is stretched above 50 %: 50 = as before, 75 = the old 100, and from 75 to 100 the lows below 900 Hz are
    trimmed by up to 9 dB against everything above (the limiter gives that level to the mids). Electric+: 450 Hz, up to 12 dB.
  The first version also doubled the engines' saturator drive by 100 %. On the car (2026-12-22) that sounded distorted, and
  the render agrees: in the demo's loud passages the crest factor fell to 1.4 dB, close to a square wave (3.4 dB at the old
  100 %). The extra drive is off (`TOP_DRIVE` 0): 100 % has the saturation of the old 100 % (3.0 dB), only brighter.
  Host renders, demo, RMS, 100 % against 75 % (the old 100 %): N 2.0T +1.2 dB with punch 2, +1.4 dB with punch off;
  Electric+ +0.5 dB. Same peak. The output is at its ceiling: more loudness than this costs distortion.
  (A first version offered this as 110-150 %; the owner preferred 100 % to simply be the loudest.)

### v3.5: brightness (`NSOUND_BRIGHT` 0-3, default 0 = off; not yet heard on a car)

On-car 2026-12-22: at the ceiling and with punch, the engine was still no louder than music, and punch itself was liked. Level
by band on the demo (I5 turbo, punch 2, 75 % = the old 100 %), dBFS, against pink noise at -12 dBFS as a stand-in for music:

| | 80-400 Hz | 400-1500 Hz | 1.5-5 kHz | crest factor (loud passages) |
|---|---|---|---|---|
| music stand-in | -17.9 | -18.8 | -19.2 | |
| brightness 0 | -8.8 | -15.6 | -32.4 | 3.4 dB |
| 1 Low | -10.9 | -12.3 | -27.4 | 3.6 dB |
| 2 Medium | -11.3 | -12.4 | -24.5 | 3.8 dB |
| 3 High | -12.5 | -11.8 | -21.3 | 3.9 dB |

The level sat where door speakers and road noise hide it. A presence shelf in front of the limiter moves almost nothing
(+8 dB at 1.8 kHz gave +1 dB): the saturator after it is driven by the lows and flattens what rides on them. What works is
trimming the lows before the limiter (a high shelf, 12 dB above 400 Hz, 18 dB above 500 Hz at High) and, from Medium, opening
the muffler (x2.2) and top-end (x1.3) low-passes so there are firing harmonics to lift. Peak and saturator drive do not change.
Engines only; Electric+ ignores it.

## v3 (after the second on-car listen)
On-car: "100 % isn't nearly enough", "crackle doesn't seem to happen", Electric+ "a buzz hum", the engine start "feels disconnected",
"Over any source" only heard once Android Auto music played.
- **Loudness.** Replaying the drive: v2 averaged -26 dBFS (a tanh ceiling at -3 dBFS and a low gain). v3: 50 % = about twice the
  old 100 % (+5 dB on the demo, +13 dB on the real drive), a peak limiter (instant attack, 120 ms release) with a soft knee, ceiling
  ~-0.5 dBFS. 100 % = denser, not distorted.
- **Crackle.** It fired (167 pops in 260 s of the drive) but was inaudible: a 12 ms tick + a 38-70 Hz thump. Now a 2 kHz snap, a
  120-200 Hz pop body and a 70-100 Hz thump, more often; `NSOUND_POPS` 3 = race (also part-throttle upshifts); `NSOUND_LIFT` 0/1/2 =
  hard lifts only / normal / any lift.
- **Engine start** `NSOUND_START`: 0 instant (at the right revs), 1 quick catch (default; short flare from where it is, no starter),
  2 starter motor (v2).
- **Gear selector** `NSOUND_PRND` (default on): can1 0x490 B2>>4 (1 P, 2 R, 0 D; N = 3 by pattern; THEORY from the drive,
  ndg_canrx fast feed `prnd`). P/N = free revs, a clunk + rev dip on engaging D/R, a straight-cut whine in reverse, a gear change wakes it.
- **Electric+** rebuilt: a chord pad (root, fifth, octaves, a high third) of detuned pairs spread L/R, each on its own slow LFO; hover
  hum at rest; pitch glides with speed and bends up under thrust; a band-passed warp whoosh on acceleration; regen sparkle; always the
  big hall reverb (unless reverb is off).
- **Audio path:** `NSOUND_MIX` default 1 (over any source). Sounds of Nature is made silent in every mode, so with nothing playing
  Media › Sounds of Nature still opens the output. The listen-only capture `logs/*/hu_audio.log` (payload.sh, can-explorer) records the
  head unit's own `com.lge.car.micom.audio` calls, to learn what a nav prompt does to open the speakers with nothing playing.
- Page: the right column scrolls; new **Behaviour** card (start, auto off, crackle on, gear selector). Tests: test_nsound 49/49.
