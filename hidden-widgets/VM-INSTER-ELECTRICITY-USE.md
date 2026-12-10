# Inster UI + Ioniq 5 "Electricity use" split screen, running in the VM

**Result:** the real 260128 firmware booted as an **Inster** (vehicle code 0x55 → AppLauncher's AX row →
`-gui:1` NEW GUI, `-dn:2` night-only, `-un:1`), with the Ioniq 5-only **Electricity use** split-screen widget
offered in Settings and shown next to the Radio app.

| | |
|---|---|
| ![home](vm_inster_NEWGUI_home.png) | Inster NEW GUI home (dark, all-menus layout) |
| ![settings](vm_inster_NEWGUI_settings_splitscreen_list.png) | Settings → Theme/Layout → Split screen: **"Electricity use" listed and checked** (hidden on a stock Inster) |
| ![widget](vm_inster_NEWGUI_electricity_use_splitscreen.png) | Radio + split screen showing **Electricity use** (drivetrain / climate / electronics / battery care, % and kW). Values are 0: no CAN data in the VM (see Limits) |

No signed vendor binary was modified. Everything lives in a qcow2 overlay; the shared `drmtest/rootfs.img` and the
live streaming VM were not touched.

## 1. VM setup (separate from the live VM)

`extras/ioniq-5-Reverse-Engineering/work/vm/inster-ax/`
- `ax-overlay.qcow2`: overlay with backing file `../drmtest/rootfs.img` (raw, read-only). Holds about 3 MB of changes.
- `ax-overlay.golden-after-setup.qcow2`: snapshot taken right after the file edits.
- `run-ax.sh`: the same vendor-kernel/SD-card/ABL recipe as the live VM (`-nic none`, `-no-reboot`), on separate
  sockets: QMP `/tmp/qmp-ax.sock`, root shell `/tmp/vmctl-ax.sock` (ttyS1), VNC `127.0.0.1:5951`, ttyS3 → null.
  `MODE=setup` boots `init=/bin/sh` on `/tmp/axcon.sock`. That mode was used once to make the edits below.
- Run logs: `live-ttyS2.log` (current), `run1-navi-on-STALLED-ttyS2.log`, `run2-usermode-agreement-STUCK-ttyS2.log`.

## 2. File modifications (all inside the overlay; originals kept as `*.orig` / `*.pristine` in the image)

| File | Change | Why |
|---|---|---|
| `/micom-sim/run.sh` | boot-info byte 3 **`0x26` → `0x55`** (`00000826…` → `00000855…`) | The micom reports the car type. 0x26 makes AppLauncher pick the Ioniq 5 row (ECO 3.0). 0x55 picks the **Inster row** (`-vv:85 -gui:1 -dn:2 -pvv:0x55 -un:1 -er:1 -is:1`) |
| `/ss-energy-unlock.so` (new, 16 KB) | `ld.so.preload` shim. Source: `vmtest/realui/src/ss-energy-unlock.c`, binary: `vmtest/realui/bin/` | In AppSetup's memory only, repoints entry 16 (ENUM_DISPLAY_SS_ENERGY_CONSUMPTION) of the split-screen support jump table (.rodata 0x9ee2d0) from `0x513a70` (*needs gui==3 && navi && modem && region≠RU*) to `0x513a48` (the shared "return true" used by Media/Clock). It checks the original value first (`0xffb257a0`) and logs to `/tmp/ss-energy-unlock.log` |
| `/init-realui.sh` | one line: `printf "/ss-energy-unlock.so\n/pixman-solid-shim.so\n…" > /etc/ld.so.preload` | Loads the shim into every process. It does nothing except in `/app/bin/AppSetup` |

Why an in-memory patch and not a patched AppSetup on disk: AppLauncher verifies each app's `.sign` section
before launch (`CheckSign … ret = 1` = valid). An edited AppSetup would fail with `ret = 0` and never start. The shim
leaves the file byte-identical, so the signature check passes. The constructor runs before `main()`, and so before
`initModelCustom()` → `correctListModelSS()`, which on a NEW-GUI car would otherwise mark item 16 as off.

### Things tried and reverted (documented so nobody repeats them)
- **Navigation bit on** (boot-info byte 8 `0x12` → `0x13`) so the gate would pass legitimately. Result: ApplicationManager
  never registers and launch group 0 stalls. The VM has no map card; the harness clears this bit on purpose (see
  ivi-vm-hmi-visibility-chain). The shim makes the bit unnecessary.
- **micom-sim "user-mode" byte patch** (0x2257 `7c 05` → `af 06`, which the live VM has applied at runtime). Applied at boot
  it leaves the standby agreement waiting (status 14 forever). The agreement only auto-confirms in factory mode, so the pristine
  sim is used.

## 3. Runtime steps after boot
1. The harness reaches the Inster home screen at about t=276 s (`HMI-ASSIST: home is foreground`).
2. Under host CPU contention, AppSetup sometimes missed AppLauncher's 10 s group-launch registration window and was
   SIGTERM'd (`[TIMEOUT] [6 Group] AppID : 60`). This happens to other apps too and has nothing to do with the shim. It was relaunched on demand with:
   `dbus-send --session --dest=com.lge.avn.applauncher /Request com.lge.avn.applauncher.request.launch int32:60 string:AppSetup string:/app/bin/AppSetup`
3. Through the UI (QMP `input-send-event` on the usb-tablet): Settings → Theme/Layout → Split screen showed
   "Electricity use" ✓. Then Home → Radio → swipe up on the split panel: EV → **Electricity use**.

## 4. Evidence
- AppSetup argv in the VM: `-vv:85 -sv:1298 … -et:8 -gui:1 -dn:2 … -pvv:0x55 -os:1 -osr:9 -un:1 -er:1 -is:1` (the Inster row).
- `/tmp/ss-energy-unlock.log`: `entry16 before=0xffb257a0 after=0xffb25778 … unlocked` on every AppSetup start.
- Persisted list after AppSetup's own correction pass (`/Data/mnt-wt/shared/public/wt.itz`):
  `0.45.6.47.8.49.43.4e.0f.50.0d.0c.4a.4b.44.41.2.`. Map/Compass/MaxOutput/… are marked off for the Inster, but
  **item 16 stays `2` (on)**. Without the shim it becomes `42` (off), as seen in the Ioniq 5-row live VM where navi=0.

## 5. What this means for the real car
On the car the micom already reports 0x55, so **only the shim is needed**. That means root, a writable `/` to add
`/etc/ld.so.preload` + the `.so`, and an AppSetup restart. No signed binary changes, and the UI stays the Inster's own.
Alternatives: `CarOption.csv` with `-gui:3` (switches the whole UI to the Ioniq 5 style), or the persisted-list write (gets undone
at the next AppSetup start). Whether the widget shows real numbers depends on the Inster's ECUs sending the power signals
on CAN. Not verified.

## 6. Limits
- **Values are 0.** AppHomeScreen reads vehicle CAN directly from SocketCAN (`can0`, raw + BCM sockets via
  `CQCANController`; signals such as `DATC_ClmtPwrCnsmptn_W`, `LDC_PwrMonVal`, `MCU_Mg2PwrAvnKwVal`,
  `xEV_BatHeatPwrMonCon_W`). The vendor kernel has `can`, `can-raw`, `can-bcm`, `can-gw` built in but **no vcan driver**,
  so the VM has no `can0`. Live values would need a `vcan.ko` built for 4.1.27-abl (source tarball is in `work/kbuild`) plus
  the frame IDs and bit layouts from `getDataFromCanData`.
- The harness is not the car's systemd/esinit (see AGENTS.md §0b).
