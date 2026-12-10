# screen — screen recording (video + snapshots)

![Tweaks](img/tweaks.jpg)

**What you see:** hub › Tweaks › Screen recording: **Video** (toggle) and **Snapshots** (toggle). Output:
`logs/<ts>/screen/`. Android Auto and the reversing camera are recorded too (Weston composites both).

- **Video** (`screen/video.sh`): injects `bin/ndg_wrec.so` into **weston**. It hooks the output frame signal (as
  weston's own recorder does), reads pixels at `WREC_FPS` (default 10), and streams them through a FIFO to
  `gst-launch-1.0`. It uses Intel HW H.264 (`mfxh264enc`) if a self-test passes, else MJPEG `.mkv`. It stops by itself on
  unplug or < 500 MB free.
- **Snapshots** (`screen/record.sh`): the car's own `weston-screenshooter` every `SCREEN_INTERVAL` s.
  `SCREEN_SKIP_AA=1` skips frames while AA is connected.

**Persistence:** process memory + tmpfs. Docs: `features/screen-recording/`.
