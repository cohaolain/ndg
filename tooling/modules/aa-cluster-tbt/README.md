# aa-cluster-tbt — Android Auto guidance on the cluster (+ the Maps → preconditioning relay)

![Android Auto page](img/aa.jpg)

**What you see:** hub › Android Auto › "Turn-by-turn on the cluster" (`AA_CLUSTER_TBT`) and "Battery
preconditioning from Google Maps" (`AA_PRECOND` 0 off / 1 chargers / 2 any destination).

**How:**
1. `aa-cluster-tbt/arm.sh` injects `bin/aa_nav.so` into AppProjection. It lets the factory code create its own
   NavigationStatus endpoint and writes what the phone sends to `/tmp/.ndg_aa_nav.json` (1 s heartbeat).
2. It starts `CANService nav-follow` (`../can-tx`), the only transmitter. It sends cluster frames 0x115/0x123/0x1E7 +
   ISO-TP 0x49B while guidance is active (≤ 2 Hz, cleared on stop), and the preconditioning frames 0x227/0x558
   (vendor AppNavi behaviour) when `AA_PRECOND` allows it.

**Since drive 1 (not yet deployed):** frames are sent only on change (as AppNavi does). Distances are shown as Maps
displays them. Roundabouts get the factory AppNavi icon from the phone's exit angle; `AA_TBT_ROUNDABOUT=0` turns that off. Re-route
blips keep the last arrow ≤ 2.5 s. Small distance increases are smoothed; near/far switches at 400/450 m. `AA_TBT_REFRESH_S=N`
re-sends every N s (test aid). The destination page needs the phone's rich AAP 1.6 messages.

**AA connection version — `AA_NAV_MODE`** (default `2`, the "Android Auto connection" card on the AA page). The receiver
sets the version byte the AA library asks the phone for (wired + wireless). `0` stock (factory 1.5). `1` = 1.6 (rich
guidance `0x8006/0x8007`: destination distance / ETA, lanes, waypoints — this is what the cluster destination page and the
Maps → preconditioning charger detection read; the receiver logs every field, `DUMP` lines, `AA_NAV_DUMP`). `2` = latest:
the newest the phone knows (6.2 as of Android Auto 18.2), which unlocks parked video apps (YouTube; the phone must also
allow it — Android Auto shows "Parked video playback available"). The factory receiver is library version 1.5 and answers a
message type it does not know with "unexpected message", which makes the phone end the session, so at `latest` the receiver
hooks `MessageRouter::routeMessage` / `sendUnexpectedMessage` (GOT) and logs (`UNHANDLED ch= type= len=`) and discards those
messages instead. Confirmed on the Inster (6.2, parked YouTube, only the phone's energy-forecast message discarded).
`arm.sh` runs whenever `AA_NAV_MODE` is 1/2 (default) as well as for cluster TBT / preconditioning; the follower stays idle
unless cluster TBT / precond is on. Internally the mode is written as `AA_NAV_AAP16` / `AA_NAV_LATEST` for the receiver
binary, and changed live with `aap16 on|off` / `latest on|off` on the command pipe; `AA_NAV_VER=M.m` (developer) pins a
specific version above 1.7 at mode 2. Details and evidence: `features/aa-cluster-tbt/README.md` "Drive 1".

**Round 3 (not yet deployed):**
- A step with no turn shows AppNavi's route frame instead of the compass.
- The destination page uses remaining time, as the car's own nav does.
- Stopping clears the destination name.
- The relay trusts the phone's charging-station field first, and never sends AC.
- The receiver log can no longer be lost: two alternating files, no truncation, raw logging of malformed messages, a summary
  line per minute.
- `aa-cluster-tbt/charger-mark.sh` backs the page button "This destination is a charger".

**Concurrency (the maintainer):** turn-by-turn and preconditioning run at the same time. `CANService` has two
channel locks: NAV `/tmp/.ndg_cantx.lock` (0x115/0x123/0x1E7/TP 0x49B) and PC `/tmp/.ndg_cantx.pc.lock` (0x227/0x558),
plus a per-frame rate lock that keeps the 40 ms gap between any two frames. Hand tests take both. The **manual timer
overrides Maps**: while it runs, the relay stands down with no cancel. When the timer ends (countdown or Stop) and the
relay still wants preconditioning, the timer hands back with no cancel and the relay sends its own 0x227 + 0x558. At
unplug (every sender gets SIGTERM) the timer sends the car's cancel. Tests: `../can-tx/test_dbus_mock.sh` (36).

**Module layout:** the follower `aa-cluster-tbt/follow.sh` and `aa-cluster-tbt/_cantx.sh` live here now (release ships them).
The hand-test helpers in `aa-cluster-tbt/_cantx.sh` sit in `# >>> mod:can-tx` blocks, so release strips them.

**Approval scope** (AGENTS.md): the only frames allowed while driving; every frame is logged to `logs/<ts>/CANTX_*.log`.
**Race / timing:** like the EV model, the navigation service is advertised once per connection, so it is armed at
plug before the phone connects. **Status:** cluster TBT driven once (fixes since then host-tested, 131/131 + mock bus 24/24 + aa_nav all pass); the relay is
host-tested, not yet on the car. Docs: `features/aa-cluster-tbt/`, `features/can-tx/INSTER-TX.md`.
