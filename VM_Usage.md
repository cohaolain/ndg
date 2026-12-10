# Testing in VMs (dev)

## ⚠ Stuck on the "Hyundai" splash / "Waiting for root device"? That's the MICOM boundary, not a bug.
The Gen5W HU is **two chips**: the x86 Linux side QEMU runs, and a companion **MICOM MCU over SPI
(`/dev/ttyS1`)** that gates boot. **QEMU does not emulate the MCU.** So a plain boot comes up, prints
`lge_lcd_driver … Micom didn't sent SPI data` / `Waiting for root device`, and the HMI **sits on the Hyundai
splash forever** waiting for MICOM's boot handshake. You must feed the recovered MICOM simulator on ttyS1.

- **Probe fs (kernel/SMACK/graphics in isolation):** `python3 extras/ioniq-5-Reverse-Engineering/tools/uk_fw/vm_boot.py boot --micom-serial`
  — the `--micom-serial` is what gets you past the splash. Without it, splash-stall is expected.
- **Real car userland, live-streamed (what most dev work wants):** the **`inster-ax`** harness —
  `extras/ioniq-5-Reverse-Engineering/work/vm/inster-ax/` (full-fat 260128, NEW GUI, micom car-type 0x55).
  Drive it via `/tmp/vmctl-ax.sock` (guest root shell on ttyS1) + QMP `/tmp/qmp-ax.sock` (`screendump`,
  `input-send-event`, `send-key`). It already wires the micom sim; don't relaunch it from scratch.

## Known caveat even WITH the sim
The sim answers the micom *method* but may not emit the boot *signal*, so AppHomeScreen can hang on the
**"Switching to user mode…" modal**. The harness's HMI-ASSIST drives HOME keys to dismiss it; see
`tooling/DEV-GUIDE.md` §VM and `../evidence/` (`micom-sim-usermode-fix.md` in the exploit area / top-level AGENTS.md §0b).
This is an orchestration wall, not something to brute-force.

## Other VM facts for dev
- **No NIC** (`-nic none`) — you cannot test network/AA bring-up in the VM; those need the real car.
- **Software rasterizer** (swrast/llvmpipe) → intermittent render corruption + background `QSGRenderThread`/
  `LocationManager` segfaults that are **VM-only** (won't happen on the car's GPU) — ignore them.
- Treat the live `inster-ax` VM as **precious**: don't reboot the guest casually.

## Canonical recipe (full detail)
The one true QEMU recipe (SD-card emulation, ABL blobs into RAM, `-cpu max`, power-of-2 SD image) is in the
**top-level `AGENTS.md` §0 / §0b** — open it directly (`../AGENTS.md`); it's the authority. Do NOT invent a
third boot command or `dd` a kernel out of the rootfs.
