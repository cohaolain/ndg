# Screen recording (head-unit display → video), RAM-only

Status: 🧪 **VM-validated ** (recording made, weston survived two start/stop cycles); on-car pending. Asked for by the maintainer. Two modes, both on the Tweaks › "Screen recording" card:

| Mode | Tap | How | Output |
|---|---|---|---|
| **Video** | `68-screen-video.sh` (card button "Video" / "Stop video") | in-weston helper `ndg_wrec.so` + gst encoder | `NET_<time>/screen/rec_<HHMMSS>.mkv` (+ `wrec_*.log`) |
| Snapshots | `67-screen-record.sh` (card button "Snapshots") | `weston-screenshooter` every few s | `NET_<time>/screen/NNNNN_<time>.png` |

Video does **not** pause for Android Auto.

## How the video mode works
1. `68` checks the weston + gl-renderer sha256 (260128 build), stages `ndg_inject` + `ndg_wrec.so` on an exec tmpfs
   (`/run/.ndg_wrec_bin`; the stick is noexec), and injects the helper into `weston` once per weston lifetime.
2. The helper's constructor runs on weston's **main thread** (ndg_inject parks it in `epoll_wait` first). It:
   - finds the compositor via weston's own static `segv_compositor` (from `/usr/bin/weston`'s `.symtab`; weston is
     non-PIE and ships `.symtab` + DWARF);
   - validates the layout before anything: `renderer->read_pixels` must equal `gl_renderer_read_pixels` from
     gl-renderer.so's symtab, `read_format` must be a8r8g8b8/a8b8g8r8, and the output must have `output->compositor`
     pointing back, a printable name, `width/height == current_mode`, `transform == 0` and a well-formed `frame_signal` list.
     Any mismatch = it stays idle and links nothing;
   - registers an eventfd on weston's `wl_event_loop`. **Every change to weston state happens in that fd callback, on
     the main thread.** The worker thread only posts requests (they time out after 3 s and are then withdrawn, never run late).
