# Wireless Android Auto and CarPlay

Branch: `feat/dual-projection-fast-start`. CarPlay now has an in-memory worker, hub controls, persistent-on-USB
configuration, and a shared AP lifecycle with Android Auto. It is integrated in the build source; the on-car transport
and audio still need validation.

## Runtime design

- Android Auto keeps the factory receiver and its existing native helper. CarPlay uses the LIVI `iap2bt` iAP2 accessory
  worker and the factory `AppProjection` AirPlay receiver.
- Both workers use the same validated, in-memory `vbtd-51` bridge. AA SPP bytes go to the factory receiver over its Unix
  socket; CarPlay iAP2 bytes use `/run/iap2bt/rx` and fixed 1028-byte TX FIFO frames. One accepted SPP slot is pinned to
  one worker at a time; the bridge does not interleave AA and CarPlay writes.
- The AP supervisor in `android-auto/projection-ap.sh` owns the single `wlan0` SoftAP and DHCP server. Each enabled
  projection claims a RAM-only owner record; stopping one keeps the AP up while the other still owns it. Both receive
  the same SSID, per-stick WPA2 key, channel and BSSID in their Bluetooth handshake.
- `AA_WIRELESS_AUTO` and `CP_WIRELESS_AUTO` are independent and default off. Start/Stop controls work independently;
  both SPP advertisements are registered only when both workers are enabled. The AP comes down and wlan0 returns to
  managed mode after the last owner stops.
- Everything created by these modules is in process memory, `/run`, `/tmp`, or iptables. The optional settings and
  random WPA2 key live on the USB stick; nothing is installed under `/rw_data` or written into `/app`.

## CarPlay configuration

- `CP_WIRELESS_AUTO=0|1`: start the CarPlay worker at plug/boot; default `0`.
- `PROJ_AP_CH`: shared 5 GHz channel; default `149`; menu choices are 36, 40, 44, 48, 149, 153, 157 and 161. Changes
  take effect after both projection workers release the AP and it starts again.
- `AA_AP_HIDDEN=0|1`: controls whether the shared SSID is broadcast. Visible (`0`) is recommended.
- Optional `ndg-projection.conf` at the USB root accepts `SSID=`, `CHANNEL=`, `HIDDEN=` and `NAME=`. Values are parsed
  as data and validated; the file is never sourced as shell code. `NAME` overrides the receiver name, otherwise the
  worker reads the head unit's Bluetooth configuration.
- `.ndg_aa_psk` is generated once per stick and reused by both protocols. Keep the stick private if you share its
  network credentials.

The hub page is PHONE › CarPlay. **Start now** runs only CarPlay for this boot; **Stop** withdraws its SPP records and
releases its AP claim. Enabling auto-start takes effect on the next plug. Wireless CarPlay refuses to start without
Wi-Fi hardware or when the vbtd-51 hash differs from the validated firmware.

## Deliberate limits

- Experimental; no end-to-end iPhone run has validated this integrated startup path yet. The VM has no Bluetooth or
  Wi-Fi and cannot test the transport.
- The reference AAC media shim is not included. Wireless video/session startup may work while CarPlay media audio is
  silent; audio behavior needs separate shim work against the exact framework and an on-car test.
- CarPlay EV routing is disabled in the worker config. Cluster/HUD output is disabled; the reference implementation
  can send navigation frames through the MICOM UART, which is outside the approved CAN transmit paths.
- There is no CarPlay DPI control yet. `CP_DPI` is not shipped because the worker does not implement it.
- iAP2 source is GPL-3.0-or-later, derived from [LIVI](https://github.com/f-io/LIVI) and the
  [ioniq5-mods bridge share](https://github.com/LocalPaperAI/ioniq6-carplay); attribution and license files are in
  `tooling/modules/carplay/iap2bt/`.

## Build and verification

`third_party/build-all.sh` builds `tooling/bin/iap2bt` from the pinned Rust source for
`x86_64-unknown-linux-musl`. CI installs stable Rust and the musl target. The build assembler packages that binary only
in the CarPlay-enabled build. The current branch's VM check verifies the page and menu placement; it cannot validate
`ListenSPP`, MFi authentication, DHCP, the phone join, or CarPlay audio.

## Android Auto startup timing

The earlier run's approximate 50 seconds from payload launch to the AA section was caused by the old payload ordering;
the new launcher removes that wait behind hub/CAN setup. The old 47 seconds before `ListenSPP` included slow module
startup, unsupported ConnMan calls and a fixed 10 second AP wait. The code changes remove known software waits; the
next car log must show whether AppProjection readiness, Wi-Fi driver readiness, or D-Bus SPP availability is the
remaining gate.

The roughly 12 seconds from `ListenSPP` to TCP was not a single measured interval. Capture `SPP_CONNECTED`, RX/TX first
bytes, WPP `WifiStartRequest/Response`, AP station association, DHCP lease, `TCP_LISTENING`, and
`PHONE_TCP_CONNECTED` on the same monotonic timeline. The CarPlay reference reports Bluetooth discovery/connection on
a similar several-second scale, but that does not prove the AA delay is phone-side.