3. `start`: link a `wl_listener` into `output->frame_signal` and `output->disable_planes++` (exactly what weston's own
   recorder does). The IAS gl-renderer emits `frame_signal` inside `gl_renderer_repaint_output` after drawing and
   **before** `eglSwapBuffers` (disassembly 0x8160–0x8349, swap at 0x83a8), so `read_pixels` reads the finished frame.
   The rate is capped (default 10 fps). Frames go into one of 3 buffers. A writer thread sends a **constant-rate** raw
   stream into `/run/ndg_wrec/frames` (repeating the last frame when weston didn't repaint), with rows flipped to top-down.
   `SIGPIPE` is blocked in the writer so a dead encoder can't kill weston (EPIPE → automatic stop).
4. Encoder (separate process, `nice 10`): `gst-launch-1.0 fdsrc ! videoparse ! …`
   - `WREC_ENC=auto` (default): Intel HW H.264 `mfxh264enc` (gst-mfx on the car has encoders h264/h265/mpeg2/jpeg) if
     a 10-frame self-test passes, else MJPEG `jpegenc` → `matroskamux` (mkv stays playable if power is cut).
   - The GStreamer registry cache is kept in `/tmp` (`GST_REGISTRY`), not `$HOME`.
5. `stop` (tap again / stick removed / < 500 MB free / encoder died): the listener is unlinked and `disable_planes`
   restored on the main thread, then the FIFO is closed (= EOS, the mkv is finalised). The helper stays loaded but
   idle (never dlclose'd, so no code can vanish under a linked listener) until weston restarts.

Settings (`ndg-settings.conf`): `WREC_FPS` (1..30, default 10), `WREC_HALF=1` (960x360, ~4x less encode CPU),
`WREC_Q` (JPEG quality, default 70), `WREC_ENC=auto|h264|jpeg`.

Build: `modules/screen/native/build_wrec.sh` (debian:jessie, glibc ≤ 2.25; max symbol version GLIBC_2.17).
The injector is the shared `bin/ndg_inject` (from `modules/aa-wireless/native/`).

## Reverse camera / overlay planes (does read_pixels see it?)
RE'd from the car's ias-backend.so / gl-renderer.so (both have DWARF):
- AppCamera runs `icamerasrc … ! mfxvpp name=filter ! mfxsink`. gst-mfx's sink is a **Wayland client**: it creates an
  `ivi_surface` and attaches `wl_drm` PRIME buffers (`create_prime_buffer`). So the camera is an ordinary Weston
  surface in the ivi-shell layer tree, not a private DRM plane.
- `ias_assign_planes` (backend "classic", HDMI1, from `ias.conf`) only puts a view on a **sprite** when the output has
  an IAS layout plugin (`ias_output->plugin`, +1064). Otherwise a view goes to the primary (GL) plane, unless it is the
  topmost view **and** `is_surface_flippable_classic` passes: at output origin, exactly 1920x720, not shm, RGBA/RGBX
  shader (`gl_is_shader_of_type` 0/1) and covering the output (or the only view). Then it is "client-flipped" (scanned
  out directly, not composited).
- The camera's NV12 buffer uses a YUV shader → never flippable → **GL-composited → read_pixels captures it.**
- While recording, `disable_planes++` skips `assign_planes` entirely (weston 1.10 `weston_output_repaint`; confirmed in the
  car's weston at 0x411c69), so even a client-flippable fullscreen RGB buffer (e.g. Android Auto or a fullscreen Qt app on the
  real GPU) is composited and recorded. The cost is that zero-copy flipping is lost while recording (more GPU composition).
- The remaining blind spot is the IAS plugin path (sprites assigned by a layout plugin). `wrec.log` prints
  `ias_plugin=` for every output at each start; it was 0 in the VM. If it is ever non-zero on the car, anything on a
  sprite would be missing from the video.

## VM proof / cost (inster-ax VM)
The VM runs the **same weston binary** (sha256 `e2e4ab38…`, as `weston.real`) but with headless-backend + `--use-pixman`
(no GPU). So the VM tests the injection, validation, main-thread hooking, listener lifecycle, FIFO/encoder and stop paths.
The `read_pixels` used there is `pixman_renderer_read_pixels`. **The ias-backend + gl-renderer path is car-only**: the
helper accepts either renderer and checks that the function pointer equals the matching symbol.
- Run 1, full 1920x720 @10 fps MJPEG q70: 26 s → `rec_161100.mkv` 15.1 MB, **262 frames**, all of which demux.
  Frame 150 decoded on the host: `tooling/evidence/VALIDATED-screen-video-vm-frame150.jpg` (identical to the QMP screendump
  `screen-video-vm-qmp-reference.png` except the clock; orientation and colours are correct).
- Run 2, `WREC_HALF=1` (960x360): 14 s, 141 frames, 2.9 MB.
- Cost (VM, 4 vCPU, 10 s sample): encoder gst **39 % of one core** at full size (MJPEG), **26 %** at half size. Weston
  goes from 16 % to 29 % of a core (pixman read_pixels averages 2.2–2.4 ms per frame, max 12.8 ms). No late ticks and no failed reads.
  Disk use ≈ 0.58 MB/s ≈ **2 GB/h** full size MJPEG, ≈ 0.2 MB/s half. On the car `mfxh264enc` should be far smaller and
  cheaper (HW). The mfx self-test fails in the VM (no VA driver), so auto-fallback to MJPEG worked there.
- Weston was not restarted. After `stop`, `disable_planes` was back to its old value and the listener was unlinked.
- Not measured (car-only): `glReadPixels` stall on the real Intel GPU (`wrec.log`/status report avg/max `read_pixels` ms),
  and `mfxh264enc` (an `auto` 10-frame self-test runs first, with a fallback to MJPEG).

## Risks / notes
- **Never overwrite a mapped .so in place.** `68` stages via copy + `mv` (new inode). `76-aa-wireless-native` uses `cp`
  onto `ndg_aa_native.so`/`ndg_vbtd_bridge.so` in `/run/.ndg_aa_bin`. If they are already mapped (re-run), that truncates
  live code → possible SIGBUS in AppProjection/vbtd. Fix the same way there.
- If injection succeeds but validation fails (helper idle), the helper stays mapped and `68` then says "helper refused".
  Retrying needs a weston restart (= the car restart). That is by design: the helper links nothing when it refuses.
- A glReadPixels on the main thread stalls the compositor for its duration. Keep `WREC_FPS` ≤ 10 unless `read_pixels max`
  stays low on the car.
- `payload.sh` unplug cleanup doesn't know about 68. That's harmless: when the stick goes, gst dies → EPIPE in the writer
  → the helper unlinks itself. The 68 monitor also stops on "stick removed".
