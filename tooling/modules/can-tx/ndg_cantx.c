/* ndg_cantx.c -> bin/CANService : the ONLY CAN transmitter in the NDG tooling (Inster S5W_L, fw 260128).
 *
 * SOURCE HISTORY (read this first; the long description below is the original 2D design and is still accurate for it):
 *  - The "next" branch's source of this file was lost (2026-12-15). It was RECOVERED from next's stripped static binary
 *    (Ghidra + disassembly) on top of main's version; the recovered build gives byte-identical dry-run output to next's
 *    binary for send / TP / lane-build fuzzing, check, nav-follow (2D settings matrix, overwrite, hold, grace, CarPlay,
 *    both phones) and the precond relay. next added over main: 0x507 / 0x3CA TBT list + TP F2 names, lanes TP 0x4E1 /
 *    0x4CF + lane point in 0x123, HU CAN-TX overwrite detection (/tmp/.ndg_hu_<id>, payload.sh's capture) with re-assert,
 *    arrival 71, the precond relay inside nav-follow, the CarPlay reader (/tmp/.ndg_cp_nav.json from iap2bt, CP_CLUSTER_TBT
 *    + TRY_UNTESTED) and the THEORETICAL 3D translation (to3g).
 *  - Since the recovery:
 *    * Lanes: while nav-follow guides it never yields 0x123 / the lane strip to AppNavi (AA_TBT_NATIVE_LANES=0, default):
 *      a foreign lane point or lane strip is overwritten again with ours (our lanes, or the clears 0x123 FF FF FF 00 FF FF
 *      FF <bar> and F1 + 80 x 00) even when the phone has no lanes; re-sent between the 500 ms cycles as soon as the
 *      capture shows it (per-ID gaps unchanged). AA_TBT_NATIVE_LANES=1 = next's behaviour (AppNavi's lanes win).
 *    * Precond relay: another app's route-state frame (2D 0x227 / 3D-High 0x0C7) that contradicts our standing status-2
 *      request makes us re-send ours (>= 1 s apart); 3D-High 0x0C7 with byte 0 = 00 (AppSetup's checkbox) is ignored.
 *    * 3D-High: Oldcustard's IONIQ 6 work (github Oldcustard/ndg, credited per piece below as "Oldcustard <commit>"):
 *      0x0C7 route state, compass lanes 0x680 / 0x681 + 0x640, destination 70 / arrival 03, TBT cards F2, 0x63E / 0x642
 *      HUD list (off by default), 0x4DF (off), faster re-assert; AA_TBT_LANES stays one key, the car family picks frames.
 *    * navi mute: /tmp/.ndg_navi_mute is present while we guide (AA or CarPlay, AA_NAVI_MUTE=1); aa-cluster-tbt/navi_mute.so
 *      (inside AppNavi) then drops AppNavi's own cluster frames. Never touched in --dry-run.
 *
 * APPROVED SCOPE (the maintainer; WIDENED the same evening after the on-car recording + MurzzZ layouts).
 * INSTER (2D family only - refused unless ndg_canrx reports CARFAM 2D), via SetCANMicomRecv unless noted:
 *     0x115  nav -> cluster: maneuver type/direction + distance (MurzzZ PLAN s8, same firmware)
 *     0x123  nav -> cluster: approach bar 00 00 00 00 FF FF 00 LL (LL 0..100)
 *     0x1E7  nav -> cluster: destination distance + ETA (byte 6 = 09)
 *     0x49B  ISO-TP via com.lge.car.micom.can.SetCANTPMicomRecv(ay): street (F0 ..) / destination (F4 00 ..) UTF-16LE text
 *     0x227  preconditioning "EV station on route" status/connector, vendor AppNavi 2D layout FF 00 00 SS CC 00 00 00
 *     0x558  preconditioning km/min to the station, vendor AppNavi 2D layout (>= 1 s apart)
 * OTHER CARS (hidden test, no effect on the Inster), via
 *   com.lge.car.micom /Can com.lge.car.micom.can.SetCANMicomRecv(ay)   (wire cmd 0x400, M-CAN)
 *     0x4E8  cluster distance/flag display (WiCAN layout)
 *     0x4CC  cluster icon request, data[0] = 0x02
 * 0x0C7 (Fidel10/WiCAN Ioniq 5 battery conditioning) was REMOVED (decision A): it is a 3DHigh HU message,
 *   the Inster (2D) equivalent is 0x227 + 0x558 (PRECONDITIONING.md). 0x227/0x558 are planned but NOT approved: the hub
 *   shows them as dry-run text only; this binary cannot send them (or 0x0C7) - refused with rc 3 like any other ID.
 * The allowlist and the 0x4CC/0x4E8 payload rules are HARD-CODED below (not configurable, no bypass flag, no env).
 * Nothing else is ever called: no other MICOM method, no other bus, no ISO-TP/UDS, no CAN socket at all.
 *
 * WHY THE NAME: micommanager_userspace only accepts callers whose /proc/<pid>/exe (canonicalised) BASENAME is in
 * its binary_list; "CANService" is listed and nothing in the rootfs ships it (MICOM-WRITE-REFERENCE.md s2.2).
 * The executable must therefore be a real file named CANService (a symlink or a script does not pass).
 *
 * TRANSPORT: a minimal raw D-Bus client (unix socket /var/run/dbus/system_bus_socket, AUTH EXTERNAL as uid 0,
 * Hello, then one method_call per frame, waiting for its reply so our PID is alive while micommanager resolves
 * /proc/<pid>/exe). Static binary: no libdbus, no glibc version coupling.
 * Payload (11 bytes): [ID_hi, ID_lo, 0x08, d0..d7]  (micommanager passes it byte-for-byte to MICOM 0x400).
 *
 * PARKED INTERLOCK (every frame, also re-checked every hold cycle): reads ndg_canrx's receive-only JSON
 *   /tmp/.ndg_can.json + /tmp/.ndg_canall.json, both rewritten every 500 ms. ALL of:
 *   - both files fresh (mtime <= 2000 ms)
 *   - can1 0x4F1 CLU11 CF_Clu_Vanz == 0, frame age <= 2000 ms
 *   - can1 0x386 WHL_SPD11 FL/FR/RL/RR raw == 0, age <= 2000 ms
 *   - can1 0x394 TCS13 StandStill == 1, age <= 2000 ms
 *   - can0 0x56E CF_Clu speed == 0 if it has been seen (on-change frame; absent = accepted, can1 decides)
 *   - parking brake: can1 0x490 EPB11 EPB_STATUS == 2 AND can1 0x394 TCS13 PBRAKE_ACT == 1, both age <= 2000 ms
 *     (gear P is NOT used: 0x200/0x1AD gear codes are unconfirmed on 2D, see CAN-INVENTORY.md)
 *   3D-High (no can1 there): all four can0 0x0A2 wheel speeds < 5 km/h (an on-change frame: its last value stands; never
 *   seen since ndg_canrx started >= 10 s ago with can0 alive = the wheels have not changed = standing); see il3d().
 *   Any failure -> REFUSED (logged with the reason), nothing sent.
 *
 * RATE: >= 40 ms between ANY two frames (also across processes: /tmp/.ndg_cantx.rate, read-modify-written per frame under
 *   the short /tmp/.ndg_cantx.rate.lock); 0x4E8 and 0x4CC each <= 5 Hz (>= 200 ms apart). Display holds re-send at 2..5 Hz.
 *
 * CHANNEL LOCKS (the maintainer: turn-by-turn and preconditioning must run at the same time; one sender per channel;
 *   manual preconditioning OVERRIDES the Maps relay):
 *     NAV  /tmp/.ndg_cantx.lock     0x115 / 0x123 / 0x1E7 / TP 0x49B (and the other-cars 0x4E8/0x4CC hand tests)
 *     PC   /tmp/.ndg_cantx.pc.lock  0x227 / 0x558
 *   hand tests (CAN TX page): BOTH locks (exclusive, as before). nav-follow: NAV while showing guidance, PC while the Maps
 *   relay owns preconditioning. precond-timer: PC only. While a precond-timer runs (/tmp/.ndg_ptimer.pid alive) the relay
 *   stands down WITHOUT a cancel (the timer's own 0x227 replaces its request). When the timer ends (countdown / Stop) and
 *   the relay still wants preconditioning (/tmp/.ndg_cantx.pc_want, refreshed every 500 ms), the timer hands back via
 *   /tmp/.ndg_cantx.pc_handoff instead of cancelling; the relay then owes the cancel and sends its own 0x227 + 0x558.
 *   A handoff nobody takes within 2.5 s is withdrawn and the timer sends the vendor cancel itself.
 *
 * LOG: every frame (and every refusal) -> --log <USB>/logs/<ts>/CANTX_<ts>.log (path chosen by aa-cluster-tbt/_cantx.sh = the plug
 *   session folder) : wall time, ID, bytes, interlock, result.
 *   Acceptance is NOT visible in the D-Bus reply (micommanager answers rejected Set* calls normally); check the car
 *   DLT (app MMUS): "got binary_list and insert - CANService" = accepted, "Dose not listed in binary_list" = rejected.
 *
 * AA -> CLUSTER TURN-BY-TURN WHILE DRIVING (the maintainer late; mode nav-follow, the ONLY mode that may transmit
 *   while moving). The PARKED interlock is replaced, for this mode only, by the FOLLOW interlock - ALL of:
 *     - /tmp/.ndg_settings.conf has the line AA_CLUSTER_TBT=1 (the stick setting; the hub's AA page toggles it)
 *     - /tmp/.ndg_aa_nav.json (written by bin/aa_nav.so inside AppProjection) is complete (seq == end), fresh
 *       (CLOCK_MONOTONIC M <= 3000 ms old; the shim rewrites it every second) and says active=1 (phone guidance running)
 *     - ndg_canrx reports CARFAM 2D (Inster)
 *   Frames: ONLY 0x115 / 0x123 / 0x1E7 + ISO-TP 0x49B (anything else -> rc 3, also inside this mode), the same payload
 *   rules as the hand tests, values ONLY from the phone's record (maneuver -> MurzzZ table via aa_to_man, roundabouts with
 *   the phone's exit angle -> the factory AppNavi roundabout icons 0x60+k / 0xC0+k (AA_TBT_ROUNDABOUT=0 disables), the
 *   distance as Maps itself displays it (0x8005 display_distance), street / destination text UTF-8 -> UTF-16LE capped at
 *   80 B, ETA from the phone). <= 2 Hz per ID (>= 500 ms apart). Like AppNavi (FrameCluster, 260127): evaluated every
 *   500 ms, each frame sent ONLY WHEN IT CHANGES (no keep-alive; AA_TBT_REFRESH_S=N re-sends every N s, test aid). A step
 *   without a cluster arrow (depart / re-route blip, distance not yet known) keeps the last arrow for <= 2.5 s, then the
 *   arrow is cleared; small distance increases (GPS jitter) are shown only after 3 s; near/far switches at 400/450 m.
 *   Any interlock loss (setting off, record
 *   stale/inactive/incomplete, AA disconnect, not 2D) or SIGTERM -> 0x115 CLEAR x2 + bar 0 (exempt, like nav-clear), then
 *   idle (no TX) until the interlock holds again. Holds the exclusive TX lock only while showing guidance.
 *
 * MAPS -> BATTERY PRECONDITIONING WHILE DRIVING (the maintainer night; also inside nav-follow): 0x227 + 0x558 ONLY,
 *   ONLY while ALL hold (the PRECOND interlock): /tmp/.ndg_settings.conf AA_PRECOND=1 (a stop the phone marks as a charging
 *   station, or one the user marked with the AA page button; see pc_match) or 2 (any destination); the AA record is complete, fresh and active with a destination
 *   distance + ETA; CARFAM 2D. Mirrors AppNavi: ONE 0x227 status 2 + connector (AA_PRECOND_CONN, default 3) per
 *   route / destination change, 0x558 km/min every 5.1 s (vendor >= 5001 ms). Interlock lost (setting off at once;
 *   record stale / guidance ended after a 10 s grace) or SIGTERM -> the vendor CANCEL (0x227 0/0 + 0x558 invalid, exempt).
 *
 * BATTERY PRECONDITIONING TIMER (the maintainer: "a Battery Preconditioning mode that sends Ultra in 15 min in 15 km,
 *   counts down that time and scales down the km"; both builds; mode precond-timer). Started by an explicit tap; MAY run while
 *   driving. 0x227 + 0x558 ONLY (anything else -> rc 3), ONLY while the TIMER interlock holds: ndg_canrx data fresh
 *   (can.json + canall.json <= 2000 ms) AND CARFAM 2D (Inster). AppNavi-shaped: ONE 0x227 status 2 + connector, then 0x558
 *   every 5.1 s with km and min counting down linearly to 0 over the chosen time (min = ceil(remaining s / 60); km scaled
 *   from the start km, >= 1 while time remains). A request file (written by the start tap) is re-read every 1 s: a new token
 *   = re-target (new time/km restart the countdown; connector change = ONE new 0x227), never a cancel in between. Countdown
 *   done, STOP (SIGTERM), interlock lost or the 60 min cap -> the vendor CANCEL (0x558 invalid + 0x227 0/0, exempt).
 *
 * Usage: CANService [--dry-run] [--log F] [--status F] [--rate HZ] <mode> ...
 *   send <id> <b0> .. <b7>                 one frame (id in allowlist; 0x4CC/0x4E8 payload must pass the rules)
 *   cluster <value> <tenths> <unit> <flag> [--hold S]   display (default hold 3 s), re-sent at --rate, then CLEAR
 *   countdown <from_s> <unit> <flag>       value counts down 1/s to 0 (re-sent at --rate), then CLEAR
 *   cluster-clear                          0x4E8 neutral frame x2 (flag F, value 0)
 *   stop-all                               cluster-clear (there is nothing else left to stop)
 *   check                                  print the interlock; sends nothing
 *   watch <secs>                           log preconditioning feedback (2D 0x55E/0x57E, 3DH 0x25D/0x2AD, heater W) 1/s; no TX
 *   cluster-params <dir> [--hold S]        like cluster, values taken from the newest-atime file per group in <dir>
 *   precond <st> <conn> <km> <min> <per> <dur_s> [resend_s]   Inster 0x227 once + 0x558 every <per> s, then the vendor CANCEL
 *   precond-params <dir>                   same, values from the hub page's picks; LIVE: picks are re-read every 1 s (km/min ->
 *                                          next 0x558, connector/status -> ONE new 0x227, never a cancel); START again
 *                                          (P_PCUPD token from the 53 tap) re-reads period/duration and restarts the timer
 *   nav-follow [--for S]                   AA turn-by-turn -> cluster (FOLLOW interlock above); until SIGTERM / S seconds
 *   precond-timer <reqfile>                the preconditioning timer above; <reqfile> = one line "<conn 0-3> <min 1-60> <km 1-300> <token>"
 *   nav-follow-probe <id> <b0..b7>         --dry-run ONLY: one frame through the nav-follow policy (host tests)
 * --dry-run: identical checks and pacing, but prints the frames instead of calling D-Bus (no socket is opened,
 *   no lock/rate/status files are touched). Only in --dry-run may NDG_CANJSON / NDG_CANALL / NDG_AANAV / NDG_SETTINGS / NDG_PCUPD
 *   point the interlocks at other files (host tests). Exit: 0 ok, 2 usage, 3 ID not allowed, 4 interlock, 6 busy, 7 D-Bus, 8 payload.
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <stdarg.h>
#include <errno.h>
#include <time.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <poll.h>
#include <dirent.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/un.h>

/* ------------------------------------------------------------------ hard-coded policy (NOT configurable) */
/* Roundabout icons (0x115 byte 0), from the factory AppNavi 260127 FrameCluster::ConvertRGIcoidToClusterID (file 0x36deaf0):
   RG roundabout icons 0x0F..0x16 -> 0x60+k (right-hand traffic, counter-clockwise) / 0xC0+k (left-hand traffic, clockwise),
   k = exit position on a clock face, 0 = straight on (k used: 0 1 3 4 6 8 9 11). The same function returns exactly the
   MurzzZ far codes for ordinary turns (41 straight, 46 left, 43 right, 47/42 slight, 45/44 sharp, 48 U-turn). */
static int rb_type_ok(uint8_t t){
  int b = (t&0xF0)==0x60 || (t&0xF0)==0xC0, k=t&0x0F;
  return b && (k==0||k==1||k==3||k==4||k==6||k==8||k==9||k==11); }
static const uint16_t ALLOWED_IDS[] = { 0x4E8, 0x4CC, 0x115, 0x123, 0x1E7, 0x227, 0x558, 0x507, 0x3CA, 0x63E, 0x642, 0x4DF };
static const uint16_t ALLOWED_TP[] = { 0x49B, 0x4E1, 0x4CF };
#define ALLOWED_TXT "{0x4E8,0x4CC,0x115,0x123,0x1E7,0x227,0x558,0x507,0x3CA,0x63E,0x642,0x4DF; TP 0x49B, TP 0x4E1 + 0x4CF (lanes)}"
#define ID_TP_TEXT 0x49B          /* ISO-TP text (street / destination / TBT list names); only via tx_tp() */
#define ID_TP_LANE1 0x4E1         /* ISO-TP lane strip (AppNavi stTPLaneInfo, 81 B), sent on both IDs; only via tx_tp() */
#define ID_TP_LANE2 0x4CF
#define ID_NAV  0x115
#define ID_BAR  0x123
#define ID_DEST 0x1E7
#define ID_PCST 0x227
#define ID_PCDT 0x558
#define ID_LIST1 0x507            /* TBT list frame 1: item 1-3 distances (AppNavi 2D) */
#define ID_LIST2 0x3CA            /* TBT list frame 2 */
/* 3D-High-only IDs sent as they are (not translated), nav-follow only (Oldcustard 9f50f1c / 3884895 / 2182193) */
#define ID_HUDLIST 0x63E          /* AppNavi's 3D-High TBT list (AA_TBT_HUD_LIST experiment) */
#define ID_PATTERN 0x642          /* junction pattern: "turn exists, no picture" / cleared (AA_TBT_HUD_LIST experiment) */
#define ID_RSTART  0x4DF          /* AppNavi's one-off route-start frame (AA_TBT_4DF experiment) */
static int inster_id(uint16_t id){ return id==ID_NAV||id==ID_BAR||id==ID_DEST||id==ID_PCST||id==ID_PCDT||id==ID_TP_TEXT||id==ID_LIST1||id==ID_LIST2; }
/* 0x115 clear (MurzzZ: type 08, byte 7 = F0) */
static const uint8_t NAV_CLEAR[8] = {0x08,0x00,0x00,0x00,0x00,0x00,0x00,0xF0};
/* AppNavi 260127 on THIS car (hu_can_tx.log): a route that is active but has no turn to show yet (parked at the
   start) is 0x115 DisplayType 02 ... F0 (+ 0x1E7 + destination name); a cancelled route ends with 0x1E7 all-invalid and an
   EMPTY destination name (TP F4 00 00 00). The 02 frame's byte 3 is AppNavi's bearing to the route; we have none -> 00. */
static const uint8_t NAV_NOTURN[8] = {0x02,0x00,0x00,0x00,0x00,0x00,0x00,0xF0};
static const uint8_t DEST_INVALID[8] = {0xFF,0xFF,0xFF,0x00,0xFF,0xFF,0xFF,0x00};
static const uint8_t TP_DEST_EMPTY[4] = {0xF4,0x00,0x00,0x00};
static const uint8_t BAR_IDLE[8] = {0xFF,0xFF,0xFF,0xC0,0xFF,0xFF,0xFF,0x00};   /* AppNavi InitSendData 0x36dc980 */
/* AppNavi mode (AA_TBT_APPNAVI=1, hu_can_tx on this car): 0x123 while guiding = no lane point FF FF FF, byte 3 00, bar in byte 7 */
static const uint8_t BAR_NOLANE[8] = {0xFF,0xFF,0xFF,0x00,0xFF,0xFF,0xFF,0x00};
/* AppNavi's route cancel: 0x115 type 09 with everything else invalid, then the 08 no-route frame */
static const uint8_t NAV_ROUTE_END[8] = {0x09,0xFF,0xFF,0x00,0xFF,0xFF,0xFF,0xFF};
static const uint8_t LIST_EMPTY[8] = {0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF};   /* 0x507 / 0x3CA: no items */
static const uint8_t TP_NAMES_EMPTY[3] = {0xF2,0x00,0x00};
static const uint8_t TP_STREET_EMPTY[3] = {0xF0,0x00,0x00};
/* ---- 3D-High frames from Oldcustard's IONIQ 6 work (fw 260319, AppNavi's own frames captured on that car) */
/* Oldcustard 4c6bbc0: approaching the destination AppNavi sends 0x4CC 70 00 00 00 <metres LE> 00 00 (counting down) and,
   when guidance ends there, the arrival frame 03 ff ff ff ff ff ff f0, its clears and ~3 s later the 08 idle frame. Built
   here in the Inster shape [70 00 00 00 hi lo unit<<4 tenth] that to3g turns into AppNavi's layout. 3D-High only. */
#define NAV_DEST_CODE 0x70
static const uint8_t NAV_ARRIVED[8] = {0x03,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xF0};
#define DEST_ARRIVE_M 300         /* guidance ending within this distance of the destination flag = arrived */
/* Oldcustard 9f50f1c: AppNavi's 3D-High TBT list 0x63E (b0 / b1 = unit of entry 1 / 2: 00 m, T1 = km + T tenths;
   b2-3 = entry 1 little-endian; b4-5 / b6-7 = entries 2 / 3, ff ff = none; all-FF = cleared) */
static const uint8_t HUDLIST_CLEAR[8] = {0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0xFF};
/* Oldcustard 3884895: junction pattern 0x642 (3D-High twin of 0x1E8): "a turn item exists, no junction picture" / cleared */
static const uint8_t PAT_TURN[8]  = {0x00,0x00,0xFF,0xFF,0xFF,0xFF,0x00,0x00};
static const uint8_t PAT_CLEAR[8] = {0xFF,0xFF,0xFF,0xFF,0xFF,0xFF,0x00,0x00};
/* Oldcustard 2182193: 0x4DF, sent by AppNavi once per route 0.7 s after its first TBT card; meaning unknown */
static const uint8_t RSTART[8] = {0x00,0x00,0x08,0x00,0x00,0x00,0x00,0x00};
/* Oldcustard 2182193: the 3D-High TBT card, TP text kind F2 on 0x6E7: clear F2 00 00 00; one card F2 01 <far arrow code>
   00 00 <road UTF-16LE> 00 00 00 00 (the 2D TBT list names on 0x49B end in 3 zero bytes; the 3D-High card in 4) */
static const uint8_t TP_CARD_EMPTY[4] = {0xF2,0x00,0x00,0x00};
/* 3D-High lanes (Oldcustard c4a10c8 / 58d39cb / 4c6bbc0): shown from LANE3_SHOW_M before the turn, the lane point in 0x640
   in metres (10 m steps), icon codes a clockwise compass 1..8, straight+right lane 10 + 12 */
#define LANE3_SHOW_M 1000
/* lane TP (stTPLaneInfo, 81 bytes): F1, lane count, pocket bits, 16 lane state bytes (2 bits per arrow slot), 16 x 3 icon
   bytes, 14 mask bytes. AppNavi clears the strip with F1 and 80 zero bytes. */
#define LANE_TP_N 81
static const uint8_t LANE_CLEAR[LANE_TP_N] = {0xF1};
/* 0x227 vendor cancel (AppNavi inType 5: status 0, connector 0) and 0x558 invalid (7FF km / 3FF min) */
static const uint8_t PC_CANCEL[8]  = {0xFF,0x00,0x00,0x00,0x00,0x00,0x00,0x00};
static const uint8_t PC_DT_INV[8]  = {0xFF,0x00,0x00,0x00,0x00,0xFF,0xFF,0xF8};
#define ID_CLUSTER 0x4E8
#define ID_ICON    0x4CC
static const uint8_t ICON_REQ[8]   = {0x02,0x00,0x00,0x00,0x00,0x00,0x00,0x00};
/* neutral 0x4E8: tenths 0 / unit m, value 0, flag F (none) -- Fidel10/WiCAN layout */
static const uint8_t CLUSTER_CLEAR[8] = {0x00,0x00,0x00,0x00,0x00,0x00,0x0F,0x00};
#define GAP_ANY_MS   40      /* >= 40 ms between any two frames */
#define GAP_DISP_MS  200     /* 0x4E8 / 0x4CC each <= 5 Hz */
#define FRESH_MS     2000    /* interlock data freshness */
#define HOLD_MAX_S   120

static const char *DBUS_SOCK = "/var/run/dbus/system_bus_socket";
static const char *P_CANJSON = "/tmp/.ndg_can.json", *P_CANALL = "/tmp/.ndg_canall.json";
/* (public release): the Inster frames need the car to BE an Inster, not just any 2D-family car (Kona, Niro,
 * Soul ... are 2D-family too, and their meaning of 0x115/0x227/0x558 is unverified). CARCODE comes from ndg_canrx, which
 * takes it from payload.sh (MICOM dmesg "Car Type : AX" or AppHomeScreen -pvv:0x55). Unknown car type = refused. */
static int setting_int(const char *key, int def);
/* AA_TBT_FORCE_CLASSIC=1 (beckershoff e8e5a55, diagnostic, read live): on an opted-in 3D-High car the cluster frames go out
   as the classic IDs 0x115 / 0x123 / 0x1E7, text TP 0x49B and lanes TP 0x4E1 + 0x4CF, untranslated, and nav-follow builds
   the 2D frame set (no 3D-only codes, cards or HUD list). The precond relay and the route state 0x0C7 stay translated. */
static int force_classic(void){ return setting_int("AA_TBT_FORCE_CLASSIC",0)==1; }
/* later (the maintainer): another car with the Inster's message set may TRY the Inster frames when its owner opted in
 * (stick setting TRY_UNTESTED=1, "Try it anyway" in the hub). That is the 2D family and 3D-Low: AppNavi builds the SAME
 * classic messages for canDBGen < 2 (2D, 3DLow) and switches to other IDs only for >= 2 (3DHigh). Logged as untested. */
static int is_ax_json(const char *j){ return j && strstr(j,"\"CARCODE\":\"AX\"") != NULL; }
static int is_classic_json(const char *j){ return j && (strstr(j,"\"CARFAM\":\"2D\"") || strstr(j,"\"CARFAM\":\"3DL\"")); }
static int is_inster_json(const char *j){
  if (!is_classic_json(j)) return 0;
  return (is_ax_json(j) && strstr(j,"\"CARFAM\":\"2D\"")) || setting_int("TRY_UNTESTED",0) == 1; }
/* (the maintainer: "if we can theorize 3d can messages then include ... label them untested, even more untested"):
 * 3D-High cars (Ioniq 5/6, EV6). AppNavi's own >= 2 branch sends the same content under other IDs with swapped byte /
 * nibble order (Ghidra, features/can-tx/3D-HIGH-TX.md). We build the Inster frame as always, check it with the same
 * rules, then translate it (to3g). Needs TWO opt-ins: TRY_UNTESTED=1 and TRY_3D_CAN=1. Owner-tested since on an IONIQ 6
 * (fw 260319: cluster TBT) and an EV6 (fw 260128: route / turns on the cluster, preconditioning). */
static int is_3d_json(const char *j){ return j && strstr(j,"\"CARFAM\":\"3DH\"") && setting_int("TRY_UNTESTED",0) == 1 && setting_int("TRY_3D_CAN",0) == 1; }
static int tx_car_ok(const char *j){ return is_inster_json(j) || is_3d_json(j); }
/* preconditioning alone on a 3D-High car: TRY_UNTESTED=1 is enough (no TRY_3D_CAN). The translated 0x0C7 + 0x4ED are what
   AppNavi sends there, and on an EV6 (ultragain, #4, fw 260128) our precond.start started the 5 kW battery heater and the
   cluster's conditioning icon; Ioniq 5 / 6 not yet seen. Cluster turn-by-turn and the hand tests still need both opt-ins. */
static int is_3dh_car(const char *j){ return j && strstr(j,"\"CARFAM\":\"3DH\"") != NULL; }
static int pc3d_json(const char *j){ return is_3dh_car(j) && !is_inster_json(j) && setting_int("TRY_UNTESTED",0) == 1; }
static const char *carword(const char *j){
  if (is_3d_json(j)) return "3D-High car: translated frames (TRY_UNTESTED=1 + TRY_3D_CAN=1; reverse engineered, owner-tested on an IONIQ 6 and an EV6)";
  if (pc3d_json(j)) return "3D-High car: preconditioning only (TRY_UNTESTED=1; translated 0x0C7 + 0x4ED; heated an EV6's battery, untested on Ioniq 5/6)";
  if (!is_inster_json(j)) return "NOT an Inster or an opted-in car (needs CARFAM 2D + CARCODE AX, or TRY_UNTESTED=1 on 2D/3DL, or both opt-ins on 3DH)";
  return (is_ax_json(j) && strstr(j,"\"CARFAM\":\"2D\"")) ? "Inster (AX, 2D)" : "untested 2D/3DL car (not an Inster; TRY_UNTESTED=1)"; }
/* Inster (classic) frame -> the 3D-High frame AppNavi sends for the same content (canDBGen >= 2 branch). 0 = no translation.
   0x1E7's 3D-High twin (0x4E8) carries the turn direction in byte 3: the last 0x115 direction (g_3d_dir). */
/* distance unit nibble in the classic 0x115 / 0x1E7 shape: 0 m, 1 km (+ tenth); 2 mi (+ tenth) and 4 yd (no tenth) exist only
   on 3D-High clusters (thewillwilson, addioCable, from an IONIQ 5's own nav) and tx() sends them only translated (to3g) */
static int unit_ok(unsigned u, unsigned tenth){ return u==0 || u==1 || u==2 || (u==4 && tenth==0); }
static int unit_imp(unsigned u){ return u==2 || u==4; }
#define SWN(x) ((uint8_t)((((x) >> 4) & 0x0F) | (((x) & 0x0F) << 4)))
static uint8_t g_3d_dir = 0xFF;
static uint16_t to3g(uint16_t id, const uint8_t c[8], uint8_t n[8]){
  memcpy(n,c,8);
  switch (id){
  case 0x115:
    g_3d_dir=c[3];
    if (!memcmp(c,NAV_ARRIVED,8)){ g_3d_dir=0xFF; return 0x4CC; }                                 /* arrival 03, as is (Oldcustard 4c6bbc0) */
    if (c[0]==NAV_DEST_CODE){ n[3]=0; n[4]=c[5]; n[5]=c[4];                                        /* destination flag 70 (Oldcustard 4c6bbc0) */
      if (c[6]>>4){ n[6]=(uint8_t)(0xF0|(c[6]>>4)); n[7]=(uint8_t)(c[7]<<4); } else { n[6]=0; n[7]=0; }   /* km form: inferred, not seen */
      g_3d_dir=0; return 0x4CC; }
    if (c[0]==0x09){ n[6]=(uint8_t)((c[6]>>4)|0xF0); n[7]=(uint8_t)(c[7]<<4); return 0x4CC; }   /* route end */
    if (c[0]==0x02 || c[0]==0x08){ n[7]=0; return 0x4CC; }                                        /* no turn / no route */
    n[4]=c[5]; n[5]=c[4];                                                                         /* distance little-endian */
    if (c[0]!=0x19 && c[0]!=0x0D && !(c[0]>=0x1F && c[0]<=0x21) && c[0]!=0x71 && (c[6]>>4)<=1 && setting_int("AA_TBT_FAR3D",0)==1){   /* metric only */
      /* AA_TBT_FAR3D=1 (beckershoff 18249fe, from the IONIQ 5's own nav on fw 260128): far distance in 100 m steps,
         TYPE 00 00 FF <m/100> 00 F1 <tens of metres << 4>, no direction (550 m = 05 00 F1 50, 4.9 km = 31 00 F1 00). The
         default (0) is the km form F<unit> + tenths that the IONIQ 6 capture (fw 260319) showed, e.g. 1.7 km = 01 00 F1 70. */
      unsigned long m = (c[6]>>4) ? (((unsigned long)c[4]<<8)|c[5])*1000UL + (unsigned long)(c[7]&0x0F)*100UL
                                  : (((unsigned long)c[4]<<8)|c[5]);
      unsigned long h = m/100UL; if (h>255UL) h=255UL;
      n[3]=0xFF; n[4]=(uint8_t)h; n[5]=0; n[6]=0xF1; n[7]=(uint8_t)(((m/10UL)%10UL)<<4); }
    else if (c[6]>>4){ n[6]=(uint8_t)((c[6]>>4)|0xF0); n[7]=(uint8_t)(c[7]<<4); n[3]=0xFF; }          /* km F1 / miles F2 / yards F4 */
    else { n[7]=0;
      if (c[0]==0x19 || c[0]==0x0D || (c[0]>=0x1F && c[0]<=0x21)) n[6]=0;                         /* near metres */
      else if (c[0]==0x71) n[6] = c[3]==0xFF ? 0xF0 : 0;
      else { n[6]=0xF0; n[3]=0xFF; } }                                                            /* far metres */
    g_3d_dir=n[3];
    return 0x4CC;
  case 0x123:
    if (!memcmp(c,BAR_IDLE,8)){ memcpy(n,BAR_NOLANE,8); return 0x640; }
    n[0]=c[1]; n[1]=c[0]; n[2]=SWN(c[2]); n[3]=(uint8_t)((c[3]>>6)|(c[3]<<4)); n[4]=c[5]; n[5]=c[4]; n[6]=0xFF; return 0x640;
  case 0x1E7: n[0]=SWN(c[0]); n[3]=g_3d_dir; n[4]=c[5]; n[5]=c[4]; n[6]=(uint8_t)((((c[6]>>2)&3)<<4)|(c[6]>>4)|(c[6]<<6));
    /* imperial (unit 2 mi / 4 yd in byte 0): byte 6 bits 4-5 = 1 instead of 2 (IONIQ 5 capture, thewillwilson: 60 metric,
       50 imperial with the ETA clock; the remaining-time twin A0 -> 90 is inferred) */
    if (unit_imp(c[0]>>4)) n[6]=(uint8_t)((n[6]&0xCF)|0x10);
    return 0x4E8;
  case 0x227: n[3]=(uint8_t)(c[3]<<5); n[4]=(uint8_t)(c[4]>>5); return 0x0C7;                  /* status<<5, connector in b0-2 */
  case 0x558: { unsigned lo=c[6]&0x1F, x=(((unsigned)c[7]>>3)|(lo<<5))*8;
                n[4]=c[4]; n[5]=(uint8_t)((c[6]>>5)|(c[5]<<3)); n[6]=(uint8_t)((x&0xFF)|(c[5]>>5)); n[7]=(uint8_t)lo; return 0x4ED; }
  case 0x507: n[0]=SWN(c[0]); n[1]=SWN(c[1]); n[2]=c[3]; n[3]=c[2]; n[4]=c[5]; n[5]=c[4]; n[6]=c[7]; n[7]=c[6]; return 0x63E;
  }
  return 0; }
static const char *P_LOCK = "/tmp/.ndg_cantx.lock", *P_RATE = "/tmp/.ndg_cantx.rate";   /* P_LOCK = the NAV channel */
static const char *P_LOCK_PC = "/tmp/.ndg_cantx.pc.lock", *P_LOCK_RATE = "/tmp/.ndg_cantx.rate.lock";
static const char *P_PCWANT = "/tmp/.ndg_cantx.pc_want", *P_PCHAND = "/tmp/.ndg_cantx.pc_handoff";
static const char *P_PTPID = "/tmp/.ndg_ptimer.pid";
static const char *P_RING = "/tmp/.ndg_cantx.ring", *P_HOLDPID = "/tmp/.ndg_cantx.hold.pid";
static const char *p_status = "/tmp/.ndg_cantx.json";
static const char *P_AANAV = "/tmp/.ndg_aa_nav.json", *P_SETTINGS = "/tmp/.ndg_settings.conf", *P_FOLLOWPID = "/tmp/.ndg_cantx.follow.pid";
#define FOLLOW_STALE_MS 3000   /* nav record older than this -> clear */
#define FOLLOW_GAP_MS   500    /* nav-follow: every ID <= 2 Hz */
static int g_follow = 0;       /* 1 = nav-follow policy: FOLLOW / PRECOND interlocks instead of PARKED */
static int g_ptimer = 0;       /* 1 = precond-timer policy: TIMER interlock (fresh data + 2D) instead of PARKED, 0x227/0x558 only */
/* Oldcustard 9fe2273: nav-follow RE-ASSERT right after another app replaced our frame on a 3D-High cluster: per-ID gap
   REACT_GAP_MS and at most REACT_MAX_S per rolling second (<= ~6.7 Hz only while under attack). 2D keeps its per-ID gaps. */
#define REACT_GAP_MS    150
#define REACT_MAX_S     5
static int g_fast = 0;         /* 1 = this send is such a 3D-High re-assert (the rate limiter uses REACT_GAP_MS) */
/* Oldcustard 9fe2273: nav-follow's ROUTE STATE on a 3D-High car (AppNavi's 0x0C7 ff 00 00 20 .. at route start, ff 00 00 00 ..
   = no route) is the 2D 0x227 status 1 / 0 translated by to3g(). g_rs makes that one send use the NAV interlock instead of
   the preconditioning relay's; tx() lets exactly those two wire frames through, 3D-High only. */
static int g_rs = 0;
static int g_rs_on = 0;        /* 1 = our route-state ACTIVE frame is standing (the cancel is owed) */
#define RS_REASSERT_MS 30000   /* re-send the route state every 30 s while guiding (AppNavi: once per route) */
#define PC_PERIOD_MS 5100  /* relay 0x558 cadence (AppNavi >= 5001 ms) */
#define PC_GRACE_MS 10000  /* record stale / guidance off this long -> vendor cancel */
static char g_follow_why[400] = "";

static int dry = 0;
static const char *logpath = NULL;
static double rate_hz = 4.0;
static volatile sig_atomic_t g_stop = 0;
static const char *g_mode = "?";
static char g_state[96] = "idle";
static char g_busname[64] = "";   /* our unique D-Bus name (Hello), shown as the sender in the HU CAN-TX capture */
/* NDG_LOG_RAW=1 (LOG_RAW=1 on the stick): log street / destination / road text and names as they are */
static int log_raw(void){ static int v=-1; if (v<0){ const char *e=getenv("NDG_LOG_RAW"); v = e && !strcmp(e,"1"); } return v; }

/* ------------------------------------------------------------------ time */
static long mono_ms(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec*1000L + t.tv_nsec/1000000; }
static long wall_ms(void){ struct timespec t; clock_gettime(CLOCK_REALTIME,&t); return t.tv_sec*1000L + t.tv_nsec/1000000; }
/* the last payload ANY head-unit app asked MICOM to send for a cluster ID, as noted (listen-only) by payload.sh's HU CAN-TX
 * capture in /tmp/.ndg_hu_<lo byte>: 8 hex bytes, then the sender's unique bus name. 1 = read; *mt = its write time (wall ms).
 * nav-follow uses it to notice AppNavi overwriting our frames and re-send ours. --dry-run reads it only from NDG_HUDIR. */
static const char *hu_dir(void){ const char *d=getenv("NDG_HUDIR"); if (d && *d) return d; return dry ? NULL : "/tmp"; }
static int hu_last(const char *lo, uint8_t b[8], long *mt, char *sender, size_t sn){
  const char *d=hu_dir(); if (!d) return 0;
  char p[200]; snprintf(p,sizeof p,"%s/.ndg_hu_%s",d,lo);
  if (sender && sn) sender[0]=0;
  struct stat st; if (stat(p,&st)) return 0;
  FILE *f=fopen(p,"r"); if (!f) return 0; unsigned v[8]; char snd[64]="";
  int n=fscanf(f,"%x %x %x %x %x %x %x %x %63s",&v[0],&v[1],&v[2],&v[3],&v[4],&v[5],&v[6],&v[7],snd); fclose(f);
  if (n<8) return 0; for (int i=0;i<8;i++){ if (v[i]>0xFF) return 0; b[i]=(uint8_t)v[i]; }
  if (n!=8 && sender && sn && snd[0]==':') snprintf(sender,sn,"%s",snd);
  *mt = (long)st.st_mtim.tv_sec*1000L + st.st_mtim.tv_nsec/1000000; return 1; }
static void sleep_ms(long ms){ if (ms<=0) return; struct timespec r={ms/1000,(ms%1000)*1000000L}; while (nanosleep(&r,&r)<0 && errno==EINTR && !g_stop); }
static long t_start;
static void wall_str(char *b, size_t n){
  long w=wall_ms(); time_t s=w/1000; struct tm tm; localtime_r(&s,&tm);
  size_t k=strftime(b,n,"%Y-%m-%d %H:%M:%S",&tm); snprintf(b+k,n-k,".%03ld",w%1000); }

/* ------------------------------------------------------------------ log + status ring */
static void sanitize(char *s){ for (;*s;s++) if (*s=='"'||*s=='\\'||(unsigned char)*s<0x20) *s=' '; }
static void ring_add(const char *line){
  if (dry) return;
  static char buf[40][400]; int n=0; FILE *f=fopen(P_RING,"r");   /* 400 B lines: the hub shows a tapped line in full */
  if (f){ while (n<40 && fgets(buf[n],sizeof buf[n],f)){ buf[n][strcspn(buf[n],"\n")]=0; n++; } fclose(f); }
  int keep = n>=14 ? 13 : n; FILE *o=fopen(P_RING,"w"); if (!o) return;
  for (int i=n-keep;i<n;i++) fprintf(o,"%s\n",buf[i]);
  char l[400]; snprintf(l,sizeof l,"%s",line); sanitize(l); fprintf(o,"%s\n",l); fclose(o); }
static char g_fsum[200]="", g_fstate[16]="";     /* nav-follow: one human line + state (showing|noturn|idle|busy) */
static void write_status(const char *il){
  if (dry || !p_status) return;
  char tmp[300]; snprintf(tmp,sizeof tmp,"%s.tmp",p_status); FILE *o=fopen(tmp,"w"); if (!o) return;
  char st[96]; snprintf(st,sizeof st,"%s",g_state); sanitize(st);
  char ilc[400]; snprintf(ilc,sizeof ilc,"%s",il?il:""); sanitize(ilc);
  char lp[300]; snprintf(lp,sizeof lp,"%s",logpath?logpath:""); sanitize(lp);
  char fs[200]; snprintf(fs,sizeof fs,"%s",g_fsum); sanitize(fs);
  fprintf(o,"{\"T\":%ld,\"mode\":\"%s\",\"state\":\"%s\",\"pid\":%d,\"il\":\"%s\",\"log\":\"%s\",\"fstate\":\"%s\",\"follow\":\"%s\",\"last\":[",
          wall_ms()/1000,g_mode,st,(int)getpid(),ilc,lp,g_fstate,fs);
  FILE *f=fopen(P_RING,"r"); int first=1; char l[420];
  if (f){ while (fgets(l,sizeof l,f)){ l[strcspn(l,"\n")]=0; sanitize(l); fprintf(o,"%s\"%s\"",first?"":",",l); first=0; } fclose(f); }
  fprintf(o,"]}\n"); fclose(o); rename(tmp,p_status); }
static void logf_(const char *fmt, ...){
  char msg[1200], ts[40]; va_list ap; va_start(ap,fmt); vsnprintf(msg,sizeof msg,fmt,ap); va_end(ap);
  wall_str(ts,sizeof ts);
  if (dry) printf("[t+%5ldms] %s\n", mono_ms()-t_start, msg); else printf("%s %s\n",ts,msg);
  fflush(stdout);
  if (logpath){ FILE *f=fopen(logpath,"a"); if (f){ fprintf(f,"%s pid=%d %s%s\n",ts,(int)getpid(),dry?"[DRY-RUN] ":"",msg); fclose(f); } }
  char sh[400]; snprintf(sh,sizeof sh,"%.8s %s",ts+11,msg); ring_add(sh); }

/* ------------------------------------------------------------------ policy checks */
static int id_allowed(long id){ for (size_t i=0;i<sizeof ALLOWED_IDS/sizeof ALLOWED_IDS[0];i++) if (id==ALLOWED_IDS[i]) return 1; return 0; }
/* 1 = this classic frame carries an imperial unit (only a 3D-High cluster knows it) */
static int frame_imp(uint16_t id, const uint8_t d[8]){
  if (id==ID_NAV) return d[0]!=0x03 && unit_imp(d[6]>>4);
  if (id==ID_DEST) return memcmp(d,DEST_INVALID,8) && unit_imp(d[0]>>4);
  return 0; }
/* 0x507 / 0x3CA list frame (all FF handled by the caller) */
static int list_ok(uint16_t id, const uint8_t d[8]){
  unsigned u1=d[0]>>4, t1=d[0]&0x0F, i1=((unsigned)d[2]<<8)|d[3], i2=((unsigned)d[4]<<8)|d[5], i3=((unsigned)d[6]<<8)|d[7];
  unsigned hi=d[1]>>4, lo=d[1]&0x0F;
  if (u1>1 || t1>9 || (t1 && !(u1&1)) || i1>(u1==0?9999u:999u)) return 0;
  if (i2==0xFFFF){ return hi==0x0F && lo==0x0F && i3==0xFFFF; }   /* no item 2: no item 3 either */
  if (i2>9999 || hi>9) return 0;
  if (id==ID_LIST2){ if (lo>1 || (hi && !(lo&1)) || (lo && i2>999)) return 0; return i3==0xFFFF || i3<=9999; }
  /* 0x507: lo = tenth of item 3 (F = no item 3) */
  if (i3==0xFFFF) return lo==0x0F;
  return i3<=9999 && lo<=9; }
static int payload_ok(uint16_t id, const uint8_t d[8], const char **why){
  if (id==ID_RSTART){ if (!memcmp(d,RSTART,8)) return 1; *why="0x4DF payload must be 00 00 08 00 00 00 00 00 (AppNavi route start)"; return 0; }
  if (id==ID_PATTERN){ if (!memcmp(d,PAT_TURN,8) || !memcmp(d,PAT_CLEAR,8)) return 1;
    *why="0x642 payload must be 00 00 FF FF FF FF 00 00 (turn, no picture) or FF FF FF FF FF FF 00 00 (cleared)"; return 0; }
  if (id==ID_HUDLIST){         /* only the shape nav-follow builds (one entry: u 00|FF dd dd ff ff ff ff, u = 00 m or T1 km) or all-FF */
    if (!memcmp(d,HUDLIST_CLEAR,8)) return 1;
    unsigned hu=d[0]&0x0F, ht=d[0]>>4;   /* unit nibble: 0 m, 1 km / 2 mi (+ T tenths, whole <= 99), 4 yd (no tenths) */
    int bad = (hu==0 && ht) || (hu==4 && ht) || ((hu==1||hu==2) && (ht>9 || d[3] || d[2]>99)) || !(hu==0||hu==1||hu==2||hu==4);
    if ((d[1] && d[1]!=0xFF) || d[4]!=0xFF || d[5]!=0xFF || d[6]!=0xFF || d[7]!=0xFF || bad){
      *why="0x63E payload must be 00 00|FF mm mm FF FF FF FF (metres; FF = destination), T1|T2 00 kk 00 FF FF FF FF (km|mi, T tenths), 04 00|FF yy yy FF FF FF FF (yards) or all FF"; return 0; }
    return 1; }
  if (id==ID_ICON){ if (!memcmp(d,ICON_REQ,8)) return 1; *why="0x4CC payload must be 02 00 00 00 00 00 00 00"; return 0; }
  if (id==ID_CLUSTER){
    if ((d[0]&0x0F) > 4){ *why="0x4E8 unit nibble must be 0..4"; return 0; }
    if (d[1]||d[2]||d[3]||d[7]){ *why="0x4E8 bytes 1,2,3,7 must be 0 (WiCAN layout)"; return 0; }
    uint8_t f=d[6]; if (!(f<=4 || f==0x0F)){ *why="0x4E8 flag must be 0..4 or F"; return 0; }
    return 1; }
  if (id==ID_NAV){
    if (!memcmp(d,NAV_CLEAR,8) || !memcmp(d,NAV_NOTURN,8) || !memcmp(d,NAV_ROUTE_END,8) || !memcmp(d,NAV_ARRIVED,8)) return 1;
    if (d[0]==NAV_DEST_CODE){    /* 3D-High destination flag (tx() refuses it on other cars) */
      if (d[1]||d[2]||d[3]||(d[6]&0x0F)||(d[6]>>4)>1||d[7]>9){   /* metric only (its metre form has no unit field) */ *why="0x115 destination flag 70 must be 70 00 00 00 hi lo unit<<4 tenth"; return 0; }
      return 1; }
    /* MurzzZ near/far codes, the AppNavi near roundabout codes 20 (anticlockwise) / 21 (clockwise), arrival 71 */
    static const uint8_t T[]={0x0D,0x1F,0x19,0x20,0x21,0x41,0x42,0x43,0x44,0x45,0x46,0x47,0x48,0x49,0xAD,0xAE,0x71}; int ok=0;   /* 49 = right U-turn far, 3D-High only (tx) */
    for (size_t i=0;i<sizeof T;i++) if (d[0]==T[i]) ok=1;
    int rb = rb_type_ok(d[0]) || d[0]==0x20 || d[0]==0x21;
    if (!ok && !rb){ *why="0x115 maneuver type not in the MurzzZ table / the AppNavi roundabout icons / arrival 71"; return 0; }
    if (d[0]==0x71 && d[3]!=0x00 && d[3]!=0xFF){ *why="0x115 arrival 71: direction 00 (near) or FF (far)"; return 0; }
    if (d[1]||d[2]){ *why="0x115 bytes 1,2 must be 0"; return 0; }
    if (!(d[3]==0x00||d[3]==0x06||d[3]==0x0C||d[3]==0x12||d[3]==0x1E||d[3]==0x24||d[3]==0x2A||d[3]==0xFF||(rb && d[3]==0x18))){ *why="0x115 direction not in table"; return 0; }
    if (((d[6]&0x0F)!=0 && (d[6]&0x0F)!=0x0F) || !unit_ok(d[6]>>4,d[7]&0x0F)){ *why="0x115 byte 6 = unit<<4 (0 m / 1 km; 3D-High: 2 mi / 4 yd, tenth 0) | 0 or F"; return 0; }
    if (((d[7]>>4)>9 && (d[7]>>4)!=0x0F) || (d[7]&0x0F)>9){ *why="0x115 byte 7 = bar level<<4 (0..9 or F) | tenth 0..9"; return 0; }
    return 1; }
  if (id==ID_BAR){
    /* 0x123 = vendor HU_CLU_PE_07 (CLUSTER-MESSAGES.md): bytes 0-2 = Remained_Distance to the LANE-guidance point (big-endian
       distance + [tenth<<4|unit]), FF FF FF = no lane point (else the cluster shows a stray "0 m" box), bar in byte 7;
       idle = AppNavi's InitSendData frame */
    if (!memcmp(d,BAR_IDLE,8)) return 1;
    if (d[0]!=0xFF || d[1]!=0xFF){
      unsigned u=d[2]&0x0F, t=d[2]>>4, m=((unsigned)d[0]<<8)|d[1];
      if (u>1 || t>9 || (t && !(u&1)) || m>(u==0?9999u:999u) || d[3] || d[4]!=0xFF || d[5]!=0xFF || d[6]!=0xFF || d[7]>100){
        *why="0x123 lane frame must be dist_hi dist_lo [tenth<<4|unit] 00 FF FF FF LL (AppNavi, metres <= 9999 / km <= 999.9)"; return 0; }
      return 1; }
    if (d[2]!=0xFF||d[3]||d[4]!=0xFF||d[5]!=0xFF||(d[6]!=0x00&&d[6]!=0xFF)||d[7]>100){ *why="0x123 must be FF FF FF 00 FF FF FF|00 LL (LL 0..100) or the idle FF FF FF C0 FF FF FF 00"; return 0; }
    return 1; }
  if (id==ID_DEST){
    if (!memcmp(d,DEST_INVALID,8)) return 1;                 /* AppNavi's end-of-route frame */
    /* byte 6: 09 = ETA clock (HH:MM, MurzzZ), 0A = remaining time (H:MM to go; what AppNavi sends on THIS car);
       byte 3: AppNavi repeats the 0x115 direction (00 / FF / 7.5 deg steps) */
    int dir = d[3]==0x00||d[3]==0x06||d[3]==0x0C||d[3]==0x12||d[3]==0x18||d[3]==0x1E||d[3]==0x24||d[3]==0x2A||d[3]==0xFF;
    if (!unit_ok(d[0]>>4,d[0]&0x0F) || (d[0]&0x0F)>9 || !(d[6]==0x09||d[6]==0x0A) || d[1]>(d[6]==0x09?23:99) || d[2]>59 || !dir || d[7]){ *why="0x1E7 must be [unit<<4|tenth] HH MM DIR dist_hi dist_lo 09|0A 00 (unit 0 m / 1 km; 3D-High: 2 mi / 4 yd)"; return 0; }
    return 1; }
  if (id==ID_LIST1 || id==ID_LIST2){
    /* AppNavi 2D TBT list: 0x507 = [unit1<<4|tenth1] [tenth2<<4|tenth3] int1 int2 int3 (BE), 0x3CA = [unit1<<4|tenth1]
       [tenth2<<4|unit2] ..; a missing item = F nibbles / FFFF; all FF = no list */
    if (!memcmp(d,LIST_EMPTY,8)) return 1;
    if (list_ok(id,d)) return 1;
    *why="0x507/0x3CA must be [unit<<4|tenth] [tenth2<<4|tenth3 (0x507) / unit2 (0x3CA)] int1 BE int2 BE int3 BE: m <= 9999 without a tenth, km <= 999.9, a missing item F/FFFF, item 3 only with item 2 (or all FF)"; return 0; }
  if (id==ID_PCST){
    int st=d[3], cn=d[4]>>5;
    if (d[0]!=0xFF||d[1]||d[2]||d[5]||d[6]||d[7]||(d[4]&0x1F)){ *why="0x227 must be the AppNavi layout FF 00 00 SS CC 00 00 00"; return 0; }
    if (!(st<=2||st==7) || (cn>3 && cn!=7) || (st==7)!=(cn==7) || (st<2 && cn)){ *why="0x227 status 0/1/2 (+connector 0..3 only with status 2) or 7/7"; return 0; }
    if (st==2 && cn==1){ *why="0x227 connector 1 (AC) refused: the car treats it like a cancel (on-car)"; return 0; }
    return 1; }
  if (id==ID_PCDT){
    if (d[0]!=0xFF||d[1]||d[2]||d[3]||d[4]||(d[7]&7)){ *why="0x558 must be FF 00 00 00 00 D>>3 .. (AppNavi layout)"; return 0; }
    return 1; }
  *why="ID not allowed"; return 0; }
/* a 0x115 FAR code (MurzzZ 41..48 / AD / AE, the AppNavi roundabout icons, arrival 71): the TBT list item icons */
static int far_icon_ok(uint8_t c){ return (c>=0x41 && c<=0x48) || c==0xAD || c==0xAE || rb_type_ok(c) || c==0x71; }
static int card_code_ok(uint8_t c){ return far_icon_ok(c) || c==0x49 || c==NAV_DEST_CODE; }
/* the lane TP (stTPLaneInfo) as we build it: 1 = ok, *why = the reason otherwise */
static int lane_tp_ok(const uint8_t *p, const char **why){
  if (p[1]>8 || p[2]){ *why="lane TP: lane count 0..8, byte 2 (pocket bits) 0"; return 0; }
  for (int i=0;i<16;i++){
    uint8_t st=p[3+i]; const uint8_t *ic=p+0x13+3*i;
    if (i<p[1]){
      if (st&0xC0){ *why="lane TP: only 3 arrow slots per lane"; return 0; }
      int arrows=0;
      for (int k=0;k<3;k++){ int s2=(st>>(2*k))&3;
        if (s2==2){ *why="lane TP: state 2 is never sent (not seen on 2D; we send 1 recommended / 3 allowed)"; return 0; }
        if (s2==0 && ic[k]){ *why="lane TP: an icon in an unused slot"; return 0; }
        if (s2){ if (ic[k]<1 || ic[k]>0x39 || ic[k]==0x2E){ *why="lane TP: icon not in AppNavi's lane image catalogue (01..39)"; return 0; } arrows++; } }
      if (!arrows){ *why="lane TP: a lane without an arrow"; return 0; } }
    else if (st || ic[0] || ic[1] || ic[2]){ *why="lane TP: data beyond the lane count"; return 0; } }
  for (int i=0x43;i<LANE_TP_N;i++) if (p[i]){ *why="lane TP: over/underpass/bus/skip/hi-pass masks must be 0 (the phone gives none)"; return 0; }
  return 1; }
/* ISO-TP checks: 0x49B text F0 + UTF-16LE + 00 00 (street), F4 00 + UTF-16LE + 00 00 (destination), <= 80 bytes, or the TBT list
   names F2 <n> <3 icons> + UTF-16LE + 00 00 00; the empty F0 00 00 / F2 00 00; 0x4E1 / 0x4CF = the 81-byte lane TP */
static int tp_ok(uint16_t id, const uint8_t *p, int n, const char **why){
  if (id==ID_TP_LANE1 || id==ID_TP_LANE2){
    if (n!=LANE_TP_N || p[0]!=0xF1){ *why="lane TP must be 81 bytes starting F1 (AppNavi stTPLaneInfo)"; return 0; }
    return lane_tp_ok(p,why); }
  if (n==3){ if (!memcmp(p,TP_STREET_EMPTY,3) || !memcmp(p,TP_NAMES_EMPTY,3)) return 1; *why="0x49B text length 4..80"; return 0; }
  if (n==4 && !memcmp(p,TP_CARD_EMPTY,4)) return 1;          /* 3D-High card clear (tx_tp: 3D-High only) */
  if (n>=9 && p[0]==0xF2 && (n&1)){                            /* 3D-High card F2 01 code 00 00 <UTF-16LE> 00 00 00 00 (Oldcustard 2182193) */
    if (n>80 || p[1]!=1 || !card_code_ok(p[2]) || p[3] || p[4] || p[n-1] || p[n-2] || p[n-3] || p[n-4]){ *why="F2 card must be F2 00 00 00 or F2 01 <far arrow code> 00 00 <name> 00 00 00 00"; return 0; }
    for (int i=5;i<n-4;i+=2) if (!p[i] && !p[i+1]){ *why="F2 card: NUL inside the name"; return 0; }
    return 1; }
  if (n>7 && p[0]==0xF2){
    int c=p[1], ok = n<=80 && c>=1 && c<=3 && !(n&1) && !p[n-1] && !p[n-2] && !p[n-3];
    for (int i=0;ok && i<3;i++){ uint8_t ic=p[2+i];
      if (i<c) ok = far_icon_ok(ic) || (i>0 && (ic==0x6D || ic==0x72));
      else ok = !ic; }
    if (!ok){ *why="0x49B F2 must be F2 <n 1..3> <n x 0x115 far icon (items 2/3 also stop 72 / charger 6D), rest 00> + UTF-16LE + 00 00 00, <= 80 B"; return 0; }
    return 1; }
  if (n<4 || n>80){ *why="0x49B text length 4..80"; return 0; }
  int hdr = p[0]==0xF0 ? 1 : (p[0]==0xF4 && p[1]==0x00 ? 2 : 0);
  if (!hdr){ *why="0x49B must start F0 (street) or F4 00 (destination)"; return 0; }
  if ((n-(hdr==1?1:0))%2 || p[n-1] || p[n-2]){ *why="0x49B: UTF-16LE + 00 00 terminator"; return 0; }
  return 1; }

/* ------------------------------------------------------------------ ndg_canrx JSON (receive-only data) */
static char *slurp(const char *p, long *age_ms){
  struct stat st; if (stat(p,&st)<0) return NULL;
  struct timespec now; clock_gettime(CLOCK_REALTIME,&now);
  *age_ms = (now.tv_sec - st.st_mtim.tv_sec)*1000L + (now.tv_nsec - st.st_mtim.tv_nsec)/1000000L;
  FILE *f=fopen(p,"r"); if (!f) return NULL;
  size_t cap=1<<20; char *b=malloc(cap+1); if (!b){ fclose(f); return NULL; }
  size_t n=fread(b,1,cap,f); fclose(f); b[n]=0; return b; }
/* "KEY":number  (exact key match) */
static int jnum(const char *j, const char *key, double *v){
  char pat[64]; snprintf(pat,sizeof pat,"\"%s\":",key); const char *p=j;
  while ((p=strstr(p,pat))){ if (p==j || p[-1]=='{' || p[-1]==','){ char *e; double x=strtod(p+strlen(pat),&e); if (e!=p+strlen(pat)){ *v=x; return 1; } } p++; }
  return 0; }
static int jok(const char *j, const char *key){ char k[64]; snprintf(k,sizeof k,"%s_OK",key); double v; return jnum(j,k,&v) && v==1; }
typedef struct { int ok; long age; uint8_t d[8]; int len; } frame_t;
/* canall row: [bus,"ID",dlc,count,rate,age_ms,"HEX",...] ; effective age = row age + file age */
static frame_t row(const char *all, long fileage, int bus, int id){
  frame_t f; memset(&f,0,sizeof f); char pat[32]; snprintf(pat,sizeof pat,"[%d,\"%03X\",",bus,id);
  const char *p=all?strstr(all,pat):NULL; if (!p) return f;
  int dlc; long cnt, age; double rate; char hex[40];
  if (sscanf(p+strlen(pat),"%d,%ld,%lf,%ld,\"%32[0-9A-Fa-f]\"",&dlc,&cnt,&rate,&age,hex)!=5) return f;
  int n=(int)strlen(hex)/2; if (n>8) n=8;
  for (int i=0;i<n;i++){ unsigned b; sscanf(hex+2*i,"%2x",&b); f.d[i]=(uint8_t)b; }
  f.len=n; f.age=age+(fileage>0?fileage:0); f.ok=1; return f; }

typedef struct {
  int ok; char why[700]; int fam2d; int inster; int car3d; int pc3d; int fresh;
  double soc; int soc_ok; double amb; int amb_ok; double heatw; int heat_ok;
} il_t;

/* 3D-High PARKED check (the owner, 2026-12-19: all four wheels under 5 km/h is enough). None of the Inster's can1 frames
   exist there (E-GMP head units see can0 only), and no brake bit was found on can0 (cheesedasher's 240710 drive).
   can0 0x0A2 = the four wheel speeds, x0.03125 km/h, ON CHANGE: ~20 Hz while the wheels turn, one all-zero frame when the
   car stops, then nothing. So its LAST value stands however old it is, and if it has not been seen since ndg_canrx
   started (>= 10 s ago) while can0 is alive, the wheels have not changed: the car has been standing since then. */
static int bus_alive(const char *all, long fileage, int bus){   /* any row of that bus with age <= FRESH_MS */
  char pat[16]; snprintf(pat,sizeof pat,"[%d,\"",bus); const char *p=all;
  while (p && (p=strstr(p,pat))){ int dlc; long cnt, age; double rate; const char *q=strchr(p+strlen(pat),'"');
    if (q && sscanf(q+1,",%d,%ld,%lf,%ld",&dlc,&cnt,&rate,&age)==4 && age+(fileage>0?fileage:0)<=FRESH_MS) return 1;
    p+=strlen(pat); }
  return 0; }
static void il3d(il_t *r, const char *j, const char *a, long aa, char *w, size_t n){
#define ADD3(...) do{ size_t _l=strlen(w); snprintf(w+_l,n-_l,__VA_ARGS__); }while(0)
  frame_t wh=row(a,aa,0,0x0A2), g=row(a,aa,0,0x036); double up=-1; int bad=0;
  if (wh.ok && wh.len>=8){ double s[4]; for (int i=0;i<4;i++) s[i]=(wh.d[2*i] | ((unsigned)(wh.d[2*i+1]&0x3F)<<8))*0.03125;
    ADD3("; 0x0A2 wheels %.1f/%.1f/%.1f/%.1f km/h (%ld ms old)", s[0],s[1],s[2],s[3], wh.age);
    for (int i=0;i<4;i++) if (s[i]>=5.0) bad=1;
    if (bad) ADD3(" (one >= 5)"); }
  else if (!jnum(j,"UP_MS",&up) || up<10000){ ADD3("; 0x0A2 wheel speeds not seen yet (ndg_canrx up %.0f s, need 10)", up/1000); bad=1; }
  else if (!bus_alive(a,aa,0)){ ADD3("; 0x0A2 not seen and can0 silent (no frame in %d ms)", FRESH_MS); bad=1; }
  else ADD3("; 0x0A2 unchanged since ndg_canrx started %.0f s ago (standing)", up/1000);
  if (g.ok && g.len>=5){ int v=g.d[4]; ADD3("; gear %s", v==0?"P":v==5?"D":v==6?"N":v==7?"R":"?"); }
  else ADD3("; gear n/a");
  double v;
  if (jok(j,"SOC") && jnum(j,"SOC",&v)){ r->soc=v; r->soc_ok=1; }
  if (jok(j,"AMB") && jnum(j,"AMB",&v)){ r->amb=v; r->amb_ok=1; }
  if (jok(j,"HEATW") && jnum(j,"HEATW",&v)){ r->heatw=v; r->heat_ok=1; }
  r->ok=!bad;
#undef ADD3
}
static void interlock(il_t *r){
  memset(r,0,sizeof *r);
  const char *pj=P_CANJSON, *pa=P_CANALL;
  if (dry){ if (getenv("NDG_CANJSON")) pj=getenv("NDG_CANJSON"); if (getenv("NDG_CANALL")) pa=getenv("NDG_CANALL"); }
  long aj=-1, aa=-1; char *j=slurp(pj,&aj), *a=slurp(pa,&aa);
  char *w=r->why; size_t n=sizeof r->why; int bad=0;
  if (j){ r->fam2d = strstr(j,"\"CARFAM\":\"2D\"")!=NULL; r->inster = is_inster_json(j); r->car3d = !r->inster && is_3d_json(j);
          r->pc3d = !r->inster && pc3d_json(j); }   /* identity: read even if the file is stale (it does not change) */
#define ADD(...) do{ size_t _l=strlen(w); snprintf(w+_l,n-_l,__VA_ARGS__); }while(0)
  if (j && r->inster && !(is_ax_json(j) && r->fam2d)) ADD("UNTESTED 2D/3DL car, not an Inster (TRY_UNTESTED=1); ");
  if (r->car3d) ADD("3D-High translation (TRY_UNTESTED=1 + TRY_3D_CAN=1; reverse engineered, owner-tested on an IONIQ 6 and an EV6); ");
  else if (r->pc3d) ADD("3D-High preconditioning only (TRY_UNTESTED=1; heated an EV6's battery, untested on Ioniq 5/6); ");
  if (!j || !a){ ADD("NO-DATA: %s missing (is ndg_canrx running?)", !j?pj:pa); free(j); free(a); return; }
  if (aj>FRESH_MS || aa>FRESH_MS){ ADD("STALE: can.json %ldms canall.json %ldms (>%d)", aj, aa, FRESH_MS); free(j); free(a); return; }
  ADD("files %ld/%ldms", aj, aa); r->fresh=1;
  if (r->car3d || r->pc3d){ il3d(r,j,a,aa,w,n); free(j); free(a); return; }
  frame_t clu=row(a,aa,1,0x4F1), whl=row(a,aa,1,0x386), tcs=row(a,aa,1,0x394), epb=row(a,aa,1,0x490), g56e=row(a,aa,0,0x56E);
  if (!clu.ok || clu.age>FRESH_MS){ ADD("; CLU11 0x4F1 %s", clu.ok?"stale":"missing"); bad=1; }
  else { unsigned v=clu.d[1] | ((unsigned)(clu.d[2]&1)<<8); ADD("; Vanz %u", v); if (v){ bad=1; ADD("!=0"); } }
  if (!whl.ok || whl.age>FRESH_MS){ ADD("; WHL_SPD11 0x386 %s", whl.ok?"stale":"missing"); bad=1; }
  else { unsigned s[4]; for (int i=0;i<4;i++) s[i]=whl.d[2*i] | ((unsigned)(whl.d[2*i+1]&0x3F)<<8);
         ADD("; whl %u/%u/%u/%u", s[0],s[1],s[2],s[3]); if (s[0]||s[1]||s[2]||s[3]){ bad=1; ADD("!=0"); } }
  /* parking brake (on-car: TCS13 StandStill dropped to 0 after a few s parked with EPB applied, wheels 0 -> a nav
     test was cut off). Now: wheels 0 AND Vanz 0 (above) AND (EPB applied OR (StandStill AND PBRAKE_ACT)). */
  int brk_tcs=0, brk_epb=0;
  if (!tcs.ok || tcs.age>FRESH_MS) ADD("; TCS13 0x394 %s", tcs.ok?"stale":"missing");
  else { int ss=(tcs.d[5]>>7)&1, pb=(tcs.d[6]>>5)&1; ADD("; standstill %d pbrake %d", ss, pb); brk_tcs = ss && pb; }
  if (!epb.ok || epb.age>FRESH_MS) ADD("; EPB11 0x490 %s", epb.ok?"stale":"missing");
  else { int st=(epb.d[2]>>3)&7; ADD("; EPB %d", st); brk_epb = st==2; }
  if (!brk_tcs && !brk_epb){ bad=1; ADD("(parking brake not confirmed: need EPB=2 or standstill+pbrake)"); }
  if (g56e.ok){ unsigned v=((unsigned)(g56e.d[5]&1)<<8) + g56e.d[6]; ADD("; 0x56E spd %u", v); if (v){ bad=1; ADD("!=0"); } }
  else ADD("; 0x56E not seen");
  ADD("; gear P n/a");
  double v;
  if (jok(j,"SOC") && jnum(j,"SOC",&v)){ r->soc=v; r->soc_ok=1; }
  if (jok(j,"AMB") && jnum(j,"AMB",&v)){ r->amb=v; r->amb_ok=1; }
  if (jok(j,"HEATW") && jnum(j,"HEATW",&v)){ r->heatw=v; r->heat_ok=1; }
  r->ok=!bad;
  free(j); free(a);
#undef ADD
}

/* ------------------------------------------------------------------ minimal raw D-Bus client */
static int dfd=-1; static uint32_t dserial=1;
typedef struct { uint8_t *b; size_t n, cap; } buf_t;
static void bput(buf_t *b, const void *p, size_t n){ if (b->n+n>b->cap){ b->cap=(b->n+n)*2+64; b->b=realloc(b->b,b->cap); } memcpy(b->b+b->n,p,n); b->n+=n; }
static void bpad(buf_t *b, size_t a){ static const uint8_t z[8]={0}; while (b->n%a) bput(b,z,1); }
static void bu32(buf_t *b, uint32_t v){ bpad(b,4); bput(b,&v,4); }
static void bstr(buf_t *b, const char *s){ bu32(b,(uint32_t)strlen(s)); bput(b,s,strlen(s)+1); }
static void bsig(buf_t *b, const char *s){ uint8_t l=(uint8_t)strlen(s); bput(b,&l,1); bput(b,s,l+1); }
static void hfield(buf_t *h, uint8_t code, const char *sig, const char *val){ bpad(h,8); bput(h,&code,1); bsig(h,sig);
  if (sig[0]=='g') bsig(h,val); else bstr(h,val); }
static int wr_all(const void *p, size_t n){ const uint8_t *c=p; while (n){ ssize_t k=write(dfd,c,n); if (k<0){ if (errno==EINTR) continue; return -1; } c+=k; n-=(size_t)k; } return 0; }
static int rd_all(void *p, size_t n, int tmo){ uint8_t *c=p; while (n){ struct pollfd pf={dfd,POLLIN,0}; int r=poll(&pf,1,tmo); if (r<=0) return -1;
  ssize_t k=read(dfd,c,n); if (k<=0){ if (k<0&&errno==EINTR) continue; return -1; } c+=k; n-=(size_t)k; } return 0; }
static uint32_t send_call(const char *dest, const char *path, const char *iface, const char *member, const uint8_t *ay, size_t ayn){
  buf_t body={0}, h={0}, m={0};
  if (ay){ bu32(&body,(uint32_t)ayn); bput(&body,ay,ayn); }
  hfield(&h,1,"o",path); hfield(&h,2,"s",iface); hfield(&h,3,"s",member); hfield(&h,6,"s",dest);
  if (ay) hfield(&h,8,"g","ay");
  uint32_t serial=dserial++; uint8_t fix[4]={'l',1,0,1}; bput(&m,fix,4);
  uint32_t bl=(uint32_t)body.n; bput(&m,&bl,4); bput(&m,&serial,4);
  uint32_t hl=(uint32_t)h.n; bput(&m,&hl,4); bput(&m,h.b,h.n); bpad(&m,8); if (body.n) bput(&m,body.b,body.n);
  int r=wr_all(m.b,m.n); free(body.b); free(h.b); free(m.b); return r<0?0:serial; }
static char *g_reply_str = NULL; static size_t g_reply_cap = 0;
/* wait for the reply to <serial>: 0 = method_return, 1 = error (name in err), -1 = timeout/IO */
static int wait_reply(uint32_t serial, char *err, size_t en, int tmo){
  long until=mono_ms()+tmo;
  for (;;){
    long left=until-mono_ms(); if (left<=0) return -1;
    uint8_t fx[16]; if (rd_all(fx,16,(int)left)<0) return -1;
    if (fx[0]!='l') return -1;
    uint32_t bl, hl; memcpy(&bl,fx+4,4); memcpy(&hl,fx+12,4);
    size_t rest=hl + ((8-((16+hl)%8))%8) + bl; if (rest>(1u<<20)) return -1;
    uint8_t *x=malloc(rest+1); if (!x || rd_all(x,rest,(int)left)<0){ free(x); return -1; }
    uint32_t rs=0; char en_[128]=""; size_t o=0;
    while (o<hl){ o=(o+7)&~(size_t)7; if (o>=hl) break; uint8_t code=x[o++]; uint8_t sl=x[o++]; char sig=(char)x[o]; o+=sl+1;
      if (sig=='u'){ o=(o+3)&~(size_t)3; uint32_t v; memcpy(&v,x+o,4); o+=4; if (code==5) rs=v; }
      else if (sig=='s'||sig=='o'){ o=(o+3)&~(size_t)3; uint32_t l; memcpy(&l,x+o,4); o+=4; if (code==4){ snprintf(en_,sizeof en_,"%.*s",(int)(l<127?l:127),(char*)x+o); } o+=l+1; }
      else if (sig=='g'){ uint8_t l=x[o]; o+=1+l+1; }
      else break; }
    if (fx[1]==2 && rs==serial && g_reply_str && g_reply_cap && bl>4){   /* the reply's first string (Hello: our unique name) */
      size_t bo=rest-bl; uint32_t sl; memcpy(&sl,x+bo,4); if (bo+4+sl<=rest && sl<g_reply_cap){ memcpy(g_reply_str,x+bo+4,sl); g_reply_str[sl]=0; } }
    free(x);
    if ((fx[1]==2||fx[1]==3) && rs==serial){ if (fx[1]==3){ snprintf(err,en,"%s",en_[0]?en_:"error"); return 1; } return 0; }
  }
}
static int dbus_open(char *err, size_t en){
  if (getenv("NDG_DBUS_SOCK")) DBUS_SOCK=getenv("NDG_DBUS_SOCK");   /* host mock-bus test only; can only REDIRECT the call */
  dfd=socket(AF_UNIX,SOCK_STREAM,0); if (dfd<0){ snprintf(err,en,"socket: %s",strerror(errno)); return -1; }
  struct sockaddr_un a; memset(&a,0,sizeof a); a.sun_family=AF_UNIX; snprintf(a.sun_path,sizeof a.sun_path,"%s",DBUS_SOCK);
  socklen_t al=sizeof a;
  /* : the standard DBUS_SYSTEM_BUS_ADDRESS, unix:path= or unix:abstract= (the dev VM's system bus is abstract).
   * Unset on the car -> the fixed path above. It only chooses WHICH system bus; the call itself is unchanged. */
  { const char *e=getenv("DBUS_SYSTEM_BUS_ADDRESS"); if (e && !getenv("NDG_DBUS_SOCK")){
      const char *v; char tmp[100];
      if ((v=strstr(e,"unix:path="))){ snprintf(tmp,sizeof tmp,"%s",v+10); tmp[strcspn(tmp,",;")]=0; snprintf(a.sun_path,sizeof a.sun_path,"%s",tmp); }
      else if ((v=strstr(e,"unix:abstract="))){ snprintf(tmp,sizeof tmp,"%s",v+14); tmp[strcspn(tmp,",;")]=0;
        memset(a.sun_path,0,sizeof a.sun_path); memcpy(a.sun_path+1,tmp,strlen(tmp)); al=(socklen_t)(offsetof(struct sockaddr_un,sun_path)+1+strlen(tmp)); } } }
  if (connect(dfd,(struct sockaddr*)&a,al)<0){ snprintf(err,en,"connect %s: %s",a.sun_path[0]?a.sun_path:"(abstract)",strerror(errno)); close(dfd); dfd=-1; return -1; }
  char uid[16], hex[40]="", line[256]; snprintf(uid,sizeof uid,"%u",(unsigned)getuid());
  for (char *p=uid;*p;p++) snprintf(hex+strlen(hex),sizeof hex-strlen(hex),"%02x",(unsigned char)*p);
  char auth[96]; int n=snprintf(auth,sizeof auth,"AUTH EXTERNAL %s\r\n",hex);
  if (wr_all("\0",1)<0 || wr_all(auth,(size_t)n)<0){ snprintf(err,en,"auth write"); return -1; }
  size_t k=0; while (k<sizeof line-1){ if (rd_all(line+k,1,2000)<0) break; if (line[k++]=='\n') break; } line[k]=0;
  if (strncmp(line,"OK ",3)){ snprintf(err,en,"auth rejected: %.60s",line); return -1; }
  if (wr_all("BEGIN\r\n",7)<0){ snprintf(err,en,"begin"); return -1; }
  uint32_t s=send_call("org.freedesktop.DBus","/org/freedesktop/DBus","org.freedesktop.DBus","Hello",NULL,0);
  g_reply_str=g_busname; g_reply_cap=sizeof g_busname;
  if (!s || wait_reply(s,err,en,2000)!=0){ g_reply_str=NULL; g_reply_cap=0; if (!err[0]) snprintf(err,en,"Hello failed"); return -1; }
  g_reply_str=NULL; g_reply_cap=0;
  /* tell payload.sh's HU CAN-TX capture which sender is us (it skips our own frames): /tmp/.ndg_cantx_bus/<unique name> = pid */
  if (!dry && g_busname[0]){ const char *c=g_busname; while (*c=='.' || (*c>='0' && *c<=':')) c++;
    if (!*c){ char bp[128]; mkdir("/tmp/.ndg_cantx_bus",0755); snprintf(bp,sizeof bp,"/tmp/.ndg_cantx_bus/%s",g_busname);
      FILE *f=fopen(bp,"w"); if (f){ fprintf(f,"%d\n",(int)getpid()); fclose(f); } } }
  return 0; }

/* ------------------------------------------------------------------ rate limiter + lock */
static long last_any=-100000, last_disp[2]={-100000,-100000};   /* [0]=0x4E8 [1]=0x4CC */
static long last_id[10]={-100000,-100000,-100000,-100000,-100000,-100000,-100000,-100000,-100000,-100000};   /* 115 123 1E7 227 558 49B 507 3CA 4E1 4CF */
static int  idx_of(uint16_t id){ switch (id){ case ID_NAV: return 0; case ID_BAR: return 1; case ID_DEST: return 2; case ID_PCST: return 3; case ID_PCDT: return 4;
  case ID_TP_TEXT: return 5; case ID_LIST1: return 6; case ID_LIST2: return 7; case ID_TP_LANE1: return 8; case ID_TP_LANE2: return 9; } return -1; }
static long gap_of(uint16_t id){ long g;
  if (id==ID_PCDT) g=1000; else if (id==ID_PCST||id==ID_TP_TEXT||id==ID_TP_LANE1||id==ID_TP_LANE2) g=500; else g = g_follow ? FOLLOW_GAP_MS : 200;
  return (g_follow && g_fast && g<=FOLLOW_GAP_MS) ? REACT_GAP_MS : g; }
/* 1 = <id> may go now without waiting for its per-ID gap (the between-cycle re-assert never blocks on a gap) */
static int gap_ready(uint16_t id){ int k=idx_of(id); return k<0 || mono_ms() > last_id[k]+gap_of(id); }
/* Oldcustard 9fe2273: reactive re-assert budget; stamps a slot when it grants, so the caller must then send */
static long g_rb_t[REACT_MAX_S]; static int g_rb_n=0;
static int react_ok(void){ long now=mono_ms(); int i,j=0;
  for (i=0;i<g_rb_n;i++) if (now-g_rb_t[i] < 1000) g_rb_t[j++]=g_rb_t[i];
  g_rb_n=j; if (g_rb_n>=REACT_MAX_S) return 0; g_rb_t[g_rb_n++]=now; return 1; }
static int g_react_n=0; static long g_react_ms=0;   /* re-asserts between cycles: count, total D-Bus cost */
static int lockfd=-1, pclockfd=-1, ratefd=-1;   /* lockfd = NAV channel, pclockfd = PC channel, ratefd = per-frame rate lock */
/* cross-process state = the newest of ours and the file's (two senders may run at once on different channels) */
static void rate_load(void){ if (dry) return; FILE *f=fopen(P_RATE,"r"); if (!f) return;
  long a,b,c; if (fscanf(f,"%ld %ld %ld",&a,&b,&c)==3){ if (a>last_any) last_any=a; if (b>last_disp[0]) last_disp[0]=b; if (c>last_disp[1]) last_disp[1]=c; } fclose(f); }
static void rate_save(void){ if (dry) return; FILE *f=fopen(P_RATE,"w"); if (!f) return; fprintf(f,"%ld %ld %ld\n",last_any,last_disp[0],last_disp[1]); fclose(f); }
static void rate_unlock(void){ if (ratefd>=0){ flock(ratefd,LOCK_UN); close(ratefd); ratefd=-1; } }
static void gap_sleep(long until){ if (g_follow){ long left; while ((left=until-mono_ms())>0){ struct timespec r={left/1000,(left%1000)*1000000L}; nanosleep(&r,NULL); } return; }   /* a signal never shortens a nav-follow gap */
  sleep_ms(until-mono_ms()); }
/* 1) the per-ID gap (in-process, no lock held); 2) under the rate lock: re-read the shared state, wait the global 40 ms /
   display gaps. The caller stamps last_any and calls rate_commit() (save + unlock) BEFORE the D-Bus call. */
static void rate_wait(uint16_t id){
  int k=idx_of(id); if (k>=0) gap_sleep(last_id[k]+gap_of(id)+1);   /* +1: ms truncation must never shave a gap below its limit */
  if (!dry){ ratefd=open(P_LOCK_RATE,O_RDWR|O_CREAT,0600); if (ratefd>=0) flock(ratefd,LOCK_EX); }
  rate_load();
  long need=last_any+GAP_ANY_MS;
  if (id==ID_CLUSTER && last_disp[0]+GAP_DISP_MS>need) need=last_disp[0]+GAP_DISP_MS;
  if (id==ID_ICON && last_disp[1]+GAP_DISP_MS>need) need=last_disp[1]+GAP_DISP_MS;
  gap_sleep(need+1); }
static void rate_commit(void){ rate_save(); rate_unlock(); }
static int lock_take_fd(int *fd, const char *path, int tries){
  if (dry) return 0;
  if (*fd<0) *fd=open(path,O_RDWR|O_CREAT,0600); if (*fd<0) return -1;
  for (int i=0;i<tries;i++){ if (flock(*fd,LOCK_EX|LOCK_NB)==0) return 0; if (i+1<tries) sleep_ms(100); }
  return -1; }
static void lock_drop_fd(int *fd){ if (!dry && *fd>=0){ flock(*fd,LOCK_UN); close(*fd); *fd=-1; } }
/* hand tests (CAN TX page): BOTH channels, ~3 s of retries, exclusive as before */
static int take_lock(void){
  if (lock_take_fd(&lockfd,P_LOCK,30)<0) return -1;
  if (lock_take_fd(&pclockfd,P_LOCK_PC,30)<0){ lock_drop_fd(&lockfd); return -1; }
  return 0; }

/* ------------------------------------------------------------------ nav-follow interlock (AA record + setting + 2D) */
typedef struct { int ok_rec; int active; int mv; long dist, dest_m, eta_s, age; int eta_hh, eta_mm; char road[100], dest_name[100];
                 int side, angle, disp_unit; long disp_e3; int ndest; long next_m; char dests[220], wps[220], dchg[170], dest_kind[16];
                 char lanes[90];        /* the phone's lane set for this step, e.g. "2*|1|1+3" (AA shape digits, * = recommended) */
                 int src;               /* 1 = Android Auto record, 2 = CarPlay record */
                 int mv2, angle2, mv3, angle3; long d2_m, d3_m;   /* CarPlay only: the 2nd / 3rd maneuver (TBT list items 2/3) */
               } aanav_t;
/* "KEY":"string" with \" \\ \uXXXX unescaped to UTF-8 */
static int jstr(const char *j, const char *key, char *out, size_t cap){
  char pat[64]; snprintf(pat,sizeof pat,"\"%s\":\"",key); const char *p=j; out[0]=0;
  while ((p=strstr(p,pat))){ if (p==j || p[-1]=='{' || p[-1]==',') break; p++; }
  if (!p) return 0;
  p+=strlen(pat); size_t o=0;
  while (*p && *p!='"'){
    unsigned c=(unsigned char)*p++; int esc=0;
    if (c=='\\'){ if (*p=='u'){ unsigned u; if (sscanf(p+1,"%4x",&u)!=1) return 0; p+=5; c=u; esc=1; } else c=(unsigned char)*p++; }
    char b[4]; int n=0;
    if (c<0x80 || !esc) b[n++]=(char)c;            /* raw UTF-8 bytes are copied as they are */
    else if (c<0x800){ b[n++]=(char)(0xC0|c>>6); b[n++]=(char)(0x80|(c&0x3F)); }
    else { b[n++]=(char)(0xE0|c>>12); b[n++]=(char)(0x80|((c>>6)&0x3F)); b[n++]=(char)(0x80|(c&0x3F)); }
    if (o+n>=cap) break;
    memcpy(out+o,b,n); o+=n; }
  out[o]=0; return *p=='"'; }
static int setting_on(void){
  const char *ps=P_SETTINGS; if (dry && getenv("NDG_SETTINGS")) ps=getenv("NDG_SETTINGS");
  FILE *f=fopen(ps,"r"); if (!f) return 0;
  char l[128]; int on=0;
  while (fgets(l,sizeof l,f)) if (!strncmp(l,"AA_CLUSTER_TBT=",15)) on = (l[15]=='1' && (l[16]=='\n'||l[16]==0||l[16]==' '||l[16]=='\r'));
  fclose(f); return on; }
/* KEY=<digits> from the settings file; def when absent / malformed */
static int setting_int(const char *key, int def){
  const char *ps=P_SETTINGS; if (dry && getenv("NDG_SETTINGS")) ps=getenv("NDG_SETTINGS");
  FILE *f=fopen(ps,"r"); if (!f) return def;
  char l[128]; size_t kl=strlen(key); int v=def;
  while (fgets(l,sizeof l,f)) if (!strncmp(l,key,kl) && l[kl]=='=' && l[kl+1]>='0' && l[kl+1]<='9'){
    char *e; long x=strtol(l+kl+1,&e,10); if ((*e=='\n'||*e==0||*e==' '||*e=='\r'||*e=='#') && x>=0 && x<100000) v=(int)x; }
  fclose(f); return v; }
static void aanav_read(aanav_t *n);
/* ---- Maps -> preconditioning: which destination is a charger (the maintainer: no keyword / whitelist matching).
   ONLY two sources: (1) the phone's own charging-station field (0x8006 destination field 2, AA-CHARGER-SIGNALS.md: rated
   power -> connector: < 50 kW = AC, NOT armed (the car treats connector 1 like a cancel), 50-149 kW = 2, >= 150 kW = 3);
   (2) a destination the user marked with the AA page button "This destination is a charger" (tap 87 writes the phone's exact
   destination name to /tmp/.ndg_chargers.ram and <stick>/ndg-chargers.conf). Matched by the WHOLE name (case-insensitive,
   trimmed), never by a substring or keyword. Every AA destination/waypoint is checked in route order; the first hit wins. */
typedef struct { int hit, conn, ac_only, idx; char rule[120], name[100]; } pc_match_t;
static char g_stick[300]="";                     /* stick root, from --log (<stick>/NET_x/CANTX_x.log) */
static const char *pc_path(const char *env, const char *file, char *b, size_t n){
  if (dry && getenv(env)) return getenv(env);
  if (!g_stick[0]) return NULL; snprintf(b,n,"%s/%s",g_stick,file); return b; }
static void pc_trimlow(const char *in, char *o, size_t n){
  size_t k=0; while (*in==' '||*in=='\t') in++;
  for (; *in && *in!='\r' && *in!='\n' && k+1<n; in++) o[k++] = (char)((*in>='A'&&*in<='Z') ? *in+32 : *in);
  while (k && (o[k-1]==' '||o[k-1]=='\t')) k--; o[k]=0; }
static void pc_match(const char *name, pc_match_t *m){
  memset(m,0,sizeof *m); m->idx=-1; snprintf(m->name,sizeof m->name,"%s",name);
  if (!name[0]) return;
  char lo[160]; pc_trimlow(name,lo,sizeof lo); if (!lo[0]) return;
  char pb[340]; const char *lists[2]={ dry && getenv("NDG_CHARGERS_RAM") ? getenv("NDG_CHARGERS_RAM") : "/tmp/.ndg_chargers.ram",
                                        pc_path("NDG_CHARGERS","ndg-chargers.conf",pb,sizeof pb) };
  for (int L=0;L<2;L++){ if (!lists[L]) continue; FILE *f=fopen(lists[L],"r"); if (!f) continue; char l[160]; int n=0;
    while (n++<200 && fgets(l,sizeof l,f)){ char e[160]; pc_trimlow(l,e,sizeof e);
      if (e[0] && e[0]!='#' && !strcmp(lo,e)){ m->hit=1; m->conn=0; snprintf(m->rule,sizeof m->rule,"marked by you as a charger (this-is-a-charger button)"); fclose(f); return; } }
    fclose(f); } }
/* the relay target: first charger among the destinations (mode 1) or the final destination (mode 2) */
typedef struct { int ok; char name[100]; long m, s, kw; int hh, mm, conn, ac_only, idx, n; char rule[120]; } pc_tgt_t;   /* kw: the phone's rated charger power, -1 unknown */
static void pc_target(const aanav_t *n, int mode, pc_tgt_t *t){
  memset(t,0,sizeof *t); t->m=t->s=t->kw=-1; t->hh=t->mm=-1; t->idx=-1;
  char items[8][100]; int ni=0;
  if (n->dests[0]){ const char *p=n->dests; while (*p && ni<8){ const char *q=strstr(p," | "); size_t l=q?(size_t)(q-p):strlen(p);
      if (l>=sizeof items[0]) l=sizeof items[0]-1; memcpy(items[ni],p,l); items[ni][l]=0; ni++; if (!q) break; p=q+3; } }
  if (!ni && n->dest_name[0]){ snprintf(items[0],sizeof items[0],"%s",n->dest_name); ni=1; }
  t->n=ni;
  int pick=-1; pc_match_t pm; memset(&pm,0,sizeof pm);
  /* AA 1.6+: the phone MARKS chargers (destination field 2 = charging station, rated power): the first marked stop wins */
  long ckw[8]; int anyc=0; for (int i=0;i<8;i++) ckw[i]=-1;
  { const char *p=n->dchg; for (int i=0;i<8 && *p;i++){ long kw; if (*p!='-' && sscanf(p,"%ld/",&kw)==1){ ckw[i]=kw; anyc=1; }
      const char *q=strchr(p,'|'); if (!q) break; p=q+1; } }
  /* under 50 kW is never warmed for, in either mode (the maintainer): mode 2 only when the phone gave no power or >= 50 kW */
  if (mode==2){ pick = ni ? ni-1 : -1; snprintf(t->rule,sizeof t->rule,"any destination (AA_PRECOND=2)");
    if (pick>=0 && pick<8 && ckw[pick]>=0){ t->kw=ckw[pick]; t->ac_only = ckw[pick]<50; if (!t->ac_only) t->conn = ckw[pick]>=150 ? 3 : 2;
      snprintf(t->rule,sizeof t->rule,"any destination (AA_PRECOND=2), the phone's charging-station field (%ld kW)",ckw[pick]); } }
  else if (anyc){ for (int i=0;i<ni && i<8;i++) if (ckw[i]>=0){ pick=i; t->kw=ckw[i];
      t->conn = ckw[i]>=150 ? 3 : ckw[i]>=50 ? 2 : 0; t->ac_only = ckw[i]<50;
      snprintf(t->rule,sizeof t->rule,"the phone's charging-station field (%ld kW)",ckw[i]); break; } }
  if (mode!=2 && pick<0) for (int i=0;i<ni;i++){ pc_match(items[i],&pm); if (pm.hit){ pick=i; snprintf(t->rule,sizeof t->rule,"%s",pm.rule); t->ac_only=0; t->conn=0; break; } }
  if (pick<0 && mode==2 && !ni){ pick=0; }                     /* no names at all: the final destination's numbers */
  if (pick<0) return;
  t->idx=pick; snprintf(t->name,sizeof t->name,"%s",pick<ni?items[pick]:n->dest_name);
  /* its distance/time: the matching wps item "m/eta/s" (route order), else the final destination / next stop numbers */
  char wl[220]; snprintf(wl,sizeof wl,"%s",n->wps); int wi=0; char *sv=NULL; int got=0;
  for (char *w=strtok_r(wl,";",&sv); w; w=strtok_r(NULL,";",&sv), wi++){
    long wm=-1, ws=-1; char we[16]=""; if (sscanf(w,"%ld/%15[^/]/%ld",&wm,we,&ws)<1) continue;
    /* 0x8007 entry i pairs with 0x8006 destination i (route order; it often carries only the next one) */
    if (wi == pick){ t->m=wm; t->s=ws; int h,mi; if (sscanf(we,"%d:%d",&h,&mi)==2){ t->hh=h; t->mm=mi; } got=1; break; } }
  if (!got){ int fin = !strcmp(n->dest_kind,"next stop") ? 0 : 1;   /* what the record's dest_* numbers belong to */
             if (ni<=1 || (fin && pick==ni-1) || (!fin && pick==0)){ t->m=n->dest_m; t->s=n->eta_s; t->hh=n->eta_hh; t->mm=n->eta_mm; }
             else if (pick==0 && n->next_m>=0){ t->m=n->next_m; } }
  t->ok = t->m>=0 && (t->s>=0 || t->hh>=0); }
/* names / road text in the log: "(text hidden, N chars)" unless NDG_LOG_RAW=1 (b: >= 40 bytes) */
static const char *hide_name(const char *s, char *b){
  if (log_raw() || !s || !*s) return s ? s : "";
  int n=0; for (const unsigned char *p=(const unsigned char*)s;*p;p++) n += (*p&0xC0)!=0x80;
  snprintf(b,40,"(text hidden, %d chars)",n); return b; }
/* the PRECOND interlock (0x227/0x558 while driving): 1 = TX allowed; why = human text either way */
static int pc_follow_ok(aanav_t *n, char *why, size_t wn){
  int mode=setting_int("AA_PRECOND",0); aanav_read(n);
  long aj=-1; const char *pj=P_CANJSON; if (dry && getenv("NDG_CANJSON")) pj=getenv("NDG_CANJSON");
  char *j=slurp(pj,&aj); int fam2d = tx_car_ok(j) || pc3d_json(j); char cw[200]; snprintf(cw,sizeof cw,"%s",carword(j)); free(j);
  int fresh = n->ok_rec && n->age>=-1000 && n->age<=FOLLOW_STALE_MS;
  pc_tgt_t t; pc_target(n,mode,&t);
  int dest = n->dest_m>=0 && (n->eta_s>=0 || n->eta_hh>=0);
  char tg[260], hb[40];
  if (t.idx<0) snprintf(tg,sizeof tg,"%s%.60s%s",n->dest_name[0]?"'":"",n->dest_name[0]?hide_name(n->dest_name,hb):"(no name)",n->dest_name[0]?(t.n>1?"' (no charger among the stops)":"' (not a charger)"):"");
  else snprintf(tg,sizeof tg,"'%.60s' (charger by %s%s%s)",hide_name(t.name,hb),t.rule,t.n>1?", stop ":"",t.n>1?(t.idx==0?"1":t.idx==t.n-1?"last":"n"):"");
  if (t.ac_only) snprintf(tg+strlen(tg),sizeof tg-strlen(tg)," AC-only charger (%ld kW, under 50 kW): not armed",t.kw);
  snprintf(why,wn,"setting AA_PRECOND=%d; nav record %s; guidance %s; destination %s %s; car %s",
           mode, !n->ok_rec?"MISSING/INCOMPLETE":fresh?"fresh":"STALE", n->active?"ACTIVE":"inactive",
           dest?"known":"UNKNOWN", tg, cw);
  return (mode==1||mode==2) && t.idx>=0 && t.ok && !t.ac_only && fresh && n->active && fam2d; }
/* a nav record (src 1 = AA: bin/aa_nav.so in AppProjection; src 2 = CarPlay: iap2bt's route guidance) */
static void nav_read_file(const char *pn, int src, aanav_t *n){
  memset(n,0,sizeof *n); n->src=src; n->mv=-1; n->dist=n->dest_m=n->eta_s=-1; n->eta_hh=n->eta_mm=-1; n->age=-1; n->angle=-1; n->disp_unit=-1; n->disp_e3=-1;
  n->mv2=n->mv3=-1; n->angle2=n->angle3=-1; n->d2_m=n->d3_m=-1;
  long fa; char *j=slurp(pn,&fa); if (!j) return;
  double seq=-1, end=-2, M=-1, v;
  if (jnum(j,"seq",&seq) && jnum(j,"end",&end) && seq==end && jnum(j,"M",&M)){
    n->ok_rec=1; n->age=mono_ms()-(long)M;
    if (jnum(j,"active",&v)) n->active=v==1;
    if (jnum(j,"mv",&v)) n->mv=(int)v;
    if (jnum(j,"distance_m",&v)) n->dist=(long)v;
    if (jnum(j,"dest_m",&v)) n->dest_m=(long)v;
    if (jnum(j,"eta_s",&v)) n->eta_s=(long)v;
    char e[16]; int hh,mm;
    if (jstr(j,"eta_hhmm",e,sizeof e) && sscanf(e,"%d:%d",&hh,&mm)==2 && (unsigned)hh<=23 && (unsigned)mm<=59){ n->eta_hh=hh; n->eta_mm=mm; }
    if (jnum(j,"angle",&v) && v>=0 && v<=360) n->angle=(int)v;
    if (jnum(j,"disp_e3",&v) && v>=0 && v<=2e9) n->disp_e3=(long)v;
    if (jnum(j,"disp_unit",&v) && v>=1 && v<=7) n->disp_unit=(int)v;
    { char sd[8]; if (jstr(j,"turn_side",sd,sizeof sd)) n->side = sd[0]=='L'?1 : sd[0]=='R'?2 : 0; }
    if (jnum(j,"ndest",&v) && v>=0 && v<100) n->ndest=(int)v;
    n->next_m=-1; if (jnum(j,"next_m",&v) && v>=0) n->next_m=(long)v;
    if (!jstr(j,"dests",n->dests,sizeof n->dests)) n->dests[0]=0;
    if (!jstr(j,"wps",n->wps,sizeof n->wps)) n->wps[0]=0;
    if (!jstr(j,"dchg",n->dchg,sizeof n->dchg)) n->dchg[0]=0;
    if (!jstr(j,"dest_kind",n->dest_kind,sizeof n->dest_kind)) n->dest_kind[0]=0;
    if (!jstr(j,"road",n->road,sizeof n->road)) n->road[0]=0;
    if (!jstr(j,"lanes",n->lanes,sizeof n->lanes)) n->lanes[0]=0;
    if (!jstr(j,"dest_name",n->dest_name,sizeof n->dest_name)) n->dest_name[0]=0;
    if (src==2){
      if (jnum(j,"mv2",&v) && jnum(j,"d2_m",&v) && v>=0 && v<1e7){ n->d2_m=(long)v; jnum(j,"mv2",&v); n->mv2=(int)v;
        if (jnum(j,"angle2",&v) && v>=0 && v<=360) n->angle2=(int)v; }
      if (n->d2_m>=0 && jnum(j,"mv3",&v) && jnum(j,"d3_m",&v) && v>=0 && v<1e7){ n->d3_m=(long)v; jnum(j,"mv3",&v); n->mv3=(int)v;
        if (jnum(j,"angle3",&v) && v>=0 && v<=360) n->angle3=(int)v; } } }
  free(j); }
static void aanav_read(aanav_t *n){ nav_read_file(dry && getenv("NDG_AANAV") ? getenv("NDG_AANAV") : P_AANAV, 1, n); }
static void cpnav_read(aanav_t *n){ nav_read_file(!dry ? "/tmp/.ndg_cp_nav.json" : getenv("NDG_CPNAV") ? getenv("NDG_CPNAV") : "/nonexistent/.ndg_cp_nav.json", 2, n); }
/* AA_NAV_FOCUS (android-auto): the car's own navigation guides (/tmp/.ndg_navfocus.json car_owns_cluster=1, writer alive) */
static int navfocus_car_owns(void){
  const char *p = dry && getenv("NDG_NAVFOCUS") ? getenv("NDG_NAVFOCUS") : "/tmp/.ndg_navfocus.json";
  long a; char *j=slurp(p,&a); if (!j) return 0;
  double own=0, pid=0; int ok = jnum(j,"car_owns_cluster",&own) && own==1 && jnum(j,"pid",&pid) && pid>1; free(j);
  if (!ok) return 0;
  if (dry && getenv("NDG_NAVFOCUS")) return 1;
  char pp[32]; snprintf(pp,sizeof pp,"/proc/%d",(int)pid); return access(pp,F_OK)==0; }
/* CarPlay turn-by-turn (UNTESTED): CP_CLUSTER_TBT=1 + TRY_UNTESTED=1 */
static int cp_enabled(void){ return setting_int("CP_CLUSTER_TBT",0)==1 && setting_int("TRY_UNTESTED",0)==1; }
static int g_cur_src = 0;     /* the guidance source shown: 0 none, 1 Android Auto, 2 CarPlay (kept while both guide) */
static int g_both = 0;        /* both phones guide at once (logged on change) */
static int g_carnav = 0;      /* the car's own navigation guides (AA_NAV_FOCUS): nav-follow yields, the relay pauses */
static int rec_fresh(const aanav_t *n){ return n->ok_rec && n->age>=-1000 && n->age<=FOLLOW_STALE_MS; }
/* the FOLLOW interlock: 1 = TX allowed; why = human text either way. Source: Android Auto, or CarPlay (UNTESTED,
   CP_CLUSTER_TBT=1 + TRY_UNTESTED=1); both guiding -> keep the one shown, else the newer record. */
static int follow_ok(aanav_t *n, char *why, size_t wn){
  int st=setting_on(), cpe=cp_enabled(), cps=setting_int("CP_CLUSTER_TBT",0);
  aanav_t aa, cp; aanav_read(&aa); cpnav_read(&cp);
  long aj=-1; const char *pj=P_CANJSON; if (dry && getenv("NDG_CANJSON")) pj=getenv("NDG_CANJSON");
  char *j=slurp(pj,&aj); int carok = tx_car_ok(j); char cw[200]; snprintf(cw,sizeof cw,"%s",carword(j)); free(j);
  int aa_live = st && rec_fresh(&aa) && aa.active, cp_live = cpe && rec_fresh(&cp) && cp.active;
  int src=1, both=0;
  if (aa_live && cp_live){ both=1; src = g_cur_src ? g_cur_src : (aa.age<=cp.age ? 1 : 2); }
  else if (aa_live) src=1;
  else if (cp_live) src=2;
  else if (cps==1 && (!st || (cp.ok_rec && cp.active))) src=2;   /* report the CarPlay side when that is what the user set up */
  *n = src==2 ? cp : aa;
  int fresh = rec_fresh(n);
  const char *rs = !n->ok_rec?"MISSING/INCOMPLETE":fresh?"fresh":"STALE", *gs = n->active?"ACTIVE":"inactive";
  if (src==1) snprintf(why,wn,"setting AA_CLUSTER_TBT=%d; nav record %s; guidance %s; car %s",st,rs,gs,cw);
  else snprintf(why,wn,"source CarPlay (UNTESTED feature: CP_CLUSTER_TBT=%d, TRY_UNTESTED=%d); nav record %s; guidance %s; car %s",cps,setting_int("TRY_UNTESTED",0),rs,gs,cw);
  if (n->ok_rec){ size_t l=strlen(why); snprintf(why+l,wn-l," (record age %ld ms)",n->age); }
  if (both){ size_t l=strlen(why); snprintf(why+l,wn-l,"; Android Auto AND CarPlay guide: showing %s (%s)",src==2?"CarPlay":"Android Auto",g_cur_src?"the one already shown":"the newer record"); }
  if (g_both!=both){ g_both=both; if (g_follow) logf_("nav-follow: %s",both?strstr(why,"Android Auto AND CarPlay"):"only one phone guides again"); }
  g_carnav = navfocus_car_owns();
  if (g_carnav){ size_t l=strlen(why); snprintf(why+l,wn-l,"; the car's own navigation is guiding (AA_NAV_FOCUS): it owns the cluster"); }
  if (src==1 ? !st : !cpe) return 0;
  return fresh && carok && n->active && !g_carnav; }

/* ------------------------------------------------------------------ the one TX path */
static char il_last[700]="";
/* our own recent plain frames (id, bytes, wall ms): payload.sh's HU CAN-TX capture sees our frames too; a capture that
   matches one of these is our own echo, not another app overwriting ours */
typedef struct { uint16_t id; uint8_t d[8]; long wall; } selfrec_t;
static selfrec_t g_self[64]; static unsigned g_selfn = 0;
static void self_add(uint16_t id, const uint8_t d[8]){ selfrec_t *r=&g_self[g_selfn++ % 64]; r->id=id; memcpy(r->d,d,8); r->wall=wall_ms(); }
static int self_find(uint16_t id, const uint8_t d[8], long now, long win, long *t){
  for (int i=0;i<64;i++){ selfrec_t *r=&g_self[i]; if (r->id==id && r->wall && !memcmp(r->d,d,8) && now-r->wall<=win){ if (t) *t=r->wall; return 1; } }
  return 0; }
static int is_self(uint16_t id, const uint8_t d[8], const char *sender){
  if (sender && sender[0] && g_busname[0] && !strcmp(sender,g_busname)) return 1;
  return self_find(id,d,wall_ms(),300000,NULL); }
/* TP payload as hex for the log; the text part is hidden unless NDG_LOG_RAW=1 (lanes are not text) */
static void tp_hex(const uint8_t *p, int n, char *o, int is_lane){
  o[0]=0; size_t cap=0x11B; for (int i=0;i<n && i<LANE_TP_N;i++) snprintf(o+3*i,cap-3*i,"%02X ",p[i]);
  if (is_lane || n<=0) return;
  int hdr = p[0]==0xF4 ? 2 : (n<=4 ? 1 : (p[0]==0xF2 ? 5 : 1));
  if (hdr>=n) return;
  int any=0; for (int i=hdr;i<n;i++) if (p[i]) any=1;
  if (any && !log_raw() && n<LANE_TP_N) snprintf(o+hdr*3,cap-hdr*3,"(text hidden, %d bytes) ",n-hdr); }
static int tx(uint16_t id, const uint8_t d[8], const char *what, int need_il){
  char hx[64]; snprintf(hx,sizeof hx,"%02X %02X %02X %02X %02X %02X %02X %02X",d[0],d[1],d[2],d[3],d[4],d[5],d[6],d[7]);
  const char *why="";
  if (!id_allowed(id)){ logf_("REFUSED id=0x%03X [%s] %s: ID NOT IN HARD-CODED ALLOWLIST " ALLOWED_TXT "%s",id,hx,what,
                                  (id==0x0C7||id==0x4ED)?" (Ioniq 5 preconditioning IDs are not approved)":""); return 3; }
  if (!payload_ok(id,d,&why)){ logf_("REFUSED id=0x%03X [%s] %s: %s",id,hx,what,why); return 8; }
  if (g_follow && !(id==ID_NAV||id==ID_BAR||id==ID_DEST||id==ID_PCST||id==ID_PCDT||id==ID_LIST1||id==ID_LIST2||id==ID_HUDLIST||id==ID_PATTERN||id==ID_RSTART)){ logf_("REFUSED id=0x%03X [%s] %s: nav-follow may only send 0x115/0x123/0x1E7/0x507/0x3CA (+TP 0x49B), the Maps precond relay 0x227/0x558 and on 3D-High 0x63E/0x642/0x4DF",id,hx,what); return 3; }
  if ((id==ID_HUDLIST||id==ID_PATTERN||id==ID_RSTART) && !g_follow){ logf_("REFUSED id=0x%03X [%s] %s: 3D-High nav-follow frame, nav-follow only",id,hx,what); return 3; }
  il_t il; interlock(&il); snprintf(il_last,sizeof il_last,"%s",il.why);
  int cls = il.car3d && force_classic() && id!=ID_PCST && id!=ID_PCDT;   /* AA_TBT_FORCE_CLASSIC: this frame goes out untranslated */
  int t3 = il.car3d || (il.pc3d && (id==ID_PCST||id==ID_PCDT));         /* translated for 3D-High (precond: TRY_UNTESTED alone) */
  if (il.pc3d && !il.car3d && !t3 && inster_id(id)){ logf_("REFUSED id=0x%03X [%s] %s: 3D-High car with TRY_UNTESTED=1 only: preconditioning (0x227/0x558) may go, cluster frames also need TRY_3D_CAN=1",id,hx,what); write_status(il.why); return 3; }
  if ((id==ID_CLUSTER||id==ID_ICON) && il.fresh && !il.fam2d && !il.car3d){ logf_("REFUSED id=0x%03X [%s] %s: Ioniq 5 test ID: needs a 3D-High car and both opt-ins (TRY_UNTESTED=1 + TRY_3D_CAN=1)",id,hx,what); write_status(il.why); return 3; }
  if ((id==ID_CLUSTER||id==ID_ICON) && il.fam2d){ logf_("REFUSED id=0x%03X [%s] %s: Ioniq 5 test ID on an Inster (CARFAM 2D): 0x4E8 is the Inster's live radio-text ID, 0x4CC unknown here",id,hx,what); write_status(il.why); return 3; }
  if ((id==ID_HUDLIST||id==ID_PATTERN||id==ID_RSTART) && (il.fam2d || !il.car3d)){ logf_("REFUSED id=0x%03X [%s] %s: 3D-High only (ndg_canrx does not report an opted-in 3D-High car)",id,hx,what); write_status(il.why); return 3; }
  if (id==ID_NAV && (d[0]==NAV_DEST_CODE || d[0]==0x49 || !memcmp(d,NAV_ARRIVED,8)) && (!il.car3d || cls)){ logf_("REFUSED id=0x115 [%s] %s: the destination flag 70 / arrival 03 / right U-turn 49 are AppNavi's 3D-High frames (0x4CC) only%s",hx,what,cls?" (AA_TBT_FORCE_CLASSIC=1 sends 0x115 as is)":""); return 3; }
  if (g_follow){ aanav_t n; char fw[400]; int pcid = (id==ID_PCST||id==ID_PCDT) && !g_rs; int fo = pcid ? pc_follow_ok(&n,fw,sizeof fw) : follow_ok(&n,fw,sizeof fw);
    if (need_il && !fo){ logf_("REFUSED id=0x%03X [%s] %s: %s interlock: %s",id,hx,what,pcid?"PRECOND-RELAY":"NAV-FOLLOW",fw); write_status(fw); return 4; }
    snprintf(g_follow_why,sizeof g_follow_why,"%s%s",need_il?"":"[exempt clear] ",fw); snprintf(il.why,sizeof il.why,"%s",g_follow_why); }
  else if (g_ptimer){
    if (!(id==ID_PCST||id==ID_PCDT)){ logf_("REFUSED id=0x%03X [%s] %s: precond-timer may only send 0x227/0x558",id,hx,what); return 3; }
    if (need_il && !(il.fresh && (il.inster || t3))){ logf_("REFUSED id=0x%03X [%s] %s: TIMER interlock: %s%s",id,hx,what,il.inster?"":(il.fam2d?"not an Inster (CARCODE != AX) and TRY_UNTESTED is off; ":"not CARFAM 2D; "),il.why); write_status(il.why); return 4; }
    char tw[700]; snprintf(tw,sizeof tw,"%s | %s",need_il?"data fresh, 2D, moving allowed":"[exempt cancel]",il.why); snprintf(il.why,sizeof il.why,"%s",tw); }
  else if (need_il && !il.ok){ logf_("REFUSED id=0x%03X [%s] %s: NOT PARKED/DATA: %s",id,hx,what,il.why); write_status(il.why); return 4; }
  if (inster_id(id) && !il.inster && !t3){ logf_("REFUSED id=0x%03X [%s] %s: Inster-only frame and ndg_canrx does not report %s",id,hx,what,il.fam2d?"CARCODE AX (a 2D car that is not an Inster; TRY_UNTESTED=1 lets its owner try)":"CARFAM 2D + CARCODE AX"); write_status(il.why); return 3; }
  if (frame_imp(id,d) && !(t3 && il.car3d && !cls)){ logf_("REFUSED id=0x%03X [%s] %s: imperial distance unit (2 mi / 4 yd) is a 3D-High encoding (translated frames only); this cluster's imperial code is not known",id,hx,what); return 3; }
  if (il.car3d && !cls && id==ID_LIST2){ logf_("3D-THEORY 0x3CA [%s] %s: not sent on 3D-High (AppNavi's canDBGen>=2 branch sends the list as one 0x63E, from 0x507)",hx,what); return 0; }
  rate_wait(id);
  { int k=idx_of(id); if (k>=0) last_id[k]=mono_ms(); }
  uint16_t wid=id; uint8_t w[8]; memcpy(w,d,8);
  if (t3 && inster_id(id) && !cls){ wid=to3g(id,d,w);
    if (!wid){ logf_("REFUSED id=0x%03X [%s] %s: no 3D-High translation for this ID",id,hx,what); return 3; }
    snprintf(hx,sizeof hx,"%02X %02X %02X %02X %02X %02X %02X %02X",w[0],w[1],w[2],w[3],w[4],w[5],w[6],w[7]);
    logf_("3D-THEORY 0x%03X -> 0x%03X [%s] (AppNavi canDBGen>=2 layout)",id,wid,hx); }
  else if (il.car3d && inster_id(id)) logf_("3D-CLASSIC 0x%03X [%s] sent as is (AA_TBT_FORCE_CLASSIC=1, diagnostic)",id,hx);
  /* nav-follow's route state may put exactly AppNavi's two 0x0C7 frames on the wire and nothing else (Oldcustard 9fe2273):
     3D-High only, ff 00 00 20 .. (route active, no station) / ff 00 00 00 .. (no route) */
  if (g_rs){ static const uint8_t RS_ON[8]={0xFF,0,0,0x20,0,0,0,0}, RS_OFF[8]={0xFF,0,0,0,0,0,0,0};
    if (!il.car3d || wid!=0x0C7 || (memcmp(w,RS_ON,8) && memcmp(w,RS_OFF,8))){
      logf_("REFUSED id=0x%03X [%s] %s: route state is 3D-High 0x0C7 ff 00 00 20/00 00 00 00 00 only",id,hx,what); return 3; } }
  uint8_t ay[11]={(uint8_t)(wid>>8),(uint8_t)wid,0x08,w[0],w[1],w[2],w[3],w[4],w[5],w[6],w[7]};
  long t=mono_ms(); last_any=t; if (id==ID_CLUSTER) last_disp[0]=t; if (id==ID_ICON) last_disp[1]=t;
  rate_commit();
  self_add(id,d); if (wid!=id) self_add(wid,w);      /* the capture sees the wire frame: 3D-High echoes are ours too */
  if (dry){
    logf_("DRYRUN would send SetCANMicomRecv ay=[%02X %02X %02X %s] id=0x%03X %s | %s: %s",ay[0],ay[1],ay[2],hx,id,what,g_follow?"follow":(g_ptimer?"timer":"parked"),il.why);
    return 0; }
  char err[160]=""; int rc=0;   /* NOTE: per-ID gaps (last_id) are in-process only; cross-process = GAP_ANY_MS (rate lock) + one sender per channel lock */
  if (dfd<0 && dbus_open(err,sizeof err)<0){ logf_("SEND-ERROR id=0x%03X [%s] %s -> D-Bus: %s",id,hx,what,err); write_status(il.why); return 7; }
  uint32_t s=send_call("com.lge.car.micom","/Can","com.lge.car.micom.can","SetCANMicomRecv",ay,sizeof ay);
  if (!s) { snprintf(err,sizeof err,"write failed"); rc=-1; } else rc=wait_reply(s,err,sizeof err,1500);
  if (rc==0) logf_("SENT id=0x%03X [%s] %s -> D-Bus method_return (acceptance: see DLT MMUS) | %s: %s",id,hx,what,g_follow?"follow":(g_ptimer?"timer":"parked"),il.why);
  else logf_("SEND-ERROR id=0x%03X [%s] %s -> %s | %s: %s",id,hx,what,rc<0?"timeout/io":err,g_follow?"follow":"parked",il.why);
  write_status(il.why);
  return rc==0?0:7; }

/* ISO-TP via SetCANTPMicomRecv([id_hi id_lo len payload..]) - the only other D-Bus call site. IDs: 0x49B text, 0x4E1 / 0x4CF lanes */
static int tp_allowed(uint16_t id){ for (size_t i=0;i<sizeof ALLOWED_TP/sizeof ALLOWED_TP[0];i++) if (id==ALLOWED_TP[i]) return 1; return 0; }
static int tx_tp(uint16_t id, const uint8_t *p, int n, const char *what, int need_il){
  int lane = id==ID_TP_LANE1 || id==ID_TP_LANE2;
  const char *why=""; char hx[0x11B+8]; tp_hex(p,n,hx,lane);
  if (!tp_allowed(id)){ logf_("REFUSED TP id=0x%03X %s: TP ID NOT IN HARD-CODED TP ALLOWLIST {0x49B, 0x4E1, 0x4CF}",id,what); return 3; }
  if (!tp_ok(id,p,n,&why)){ logf_("REFUSED TP id=0x%03X [%s] %s: %s",id,hx,what,why); return 8; }
  il_t il; interlock(&il); snprintf(il_last,sizeof il_last,"%s",il.why);
  int x3 = il.car3d && !force_classic();                         /* 3D-High wire IDs (0x6E7 / 0x680 / 0x681); else classic */
  /* the clears (empty street / destination / list names, the empty lane strip): exempt like the 0x115 clear */
  int empty = lane ? !memcmp(p,LANE_CLEAR,LANE_TP_N) : n==4 ? (!memcmp(p,TP_DEST_EMPTY,4) || !memcmp(p,TP_CARD_EMPTY,4)) : n==3;
  int card3 = !lane && p[0]==0xF2 && ((n==4 && !memcmp(p,TP_CARD_EMPTY,4)) || (n>=9 && (n&1)));             /* the 3D-High TBT card shape (Oldcustard 2182193) */
  int cardclr = card3 && n==4;                                   /* its clear still goes out on 0x6E7 after a switch to AA_TBT_FORCE_CLASSIC */
  if (cardclr && il.car3d) x3=1;
  if (card3 && (!g_follow || !x3 || il.fam2d)){ logf_("REFUSED TP id=0x%03X [%s] %s: the F2 TBT card is nav-follow + 3D-High only",id,hx,what); return 3; }
  if (lane && x3 && !empty){                               /* 3D-High lane icons: the compass codes only (Oldcustard 58d39cb) */
    for (int i=0;i<p[1] && i<8;i++) for (int k=0;k<3;k++){ uint8_t ic=p[0x13+3*i+k];
      if (ic && !((ic>=1 && ic<=8) || ic==0x10 || ic==0x12)){ logf_("REFUSED TP id=0x%03X [%s] %s: 3D-High lane icon code must be 1..8 (compass) or 0x10/0x12 (straight+right lane)",id,hx,what); return 8; } } }
  if (g_follow){ aanav_t nn; char fw[400]; if (!follow_ok(&nn,fw,sizeof fw) && (!empty || need_il)){ logf_("REFUSED TP id=0x%03X [%s] %s: NAV-FOLLOW interlock: %s",id,hx,what,fw); write_status(fw); return 4; }
    snprintf(il.why,sizeof il.why,"%s%s",empty&&!need_il?"[exempt clear] ":"",fw); }     /* text is never exempt, only its clear */
  else if (need_il && !il.ok){ logf_("REFUSED TP id=0x%03X [%s] %s: NOT PARKED/DATA: %s",id,hx,what,il.why); write_status(il.why); return 4; }
  uint8_t q[LANE_TP_N+3];
  if (!lane && x3 && n>3 && p[0]==0xF4 && !p[n-1] && !p[n-2]){   /* 3D-High destination text: AppNavi drops the last 2 bytes */
    memcpy(q,p,n); n = n==4 ? 3 : n-2; p=q; tp_hex(p,n,hx,0); }
  if (!il.inster && !il.car3d){ logf_("REFUSED TP id=0x%03X %s: Inster-only and ndg_canrx does not report CARFAM 2D + CARCODE AX (or an opted-in car)",id,what); return 3; }
  rate_wait(id); { int k=idx_of(id); last_any=mono_ms(); if (k>=0) last_id[k]=last_any; } rate_commit();
  if (lane) self_add(x3 ? (id==ID_TP_LANE1?0x680:0x681) : id, p);   /* the capture keeps a lane frame's first 8 bytes */
  uint8_t ay[3+LANE_TP_N]; ay[0]=(uint8_t)(id>>8); ay[1]=(uint8_t)id; ay[2]=(uint8_t)n; memcpy(ay+3,p,n);
  if (x3){ uint16_t w = id==ID_TP_LANE1 ? 0x680 : id==ID_TP_LANE2 ? 0x681 : 0x6E7; ay[0]=(uint8_t)(w>>8); ay[1]=(uint8_t)w;
    logf_("3D-THEORY TP 0x%03X -> 0x%03X (same payload; AppNavi canDBGen>=2)",id,w); }
  else if (il.car3d) logf_("3D-CLASSIC TP 0x%03X sent as is (AA_TBT_FORCE_CLASSIC=1, diagnostic)",id);
  if (dry){ logf_("DRYRUN would send SetCANTPMicomRecv ay=[%02X %02X %02X %s] %s | %s: %s",ay[0],ay[1],n,hx,what,g_follow?"follow":"parked",il.why); return 0; }
  char err[160]=""; int rc;
  if (dfd<0 && dbus_open(err,sizeof err)<0){ logf_("SEND-ERROR TP 0x%03X %s -> D-Bus: %s",id,what,err); return 7; }
  uint32_t s=send_call("com.lge.car.micom","/Can","com.lge.car.micom.can","SetCANTPMicomRecv",ay,(size_t)n+3);
  rc = s ? wait_reply(s,err,sizeof err,1500) : -1;
  if (rc==0) logf_("SENT TP id=0x%03X [%s] %s -> D-Bus method_return | %s: %s",id,hx,what,g_follow?"follow":"parked",il.why);
  else logf_("SEND-ERROR TP id=0x%03X [%s] %s -> %s",id,hx,what,rc<0?"timeout/io":err);
  write_status(il.why); return rc==0?0:7; }
/* the lane strip goes out on both lane IDs (AppNavi sends the same 81 bytes on 0x4E1 and 0x4CF) */
static int tx_lanes(const uint8_t *p, const char *what, int need_il){
  char w[260]; snprintf(w,sizeof w,"%s (0x4E1)",what);
  int rc=tx_tp(ID_TP_LANE1,p,LANE_TP_N,w,need_il); if (rc) return rc;
  snprintf(w,sizeof w,"%s (0x4CF, same bytes)",what);
  return tx_tp(ID_TP_LANE2,p,LANE_TP_N,w,need_il); }

/* another app's frame for <id> in the HU CAN-TX capture, written after <since> (+50 ms) and not our own: 1 = overwrite */
static int hu_over(const char *lo, uint16_t id, long since, uint8_t b[8], char *sender, long *mt){
  long t; if (!hu_last(lo,b,&t,sender,64) || t<=since+50 || is_self(id,b,sender)) return 0;
  if (mt) *mt=t; return 1; }
/* overwrite counts per ID (0x115, 0x123, 0x1E7), summarised in the log once a minute instead of one line per re-send */
#define OVER_N 3
static const uint16_t OVER_ID[OVER_N] = { ID_NAV, ID_BAR, ID_DEST };
static struct { int n; uint8_t last[8]; char from[64]; } g_over[OVER_N];
static long g_over_t = -1;
static void over_stat(int k, const uint8_t b[8], const char *from){
  g_over[k].n++; memcpy(g_over[k].last,b,8); snprintf(g_over[k].from,sizeof g_over[k].from,"%s",from && *from ? from : "?"); }
static void over_summary(int force){
  long now=mono_ms(); if (g_over_t<0) g_over_t=now;
  long every = dry && getenv("NDG_OVER_SUM_MS") ? strtol(getenv("NDG_OVER_SUM_MS"),NULL,10) : 60000;
  if (!force && now-g_over_t<every) return;
  char items[600]=""; size_t l=0;
  for (int k=0;k<OVER_N;k++) if (g_over[k].n){ const uint8_t *b=g_over[k].last;
    l += (size_t)snprintf(items+l,sizeof items-l,"%s0x%03X %dx (last [%02X %02X %02X %02X %02X %02X %02X %02X] from %s)",l?", ":"",OVER_ID[k],g_over[k].n,
                          b[0],b[1],b[2],b[3],b[4],b[5],b[6],b[7],g_over[k].from); if (l>=sizeof items) l=sizeof items-1; }
  if (l){
    /* how far payload.sh's listener lags: our own last 0x115 as it saw it (/tmp/.ndg_hu_self) vs when we sent it */
    char lag[80]="listener lag unknown"; uint8_t b[8]; long t, ts;
    if (hu_last("self",b,&t,NULL,0) && self_find(ID_NAV,b,wall_ms(),600000,&ts)){ long d=t-ts; if (d<0) d=0; snprintf(lag,sizeof lag,"listener lag ~%ld.%ld s",d/1000,(d%1000)/100); }
    logf_("nav-follow: %s another app overwrote ours: %s - ours re-sent each time (%s)",force?"since the last summary,":"last minute,",items,lag); }
  g_over_t=now; memset(g_over,0,sizeof g_over); }

/* ------------------------------------------------------------------ Inster nav -> cluster (MurzzZ PLAN s8 encoder) */
/* maneuver index (hub): 0 straight 1 slight-L 2 left 3 sharp-L 4 U-turn-L 5 fork-L 6 slight-R 7 right 8 sharp-R 9 fork-R */
static const char *MAN_NAME[10]={"straight","slight left","left","sharp left","left U-turn","left fork","slight right","right","sharp right","right fork"};
static const uint8_t MAN_NEAR[10]={0x0D,0x0D,0x0D,0x0D,0x1F,0x19,0x0D,0x0D,0x0D,0x19};
static const uint8_t MAN_FAR[10] ={0x41,0x47,0x46,0x45,0x48,0xAE,0x42,0x43,0x44,0xAD};
static const uint8_t MAN_DIR[10] ={0x00,0x2A,0x24,0x1E,0x24,0x24,0x06,0x0C,0x12,0x0C};
/* text presets (no keyboard on the hub): street / destination names, sent as UTF-16LE */
static const char *STREET[4]={"","NDG test","Main Street","Hauptstrasse"};
static const char *DESTN[3]={"","Fast charger","Home"};
static int utf16_text(uint8_t *o, int hdr, const char *s){ int n=0; if (hdr==1) o[n++]=0xF0; else { o[n++]=0xF4; o[n++]=0x00; }
  for (;*s && n<76;s++){ o[n++]=(uint8_t)*s; o[n++]=0; } o[n++]=0; o[n++]=0; return n; }
static void nav_frames(int man, unsigned meters, uint8_t f115[8], uint8_t f123[8]){
  memset(f115,0,8); memset(f123,0,8);
  int near = meters < 400; unsigned whole, unit=0, tenth=0;
  if (meters >= 1000){ unit=1; whole=meters/1000; tenth=(meters%1000)/100; } else whole=meters;
  f115[0]= near ? MAN_NEAR[man] : MAN_FAR[man]; f115[3]=MAN_DIR[man];
  f115[4]=(whole>>8)&0xFF; f115[5]=whole&0xFF; f115[6]=(uint8_t)(unit<<4); f115[7]=(uint8_t)tenth;
  unsigned bar = near ? (meters*100+399)/400 : 0; if (near && bar<1) bar=1; if (bar>100) bar=100;
  f123[0]=f123[1]=f123[2]=0xFF; f123[4]=0xFF; f123[5]=0xFF; f123[7]=(uint8_t)bar; }
static void dest_frame(unsigned dm, int eta_min, uint8_t f[8]){
  memset(f,0,8); unsigned unit = dm>=1000, whole = unit ? dm/1000 : dm, tenth = unit ? (dm%1000)/100 : 0;
  long w=wall_ms()/1000 + (long)eta_min*60; time_t t=(time_t)w; struct tm tm; localtime_r(&t,&tm);
  f[0]=(uint8_t)((unit<<4)|tenth); f[1]=(uint8_t)tm.tm_hour; f[2]=(uint8_t)tm.tm_min; f[4]=(whole>>8)&0xFF; f[5]=whole&0xFF; f[6]=0x09; }
static int nav_clear(int need_il){
  int rc=tx(ID_NAV,NAV_CLEAR,"nav CLEAR 1/2 (0x115 type 08, F0)",need_il); if (rc) return rc;
  tx(ID_BAR,BAR_IDLE,"nav bar idle (AppNavi idle frame)",need_il);
  rc=tx(ID_NAV,NAV_CLEAR,"nav CLEAR 2/2",need_il);
  /* like AppNavi's cancel: destination frame invalid + empty destination name (else the cluster keeps the old one) */
  tx(ID_DEST,DEST_INVALID,"nav destination cleared (0x1E7 invalid)",need_il);
  tx_tp(ID_TP_TEXT,TP_DEST_EMPTY,4,"nav destination name cleared",need_il);
  return rc; }
/* nav session: static (approach=0) or approach demo (distance falls at 10 m/s). Re-sent at 2 Hz (0x115/0x123),
   text + destination once at start and every 5 s. Ends with nav_clear (interlock lost -> ONE exempt 0x115 CLEAR). */
static int nav_run(int man, unsigned meters, int street, int eta_off, unsigned dest_m, int destname, int hold_s, int approach){
  if (man<0||man>9||meters>9999||street<0||street>3||destname<0||destname>2||eta_off<0||eta_off>600||dest_m>999000){ logf_("REFUSED nav: bad parameters"); return 8; }
  if (hold_s<1) hold_s=1; if (hold_s>HOLD_MAX_S) hold_s=HOLD_MAX_S;
  if (approach){ int need=(int)(meters/10)+2; if (need<hold_s) hold_s=need; if (hold_s>HOLD_MAX_S) hold_s=HOLD_MAX_S; }
  if (!dry){ FILE *f=fopen(P_HOLDPID,"w"); if (f){ fprintf(f,"%d\n",(int)getpid()); fclose(f); } }
  logf_("nav %s: %s, %u m, street '%s', dest %s%u m eta +%d min name '%s', %d s, then CLEAR. (Cluster: select the navigation page; no factory route active.)",
        approach?"APPROACH demo (10 m/s)":"hold", MAN_NAME[man], meters, STREET[street], dest_m?"":"off ", dest_m, eta_off, DESTN[destname], hold_s);
  long t0=mono_ms(), end=t0+hold_s*1000L, last_slow=-100000; int rc=0, n=0;
  while (!g_stop && mono_ms()<end){
    long cyc=mono_ms(); unsigned m=meters;
    if (approach){ long el=(cyc-t0)/100; m = (unsigned)el >= meters ? 0 : meters-(unsigned)el; }   /* 10 m per 1 s */
    uint8_t f115[8], f123[8]; nav_frames(man,m,f115,f123);
    char w[96]; snprintf(w,sizeof w,"nav %s %u m #%d",MAN_NAME[man],m,++n);
    snprintf(g_state,sizeof g_state,"nav %s %u m (%lds/%ds)",MAN_NAME[man],m,(cyc-t0)/1000,hold_s);
    if ((rc=tx(ID_NAV,f115,w,1))) break;
    if ((rc=tx(ID_BAR,f123,"nav bar",1))) break;
    if (cyc-last_slow >= 5000){ last_slow=cyc;
      /* optional fields: a failure (e.g. the TP method errors) is logged and that field is dropped for this run;
         only NOT PARKED (rc 4) ends the session */
      if (street){ uint8_t t[80]; int k=utf16_text(t,1,STREET[street]); int r=tx_tp(ID_TP_TEXT,t,k,"street text",1);
        if (r==4){ rc=4; break; } if (r){ logf_("street text failed (rc %d) - continuing without it",r); street=0; } }
      if (dest_m){ uint8_t fd[8]; dest_frame(dest_m,eta_off,fd); int r=tx(ID_DEST,fd,"destination dist+ETA",1);
        if (r==4){ rc=4; break; } if (r){ logf_("destination frame failed (rc %d) - continuing without it",r); dest_m=0; destname=0; }
        if (destname){ uint8_t t[80]; int k=utf16_text(t,2,DESTN[destname]); int r2=tx_tp(ID_TP_TEXT,t,k,"destination name",1);
          if (r2==4){ rc=4; break; } if (r2){ logf_("destination name failed (rc %d) - continuing without it",r2); destname=0; } } } }
    if (approach && m==0 && (cyc-t0)>1000) break;
    sleep_ms(500-(mono_ms()-cyc));
  }
  int rc2;
  if (rc==4 && n<=1){ logf_("not PARKED before any nav frame: nothing to clear, nothing sent"); rc2=4; }
  else if (rc==4){ logf_("interlock lost during nav: ONE 0x115 CLEAR (exempt, like the cluster clear), then stop"); tx(ID_NAV,NAV_CLEAR,"nav CLEAR on leaving PARKED (1/1, interlock-exempt)",0); rc2=4; }
  else rc2=nav_clear(1);
  if (!dry) unlink(P_HOLDPID);
  snprintf(g_state,sizeof g_state,"idle"); write_status(il_last);
  return rc?rc:rc2; }

/* ------------------------------------------------------------------ AA turn-by-turn -> cluster (nav-follow) */
/* AA maneuver (rich NavigationType numbering, see aa-cluster-tbt/aa_nav_parse.h) -> MAN_* index of the MurzzZ table.
   -1 = no arrow for it (roundabouts, merges, right U-turn, ferries, depart, destination, unknown): the arrow is CLEARED,
   (a name change is not in that list: Maps draws "Continue onto <road>" with the straight-on arrow, so the cluster does too.
   On-car 2026-12-21 it showed "no turn" for 670 m while Maps showed the arrow and lanes)
   never replaced by a nearby familiar one (MurzzZ s7). Ramps use the MurzzZ "forks or exits" / turn classes. */
static int aa_to_man(int t){
  switch (t){
    case 36: case 2: return 0;                      /* straight; name change = "continue onto", Maps shows straight on */
    case 5: case 13: return 1;                      /* slight left, on-ramp slight left */
    case 7: case 15: return 2;                      /* left, on-ramp left */
    case 9: case 17: return 3;                      /* sharp left, on-ramp sharp left */
    case 11: return 4;                              /* U-turn left */
    case 3: case 25: case 21: case 23: return 5;    /* keep left, fork left, off-ramp slight/normal left */
    case 6: case 14: return 6;                      /* slight right, on-ramp slight right */
    case 8: case 16: return 7;                      /* right, on-ramp right */
    case 10: case 18: return 8;                     /* sharp right, on-ramp sharp right */
    case 4: case 26: case 22: case 24: return 9;    /* keep right, fork right, off-ramp slight/normal right */
    /* roundabout EXIT (newer phones, 44 CW / 46 CCW) comes with no exit angle, so no roundabout icon: show the way out of
       the circle (CW = left-hand traffic leaves to the left). On-car 2026-12-20 it showed "no turn"; check the arrow on the car */
    case 44: return 1; case 46: return 6;
    default: return -1; } }
/* ---- nav-follow display model (fixes after the drive, see features/aa-cluster-tbt/README.md "Drive 1")
   Factory reference (AppNavi 260127, FrameCluster / NaviDrivingAssistManager::sendClusterTurnData_Linux): the cluster
   data is recomputed every >= 500 ms and 0x115 / 0x1E7 / text are sent ONLY WHEN THEY CHANGE (memcmp against the last
   frame); MICOM holds the last frame. The distance shown is the HU's own display rounding. We do the same: */
#define FOLLOW_GRACE_MS 2500   /* a step with no cluster arrow / no distance keeps the last arrow this long (re-route blips) */
#define SMOOTH_UP_MS    3000   /* a small distance INCREASE (GPS jitter) must persist this long before it is shown */
#define NEAR_IN_M        400   /* near (junction) layout below 400 m (MurzzZ) ... */
#define NEAR_OUT_M       450   /* ... and back to far only at >= 450 m (hysteresis) */
typedef struct { int ok, rb; uint8_t tn, tf, dir; char name[64]; } arrow_t;
static const uint8_t RB_DIR[12]={0x00,0x06,0,0x0C,0x12,0,0x18,0,0x1E,0x24,0,0x2A};   /* exit k -> direction (7.5 deg units) */
static const char *RB_NAME[12]={"straight on","slight right","","right","sharp right","","back (U)","","sharp left","left","","slight left"};
/* AA step -> cluster arrow. 0 = no arrow for it (merges, depart, ferries, destination, unknown, roundabouts without an exit
   angle): never a substitute arrow (MurzzZ s7). Roundabouts with the phone's exit angle -> the factory roundabout icon. */
/* nav-follow, per cycle: 1 = the car is an opted-in 3D-High car (the 3D-High frames below apply), and AA_TBT_DEST there */
static int g_fam3d = 0, g_dest3d = 0;
static int g_cls3d = 0;   /* 3D-High car with AA_TBT_FORCE_CLASSIC=1: g_fam3d is 0 (2D frame set), the route state 0x0C7 stays */
static int g_pc3d = 0;    /* 3D-High car with TRY_UNTESTED=1 but not TRY_3D_CAN: preconditioning (0x0C7 / 0x4ED) only */
static int aa_arrow(const aanav_t *n, int rb_on, int appnavi, arrow_t *a){
  memset(a,0,sizeof *a);
  /* 3D-High (Oldcustard 4c6bbc0, AA_TBT_DEST=1): AA destination steps (39 ahead, 40 straight, 41 left, 42 right) -> AppNavi's
     destination flag 70; AppNavi has no side for it, so left / right show the same flag */
  if (g_fam3d && g_dest3d && n->mv>=39 && n->mv<=42){ static const char *S[4]={"ahead","ahead","on the left","on the right"};
    a->ok=1; a->tn=a->tf=NAV_DEST_CODE; a->dir=0; snprintf(a->name,sizeof a->name,"destination %s",S[n->mv-39]); return 1; }
  /* 3D-High (Oldcustard 2182193): right U-turn as AppNavi on the IONIQ 6 - near 1F, far 49, direction 0C */
  if (g_fam3d && n->mv==12){ a->ok=1; a->tn=0x1F; a->tf=0x49; a->dir=0x0C; snprintf(a->name,sizeof a->name,"right U-turn"); return 1; }
  int man=aa_to_man(n->mv);
  if (man>=0){ a->ok=1; a->tn=MAN_NEAR[man]; a->tf=MAN_FAR[man]; a->dir=MAN_DIR[man]; snprintf(a->name,sizeof a->name,"%s",MAN_NAME[man]); return 1; }
  /* AA destination steps (39..42) -> AppNavi's arrival icon 71 (AA_TBT_ARRIVAL=0: no arrow, as before) */
  if (n->mv>=39 && n->mv<=42){ if (!setting_int("AA_TBT_ARRIVAL",1)) return 0;
    a->ok=1; a->tn=a->tf=0x71; a->dir=0; snprintf(a->name,sizeof a->name,"destination (arrival)"); return 1; }
  int cw=-1;
  if (n->mv==32||n->mv==33) cw=1; else if (n->mv==34||n->mv==35) cw=0;           /* CW = left-hand traffic (IE/UK) */
  else if (n->mv==43) cw=1; else if (n->mv==45) cw=0;                            /* roundabout enter CW / CCW (newer phones) */
  else if ((n->mv==30||n->mv==31) && n->side) cw = n->side==1;
  if (cw<0 || !rb_on || n->angle<=0 || n->angle>360) return 0;
  /* turn_angle = exit angle measured in the direction of travel (on-car: 1st exit 90, 2nd 180, city). Right-positive turn: */
  int t = cw ? n->angle-180 : 180-n->angle, k;
  if (t>=-20 && t<=20) k=0; else if (t>20 && t<=60) k=1; else if (t>60 && t<=120) k=3; else if (t>120 && t<=165) k=4;
  else if (t<-20 && t>=-60) k=11; else if (t<-60 && t>=-120) k=9; else if (t<-120 && t>=-165) k=8; else k=6;
  a->ok=1; a->rb=1; a->tn=a->tf=(uint8_t)((cw?0xC0:0x60)+k); a->dir=RB_DIR[k];
  if (appnavi) a->tn = cw ? 0x21 : 0x20;     /* AppNavi's near roundabout codes (21 clockwise / 20 anticlockwise) */
  snprintf(a->name,sizeof a->name,"roundabout (%s) %d deg -> %s",cw?"clockwise":"anti-clockwise",n->angle,RB_NAME[k]);
  return 1; }
/* the phone's displayed distance (what Maps shows) -> cluster whole/unit/tenth; 0 = not usable. imp = 1: the cluster shows
   imperial (3D-High unit nibbles 2 miles + tenth, 4 yards; feet have no known code -> yards); 0 = metric only */
static int phone_disp(const aanav_t *n, int imp, unsigned long *whole, unsigned *unit, unsigned *tenth){
  long e=n->disp_e3; if (e<0) return 0;
  if (imp) switch (n->disp_unit){
    case 4: *whole=(unsigned long)(e+500)/1000; *unit=2; *tenth=0; return *whole<=999;               /* miles */
    case 5: *whole=(unsigned long)e/1000; *unit=2; *tenth=(unsigned)((e/100)%10); return *whole<=999; /* miles, one decimal */
    case 6: *whole=(unsigned long)(e+1500)/3000; *unit=4; *tenth=0; return *whole<=9999;             /* feet -> yards */
    case 7: *whole=(unsigned long)(e+500)/1000; *unit=4; *tenth=0; return *whole<=9999;              /* yards */
    default: return 0; }                                                                             /* metric phone: own */
  switch (n->disp_unit){
    case 1: *whole=(unsigned long)(e+500)/1000; *unit=0; *tenth=0; return *whole<=9999;              /* metres */
    case 2: *whole=(unsigned long)(e+500)/1000; *unit=1; *tenth=0; return *whole<=999;               /* km */
    case 3: *whole=(unsigned long)e/1000; *unit=1; *tenth=(unsigned)((e/100)%10); return *whole<=999; /* km, one decimal */
    default: return 0; } }                                                                           /* miles/feet/yards: own */
/* metres -> imperial display (addioCable's magnitude rule): yards below ~0.2 mi (322 m), else miles + tenths (<= 999.9) */
#define YARDS_BELOW_M 322
static void imp_disp(unsigned long m, unsigned long *whole, unsigned *unit, unsigned *tenth){
  if (m<YARDS_BELOW_M){ *unit=4; *whole=(m*10000UL+4572UL)/9144UL; *tenth=0; return; }
  unsigned long t=(m*100UL+8046UL)/16093UL;     /* tenths of a mile (160.9344 m) */
  *unit=2; *whole=t/10; *tenth=(unsigned)(t%10); if (*whole>999){ *whole=999; *tenth=9; } }
/* the distance as the cluster shows it, for the log: "1.2 mi", "270 yd", "1.3 km", "80 m" */
static void disp_str(char *o, size_t on, unsigned long whole, unsigned unit, unsigned tenth){
  if (unit==1) snprintf(o,on,"%lu.%u km",whole,tenth); else if (unit==2) snprintf(o,on,"%lu.%u mi",whole,tenth);
  else if (unit==4) snprintf(o,on,"%lu yd",whole); else snprintf(o,on,"%lu m",whole); }
/* AA_TBT_UNITS (read live): 1 = metric (default: the imperial encoding has not been seen on a car from NDG yet), 0 = follow
   the phone (its display unit: 4..7 imperial, 1..3 metric; a record without one keeps the last system seen), 2 = imperial.
   Returns 1 = imperial wanted (the caller decides whether this cluster can show it) */
static int g_phone_imp = 0;
static int units_imperial(const aanav_t *n){
  int u=setting_int("AA_TBT_UNITS",1);
  if (n->disp_unit>=4) g_phone_imp=1; else if (n->disp_unit>=1) g_phone_imp=0;
  if (u==1) return 0;
  if (u==2) return 1;
  return g_phone_imp; }
/* metres -> km display (unit 1, whole km, one decimal), capped at 999.9 */
static void km_disp(unsigned long m, unsigned long *whole, unsigned *unit, unsigned *tenth){
  *unit=1; *whole=m/1000; *tenth=(unsigned)((m%1000)/100); if (*whole>999){ *whole=999; *tenth=9; } }
/* 0x115 + 0x123 for a shown arrow. bar = approach level 1..9 (near only). AppNavi mode (hu_can_tx on this car): far = no
   direction (FF) and F nibbles; near carries the bar level in 0x115 byte 7 high nibble; 0x123 = no lane point FF FF FF 00
   FF FF FF <bar*10>. Classic (MurzzZ) mode: 0x123 FF FF FF 00 FF FF 00 <bar*10>. */
static void follow_frames(const arrow_t *a, int near, unsigned bar, unsigned long whole, unsigned unit, unsigned tenth, int appnavi, uint8_t f115[8], uint8_t f123[8]){
  memset(f115,0,8); memcpy(f123,BAR_NOLANE,8);
  if (bar<1) bar=1; if (bar>9) bar=9;
  if (a->tf==NAV_DEST_CODE){                     /* 3D-High destination flag: 70 00 00 00 hi lo unit<<4 tenth (to3g: AppNavi's layout) */
    f115[0]=NAV_DEST_CODE; f115[4]=(uint8_t)((whole>>8)&0xFF); f115[5]=(uint8_t)(whole&0xFF); f115[6]=(uint8_t)(unit<<4); f115[7]=(uint8_t)tenth;
    if (near) f123[7]=(uint8_t)(bar*10); return; }
  f115[0]= near ? a->tn : a->tf;
  f115[4]=(uint8_t)((whole>>8)&0xFF); f115[5]=(uint8_t)(whole&0xFF);
  if (!appnavi){ f115[3]=a->dir; f115[6]=(uint8_t)(unit<<4); f115[7]=(uint8_t)tenth; if (near) f123[7]=(uint8_t)(bar*10); f123[6]=0; return; }
  if (!near){ f115[3]=0xFF; f115[6]=(uint8_t)((unit<<4)|0x0F); f115[7]=(uint8_t)(tenth|0xF0); return; }
  f115[3]=a->dir; f115[6]=(uint8_t)(unit<<4); f115[7]=(uint8_t)(tenth|(bar<<4)); f123[7]=(uint8_t)(bar*10); }
/* ---- lane guidance (AA lane set -> AppNavi lane TP, stTPLaneInfo). AA shape digits (0x8004 lane direction):
   1 straight, 2 slight left, 3 slight right, 4 left, 5 right, 6 sharp left, 7 sharp right, 8 U-turn left, 9 U-turn right.
   Internal arrow codes: 1 straight, 2 slight right, 3 right, 4 sharp right, 5 U-turn right, 6 slight left, 7 left,
   8 sharp left, 9 U-turn left. The lane image numbers are AppNavi's lane image catalogue (RE of the 260127 lane
   images; verify on the car). */
static const uint8_t LANE_SHAPE[10] = {0,1,6,2,7,3,8,4,9,5};        /* AA digit -> internal arrow code */
static const int LANE_ORDER[10] = {9,4,5,6,7,8,3,2,1,0};            /* left-to-right rank when a lane has arrows both ways */
static const uint8_t LANE_IMG1[10] = {0x00,0x01,0x02,0x03,0x04,0x22,0x08,0x07,0x06,0x05};   /* one arrow */
static const uint8_t LANE_IMG3L[10]= {0x00,0x25,0x00,0x00,0x00,0x00,0x26,0x27,0x28,0x38};   /* 3 arrows, left-hand set */
static const uint8_t LANE_IMG3R[10]= {0x00,0x2A,0x2B,0x2C,0x2D,0x39,0x00,0x00,0x00,0x00};   /* 3 arrows, right-hand set */
static const uint8_t LANE_IMG3B[10]= {0x00,0x2F,0x34,0x35,0x36,0x37,0x30,0x31,0x32,0x33};   /* 3 arrows, both ways */
/* icons for one lane's arrows (a[0..n-1], sorted), mode 0 = one arrow, 1 = left / straight, 2 = right / straight, 3 = both */
static void lane_icons(int mode, const int *a, int n, uint8_t *o){
  int nl=0, ns=0;   /* left-ish and straight-ish counters (the AppNavi image set picks the combined variants) */
  for (int i=0;i<n;i++){ int c=a[i]; uint8_t v=0;
    if (mode==0) v=LANE_IMG1[c];
    else if (n>=3) { if (mode==1){ v=LANE_IMG3L[c]; nl += (c==8||c==9); } else if (mode==2) v=LANE_IMG3R[c]; else v=LANE_IMG3B[c]; }
    else if (mode==1) switch (c){
      case 1: ns++; v=0x09; break;
      case 5: v=0x23; break;
      case 6: v = ns==0 ? 0x0F : 0x0D; ns++; break;
      case 7: v = ns==0 ? 0x0E : 0x0C; ns++; break;
      case 8: nl++; ns++; v=0x0B; break;
      case 9: nl++; ns++; v=0x0A; break;
      default: v=0; }
    else if (mode==2) switch (c){
      case 1: ns++; v=0x10; break;
      case 2: v = ns==0 ? 0x15 : 0x13; ns++; break;
      case 3: v = ns==0 ? 0x14 : 0x12; ns++; break;
      case 4: ns++; v=0x11; break;
      case 5: ns++; v=0x23; break;
      default: v=0; }
    else switch (c){
      case 1: ns++; nl++; v=0x16; break;
      case 2: v = ns==0 ? 0x21 : 0x17; ns++; break;
      case 3: v = ns==0 ? 0x20 : 0x18; ns++; break;
      case 4: ns++; v=0x19; break;
      case 5: v = ns==0 ? 0x24 : 0x37; ns++; break;
      case 6: v = nl<2 ? 0x1E : 0x1D; nl++; break;
      case 7: v = nl==0 ? 0x1F : 0x1C; nl++; break;
      case 8: nl++; v=0x1B; break;
      case 9: nl++; v=0x1A; break;
      default: v=0; }
    o[i]=v; }
  if (nl>1 && mode==1) for (int i=0;i<n;i++){ if (a[i]==9) o[i]=0x29; else if (o[i]==0x0B) o[i]=0x06; } }
/* the phone's lane string ("2*|1|1+3": lanes left to right, '+' = arrows in one lane, '*' = a recommended arrow) ->
   the 81-byte lane TP. 1 = ok (desc = "N lanes: [..] .."); 0 = *why */
static int lane_build(const char *ls, uint8_t p[LANE_TP_N], char *desc, const char **why){
  memcpy(p,LANE_CLEAR,LANE_TP_N); if (desc) desc[0]=0;
  if (!ls || !*ls){ *why="no lanes from the phone for this step"; return 0; }
  int shp[8][3], hl[8][3], cnt[8], nl=0; const char *c=ls;
  for (;;){
    int k=0; cnt[nl]=0;
    for (;;){
      if (c[0]<'1' || c[0]>'9' || (c[1]>='0' && c[1]<='9')){ *why="lane shape unknown / unusable (record has '?', '!', 0 or > 9)"; return 0; }
      shp[nl][k]=LANE_SHAPE[c[0]-'0']; if (c[1]=='*'){ hl[nl][k]=1; c+=2; } else { hl[nl][k]=0; c+=1; }
      k++;
      if (*c!='+') break;
      c++; if (k==3){ if (c[0]<'1' || c[0]>'9' || (c[1]>='0' && c[1]<='9')){ *why="lane shape unknown / unusable (record has '?', '!', 0 or > 9)"; return 0; }
                      *why="more than 3 arrows in a lane (AppNavi's lane block has 3 slots)"; return 0; } }
    cnt[nl++]=k;
    if (*c=='|'){ if (nl==8){ *why="more than 8 lanes (AppNavi shows at most 8)"; return 0; } c++; continue; }
    if (*c){ *why="lane string malformed"; return 0; }
    break; }
  size_t dl=0; if (desc) dl=(size_t)snprintf(desc,0xA0,"%d lanes:",nl);
  p[1]=(uint8_t)nl;
  for (int i=0;i<nl;i++){
    int n=cnt[i], a[3], h[3]; uint8_t ic[3]={0,0,0};
    for (int k=0;k<n;k++){ a[k]=shp[i][k]; h[k]=hl[i][k]; }
    if (n==1) lane_icons(0,a,1,ic);
    else {
      int right=0, left=0; for (int k=0;k<n;k++){ if (a[k]>=6) left=1; else if (a[k]>1) right=1; }
      int mode = (left && right) ? 3 : right ? 2 : 1;
      for (int k=1;k<n;k++){ int x=a[k], y=h[k], j=k-1;   /* stable insertion sort, left to right */
        while (j>=0 && (mode==3 ? LANE_ORDER[a[j]]>LANE_ORDER[x] : a[j]>x)){ a[j+1]=a[j]; h[j+1]=h[j]; j--; }
        a[j+1]=x; h[j+1]=y; }
      lane_icons(mode,a,n,ic); }
    int zero=0; for (int k=0;k<n;k++) if (!ic[k]) zero=1;
    if (zero) lane_icons(3,a,n,ic);
    for (int k=0;k<n;k++){ p[3+i] |= (uint8_t)((h[k]?1:3) << (2*k)); p[0x13+3*i+k]=ic[k]; }
    if (desc && dl+1<0xA0){
      dl += (size_t)snprintf(desc+dl,0xA0-dl," [");
      for (int k=0;k<n && dl+1<0xA0;k++) dl += (size_t)snprintf(desc+dl,0xA0-dl,"%s%02X%s",k?"+":"",ic[k],h[k]?"*":"");
      if (dl+1<0xA0) dl += (size_t)snprintf(desc+dl,0xA0-dl,"]"); if (dl>=0xA0) dl=0x9F; } }
  if (p[0]!=0xF1){ *why="lane TP must be 81 bytes starting F1 (AppNavi stTPLaneInfo)"; return 0; }
  return lane_tp_ok(p,why); }
/* 3D-High lanes (Oldcustard c4a10c8 / 58d39cb / 4c6bbc0, from AppNavi's own frames on an IONIQ 6 paired with the phone's lanes
   at the same junctions): one arrow per lane as a rule, icon = a clockwise compass 1 straight, 2 slight right, 3 right,
   4 sharp right, 5 U-turn, 6 sharp left, 7 left, 8 slight left (1/2/3/7 seen, the rest by the pattern); a straight+right lane
   = AppNavi's 10 + 12; any other multi-arrow lane shows its recommended arrow (else its first). Highlight: 1 = this way,
   3 = not this way; no recommendation at all -> every lane 1. */
static int lane_build3(const char *ls, uint8_t p[LANE_TP_N], char *desc, const char **why){
  static const int A2C[10]={-1,1,8,2,7,3,6,4,5,5};
  int sh[8][3], hl[8][3], na[8]; memset(na,0,sizeof na);
  memcpy(p,LANE_CLEAR,LANE_TP_N); if (desc) desc[0]=0;
  if (!ls || !*ls){ *why="no lanes from the phone for this step"; return 0; }
  if (strchr(ls,'!')){ *why="lane shape unknown / unusable (record has '?', '!', 0 or > 9)"; return 0; }
  int lane=0;
  for (const char *c=ls; *c; ){
    if (*c=='|'){ lane++; c++; if (lane>=8){ *why="more than 8 lanes (AppNavi shows at most 8)"; return 0; } continue; }
    if (*c=='+'){ c++; continue; }
    if (*c<'0' || *c>'9'){ c++; continue; }                       /* '?' = a lane with no arrow */
    int v=0; while (*c>='0' && *c<='9'){ v=v*10+(*c-'0'); c++; }
    int h = *c=='*'; if (h) c++;
    if (v<1 || v>9 || na[lane]>=3) continue;
    sh[lane][na[lane]]=v; hl[lane][na[lane]]=h; na[lane]++; }
  int any=0, combo=0, anyhl=0;
  for (int i=0;i<=lane;i++) for (int j=0;j<na[i];j++) if (hl[i][j]) anyhl=1;
#define LPOS(h) ((h)||!anyhl ? 1 : 3)
  for (int i=0;i<=lane;i++){
    if (!na[i]) continue;
    any=1;
    if (na[i]==2 && ((sh[i][0]==1 && sh[i][1]==5) || (sh[i][0]==5 && sh[i][1]==1))){
      int st = sh[i][0]==1 ? 0 : 1;                                  /* straight slot first, as AppNavi */
      p[0x13+3*i]=0x10; p[0x13+3*i+1]=0x12;
      p[3+i]=(uint8_t)(LPOS(hl[i][st]) | (LPOS(hl[i][1-st])<<2)); continue; }
    int k=0; if (na[i]>1){ combo=1; for (int j=0;j<na[i];j++) if (hl[i][j]){ k=j; break; } }
    p[0x13+3*i]=(uint8_t)A2C[sh[i][k]]; p[3+i]=(uint8_t)LPOS(hl[i][k]); }
#undef LPOS
  if (!any){ *why="no lane with an arrow"; return 0; }
  p[1]=(uint8_t)(lane+1);
  if (desc){ size_t dl=(size_t)snprintf(desc,0xA0,"%d lanes:",lane+1);
    for (int i=0;i<=lane && dl+1<0xA0;i++){ dl+=(size_t)snprintf(desc+dl,0xA0-dl," [");
      for (int k=0;k<3 && dl+1<0xA0;k++){ int v=(p[3+i]>>(2*k))&3; if (v) dl+=(size_t)snprintf(desc+dl,0xA0-dl,"%s%02X%s",k?"+":"",p[0x13+3*i+k],v==1&&anyhl?"*":""); }
      if (dl+1<0xA0) dl+=(size_t)snprintf(desc+dl,0xA0-dl,"]"); if (dl>=0xA0) dl=0x9F; }
    if (combo && dl+1<0xA0) snprintf(desc+dl,0xA0-dl," (two-arrow lane shown with one arrow)"); }
  return lane_tp_ok(p,why); }
/* per-step distance smoothing: decreases at once, big jumps (re-route) at once, small increases only after SMOOTH_UP_MS */
typedef struct { int have, mv, angle, near, dvalid, dimp; char road[100]; long h, up_since; unsigned long dw; unsigned du, dt; long t_ref, bar_ref; } smooth_t;
/* 0x1E7 with the phone's local ETA (HH:MM). Destination units switch at 1000 m (MurzzZ s7). */
static void dest_frame_hm(unsigned long dm, int imp, int hh, int mm, uint8_t f[8]){
  memset(f,0,8); unsigned long unit = dm>=1000, whole = unit ? dm/1000 : dm, tenth = unit ? (dm%1000)/100 : 0;
  if (imp){ unsigned u, t; imp_disp(dm,&whole,&u,&t); unit=u; tenth=t; }   /* 3D-High imperial: yards / miles + tenth */
  if (whole>65535){ whole=65535; tenth=9; }
  f[0]=(uint8_t)((unit<<4)|tenth); f[1]=(uint8_t)hh; f[2]=(uint8_t)mm; f[4]=(uint8_t)((whole>>8)&0xFF); f[5]=(uint8_t)(whole&0xFF); f[6]=0x09; }
/* phone text (UTF-8) -> 0x49B payload: F0 / F4 00 + UTF-16LE (surrogate pairs kept whole) + 00 00, total <= 80 B */
static int utf8_tp(uint8_t *o, int hdr, const char *s){
  int n=0; if (hdr==1) o[n++]=0xF0; else { o[n++]=0xF4; o[n++]=0x00; }
  const unsigned char *p=(const unsigned char*)s;
  while (*p){
    unsigned c; int k = *p<0x80?1 : (*p>>5)==6?2 : (*p>>4)==14?3 : (*p>>3)==30?4 : 0;
    for (int i=1;i<k;i++) if ((p[i]&0xC0)!=0x80){ k=0; break; }
    if (!k){ p++; continue; }
    c = k==1 ? p[0] : k==2 ? ((p[0]&0x1Fu)<<6)|(p[1]&0x3Fu) : k==3 ? ((p[0]&0x0Fu)<<12)|((p[1]&0x3Fu)<<6)|(p[2]&0x3Fu)
                    : ((p[0]&0x07u)<<18)|((p[1]&0x3Fu)<<12)|((p[2]&0x3Fu)<<6)|(p[3]&0x3Fu);
    p+=k;
    if (c<0x20 || (c>=0xD800 && c<=0xDFFF) || c>0x10FFFF) continue;
    int need = c>0xFFFF ? 4 : 2;
    if (n+need+2>80) break;
    if (c>0xFFFF){ unsigned v=c-0x10000, hi=0xD800|(v>>10), lo=0xDC00|(v&0x3FF); o[n++]=hi&0xFF; o[n++]=(uint8_t)(hi>>8); o[n++]=lo&0xFF; o[n++]=(uint8_t)(lo>>8); }
    else { o[n++]=c&0xFF; o[n++]=(uint8_t)(c>>8); } }
  o[n++]=0; o[n++]=0; return n; }
static int lock_try(void){ return dry ? 1 : lock_take_fd(&lockfd,P_LOCK,1)==0; }          /* NAV channel */
static void lock_release(void){ lock_drop_fd(&lockfd); }
static int pclock_try(void){ return dry ? 1 : lock_take_fd(&pclockfd,P_LOCK_PC,1)==0; }    /* PC channel */
static void pclock_release(void){ lock_drop_fd(&pclockfd); }
/* pid in file f is alive and its cmdline contains tag */
static int pidfile_alive(const char *f, const char *tag){
  if (!f) return 0; FILE *x=fopen(f,"r"); if (!x) return 0; int pid=0; if (fscanf(x,"%d",&pid)!=1) pid=0; fclose(x);
  if (pid<=1) return 0; char cp[64], b[512]; snprintf(cp,sizeof cp,"/proc/%d/cmdline",pid);
  int fd=open(cp,O_RDONLY); if (fd<0) return 0; ssize_t n=read(fd,b,sizeof b-1); close(fd); if (n<=0) return 0;
  for (ssize_t i=0;i<n;i++) if (!b[i]) b[i]=' '; b[n]=0; return strstr(b,tag)!=NULL; }
/* the manual Battery Preconditioning timer is running (it OVERRIDES the Maps relay) */
static int ptimer_active(void){ const char *f = dry ? getenv("NDG_PTPID") : P_PTPID; return pidfile_alive(f,"precond-timer"); }
static const char *pcwant_path(void){ return dry ? getenv("NDG_PCWANT") : P_PCWANT; }
static const char *pchand_path(void){ return dry ? getenv("NDG_PCHAND") : P_PCHAND; }
/* the only exempt frames of nav-follow: the fixed approved clear (0x115 08..F0 x2 + bar 0) */
/* end of guidance (exempt). Classic: 0x115 CLEAR x2 + bar idle + 0x1E7 invalid + empty F4. AppNavi mode: AppNavi's own route
   cancel order: 0x115 09 FF.. (route end), 0x1E7 invalid, empty F4, [list all FF], [names F2 00 00], [street F0 00 00], 0x115 08
   (no route), [0x123 no lane point], [empty lane strip] - the bracketed ones only if we showed them */
static void clear3d(void);
static int g_arrived = 0;      /* 3D-High: guidance ended at the destination (AppNavi's arrival sequence, Oldcustard 4c6bbc0) */
static void follow_clear(const char *why, int appnavi, int bar, int street, int list, int names, int lanes){
  char w[200];
  int arr = g_fam3d && g_arrived && !tx(ID_NAV,NAV_ARRIVED,"nav-follow ARRIVED (0x4CC 03 ff .. f0, as AppNavi at the destination)",0);
  g_arrived=0;
  if (!appnavi && !arr){
    snprintf(w,sizeof w,"nav-follow CLEAR 1/2 (%s)",why); tx(ID_NAV,NAV_CLEAR,w,0);
    tx(ID_BAR,BAR_IDLE,"nav-follow bar idle (AppNavi idle frame)",0);
    tx(ID_NAV,NAV_CLEAR,"nav-follow CLEAR 2/2",0);
    tx(ID_DEST,DEST_INVALID,"nav-follow destination cleared (0x1E7 invalid, AppNavi end of route)",0);
    tx_tp(ID_TP_TEXT,TP_DEST_EMPTY,4,"nav-follow destination name cleared (empty F4)",0); clear3d(); return; }
  if (!arr){ snprintf(w,sizeof w,"nav-follow CLEAR: route end marker (0x115 09 FF.., AppNavi cancel) (%s)",why); tx(ID_NAV,NAV_ROUTE_END,w,0); }
  tx(ID_DEST,DEST_INVALID,"nav-follow destination cleared (0x1E7 invalid, AppNavi end of route)",0);
  tx_tp(ID_TP_TEXT,TP_DEST_EMPTY,4,"nav-follow destination name cleared (empty F4)",0);
  if (list){ tx(ID_LIST1,LIST_EMPTY,"nav-follow TBT list cleared (0x507 all FF, AppNavi end of route)",0);
             tx(ID_LIST2,LIST_EMPTY,"nav-follow TBT list cleared (0x3CA all FF)",0); }
  if (names) tx_tp(ID_TP_TEXT,TP_NAMES_EMPTY,3,"nav-follow TBT list names cleared (F2 00 00, as AppNavi)",0);
  if (street) tx_tp(ID_TP_TEXT,TP_STREET_EMPTY,3,"nav-follow street cleared (empty F0, as AppNavi)",0);
  clear3d();
  if (arr) for (int i=0;i<30 && !g_stop;i++) sleep_ms(100);   /* the arrival frame stands ~3 s, as AppNavi's (Oldcustard 4c6bbc0) */
  tx(ID_NAV,NAV_CLEAR,"nav-follow CLEAR: no route (0x115 08 .. F0)",0);
  if (bar) tx(ID_BAR,BAR_NOLANE,"nav-follow bar / lane point cleared (0x123 FF FF FF 00 FF FF FF 00, as AppNavi)",0);
  if (lanes) tx_lanes(LANE_CLEAR,"nav-follow lanes cleared (F1 + 80 x 00, AppNavi's empty lane payload)",0); }
/* ---- 3D-High extras (Oldcustard): route state, HUD list / junction pattern, TBT card - each cleared only if we sent it */
static int g_pat_on=0, g_hudlist_on=0, g_card_on=0;
/* ROUTE STATE (Oldcustard 9fe2273): 1 = a route is active (0x0C7 ff 00 00 20 ..), 0 = no route. Without it a 3D-High cluster
   can treat our arrow as "no route" and draw nothing (the built-in nav sends it at route start). */
static int rs_frame(int on, const char *what, int need_il){
  static int refused = 0;                   /* policy refusal (not a 3D-High car): never retried by this process */
  if (refused) return 3;
  uint8_t d[8]={0xFF,0,0,0,0,0,0,0}; d[3]=(uint8_t)(on?1:0);
  g_rs=1; int r=tx(ID_PCST,d,what,need_il); g_rs=0;
  if (r==3) refused=1;
  if (!r) g_rs_on=on;
  return r; }
static void clear3d_extras(void);
static void clear3d(void){
  if (g_rs_on) rs_frame(0,"nav-follow route state cleared (0x0C7 status 0, as AppNavi end of route)",0);
  clear3d_extras(); }
static void clear3d_extras(void){
  if (g_hudlist_on && !tx(ID_HUDLIST,HUDLIST_CLEAR,"nav-follow TBT list cleared (0x63E all-FF, AppNavi end of route)",0)) g_hudlist_on=0;
  if (g_pat_on && !tx(ID_PATTERN,PAT_CLEAR,"nav-follow junction pattern cleared (0x642 all-FF, AppNavi end of route)",0)) g_pat_on=0;
  if (g_card_on && !tx_tp(ID_TP_TEXT,TP_CARD_EMPTY,4,"nav-follow TBT card cleared (F2 00 00 00, end of route)",0)) g_card_on=0; }
/* the 3D-High TBT card (Oldcustard 2182193): F2 01 code 00 00 + the road as UTF-16LE (cut to fit 80 bytes, never inside a
   surrogate pair) + 00 00 00 00 */
static int card_tp(uint8_t *o, uint8_t code, const char *road){
  uint8_t t[84]; int k=utf8_tp(t,1,road), tl=k-3;                 /* t = F0 + text + 00 00 -> text = t[1..k-3] */
  if (tl>80-9) tl=80-9; tl&=~1;
  if (tl>=2 && (t[tl]&0xFC)==0xD8) tl-=2;
  int n=0; o[n++]=0xF2; o[n++]=0x01; o[n++]=code; o[n++]=0; o[n++]=0;
  memcpy(o+n,t+1,(size_t)tl); n+=tl; o[n++]=0; o[n++]=0; o[n++]=0; o[n++]=0; return n; }
/* MUTE THE FACTORY NAV (AA_NAVI_MUTE=1, Oldcustard e9a83a9): navi_mute.so (aa-cluster-tbt/navi_mute.sh, injected into
   AppNavi) drops AppNavi's own cluster frames while this file is younger than 3 s. Touched every cycle while we show
   guidance (Android Auto or CarPlay), removed the moment we stop. The dry run never touches it. */
static const char *P_NAVIMUTE = "/tmp/.ndg_navi_mute";
static int g_mute_on = 0;
static void navi_mute(int on){
  if (dry) return;
  if (on){ int fd=open(P_NAVIMUTE,O_WRONLY|O_CREAT|O_CLOEXEC,0644); if (fd>=0){ futimens(fd,NULL); close(fd); }
           if (!g_mute_on){ g_mute_on=1; logf_("nav-follow: AppNavi's cluster frames MUTED while we guide (AA_NAVI_MUTE=1, %s)",P_NAVIMUTE); } }
  else if (g_mute_on){ unlink(P_NAVIMUTE); g_mute_on=0; logf_("nav-follow: AppNavi's cluster frames unmuted"); } }
/* the frame the capture sees for our Inster frame on this car (3D-High: to3g's wire frame), its ID and capture file */
static uint16_t wire_of(uint16_t id, const uint8_t c[8], uint8_t o[8]){
  memcpy(o,c,8);   /* preconditioning goes out translated on every 3D-High car that may send it (also FORCE_CLASSIC / pc3d) */
  if (!g_fam3d && !((id==ID_PCST||id==ID_PCDT) && (g_cls3d || g_pc3d))) return id;
  uint8_t sv=g_3d_dir; uint16_t w=to3g(id,c,o); g_3d_dir=sv; return w ? w : id; }
static const char *hu_lo(uint16_t wid){ static char b[4]; snprintf(b,sizeof b,"%02x",wid&0xFF); return b; }
/* another app sent its own frame for our <id> (or its 3D-High twin) after <since> and it differs from ours -> 1 */
static int ov(uint16_t id, const uint8_t ours[8], long since, uint8_t hb[8], char *snd){
  uint8_t w[8]; uint16_t wid=wire_of(id,ours,w); long t;
  if (!hu_over(hu_lo(wid),wid,since,hb,snd,&t)) return 0;
  return memcmp(hb,w,8)!=0; }
/* another app's lane strip (first 8 bytes of 0x4E1 / 3D-High 0x680, payload.sh's capture) after <since>, not ours -> 1 */
static int lane_over(long since, const uint8_t *ours, uint8_t hb[8], char *snd){
  uint16_t wid = g_fam3d ? 0x680 : ID_TP_LANE1; long t;
  if (!hu_over(hu_lo(wid),wid,since,hb,snd,&t) || wall_ms()-t>30000) return 0;
  return memcmp(hb,ours,8)!=0; }
static void pc_st(uint8_t d[8], int st, int cn);
static void pc_dt(uint8_t d[8], unsigned D, unsigned T);
/* ---- Maps -> preconditioning relay state (one per nav-follow process) */
static int  pc_on=0;            /* 1 = our 0x227 status 2 is standing (cancel owed) */
static char g_pcsum[120]="";    /* hub line while the relay stands down for the manual timer */
static long pc_ldt=-100000, pc_lost=-1, pc_lastm=-1;
static char pc_dest[100]="", pc_lastwhy[400]="";
static int  pc_yield=0;         /* 1 = standing down for the manual timer (no cancel sent; its 0x227 replaced ours) */
static uint8_t pc_s8[8];        /* our standing 0x227 status-2 frame */
static long pc_wst=0, pc_tre=-100000; static int pc_re_n=0;   /* its wall time; last contradiction re-send (mono); count */
static void pc_relay_cancel(const char *why){
  char w[200]; snprintf(w,sizeof w,"precond-relay CANCEL (0x227 status 0/0, vendor guidance-cancel) - %.150s",why);
  tx(ID_PCDT,PC_DT_INV,"precond-relay 0x558 invalid (7FF km / 3FF min) - vendor order: invalid first",0); sleep_ms(160);
  tx(ID_PCST,PC_CANCEL,w,0);
  pc_on=0; pc_dest[0]=0; pc_lastm=-1; pc_lost=-1; }
/* one relay step; returns 1 while the relay wants the TX lock */
static int pc_carnav=0;          /* 1 = paused while the car's own navigation guides (AA_NAV_FOCUS) */
static int pc_relay_step(int lockheld, int carnav){
  aanav_t n; char why[400]; int ok=pc_follow_ok(&n,why,sizeof why); long now=mono_ms();
  /* tell a running manual timer whether we would take preconditioning back when it ends */
  { const char *wf=pcwant_path(); if (wf){ if (ok && !carnav){ FILE *f=fopen(wf,"w"); if (f){ fprintf(f,"%d\n",(int)getpid()); fclose(f); } } else unlink(wf); } }
  /* a timer that just ended handed its standing 0x227 to us: we now owe the cancel, and send our own 0x227 at once */
  { const char *hf=pchand_path(); if (hf && !access(hf,F_OK) && unlink(hf)==0){
      logf_("precond-relay: HANDOFF from the manual timer - the Maps relay takes preconditioning back (no cancel in between)");
      pc_on=1; pc_dest[0]=0; pc_lastm=-1; pc_lost=-1; pc_yield=0; pc_lastwhy[0]=0; } }
  if (ptimer_active()){
    if (!pc_yield){ logf_("precond-relay: the manual preconditioning timer is running - it overrides Maps; relay paused%s",
                          pc_on?" (no cancel: the timer's own 0x227 replaces ours)":""); pc_yield=1; }
    pc_on=0; pc_dest[0]=0; pc_lastm=-1; pc_lost=-1;
    if (ok) snprintf(g_pcsum,sizeof g_pcsum,"Maps preconditioning paused: the manual timer overrides it");
    return 0; }
  if (pc_yield){ pc_yield=0; pc_lastwhy[0]=0; logf_("precond-relay: the manual timer has ended"); }
  g_pcsum[0]=0;
  /* the car's own navigation guides (AA_NAV_FOCUS): AppNavi owns preconditioning (it sent its own 0x227 with its route) */
  if (carnav){
    if (!pc_carnav){ logf_("precond-relay: the car's own navigation is guiding (AA_NAV_FOCUS) - it owns preconditioning; relay paused%s",
                           pc_on?" (no cancel: AppNavi sent its own 0x227 when it selected its route)":""); pc_carnav=1; }
    if (ok) snprintf(g_pcsum,sizeof g_pcsum,"Maps preconditioning paused: the car's navigation is guiding");
    pc_on=0; pc_dest[0]=0; pc_lastm=-1; pc_lost=-1;
    return 0; }
  if (pc_carnav){ pc_carnav=0; pc_lastwhy[0]=0; logf_("precond-relay: the car's own navigation stopped guiding - the Maps relay may resume"); }
  if (strcmp(why,pc_lastwhy)){ if (ok || pc_on || setting_int("AA_PRECOND",0)) { logf_("precond-relay: %s - %s",ok?"GO":"hold",why); write_status(why); } snprintf(pc_lastwhy,sizeof pc_lastwhy,"%s",why); }
  if (!ok){
    if (!pc_on) return 0;
    pc_tgt_t t0; int md=setting_int("AA_PRECOND",0); pc_target(&n,md,&t0);
    int off = md==0 || (md==1 && n.ok_rec && n.active && (t0.idx<0 || t0.ac_only) && (n.dest_name[0] || n.dests[0]))
              || (md==2 && n.ok_rec && n.active && t0.ac_only);
    if (pc_lost<0) pc_lost=now;
    if ((off || now-pc_lost>=PC_GRACE_MS) && lockheld) pc_relay_cancel(off?"setting off / destination no longer a charger":"guidance ended or record stale > 10 s");
    return pc_on; }
  pc_lost=-1; if (!lockheld) return 1;
  pc_tgt_t t; pc_target(&n,setting_int("AA_PRECOND",0),&t);
  long km=(t.m+500)/1000; if (km>2047) km=2047;
  long mn=-1;
  if (t.s>=0) mn=(t.s+59)/60;
  else { time_t tt=(time_t)(wall_ms()/1000); struct tm tm; localtime_r(&tt,&tm); long d=(t.hh*60+t.mm)-(tm.tm_hour*60+tm.tm_min); if (d<0) d+=1440; mn=d; }
  if (mn>1023) mn=1023;
  /* new route / target: the charger changed, or its distance grew by > 3 km (a re-route to somewhere further) */
  int newroute = !pc_on || strcmp(t.name,pc_dest) || (pc_lastm>=0 && t.m > pc_lastm+3000);
  if (newroute){
    int cn = t.conn ? t.conn : setting_int("AA_PRECOND_CONN",3); if (cn<2||cn>3) cn=3;   /* never 1: the car treats AC as a cancel */
    uint8_t s8[8]; pc_st(s8,2,cn); char w[240], hb[40];
    snprintf(w,sizeof w,"precond-relay 0x227 status 2 conn %d (%s '%.60s', %ld km / %ld min; %s)",cn,pc_on?"destination changed":"route to",hide_name(t.name,hb),km,mn,t.rule);
    if (tx(ID_PCST,s8,w,1)) return 1;
    pc_on=1; snprintf(pc_dest,sizeof pc_dest,"%s",t.name); pc_ldt=-100000; memcpy(pc_s8,s8,8); pc_wst=wall_ms(); }
  pc_lastm=t.m;
  /* another app's route-state frame contradicts our standing request (seen on an EV6: AppNavi's 0x0C7 ff 00 00 20 = "route
     active, no station" stopped the heating and nothing noticed): re-send ours, >= 1 s apart. The capture keeps the last
     0x227 (2D) / 0x0C7 (3D-High) in /tmp/.ndg_hu_27 / _c7; a 3D-High 0x0C7 with byte 0 = 00 is AppSetup's settings
     checkbox frame, not a route state - ignored. */
  /* Our own echo: the sender says so when the capture has it; otherwise only a frame we sent in the last 3 s counts as
     ours. Not the usual 5-minute self ring: AppNavi's "route active" frame is byte-identical to our own nav-follow route
     state sent at the start of guidance, and that is exactly the frame that must be caught here. */
  { uint8_t hb[8]; char snd[64]; long ht; uint8_t ow[8]; uint16_t wid=wire_of(ID_PCST,pc_s8,ow);
    int got = now-pc_tre>=1000 && hu_last(hu_lo(wid),hb,&ht,snd,sizeof snd) && ht>pc_wst+50;
    if (got){ if (snd[0] && g_busname[0]) got = strcmp(snd,g_busname)!=0; else got = !self_find(wid,hb,wall_ms(),3000,NULL); }
    if (got && memcmp(hb,ow,8) && !(wid==0x0C7 && hb[0]==0x00)){
      int st = wid==0x0C7 ? hb[3]>>5 : hb[3];
      if (st!=2){ char w[200]; pc_tre=now; pc_re_n++;
        if (pc_re_n<=20) logf_("precond-relay: another app's route state 0x%03X [%02X %02X %02X %02X %02X %02X %02X %02X] (status %d) contradicts our request - re-sending ours (%d)",
                               wid,hb[0],hb[1],hb[2],hb[3],hb[4],hb[5],hb[6],hb[7],st,pc_re_n);
        snprintf(w,sizeof w,"precond-relay 0x227 status 2 RE-ASSERT (another app's route state contradicted it)");
        if (!tx(ID_PCST,pc_s8,w,1)) pc_wst=wall_ms(); } } }
  if (now-pc_ldt>=PC_PERIOD_MS){ uint8_t d8[8]; pc_dt(d8,(unsigned)km,(unsigned)mn); char w[120];
    if (t.kw>=0) snprintf(w,sizeof w,"precond-relay 0x558 %ld km %ld min (phone), charger %ld kW",km,mn,t.kw);
    else snprintf(w,sizeof w,"precond-relay 0x558 %ld km %ld min (phone)",km,mn);
    if (!tx(ID_PCDT,d8,w,1)) pc_ldt=now; }
  snprintf(g_state,sizeof g_state,"precond relay: %ld km / %ld min",km,mn);
  return 1; }
/* bar level 1..9 for a near arrow: ceil(h * 9 / ref), ref = the distance where the near phase began (10..600 m) */
static unsigned bar_level(long h, long ref){ if (ref>600) ref=600; if (ref<10) ref=10; unsigned long b=((unsigned long)ref+(unsigned long)h*9-1)/(unsigned long)ref; return b==0?1 : b>9?9 : (unsigned)b; }
/* 0x507 / 0x3CA / names for the TBT list. item 1 = the shown 0x115 (far icon + its distance); items 2/3 optional */
typedef struct { long d; uint8_t icon; int stop; } litem_t;
static void list_dist(long m, unsigned *whole, unsigned *unit, unsigned *tenth){
  if (m<=900){ *whole=(unsigned)m; *unit=0; *tenth=0; } else { unsigned long w; km_disp((unsigned long)m,&w,unit,tenth); *whole=(unsigned)w; } }
static int nav_follow(int for_s){
  g_follow=1;
  if (!dry){ FILE *f=fopen(P_FOLLOWPID,"w"); if (f){ fprintf(f,"%d\n",(int)getpid()); fclose(f); } }
  logf_("nav-follow: START (AA turn-by-turn -> cluster, CarPlay too with CP_CLUSTER_TBT=1 + TRY_UNTESTED=1 [untested]; IDs 0x115/0x123/0x1E7/0x507/0x3CA + TP 0x49B (+ lanes TP 0x4E1/0x4CF) only; <= 2 Hz per ID; clear on stop%s)",
        for_s>0?"":"; runs until SIGTERM");
  long t0=mono_ms();
  uint8_t l115[8]={0}, l123[8]={0}, l1E7[8]={0}, l507[8], l3CA[8], llanes[LANE_TP_N], lnames[84]; int lnames_n=-1;
  memcpy(l507,LIST_EMPTY,8); memcpy(l3CA,LIST_EMPTY,8); memcpy(llanes,LANE_CLEAR,LANE_TP_N);
  char lst[100]="", ldn[100]="", lastwhy[400]="", lsum[200]="", lane_why[120]="";
  long t115=-100000, t123=-100000, t1E7=-100000, tst=-100000, tdn=-100000, tstat=-100000, t_arrow=-100000;
  long w115=0, w123=0, w1E7=0;                     /* wall time of our last 0x115 / 0x123 / 0x1E7 (overwrite check) */
  int showing=0, sent=0, lockheld=0, pcheld=0, pcbusy=0, textoff=0, arrow_up=0, holdlog=0, destlog=0;
  int bar_valid=0, street_shown=0, list_shown=0, names_shown=0, lanes_shown=0, lanes_sent=0;
  int listener=-1, lanes_mode=-1, list_mode=-1, wp_mode=-1, lp_state=-1;
  smooth_t sm; memset(&sm,0,sizeof sm);
  struct { int ok; int mv; arrow_t a; } held; memset(&held,0,sizeof held);
  uint8_t list_icon=0;                             /* item 1 icon: the far code of the arrow shown */
  long w_lanes=0;                                  /* wall time of our last lane strip (overwrite check) */
  int lp_log=0, lo_log=0;                          /* AA_TBT_NATIVE_LANES=0: re-sends over another app's lane point / strip */
  int units_mode=-1, units_2d_log=0;               /* AA_TBT_UNITS: metric / imperial on the cluster (logged on change) */
  /* 3D-High (Oldcustard): route state, destination / arrival, HUD list + 09 reset, TBT card, 0x4DF */
  long t_rs=-100000, w_rs=0, dest_last=-1, t_dest=0, t_rst=0, t_card=0; int rs_over_log=0, rst=0, rst_off=0;
  uint8_t lhud[8]; memset(lhud,0,8); uint8_t lcard[84]; int lcardn=0, card_stage=0, card_off=0, rstart_sent=0, fam_log=-1;
  g_over_t=mono_ms();
  while (!g_stop && (for_s<=0 || mono_ms()-t0 < for_s*1000L)){
    long cyc=mono_ms(); aanav_t n; char why[400]; int ok=follow_ok(&n,why,sizeof why);
    { il_t fi; interlock(&fi); int c3 = fi.car3d && !fi.fam2d && force_classic(), was = g_fam3d+2*g_cls3d;
      g_cls3d = c3; g_fam3d = fi.car3d && !fi.fam2d && !c3; g_pc3d = !fi.car3d && fi.pc3d; g_dest3d = g_fam3d && setting_int("AA_TBT_DEST",1)==1;
      if (was!=g_fam3d+2*g_cls3d && showing){             /* frame set switched live (AA_TBT_FORCE_CLASSIC): re-send everything */
        if (g_cls3d) clear3d_extras();                     /* the 3D-only card / HUD list / pattern have no classic twin */
        memset(l115,0,8); memset(l123,0,8); memset(l1E7,0,8); lst[0]=0; ldn[0]=0; sm.have=0; }
      if (g_fam3d+2*g_cls3d!=fam_log && (fam_log>=0 || g_fam3d || g_cls3d)){ fam_log=g_fam3d+2*g_cls3d;
        logf_("nav-follow: car family %s",g_cls3d?"3D-High with AA_TBT_FORCE_CLASSIC=1 (diagnostic): the classic 2D frames 0x115/0x123/0x1E7, text 0x49B, lanes 0x4E1/0x4CF, sent untranslated; route state 0x0C7 stays (AA_TBT_ROUTE_STATE)":g_fam3d?"3D-High (opted in): route state 0x0C7, lanes 0x680/0x681 (compass icons) + 0x640, destination 70 / arrival 03, TBT card F2 (Oldcustard's IONIQ 6 frames); no 0x507/0x3CA list":"2D / 3D-Low"); } }
    int pcw = pc_relay_step(pcheld,g_carnav);              /* Maps -> preconditioning (AA_PRECOND): its own PC lock */
    if (pcw && !pcheld){
      if (pclock_try()) pcheld=1;
      else if (!pcbusy){ pcbusy=1; logf_("precond-relay: BUSY - %s is held (a CAN TX page precond test?); not sending",P_LOCK_PC); } }
    if (pcheld) pcbusy=0;
    if (!pcw && !pc_on && pcheld){ pclock_release(); pcheld=0; }
    if (ok && !lockheld){
      if (lock_try()) lockheld=1;
      else { snprintf(g_fstate,sizeof g_fstate,"busy"); snprintf(g_fsum,sizeof g_fsum,"paused: a CAN TX page test is sending");
             if (strcmp(lastwhy,"BUSY")){ logf_("nav-follow: BUSY - another CANService holds %s (a CAN TX page test?); not sending",P_LOCK); snprintf(lastwhy,sizeof lastwhy,"BUSY"); }
             sleep_ms(500-(mono_ms()-cyc)); continue; } }
    if (ok){
      if (n.src!=g_cur_src){
        if (g_cur_src) logf_("nav-follow: guidance source %s -> %s",g_cur_src==2?"CarPlay":"Android Auto",n.src==2?"CarPlay":"Android Auto");
        if (n.src==2) logf_("nav-follow: source CarPlay (iAP2 route guidance via iap2bt) - UNTESTED feature (CP_CLUSTER_TBT=1 + TRY_UNTESTED=1)");
        if (g_cur_src){ sm.have=0; ldn[0]=0; lst[0]=0; arrow_up=0; }
        g_cur_src=n.src; }
      if (strncmp(lastwhy,"GO",2)){ logf_("nav-follow: GO - %s",why); snprintf(lastwhy,sizeof lastwhy,"GO"); textoff=0; destlog=0; }
      /* 3D-High ROUTE STATE (Oldcustard 9fe2273): 0x0C7 status 1 before the first arrow, re-asserted every 30 s and at once
         (>= 2 s apart) when another app's 0x0C7 replaced ours; not while the precond relay holds its own status-2 frame */
      if (g_fam3d || g_cls3d){
        int rs_over=0; { uint8_t hb[8]; char hs[64]; static const uint8_t RS_ON_W[8]={0xFF,0,0,0x20,0,0,0,0}; long ht;
          if (g_rs_on && cyc-t_rs>=2000 && hu_over("c7",0x0C7,w_rs,hb,hs,&ht) && memcmp(hb,RS_ON_W,8) && hb[0]!=0x00){ rs_over=1;
            if (rs_over_log < 50){ rs_over_log++; logf_("nav-follow: another app sent route state 0x0C7 [%02X %02X %02X %02X %02X %02X %02X %02X] over ours - re-sending ours",
                                                        hb[0],hb[1],hb[2],hb[3],hb[4],hb[5],hb[6],hb[7]); } } }
        if (setting_int("AA_TBT_ROUTE_STATE",1)==1 && !pc_on && (!g_rs_on || rs_over || cyc-t_rs>=RS_REASSERT_MS)){
          char wr[200]; int re = g_rs_on;
          snprintf(wr,sizeof wr,"nav-follow route state %s (0x0C7 status 1 = route active, no station; as AppNavi at route start)",
                   rs_over?"RE-ASSERT: another app cleared it":re?"re-assert":"ACTIVE");
          if (!rs_frame(1,wr,1)){ t_rs=cyc; w_rs=wall_ms(); } } }
      int appnavi = setting_int("AA_TBT_APPNAVI",1)!=0;
      /* distance units (AA_TBT_UNITS): imperial only on a 3D-High cluster (unit nibbles 2 mi / 4 yd, thewillwilson's IONIQ 5
         decode in addioCable); the 2D / 3D-Low cluster's imperial code is not known, so it stays metric */
      int impw = units_imperial(&n), imp = impw && g_fam3d;
      if (impw && !g_fam3d && !units_2d_log){ units_2d_log=1;
        logf_("nav-follow: imperial units wanted (AA_TBT_UNITS=%d, phone unit %d) but not supported on this cluster yet (%s): distances stay metric",
              setting_int("AA_TBT_UNITS",1),n.disp_unit,g_cls3d?"AA_TBT_FORCE_CLASSIC=1":"2D / 3D-Low: imperial code unknown"); }
      if (imp!=units_mode && (units_mode>=0 || imp)){ units_mode=imp;
        logf_("nav-follow: cluster distances %s (AA_TBT_UNITS=%d, phone unit %d)",imp?"imperial: miles + tenths, yards below 0.2 mi (3D-High unit 2 / 4; near turns and the destination flag stay metres)":"metric",
              setting_int("AA_TBT_UNITS",1),n.disp_unit); }
      if (units_mode<0) units_mode=imp;
      int rb_on = setting_int("AA_TBT_ROUNDABOUT",1)!=0;
      /* payload.sh's HU CAN-TX listener alive (heartbeat <= 5 s old): overwrites are seen -> frames on change only;
         else AA_TBT_REFRESH_S (default 2 s) keep-alive as the fallback */
      long refresh_ms; { const char *hd=hu_dir(); char hp[220]; struct stat hs; int alive=0;
        if (hd){ snprintf(hp,sizeof hp,"%s/.ndg_hu_alive",hd); if (!stat(hp,&hs)){ long age=wall_ms()-((long)hs.st_mtim.tv_sec*1000L+hs.st_mtim.tv_nsec/1000000); alive = age+2000>=0 && age+2000<=7000; } }
        if (alive){ refresh_ms=0; if (listener!=1){ listener=1; logf_("nav-follow: %s","HU CAN-TX listener running: frames on change only (AppNavi style) + re-sent when another app overwrites them; no keep-alive"); } }
        else { refresh_ms=(long)setting_int("AA_TBT_REFRESH_S",2)*1000; if (refresh_ms>60000) refresh_ms=60000; if (refresh_ms<0) refresh_ms=0;
               if (listener!=0){ listener=0; logf_("nav-follow: %s","HU CAN-TX listener not running (no eavesdrop policy?): overwrites by other apps are not seen -> keep-alive AA_TBT_REFRESH_S as a fallback"); } } }
      long hold_ms=(long)setting_int("AA_TBT_HOLD_S",600)*1000; if (hold_ms<0) hold_ms=0; if (hold_ms>3600000) hold_ms=3600000;
      if (sm.near){ long cap = sm.h<60 ? FOLLOW_GRACE_MS : 8000; if (hold_ms>cap) hold_ms=cap; }   /* near the junction: a short hold only */
      arrow_t ar; int arr = aa_arrow(&n,rb_on,appnavi,&ar), has = arr && n.dist>=0;
      if (has){ dest_last = ar.tf==NAV_DEST_CODE ? n.dist : -1; t_dest=cyc; rst=0; }
      int hud = g_fam3d && setting_int("AA_TBT_HUD_LIST",0)==1;   /* 3D-High HUD experiment (Oldcustard 9f50f1c / 3884895) */
      uint8_t f115[8], f123[8]; char w[220]=""; long r=n.dist;
      int show_arrow=0;          /* 1 = f115/f123 from an arrow (fresh or held) */
      if (has){
        int newstep = !sm.have || sm.mv!=n.mv || sm.angle!=n.angle || strcmp(sm.road,n.road);
        long dt_ref=0, near_age=0;
        if (newstep){
          long prev_ref = sm.have ? sm.bar_ref : 0, prev_t = sm.have ? sm.t_ref : 0; int prev_near = sm.have ? sm.near : (r<600);
          int nnear = r<600, cont = sm.have && nnear==prev_near && prev_t!=0;
          memset(&sm,0,sizeof sm); sm.have=1; sm.mv=n.mv; sm.angle=n.angle; snprintf(sm.road,sizeof sm.road,"%s",n.road);
          sm.t_ref=cyc; if (cont){ near_age=cyc-prev_t; sm.t_ref=prev_t; }
          long lt = cont ? prev_t : 0;
          if (!arrow_up || cyc-t_arrow>2999){ sm.bar_ref=600; if (lt) goto keepref; }
          else if (!lt || nnear!=prev_near || !nnear) sm.bar_ref = r<600 ? r : 600;
          else { keepref: sm.bar_ref = (nnear==prev_near && nnear==1 && prev_ref>=r) ? prev_ref : 600; }
          sm.near=nnear; sm.up_since=-1; sm.h=r; dt_ref=near_age; }
        else if (r<=sm.h || r-sm.h > (sm.h>254 ? sm.h/5 : 50)){
          if (sm.near && sm.bar_ref<r) sm.bar_ref = r<=600 ? r : 600;
          sm.up_since=-1; sm.h=r; dt_ref=cyc-sm.t_ref; }
        else {                                                    /* small increase: shown only after 3 s */
          if (sm.up_since<0) sm.up_since=cyc;
          if (cyc-sm.up_since>=SMOOTH_UP_MS){ if (sm.near && sm.bar_ref<r) sm.bar_ref = r<=600 ? r : 600; sm.up_since=-1; sm.h=r; }
          dt_ref=cyc-sm.t_ref; }
        if (dt_ref>3999){                                         /* near / far hysteresis 600 / 800 m, >= 4 s apart */
          if (!sm.near){ if (sm.h<600){ sm.near=1; sm.t_ref=cyc; sm.bar_ref=sm.h; } }
          else if (sm.h>799){ sm.near=0; sm.t_ref=cyc; } }
        unsigned long dw; unsigned du=0, dtn=0; const char *src;
        /* imperial only in the far form: the near 0x4CC (and the destination flag 70) has no unit field and stays in metres */
        int dimp = imp && !sm.near && ar.tf!=NAV_DEST_CODE;
        if (sm.h!=r){
          if (sm.dvalid && sm.dimp==dimp){ dw=sm.dw; du=sm.du; dtn=sm.dt; src="held: small increase"; }
          else { if (dimp) imp_disp((unsigned long)sm.h,&dw,&du,&dtn); else if (sm.h<=900) dw=(unsigned long)sm.h; else km_disp((unsigned long)sm.h,&dw,&du,&dtn); src="held: small increase"; sm.du=du; sm.dt=dtn; sm.dvalid=1; } }
        else if (phone_disp(&n,dimp,&dw,&du,&dtn)){ src="as Maps shows it"; sm.du=du; sm.dt=dtn; sm.dvalid=1; }
        else { if (dimp) imp_disp((unsigned long)sm.h,&dw,&du,&dtn); else if (sm.h<=900){ dw=(unsigned long)sm.h; du=0; dtn=0; } else km_disp((unsigned long)sm.h,&dw,&du,&dtn); src="own rounding"; sm.du=du; sm.dt=dtn; sm.dvalid=1; }
        sm.dw=dw; sm.dimp=dimp;
        unsigned bar=bar_level(sm.h,sm.bar_ref);
        follow_frames(&ar,sm.near,bar,dw,du,dtn,appnavi,f115,f123);
        list_icon=ar.tf;
        char shown[24], bs[24]=""; disp_str(shown,sizeof shown,dw,du,dtn);
        if (sm.near) snprintf(bs,sizeof bs,", bar %u/9",bar);
        snprintf(w,sizeof w,"nav-follow %s %ld m, shows %s (%s; %s%s; AA type %d)",ar.name,r,shown,src,sm.near?"near":"far",bs,n.mv);
        held.ok=1; held.mv=n.mv; held.a=ar; holdlog=0; arrow_up=1; t_arrow=cyc; show_arrow=1; }
      else if (arr && hold_ms>0 && r<0 && sm.have && held.ok && sm.dvalid && held.mv==n.mv && cyc-t_arrow<hold_ms){
        /* the maneuver is still there but its distance is not fresh: keep the arrow (no flip to no-turn) */
        unsigned bar=bar_level(sm.h,sm.bar_ref);
        follow_frames(&held.a,sm.near,bar,sm.dw,sm.du,sm.dt,appnavi,f115,f123);
        list_icon=held.a.tf;
        if (!holdlog){ char hb[40]; logf_("nav-follow: maneuver has no fresh distance (AA type %d '%s') - holding the %s arrow (%s, last %ld m) up to %ld s, no flip to no-turn",
                                          n.mv,hide_name(n.road,hb),held.a.name,sm.near?"near":"far",sm.h,hold_ms/1000); holdlog=1; }
        snprintf(w,sizeof w,"nav-follow %s (held, %s)",held.a.name,sm.near?"near":"far-arrow, far");
        arrow_up=1; show_arrow=1; }
      else if (arrow_up && cyc-t_arrow < FOLLOW_GRACE_MS){
        memcpy(f115,l115,8); memcpy(f123,l123,8);                                   /* re-route / depart blip: keep it */
        if (!holdlog){ char hb[40]; logf_("nav-follow: step without a cluster arrow (AA type %d '%s', distance %ld) - keeping the last arrow up to %d ms",
                                          n.mv,hide_name(n.road,hb),n.dist,FOLLOW_GRACE_MS); holdlog=1; }
        snprintf(w,sizeof w,"nav-follow (held)"); }
      else {
        held.ok=0;
        int noturn = setting_int("AA_TBT_NOTURN",1)!=0;
        memcpy(f115,noturn?NAV_NOTURN:NAV_CLEAR,8); memcpy(f123,appnavi?BAR_NOLANE:BAR_IDLE,8);
        /* AA_TBT_HUD_LIST=1 (AppNavi's order on the IONIQ 6): 02 now, the list clear right after it, the 09 reset >= 1 s later */
        if (hud && noturn && arrow_up){ rst=1; t_rst=cyc; }
        int reset_now = hud && noturn && rst && !rst_off && cyc-t_rst>=1000;
        if (reset_now) memcpy(f115,NAV_ROUTE_END,8);
        int isrb = n.mv>=30 && n.mv<=35;
        snprintf(w,sizeof w,"nav-follow %s (AA type %d %s, distance %ld%s)",reset_now?"manoeuvre passed: reset (0x115 type 09 -> 0x4CC 09 .. F0, AppNavi's frame after the list clear)":noturn?"route active, no turn to show (0x115 type 02 as AppNavi)":"arrow OFF",n.mv,
                 isrb ? (rb_on ? "is a roundabout without the phone's exit angle" : "is a roundabout and AA_TBT_ROUNDABOUT=0")
                      : aa_to_man(n.mv)<0 ? "has no cluster arrow" : "has no distance",
                 n.dist,arrow_up?"; after the grace":"");
        if (arrow_up) lst[0]=0;                                                      /* street re-sent when an arrow returns */
        sm.have=0; arrow_up=0; list_icon=0; }
      (void)show_arrow;
      /* 0x115: on change, when another app overwrote it (HU CAN-TX capture), or on the keep-alive */
      int over115=0; uint8_t hb[8]; char hsnd[64];
      if (showing && ov(ID_NAV,l115,w115,hb,hsnd)){ over115=1; over_stat(0,hb,hsnd); }
      if (hud && has && !g_pat_on && !tx(ID_PATTERN,PAT_TURN,"nav-follow junction pattern 0x642 (turn exists, no picture; as AppNavi before an arrow)",1)) g_pat_on=1;
      if (!showing || memcmp(f115,l115,8) || over115 || (refresh_ms && cyc-t115>=refresh_ms)){
        int rc=tx(ID_NAV,f115,w,1);
        if (rc==3 && !memcmp(f115,NAV_ROUTE_END,8) && hud){ rst_off=1; logf_("nav-follow: the 09 reset was refused - not tried again in this run"); }
        if (rc==4){ sleep_ms(500-(mono_ms()-cyc)); continue; }        /* interlock changed under us: next cycle decides */
        if (!rc){ memcpy(l115,f115,8); w115=wall_ms(); snprintf(g_state,sizeof g_state,"following: %.80s",w); showing=1; sent=1; t115=cyc; } }
      /* lanes (AppNavi mode): the phone's lane set for the shown turn -> TP 0x4E1 + 0x4CF (3D-High: 0x680 + 0x681 with the
         compass icons, from 1 km before the turn, Oldcustard c4a10c8), lane-point distance in 0x123 (3D-High 0x640) */
      int lanes_on = appnavi && setting_int("AA_TBT_LANES",1)!=0;
      /* AA_TBT_NATIVE_LANES=1: when the phone has no lanes for this step, leave 0x123 and the lane strip to AppNavi's own
         lane guidance (next's behaviour). 0 (default): while we guide, any lane point / lane strip from another app is an
         overwrite and ours (our lanes, or our clears FF FF FF 00 FF FF FF <bar> + F1 + 80 x 00) go out again at once. */
      int native = setting_int("AA_TBT_NATIVE_LANES",0)==1;
      uint8_t lp[LANE_TP_N]; char ldesc[0xA0]=""; const char *lwhy=""; int have_lanes=0; char reason[120]="";
      memcpy(lp,LANE_CLEAR,LANE_TP_N);
      int lane_turn = arrow_up && sm.dvalid && !(f115[0]==0x08||f115[0]==0x09||f115[0]==0x02);
      if (!lanes_on){ snprintf(reason,sizeof reason,"off");
        if (lanes_mode!=0){ logf_("nav-follow: lanes (TP 0x4E1 + 0x4CF) %s","OFF (AA_TBT_LANES=0 or AA_TBT_APPNAVI=0)"); lanes_mode=0; } }
      else {
        if (!lane_turn) snprintf(reason,sizeof reason,"no turn shown");
        else if (g_fam3d && sm.h>LANE3_SHOW_M) snprintf(reason,sizeof reason,"more than 1 km before the turn (3D-High: as AppNavi)");
        else if (g_fam3d ? lane_build3(n.lanes,lp,ldesc,&lwhy) : lane_build(n.lanes,lp,ldesc,&lwhy)){ have_lanes=1; snprintf(reason,sizeof reason,"on"); }
        else { memcpy(lp,LANE_CLEAR,LANE_TP_N); snprintf(reason,sizeof reason,"%s",lwhy); }
        if (lanes_mode!=1){ logf_("nav-follow: lanes (TP 0x4E1 + 0x4CF) %s","ON: the phone's lane set for the shown turn, lane-point distance in 0x123"); lanes_mode=1; snprintf(lane_why,sizeof lane_why,"%s",reason); }
        else if (strcmp(reason,lane_why)){
          if (!have_lanes && (lanes_shown || !strcmp(lane_why,"on"))) logf_("nav-follow: lanes: none for this step (%s)",reason);
          snprintf(lane_why,sizeof lane_why,"%s",reason); } }
      if (!lanes_on) snprintf(lane_why,sizeof lane_why,"%s",reason);
      int lanes_act = lanes_shown || have_lanes;
      uint8_t s123[8]; memcpy(s123,f123,8); unsigned lunit=f115[6]>>4;
      if (have_lanes && g_fam3d){                 /* 3D-High lane point: metres in 10 m steps (Oldcustard c4a10c8) */
        unsigned long lm = sm.h>=10 ? (unsigned long)(sm.h/10)*10 : (unsigned long)sm.h; lunit=0;
        s123[0]=(uint8_t)((lm>>8)&0xFF); s123[1]=(uint8_t)(lm&0xFF); s123[2]=0; s123[3]=0; s123[4]=s123[5]=s123[6]=0xFF; s123[7]=f123[7]; }
      else if (have_lanes){ s123[0]=f115[4]; s123[1]=f115[5]; s123[2]=(uint8_t)((f115[7]<<4)|lunit); s123[3]=0; s123[4]=s123[5]=s123[6]=0xFF; s123[7]=f123[7]; }
      /* another app's lane point in 0x123 (AppNavi's own lane strip) */
      int lp_seen=0; { uint8_t b[8]; long t; char snd[64]; uint16_t bw=g_fam3d?0x640:ID_BAR;
        if (hu_last(hu_lo(bw),b,&t,snd,sizeof snd) && !is_self(bw,b,snd) && !(b[0]==0xFF && b[1]==0xFF) && wall_ms()-t<=30000 && t>w123+50) lp_seen=1; }
      if (native){
        if (!lp_seen){ if (lp_state==1 && !lanes_act){ lp_state=0; logf_("nav-follow: %s","no lane point from another app any more - 0x123 (bar) is ours again"); }
                       else if (lp_state!=1 && !lanes_act) lp_state=0; }
        else if (lp_state!=1 && !lanes_act){ lp_state=1; logf_("nav-follow: %s","another app (AppNavi) shows a lane point in 0x123 (its lane strip) - 0x123 left to it; our bar level stays in 0x115 byte 7"); } }
      int lp_other = native && (lp_seen ? 1 : (lp_state==1));
      /* another app's lane strip after ours (capture: the first 8 bytes of 0x4E1 / 3D-High 0x680) */
      int lover=0; if (lanes_on && showing && !(native && !have_lanes && !lanes_shown)){ uint8_t lb[8]; char ls[64];
        if (lane_over(w_lanes,lanes_sent?llanes:LANE_CLEAR,lb,ls)){ lover=1;
          if (lo_log<20){ lo_log++; logf_("nav-follow: another app sent its lane strip [%02X %02X %02X %02X %02X %02X %02X %02X ..] over %s - re-sending %s",
                                         lb[0],lb[1],lb[2],lb[3],lb[4],lb[5],lb[6],lb[7],have_lanes?"our lanes":"ours",have_lanes?"them":"our empty strip (AA_TBT_NATIVE_LANES=0)"); } } }
      if (showing){
        int over123=0, do123=0;
        if (!have_lanes && !lanes_shown && lp_other) do123=0;               /* AA_TBT_NATIVE_LANES=1: left to AppNavi's lane strip */
        else {
          int changed = memcmp(s123,l123,8)!=0;
          if ((bar_valid || (!native && lp_seen)) && ov(ID_BAR,l123,w123,hb,hsnd)){ over123=1; over_stat(1,hb,hsnd);
            if (!native && lp_seen && !have_lanes && lp_log<20){ lp_log++; logf_("nav-follow: another app (AppNavi) sent a lane point in 0x123 [%02X %02X %02X %02X ..] - ours re-sent (no lanes from the phone for this step; AA_TBT_NATIVE_LANES=0)",hb[0],hb[1],hb[2],hb[3]); } }
          if (over123) do123=1;
          else if (changed && !(s123[7]==0 && !bar_valid && !have_lanes)) do123=1;
          else if (bar_valid && refresh_ms>0 && cyc-t123>=refresh_ms) do123=1; }
        if (do123){
          char d[24], wd[160]; unsigned dm=((unsigned)s123[0]<<8)|s123[1];
          if (lunit==0) snprintf(d,sizeof d,"%u m",dm); else snprintf(d,sizeof d,"%u.%u km",dm,s123[2]>>4);
          if (have_lanes) snprintf(wd,sizeof wd,"nav-follow lane point %s (0x123 bytes 0-2, with our lanes)%s",d,s123[7]?" + bar":"");
          else snprintf(wd,sizeof wd,"nav-follow bar");
          if (!tx(ID_BAR,s123,wd,1)){ memcpy(l123,s123,8); w123=wall_ms(); t123=cyc; bar_valid = s123[7]!=0 || s123[0]!=0xFF; } }
        if (lanes_act || (lover && !native)){
          int lchg = memcmp(lp,llanes,LANE_TP_N) || !lanes_sent;
          if (lchg || ((over123 || lover) && have_lanes) || (lover && !have_lanes)){
            char wl[240];
            if (have_lanes) snprintf(wl,sizeof wl,"nav-follow lanes %s (phone %s)%s",ldesc,n.lanes,!lchg?" - re-sent: AppNavi overwrote the lane point":"");
            else snprintf(wl,sizeof wl,"nav-follow lanes cleared (F1 + 80 x 00, AppNavi's empty payload): %s",lover&&!lchg?"another app's lane strip was over ours (AA_TBT_NATIVE_LANES=0)":lane_why);
            if (!tx_lanes(lp,wl,1)){ lanes_sent=1; memcpy(llanes,lp,LANE_TP_N); lanes_shown=have_lanes; w_lanes=wall_ms(); } } }
        else lanes_shown=0; }
      /* 0x1E7 destination distance + ETA */
      if (n.dest_m<0 || (n.eta_hh<0 && n.eta_s<0)){
        if (showing && !destlog){ destlog=1;
          logf_("nav-follow: destination page: no destination distance + ETA from the phone (dest_m %ld, eta_s %ld, ETA clock %s) -> 0x1E7 not sent, "
                "that page stays blank%s",n.dest_m,n.eta_s,n.eta_hh>=0?"yes":"none",
                n.dest_m<0?" (the old AAP 1.5 turn messages 0x8004/0x8005 carry no destination; it comes only in the rich 0x8006/0x8007 = AA_TBT_VER16)":""); } }
      else {
        int hh=n.eta_hh, mm=n.eta_mm;
        if (hh<0){ time_t t=(time_t)(wall_ms()/1000+n.eta_s); struct tm tm; localtime_r(&t,&tm); hh=tm.tm_hour; mm=tm.tm_min; }
        uint8_t fd[8]; dest_frame_hm((unsigned long)n.dest_m,imp,hh,mm,fd);
        int remain = setting_int("AA_TBT_ETA",2)==2 && n.eta_s>=0 && n.eta_s<100*3600L;   /* AppNavi on this car: remaining time */
        if (remain){ fd[1]=(uint8_t)(n.eta_s/3600); fd[2]=(uint8_t)((n.eta_s%3600)/60); fd[6]=0x0A; }
        if (appnavi){ uint8_t d3=l115[3]; if (d3!=0xFF && (!memcmp(l115,NAV_NOTURN,8) || !memcmp(l115,NAV_CLEAR,8))) d3=0; fd[3]=d3; }   /* AppNavi repeats the turn direction */
        int over7=0; if (l1E7[0] && ov(ID_DEST,l1E7,w1E7,hb,hsnd)){ over7=1; over_stat(2,hb,hsnd); }
        if (memcmp(fd,l1E7,8) || over7 || (refresh_ms>0 && cyc-t1E7>=(refresh_ms>3000?refresh_ms:3000))){ char wd[120];
          char dsh[32]=""; if (imp){ char t[24]; disp_str(t,sizeof t,((unsigned long)fd[4]<<8)|fd[5],fd[0]>>4,fd[0]&0x0F); snprintf(dsh,sizeof dsh," (shows %s)",t); }
          if (remain) snprintf(wd,sizeof wd,"nav-follow destination %ld m%s, %d:%02d to go (remaining-time mode, as AppNavi)",n.dest_m,dsh,fd[1],fd[2]);
          else snprintf(wd,sizeof wd,"nav-follow destination %ld m%s ETA %02d:%02d",n.dest_m,dsh,hh,mm);
          if (!tx(ID_DEST,fd,wd,1)){ memcpy(l1E7,fd,8); w1E7=wall_ms(); t1E7=cyc; } } }
      /* street text: classic = while an arrow is shown; AppNavi mode = only in the near phase (cleared with an empty F0 after) */
      int textok = showing && !textoff, street_now = arrow_up && (!appnavi || sm.near);
      if (appnavi && !street_now && showing && street_shown){
        if (!tx_tp(ID_TP_TEXT,TP_STREET_EMPTY,3,"nav-follow street cleared (empty F0: near phase over, as AppNavi)",1)){ lst[0]=0; street_shown=0; } }
      if (street_now && textok && n.road[0] && (strcmp(n.road,lst) || (refresh_ms>0 && cyc-tst>=(refresh_ms>5000?refresh_ms:5000)))){
        uint8_t t[84]; int k=utf8_tp(t,1,n.road); int rc=tx_tp(ID_TP_TEXT,t,k,"nav-follow street (phone)",1);
        if (!rc){ snprintf(lst,sizeof lst,"%s",n.road); street_shown=1; textoff=0; tst=cyc; }
        else { textoff=0; if (rc!=4){ logf_("nav-follow: street text failed (rc %d) - text off for this guidance",rc); textoff=1; } } }
      textok = showing && !textoff;
      /* TBT list (AppNavi mode, AA_TBT_LIST=1): 0x507 / 0x3CA distances + TP F2 icons and the road of item 1 */
      /* 3D-High: no 0x507/0x3CA list (next's untested 0x63E translation) - the TBT card and the AA_TBT_HUD_LIST experiment
         below replace it (Oldcustard 9f50f1c / 2182193, matched to the IONIQ 6's own frames) */
      int list_on = appnavi && setting_int("AA_TBT_LIST",1)!=0 && !g_fam3d && !g_cls3d;
      if (list_on && list_mode!=1){ list_mode=1; logf_("nav-follow: TBT list (0x507/0x3CA + TP F2) %s","ON: item 1 = the next maneuver; items 2/3 from CarPlay, or the next stops with AA_TBT_LIST_WAYPOINTS=1 (Android Auto sends one step)"); }
      if (!list_on && list_mode!=0){ list_mode=0; logf_("nav-follow: TBT list (0x507/0x3CA + TP F2) %s","OFF (AA_TBT_LIST=0 or AA_TBT_APPNAVI=0)"); }
      if (showing && (names_shown || list_shown || list_mode==1)){
        uint8_t f507[8], f3CA[8], nm[84]; int nn=3; litem_t it[2]={{-1,0,-1},{-1,0,-1}};
        memcpy(f507,LIST_EMPTY,8); memcpy(f3CA,LIST_EMPTY,8); memcpy(nm,TP_NAMES_EMPTY,3);
        if (list_mode==1){
          if (n.src==1){ int wpm = setting_int("AA_TBT_LIST_WAYPOINTS",0)==1;
            if (wp_mode!=wpm){ wp_mode=wpm; logf_("nav-follow: TBT list items 2/3 = %s",wpm?"the next stops still ahead (AA_TBT_LIST_WAYPOINTS=1; icons 72 stop / 6D charger / 71 destination, distance from the previous item)":"none (Android Auto sends one step; AA_TBT_LIST_WAYPOINTS=0)"); }
            if (wpm && n.dist>=0 && n.wps[0]){
              long wm[8]; int nw=0; const char *p=n.wps;
              while (nw<8){ char *e; long v=strtol(p,&e,10); const char *s2;
                if (e==p || *e!='/' || !(s2=strchr(e+1,'/'))) break;
                const char *sc=strchr(p,';'); if (!sc){ wm[nw++]=v; break; }
                if (sc<s2) break;
                wm[nw++]=v; p=sc+1; if (!*p) break; }
              int cnt = n.ndest>=1 ? n.ndest : nw, k=0; long prev=n.dist;
              for (int i=0; i<nw && k<2; i++){ long m=wm[i]; if (m<0) continue; long d=m-prev; if (d<=49) continue;
                const char *f=n.dchg; int ok2=1; for (int j=0;j<i && ok2;j++){ const char *q=strchr(f,'|'); if (!q) ok2=0; else f=q+1; }
                it[k].icon = (ok2 && *f && *f!='-' && *f!='|') ? 0x6D : (i!=cnt-1 ? 0x72 : 0x71);
                it[k].d=d; it[k].stop=i; k++; prev=m; } } }
          else if (n.src==2 && n.d2_m>=0){                                   /* CarPlay: its 2nd / 3rd maneuver */
            aanav_t x=n; arrow_t a2, a3; x.mv=n.mv2; x.angle=n.angle2;
            if (aa_arrow(&x,rb_on,appnavi,&a2)){ it[0].d=n.d2_m; it[0].icon=a2.tf;
              if (n.d3_m>=0){ x.mv=n.mv3; x.angle=n.angle3; if (aa_arrow(&x,rb_on,appnavi,&a3)){ it[1].d=n.d3_m; it[1].icon=a3.tf; } } } }
          if (list_icon && !(l115[0]==0x08||l115[0]==0x09||l115[0]==0x02)){
            f507[0]=(uint8_t)((l115[6]&0xF0)|(l115[7]&0x0F)); f507[2]=l115[4]; f507[3]=l115[5];
            if (it[0].d>=0){ unsigned w2,u2,t2; list_dist(it[0].d,&w2,&u2,&t2);
              f507[1]=(uint8_t)((t2<<4)|0x0F); f3CA[1]=(uint8_t)((t2<<4)|u2); f507[4]=(uint8_t)(w2>>8); f507[5]=(uint8_t)w2;
              if (it[1].d>=0){ unsigned w3,u3,t3; list_dist(it[1].d,&w3,&u3,&t3); f507[1]=(uint8_t)((t2<<4)|t3); f507[6]=(uint8_t)(w3>>8); f507[7]=(uint8_t)w3; } }
            f3CA[0]=f507[0]; memcpy(f3CA+2,f507+2,6); }
          if (memcmp(f507,LIST_EMPTY,8)){
            uint8_t t[84]; int k=utf8_tp(t,1,n.road)-3; if (k>0x48) k = (t[0x49]>=0xD8 && t[0x49]<0xDC) ? 0x46 : 0x48;   /* never split a surrogate pair */
            nm[0]=0xF2; nm[1]=(uint8_t)(it[0].icon ? (it[1].icon ? 3 : 2) : 1); nm[2]=list_icon; nm[3]=it[0].icon; nm[4]=it[0].icon?it[1].icon:0;
            memcpy(nm+5,t+1,(size_t)k); nm[5+k]=nm[6+k]=nm[7+k]=0; nn=k+8; } }
        if ((memcmp(f507,l507,8) || memcmp(f3CA,l3CA,8)) && (list_shown || memcmp(f507,LIST_EMPTY,8))){
          char x[128]="", wd[240];
          if (it[0].d<0) snprintf(x,sizeof x," (items 2/3 none)");
          else { size_t l=(size_t)snprintf(x,sizeof x,"; item 2: icon %02X, %ld m after it",it[0].icon,it[0].d);
            if (it[0].stop>=0 && l<sizeof x) l+=(size_t)snprintf(x+l,sizeof x-l," (stop %d)",it[0].stop+1);
            if (it[1].d>=0 && l<sizeof x){ l+=(size_t)snprintf(x+l,sizeof x-l,"; item 3: icon %02X, %ld m after that",it[1].icon,it[1].d);
              if (it[1].stop>=0 && l<sizeof x) snprintf(x+l,sizeof x-l," (stop %d)",it[1].stop+1); } }
          if (!memcmp(f507,LIST_EMPTY,8)) snprintf(wd,sizeof wd,"nav-follow TBT list empty (all FF, as AppNavi with no turn)");
          else if (!(f507[0]>>4)) snprintf(wd,sizeof wd,"nav-follow TBT list item 1: icon %02X, %u m%s",list_icon,((unsigned)f507[2]<<8)|f507[3],x);
          else snprintf(wd,sizeof wd,"nav-follow TBT list item 1: icon %02X, %u.%u km%s",list_icon,((unsigned)f507[2]<<8)|f507[3],f507[0]&0x0F,x);
          if (!tx(ID_LIST1,f507,wd,1) && !tx(ID_LIST2,f3CA,"nav-follow TBT list frame 2 (0x3CA)",1)){ memcpy(l507,f507,8); memcpy(l3CA,f3CA,8); list_shown = memcmp(f507,LIST_EMPTY,8)!=0; } }
        int nempty = nn==3;
        /* names: after the 0x49B gap of a street sent in this cycle; a new item is preceded by F2 00 00 (AppNavi order) */
        if (last_id[5]<cyc && (nn!=lnames_n || memcmp(nm,lnames,(size_t)nn))){
          if (nempty && lnames_n<0 && !names_shown) names_shown=0;
          else if (!nempty && lnames_n!=3){
            if (!tx_tp(ID_TP_TEXT,TP_NAMES_EMPTY,3,"nav-follow TBT list names cleared before the new item (F2 00 00, AppNavi order)",1)){ lnames_n=3; memcpy(lnames,TP_NAMES_EMPTY,3); } }
          else {
            const char *wd = nempty ? "nav-follow TBT list names empty (F2 00 00)" : nm[1]>1 ? "nav-follow TBT list names: item 1-3 icons + item 1 road (phone)" : "nav-follow TBT list names: item 1 icon + road (phone)";
            if (!tx_tp(ID_TP_TEXT,nm,nn,wd,1)){ memcpy(lnames,nm,(size_t)nn); lnames_n=nn; names_shown=!nempty; } } } }
      /* 3D-High TBT list 0x63E (HUD experiment, AA_TBT_HUD_LIST=1; Oldcustard 9f50f1c) in AppNavi's shape: entry 1 = exactly the
         arrow's distance as shown (metres, or T1 + whole km), entries 2/3 ff ff; all-FF when the manoeuvre is passed */
      if (hud && showing){
        uint8_t fl[8]; int want=0; char wl[160];
        if (has){ memset(fl,0xFF,8); fl[0]=(uint8_t)((sm.dt<<4)|sm.du); fl[1]=(uint8_t)(ar.tf==NAV_DEST_CODE?0xFF:0); fl[2]=(uint8_t)(sm.dw&0xFF); fl[3]=(uint8_t)((sm.dw>>8)&0xFF); want=1;
          char lsh[24]; disp_str(lsh,sizeof lsh,sm.dw,sm.du,sm.dt);
          snprintf(wl,sizeof wl,"nav-follow TBT list 0x63E (this manoeuvre %s, none after; AppNavi list shape)",lsh); }
        else if (rst && g_hudlist_on){ memcpy(fl,HUDLIST_CLEAR,8); want=1; snprintf(wl,sizeof wl,"nav-follow TBT list cleared (0x63E all-FF, manoeuvre passed, as AppNavi)"); }
        if (want && memcmp(fl,lhud,8) && !tx(ID_HUDLIST,fl,wl,1)){ memcpy(lhud,fl,8); g_hudlist_on = memcmp(fl,HUDLIST_CLEAR,8)!=0; }
        if (!has && rst && g_pat_on && !tx(ID_PATTERN,PAT_CLEAR,"nav-follow junction pattern cleared (0x642 all-FF, manoeuvre passed, as AppNavi)",1)) g_pat_on=0; }
      /* 3D-High TBT card (AA_TBT_CARDS=1, Oldcustard 2182193): AppNavi's turn card (TP F2), which the HUD mirrors. AppNavi sends
         F2 00 00 00 first and the card 0.2-0.5 s later; AA gives one step, so one card: the far arrow code + the road */
      if (g_fam3d && showing && !card_off && setting_int("AA_TBT_CARDS",1)==1){
        uint8_t cw[84]; int cn=0;
        if (has && arrow_up) cn=card_tp(cw,ar.tf,n.road);
        int differs = cn ? (cn!=lcardn || memcmp(cw,lcard,(size_t)cn)) : g_card_on;
        if (!has && arrow_up) differs=0;                         /* grace / hold: the card stays with the held arrow */
        if (!differs) card_stage=0;
        else if (card_stage==0 || !cn){                          /* step 1 (or a passed manoeuvre): the clear */
          int r=tx_tp(ID_TP_TEXT,TP_CARD_EMPTY,4,cn?"nav-follow TBT card cleared before the next (F2 00 00 00, as AppNavi)":"nav-follow TBT card cleared (manoeuvre passed)",1);
          if (!r){ g_card_on=0; lcardn=0; card_stage=cn?1:0; t_card=cyc; }
          else if (r==3 || r==8){ card_off=1; logf_("nav-follow: TBT card refused (rc %d) - cards off for this run",r); } }
        else if (cyc-t_card>=200){                               /* step 2: the card */
          char wc[200], hb2[40]; snprintf(wc,sizeof wc,"nav-follow TBT card (F2: code %02X '%s', AA_TBT_CARDS)",ar.tf,hide_name(n.road,hb2));
          int r=tx_tp(ID_TP_TEXT,cw,cn,wc,1);
          if (!r){ memcpy(lcard,cw,(size_t)cn); lcardn=cn; g_card_on=1; card_stage=0;
            if (!rstart_sent && setting_int("AA_TBT_4DF",0)==1){ rstart_sent=1;
              tx(ID_RSTART,RSTART,"nav-follow route start 0x4DF (00 00 08 00 .., AppNavi after its first card; AA_TBT_4DF)",1); } }
          else if (r==3 || r==8){ card_off=1; logf_("nav-follow: TBT card refused (rc %d) - cards off for this run",r); } } }
      /* the follow summary for the hub (AA page / CAN TX log card): what the cluster is being shown right now */
      { char d[80]="";
        if (n.dest_m>=0) { char e[16]=""; if (n.eta_hh>=0) snprintf(e,sizeof e," arrive %02d:%02d",n.eta_hh,n.eta_mm); snprintf(d,sizeof d," \xC2\xB7 destination %.1f km%s",n.dest_m/1000.0,e); }
        if (!memcmp(l115,NAV_NOTURN,8)) { snprintf(g_fstate,sizeof g_fstate,"noturn"); snprintf(g_fsum,sizeof g_fsum,"route shown, no turn yet (phone: %s)%s",n.mv==1?"depart":"no arrow for this step",d); }
        else if (l115[0]==0x08) { snprintf(g_fstate,sizeof g_fstate,"noturn"); snprintf(g_fsum,sizeof g_fsum,"guiding, no arrow for this step (cleared)%s",d); }
        else { snprintf(g_fstate,sizeof g_fstate,"showing"); snprintf(g_fsum,sizeof g_fsum,"showing: %.70s%s",w[0]=='n'&&!strncmp(w,"nav-follow ",11)?w+11:"last arrow",d); }
        if (n.src==2){ char t[200]; snprintf(t,sizeof t,"CarPlay (untested) - %s",g_fsum); snprintf(g_fsum,sizeof g_fsum,"%s",t); } }
      if (textok && n.dest_name[0] && (strcmp(n.dest_name,ldn) || (refresh_ms>0 && cyc-tdn>=(refresh_ms>5000?refresh_ms:5000)))){
        uint8_t t[84]; int k=utf8_tp(t,2,n.dest_name); int rc=tx_tp(ID_TP_TEXT,t,k,"nav-follow destination name (phone)",1);
        textoff=0;
        if (!rc){ snprintf(ldn,sizeof ldn,"%s",n.dest_name); tdn=cyc; }
        else if (rc!=4){ logf_("nav-follow: destination text failed (rc %d) - text off for this guidance",rc); textoff=1; } }
      over_summary(0);
    } else {
      g_cur_src=0;
      char wk[400]; snprintf(wk,sizeof wk,"%s",why); { char *ra=strstr(wk," (record age"); if (ra) *ra=0; }   /* the age changes every cycle: not a new reason */
      if (strcmp(lastwhy,wk) || showing){ logf_("nav-follow: %s%s",showing?(g_carnav?"STOP (yield, no clear): ":"STOP -> CLEAR: "):"idle, nothing sent: ",why); snprintf(lastwhy,sizeof lastwhy,"%s",wk);
                                 snprintf(g_state,sizeof g_state,"nav-follow idle"); write_status(why); }
      snprintf(g_fstate,sizeof g_fstate,"idle");
      snprintf(g_fsum,sizeof g_fsum,"waiting: %s",g_carnav?"the car's own navigation is guiding (it owns the cluster)"
               : !n.ok_rec?(n.src==2?"no CarPlay record (CarPlay not connected?)":"no phone record (Android Auto not connected?)")
               : !n.active?(n.src==2?"no guidance in CarPlay":"no guidance in Maps")
               : (n.src==2?cp_enabled():setting_on())?"car / record check failed":"switched off");
      if (showing){
        over_summary(1);
        g_arrived = g_fam3d && l115[0]==NAV_DEST_CODE && dest_last>=0 && dest_last<=DEST_ARRIVE_M && cyc-t_dest<15000;
        if (g_carnav) logf_("nav-follow: YIELD to the car's own navigation (AA_NAV_FOCUS) - no clear: AppNavi's frames replace ours");
        else follow_clear("interlock lost",setting_int("AA_TBT_APPNAVI",1)!=0,bar_valid,street_shown,list_shown,names_shown,lanes_shown);
        showing=0; ldn[0]=lst[0]=0; memset(l1E7,0,8); memset(l123,0,8); memset(l115,0,8);
        memcpy(llanes,LANE_CLEAR,LANE_TP_N); lanes_sent=0; lanes_shown=0; lnames_n=-1; memcpy(l507,LIST_EMPTY,8); memcpy(l3CA,LIST_EMPTY,8);
        names_shown=0; list_shown=0; street_shown=0; bar_valid=0; dest_last=-1; lcardn=0; card_stage=0; rstart_sent=0; memset(lhud,0,8); rst=0; }
      else if (g_rs_on && !g_carnav) clear3d();                    /* route state stood without an arrow */
      sm.have=0; arrow_up=0;
      if (lockheld){ lock_release(); lockheld=0; } }
    if (g_pcsum[0] && !strstr(g_fsum,"manual timer")){ size_t l=strlen(g_fsum); snprintf(g_fsum+l,sizeof g_fsum-l," \xC2\xB7 %s",g_pcsum); }
    if (strcmp(lsum,g_fsum) || cyc-tstat>=2000){ snprintf(lsum,sizeof lsum,"%s",g_fsum); tstat=cyc; write_status(g_follow_why); }   /* hub heartbeat */
    navi_mute(showing && setting_int("AA_NAVI_MUTE",1)==1);
    /* Between cycles (Oldcustard 9fe2273, extended to 2D and the lane strip): the cluster shows the LAST frame it got, so
       another app's frame blanks ours until we send again. Only the capture files are polled here (every 50 ms) and ours is
       re-sent the moment it was replaced: 2D as soon as that ID's own gap allows (gaps unchanged), 3D-High at the
       re-assert gap (REACT_GAP_MS, <= REACT_MAX_S per second). */
    { long left = 500-(mono_ms()-cyc); uint8_t hb[8]; char hs[64];
      while (left > 30 && !g_stop){
        if (!showing || !lockheld){ sleep_ms(left); break; }
        sleep_ms(left>50?50:left); left = 500-(mono_ms()-cyc);
        int native = setting_int("AA_TBT_NATIVE_LANES",0)==1;
        long t0=mono_ms(); int k=0;
        if (ov(ID_NAV,l115,w115,hb,hs)) k=1;
        else if (bar_valid && !(native && lp_state==1) && ov(ID_BAR,l123,w123,hb,hs) && (!native || (hb[0]==0xFF && hb[1]==0xFF))) k=2;   /* native: AppNavi's lane point wins */
        else if (!native && !bar_valid && ov(ID_BAR,l123,w123,hb,hs) && !(hb[0]==0xFF && hb[1]==0xFF)) k=2;
        else if (lanes_sent && (lanes_shown || !native) && lane_over(w_lanes,llanes,hb,hs)) k=3;
        else if (l1E7[0] && ov(ID_DEST,l1E7,w1E7,hb,hs)) k=4;
        if (!k) continue;
        uint16_t kid = k==1?ID_NAV : k==2?ID_BAR : k==3?ID_TP_LANE1 : ID_DEST;
        { aanav_t nn; char fw[400]; if (!follow_ok(&nn,fw,sizeof fw)){ sleep_ms(500-(mono_ms()-cyc)); break; } }   /* guidance ended: the next cycle clears */
        g_fast = g_fam3d;
        if (!gap_ready(kid) || (g_fam3d && !react_ok())){ g_fast=0; continue; }   /* next poll */
        if (k<=2) over_stat(k-1,hb,hs); else if (k==4) over_stat(2,hb,hs);
        int r=1;
        if (k==1){ if (!(r=tx(ID_NAV,l115,"nav-follow RE-ASSERT: another app's frame replaced ours on the cluster",1))){ w115=wall_ms(); t115=mono_ms(); } }
        else if (k==2){ if (!(r=tx(ID_BAR,l123,"nav-follow RE-ASSERT bar / lane point: another app's frame replaced ours",1))){ w123=wall_ms(); t123=mono_ms(); } }
        else if (k==3){ if (!(r=tx_lanes(llanes,lanes_shown?"nav-follow RE-ASSERT lanes: another app's lane strip replaced ours":"nav-follow RE-ASSERT lanes cleared (F1 + 80 x 00): another app's lane strip (AA_TBT_NATIVE_LANES=0)",1))) w_lanes=wall_ms(); }
        else { if (!(r=tx(ID_DEST,l1E7,"nav-follow RE-ASSERT destination: another app's frame replaced ours",1))){ w1E7=wall_ms(); t1E7=mono_ms(); } }
        g_fast=0;
        if (!r){ g_react_n++; g_react_ms+=mono_ms()-t0; } }
      sleep_ms(500-(mono_ms()-cyc)); } }
  navi_mute(0);
  if (showing){ over_summary(1); logf_("nav-follow: %s -> CLEAR",g_stop?"signal":"time limit");
    follow_clear(g_stop?"SIGTERM":"end",setting_int("AA_TBT_APPNAVI",1)!=0,bar_valid,street_shown,list_shown,names_shown,lanes_shown); }
  else if (g_rs_on) clear3d();
  snprintf(g_fstate,sizeof g_fstate,"idle"); snprintf(g_fsum,sizeof g_fsum,"follower stopped");
  if (pc_on){ if (!pcheld && pclock_try()) pcheld=1; pc_relay_cancel(g_stop?"SIGTERM":"time limit"); }
  if (lockheld) lock_release();
  if (pcheld) pclock_release();
  { const char *wf=pcwant_path(); if (wf) unlink(wf); }
  if (!dry) unlink(P_FOLLOWPID);
  if (g_react_n) logf_("nav-follow: %d re-asserts between cycles (another app's frame replaced ours; mean cost %ld ms)",g_react_n,g_react_ms/g_react_n);
  logf_("nav-follow: END (%s)",sent?"guidance was shown":"nothing was sent");
  if (pc_ldt>=0) sent=1;
  snprintf(g_state,sizeof g_state,"idle"); write_status(g_follow_why);
  return sent?0:4; }

/* ------------------------------------------------------------------ Inster preconditioning (vendor AppNavi 2D frames) */
static void pc_st(uint8_t d[8], int st, int cn){ memset(d,0,8); d[0]=0xFF; d[3]=(uint8_t)(st&7); d[4]=(uint8_t)((cn&7)<<5); }
static void pc_dt(uint8_t d[8], unsigned D, unsigned T){ memset(d,0,8); d[0]=0xFF; if (D>0x7FF) D=0x7FF; if (T>0x3FF) T=0x3FF;
  d[5]=(uint8_t)(D>>3); d[6]=(uint8_t)(((D&7)<<5)|((T>>5)&0x1F)); d[7]=(uint8_t)((T&0x1F)<<3); }
static int pc_cancel(int need_il){ /* AppNavi order (hu_can_tx): 0x558 invalid first, 0x227 0/0 ~160 ms later */
  int rc=tx(ID_PCDT,PC_DT_INV,"precond 0x558 invalid (7FF km / 3FF min)",need_il); sleep_ms(160);
  int r2=tx(ID_PCST,PC_CANCEL,"precond CANCEL (0x227 status 0 / connector 0 = AppNavi guidance-cancel)",need_il);
  return rc?rc:r2; }
/* AppNavi behaviour mirrored: ONE 0x227 status frame per event, then 0x558 every <period> s (vendor >= 5001 ms) while
   "guiding". Our extras: optional re-send of the status every <restat> s (0 = vendor: once), duration cap 30 min.
   LIVE UPDATE (night, the maintainer: "a START after another START ... updates the params being sent"): with a parameter
   dir (precond-params, the hub page) the run re-reads the page's picks once a second, exactly as AppNavi behaves on a route:
     - km / min changed      -> the NEXT 0x558 carries the new values (sent at once, >= 1 s rate limit); NO 0x227, NO cancel
                                (in AppNavi a changing distance/time is not a route event: 0x558 only)
     - status / connector    -> ONE new 0x227 (as AppNavi on a route change / new destination), no cancel in between;
                                status 1 (no station) -> 0x227 1/0 + ONE 0x558 invalid, no periodic 0x558 (vendor cs_previous)
     - START tapped again    -> the tap writes P_PCUPD instead of killing us: re-read everything incl. period + duration and
                                restart the duration timer (still capped at 30 min per update)
   Every frame still goes through tx(): hard allowlist, payload rules, PARKED interlock, rate limits, log. STOP = SIGTERM ->
   the vendor cancel, as before. */
static const char *P_PCUPD = "/tmp/.ndg_cantx.pc_update";
typedef struct { long st, cn, km, mn, per, dur, rs; } pcp_t;
static int newest(const char *dir, const char *pfx, char *out, size_t on);
static int pc_valid(long st, long cn, long km, long mn, long per, long rs){
  return (st==1||st==2) && cn>=0 && cn<=3 && !(st==1&&cn) && km>=0 && km<=2047 && mn>=0 && mn<=1023 && per>=1 && per<=60 && rs>=0 && rs<=600; }
static int pc_read(const char *dir, pcp_t *p){
  const char *gr[13]={"ps_","pc_","pk3_","pk2_","pk1_","pk0_","pt3_","pt2_","pt1_","pt0_","pp_","pd_","pr_"}; long g[13]; char x[16];
  for (int k=0;k<13;k++){ if (newest(dir,gr[k],x,sizeof x)<0) return -1; char *e; g[k]=strtol(x,&e,10); if (e==x||*e) return -1; }
  p->st=g[0]; p->cn=g[1]; p->km=g[2]*1000+g[3]*100+g[4]*10+g[5]; p->mn=g[6]*1000+g[7]*100+g[8]*10+g[9]; p->per=g[10]; p->dur=g[11]; p->rs=g[12];
  return pc_valid(p->st,p->cn,p->km,p->mn,p->per,p->rs) ? 0 : -2; }
/* the START-again token (written by 53-precond-start when a run is already active); "" = none / unchanged */
static int pc_upd_take(char *tok, size_t tn){
  const char *pu=P_PCUPD; if (dry){ if (!getenv("NDG_PCUPD")) return 0; pu=getenv("NDG_PCUPD"); }   /* dry-run touches no real file */
  FILE *f=fopen(pu,"r"); if (!f) return 0; char b[80]=""; if (!fgets(b,sizeof b,f)) b[0]=0; fclose(f); unlink(pu);
  b[strcspn(b,"\r\n")]=0; sanitize(b); snprintf(tok,tn,"%s",b[0]?b:"?"); return 1; }
static const char *CONN_NAME[4]={"none","AC","DC","ultra"};
static int pc_run(int st, int cn, unsigned km, unsigned mn, int period, int dur_s, int restat, const char *pdir){
  if (!pc_valid(st,cn,km,mn,period,restat)){ logf_("REFUSED precond: bad parameters"); return 8; }
  if (dur_s<10) dur_s=10; if (dur_s>1800) dur_s=1800;
  if (!dry){ FILE *f=fopen(P_HOLDPID,"w"); if (f){ fprintf(f,"%d\n",(int)getpid()); fclose(f); } }
  { char t[80]; pc_upd_take(t,sizeof t); }                 /* a stale token from an earlier run must not count */
  logf_("precond: status %d connector %d, %u km / %u min, 0x558 every %d s, status re-send %s, for %d s, then CANCEL%s", st, cn, km, mn, period, restat?"on":"off (vendor: once)", dur_s,
        pdir?"; live: km/min/connector/status re-read every 1 s, START again = update (no cancel)":"");
  long t0=mono_ms(), end=t0+dur_s*1000L, lst=-1000000, ldt=-1000000, nchk=t0+1000, nst=0; int rc=0, n=0, sent=0, need227=0, inv1=0, nupd=0;
  uint8_t s8[8], d8[8]; pc_st(s8,st,cn); pc_dt(d8,km,mn);
  while (!g_stop && mono_ms()<end){
    long now=mono_ms();
    if (pdir && now>=nchk){ nchk=now+1000; pcp_t p; char tok[80]=""; int upd=pc_upd_take(tok,sizeof tok); int r=pc_read(pdir,&p);
      if (r<0){ if (upd) logf_("precond live: UPDATE %s ignored: parameter files %s - the run keeps %u km / %u min",tok,r==-1?"missing":"out of range",km,mn); }
      else {
        if (p.st!=st || p.cn!=cn){ logf_("precond live: status %d conn %d -> %ld conn %ld (%s): ONE new 0x227, no cancel (AppNavi: route change)",st,cn,p.st,p.cn,CONN_NAME[p.cn&3]);
          st=(int)p.st; cn=(int)p.cn; pc_st(s8,st,cn); need227=1; inv1=0; }
        if ((unsigned)p.km!=km || (unsigned)p.mn!=mn){ logf_("precond live: 0x558 now %ld km / %ld min (was %u / %u): next 0x558 at once, no 0x227",p.km,p.mn,km,mn);
          km=(unsigned)p.km; mn=(unsigned)p.mn; pc_dt(d8,km,mn); ldt=-1000000; }
        if (upd){ int nd=(int)p.dur*60; if (nd<10) nd=10; if (nd>1800) nd=1800; period=(int)p.per; restat=(int)p.rs; end=now+nd*1000L; nupd++;
          logf_("precond live: UPDATE %s (START again #%d): status %d conn %d %u km / %u min, 0x558 every %d s, timer restarted: %d s more, then CANCEL",tok,nupd,st,cn,km,mn,period,nd); } } }
    if (n==0 || need227 || (restat && now-lst>=restat*1000L)){ lst=now; need227=0; char w[80]; snprintf(w,sizeof w,"precond 0x227 status %d conn %d #%d",st,cn,++n);
      if ((rc=tx(ID_PCST,s8,w,1))) break; sent=1; sleep_ms(130); }    /* AppNavi thread: 10 ms + 120 ms between queued frames */
    if (st==1){ if (!inv1){ inv1=1; if ((rc=tx(ID_PCDT,PC_DT_INV,"precond 0x558 invalid (status 1 = no station on route: vendor sends no km/min)",1))) break; sent=1; ldt=mono_ms(); } }
    else if (now-ldt>=period*1000L){ ldt=mono_ms(); char w[80]; snprintf(w,sizeof w,"precond 0x558 %u km %u min",km,mn); if ((rc=tx(ID_PCDT,d8,w,1))) break; sent=1; }
    snprintf(g_state,sizeof g_state,"precond %s %u km/%u min %ld/%d s",st==2?CONN_NAME[cn&3]:"no-station",km,mn,(mono_ms()-t0)/1000,(int)((end-t0)/1000));
    if (now>=nst){ nst=now+1000; write_status(il_last); }   /* the page shows "running" + the live values (status 1 sends no periodic frame) */
    sleep_ms(250);
  }
  int rc2;
  if (rc==4 && !sent){ logf_("not PARKED before any precond frame: nothing sent"); rc2=4; }
  else if (rc==4){ logf_("interlock lost: ONE vendor CANCEL frame (exempt), then stop"); tx(ID_PCST,PC_CANCEL,"precond CANCEL on leaving PARKED (1/1, interlock-exempt)",0); rc2=4; }
  else rc2=pc_cancel(1);
  if (!dry) unlink(P_HOLDPID);
  snprintf(g_state,sizeof g_state,"idle"); write_status(il_last);
  return rc?rc:rc2; }

/* ------------------------------------------------------------------ battery preconditioning timer (both builds) */
typedef struct { long cn, mn, km; char tok[48]; } ptreq_t;
static int pt_read(const char *f, ptreq_t *r){
  FILE *x=fopen(f,"r"); if (!x) return -1; char b[160]=""; if (!fgets(b,sizeof b,x)) b[0]=0; fclose(x);
  char tk[48]=""; if (sscanf(b,"%ld %ld %ld %47s",&r->cn,&r->mn,&r->km,tk)<4) return -1; sanitize(tk); snprintf(r->tok,sizeof r->tok,"%s",tk);
  return (r->cn>=0 && r->cn<=3 && r->mn>=1 && r->mn<=60 && r->km>=1 && r->km<=300) ? 0 : -2; }
/* the maintainer: when the manual timer ends and the AA/Maps relay still wants preconditioning, the relay takes over.
   Only if a live nav-follow refreshed its want file in the last 3 s. Returns 1 = the relay took the handoff (no cancel). */
static int pc_handback(const char *ppf){
  const char *wf=pcwant_path(), *hf=pchand_path(); if (!wf || !hf) return 0;
  /* the relay must be ALIVE and LOOPING: its want file has to be rewritten after this moment (it does so every 500 ms).
     At unplug every CANService gets SIGTERM at once; a dying follower stops refreshing -> no handoff -> we cancel. */
  long t0=wall_ms(); struct stat st; int fresh=0;
  for (int i=0;i<8 && !fresh;i++){ sleep_ms(100);
    if (stat(wf,&st)==0 && (long)st.st_mtim.tv_sec*1000L + st.st_mtim.tv_nsec/1000000 > t0) fresh=1; }
  if (!fresh || !pidfile_alive(wf,"nav-follow")) return 0;
  if (ppf) unlink(ppf);                                  /* the relay must see the timer gone */
  FILE *f=fopen(hf,"w"); if (!f) return 0; fprintf(f,"%d\n",(int)getpid()); fclose(f);
  pclock_release();                                      /* the relay sends under its own PC lock */
  for (int i=0;i<25;i++){ if (access(hf,F_OK)) return 1; sleep_ms(100); }
  if (unlink(hf)==0){ logf_("precond-timer: the Maps relay did not take the handoff within 2.5 s - withdrawn");
    if (lock_take_fd(&pclockfd,P_LOCK_PC,30)<0) logf_("precond-timer: PC lock busy after the withdrawn handoff - sending the cancel anyway (exempt)");
    return 0; }
  return 1; }                                            /* gone between the loop and unlink: taken */
static int pt_run(const char *reqf){
  ptreq_t q; int r=pt_read(reqf,&q);
  if (r<0){ logf_("REFUSED precond-timer: request %s %s (want: conn 0-3, min 1-60, km 1-300, token)",reqf,r==-1?"missing/unreadable":"out of range"); return 8; }
  g_ptimer=1;
  const char *ppf = !dry ? P_PTPID : getenv("NDG_PTPID");   /* dry-run writes a pid file only when a host test asks */
  if (ppf){ FILE *f=fopen(ppf,"w"); if (f){ fprintf(f,"%d\n",(int)getpid()); fclose(f); } }
  /* the PC channel only (turn-by-turn keeps the cluster). The pid file is written FIRST: a Maps relay holding the PC lock
     sees it within 500 ms and stands down (no cancel), then we get the lock. A CAN TX page test holds it longer -> BUSY. */
  if (lock_take_fd(&pclockfd,P_LOCK_PC,40)<0){ logf_("BUSY: %s is held (a CAN TX page precond test?) - stop it first",P_LOCK_PC); if (ppf) unlink(ppf); return 6; }
  logf_("precond-timer: %s connector, %ld km in %ld min, counting down; 0x558 every %.1f s; then the vendor CANCEL (request re-read every 1 s)",
        CONN_NAME[q.cn&3],q.km,q.mn,PC_PERIOD_MS/1000.0);
  long tsec = dry && getenv("NDG_PTSECS") ? atol(getenv("NDG_PTSECS")) : 0;   /* host tests only: total in s instead of min */
  int cn=(int)q.cn; long km0=q.km, tot=tsec>0?tsec*1000L:q.mn*60000L, t0=mono_ms(), ldt=-1000000, nchk=t0+1000, nst=0, capend=t0+3600000L;
  char tok[48]; snprintf(tok,sizeof tok,"%s",q.tok);
  int rc=0, sent=0, need227=1, nupd=0, done=0, nre=0; unsigned lkm=0, lmn=0; uint8_t s8[8], d8[8];
  long wst=0, tre=-100000;   /* wall time of our last 0x227; last contradiction re-send (mono) */
  while (!g_stop){
    long now=mono_ms();
    if (now>=capend){ logf_("precond-timer: 60 min cap reached"); break; }
    if (now>=nchk){ nchk=now+1000; ptreq_t p; if (pt_read(reqf,&p)==0 && strcmp(p.tok,tok)){
        snprintf(tok,sizeof tok,"%s",p.tok); nupd++;
        if (p.cn!=cn){ cn=(int)p.cn; need227=1; }
        km0=p.km; tot=tsec>0?tsec*1000L:p.mn*60000L; t0=now; ldt=-1000000;
        logf_("precond-timer: RE-TARGET #%d (%s): %s, %ld km in %ld min, countdown restarted, no cancel%s",nupd,tok,CONN_NAME[cn&3],p.km,p.mn,need227?", ONE new 0x227 (connector changed)":""); } }
    long rem=tot-(now-t0); if (rem<=0){ done=1; logf_("precond-timer: countdown finished (arrived)"); break; }
    unsigned mn=(unsigned)((rem+59999)/60000), km=(unsigned)((km0*rem+tot/2)/tot); if (km<1) km=1;
    if (need227){ need227=0; pc_st(s8,2,cn); char w[80]; snprintf(w,sizeof w,"precond-timer 0x227 status 2 conn %d (%s)",cn,CONN_NAME[cn&3]);
      if ((rc=tx(ID_PCST,s8,w,1))) break; sent=1; wst=wall_ms(); sleep_ms(130); ldt=-1000000; }
    /* as the Maps relay does: another app's route-state frame that contradicts our standing request (EV6, ultragain #4:
       AppNavi's 0x0C7 ff 00 00 20 "route active, no station" stopped the heater mid-countdown while our 0x4ED kept
       counting) -> re-send our 0x227, >= 1 s apart. 3D-High 0x0C7 with byte 0 = 00 is AppSetup's checkbox: ignored. */
    if (sent){ uint8_t hb[8], ow[8]; char snd[64]; long ht; uint16_t wid=wire_of(ID_PCST,s8,ow);
      int got = now-tre>=1000 && hu_last(hu_lo(wid),hb,&ht,snd,sizeof snd) && ht>wst+50;
      if (got){ if (snd[0] && g_busname[0]) got = strcmp(snd,g_busname)!=0; else got = !self_find(wid,hb,wall_ms(),3000,NULL); }
      if (got && memcmp(hb,ow,8) && !(wid==0x0C7 && hb[0]==0x00)){
        int st = wid==0x0C7 ? hb[3]>>5 : hb[3];
        if (st!=2){ char w[120]; tre=now; nre++;
          if (nre<=20) logf_("precond-timer: another app's route state 0x%03X [%02X %02X %02X %02X %02X %02X %02X %02X] (status %d) contradicts our request - re-sending ours (%d)",
                             wid,hb[0],hb[1],hb[2],hb[3],hb[4],hb[5],hb[6],hb[7],st,nre);
          snprintf(w,sizeof w,"precond-timer 0x227 status 2 RE-ASSERT (another app's route state contradicted it)");
          if ((rc=tx(ID_PCST,s8,w,1))) break; wst=wall_ms(); } } }
    if (mono_ms()-ldt>=PC_PERIOD_MS){ ldt=mono_ms(); pc_dt(d8,km,mn); char w[80]; snprintf(w,sizeof w,"precond-timer 0x558 %u km %u min",km,mn);
      if ((rc=tx(ID_PCDT,d8,w,1))) break; sent=1; lkm=km; lmn=mn; }
    snprintf(g_state,sizeof g_state,"ptimer %s %u km %u min left %ld s of %ld s",CONN_NAME[cn&3],lkm,lmn,rem/1000,tot/1000);
    if (now>=nst){ nst=now+1000; write_status(il_last); }
    sleep_ms(250);
  }
  int rc2=0;
  if (!sent) logf_("precond-timer: nothing was sent (%s) -> no cancel needed",rc==4?"TIMER interlock refused the first frame":(g_stop?"stopped":"ended"));
  else if (rc!=4 && pc_handback(ppf)) logf_("precond-timer: %s -> handed back to the Maps relay (it still wants preconditioning): no cancel, it sends its own 0x227 + 0x558",done?"done":(g_stop?"STOP":"ended"));
  else { logf_("precond-timer: %s -> the vendor CANCEL (exempt)",done?"done":(g_stop?"STOP":(rc==4?"interlock lost":"ended"))); rc2=pc_cancel(0); }
  if (ppf) unlink(ppf);
  pclock_release();
  snprintf(g_state,sizeof g_state,"idle"); write_status(il_last);
  return rc==4&&!sent ? 4 : (rc?rc:rc2); }

/* ------------------------------------------------------------------ modes */
static void cl_frame(uint8_t d[8], unsigned value, unsigned tenths, unsigned unit, unsigned flag){
  memset(d,0,8); d[0]=(uint8_t)(((tenths&0xF)<<4)|(unit&0xF)); d[4]=value&0xFF; d[5]=(value>>8)&0xFF; d[6]=flag&0xF; }
static int do_clear(void){
  int rc=tx(ID_CLUSTER,CLUSTER_CLEAR,"cluster CLEAR (flag F, value 0) 1/2",1); if (rc) return rc;
  return tx(ID_CLUSTER,CLUSTER_CLEAR,"cluster CLEAR 2/2",1); }
/* display loop: value may change per second (countdown). Ends with CLEAR (if still parked). */
static int display(unsigned value, unsigned tenths, unsigned unit, unsigned flag, int hold_s, int countdown){
  if (hold_s<1) hold_s=1;
  if (hold_s>HOLD_MAX_S) hold_s=HOLD_MAX_S;
  long period=(long)(1000.0/rate_hz), t0=mono_ms(), end=t0+hold_s*1000L; int rc=0, n=0;
  if (!dry){ FILE *f=fopen(P_HOLDPID,"w"); if (f){ fprintf(f,"%d\n",(int)getpid()); fclose(f); } }
  logf_("cluster %s: value %u.%u unit %u flag %X, %d s at %.1f Hz, then CLEAR", countdown?"countdown":"hold", value, tenths, unit, flag, hold_s, rate_hz);
  while (!g_stop && mono_ms()<end){
    long cyc=mono_ms();
    unsigned v=value; if (countdown){ long el=(cyc-t0)/1000; v = el>=value?0:(unsigned)(value-el); }
    uint8_t d[8]; cl_frame(d,v,tenths,unit,flag);
    char w[64]; snprintf(w,sizeof w,"cluster %u.%u u%u f%X #%d",v,tenths,unit,flag,++n);
    snprintf(g_state,sizeof g_state,"holding %ld/%d s (value %u)",(cyc-t0)/1000,hold_s,v);
    if ((rc=tx(ID_CLUSTER,d,w,1))) break;
    if ((rc=tx(ID_ICON,ICON_REQ,"icon request 02",1))) break;
    sleep_ms(period-(mono_ms()-cyc));
  }
  if (g_stop) logf_("hold interrupted by signal -> CLEAR");
  /* the maintainer: on leaving PARKED mid-hold, send exactly ONE display-clear frame (0x4E8, value 0, flag F)
     without the interlock, then stop - leaves the cluster tidy. Only this fixed clear payload is exempt. */
  int rc2;
  if (rc==4 && n<=1){ logf_("not PARKED before any display frame was sent: nothing to clear, nothing sent"); rc2=4; }
  else if (rc==4){ logf_("interlock lost during hold: sending ONE cluster CLEAR (approved exception), then stopping");
              tx(ID_CLUSTER,CLUSTER_CLEAR,"cluster CLEAR on leaving PARKED (1/1, interlock-exempt)",0); rc2=4; }
  else rc2=do_clear();
  if (!dry) unlink(P_HOLDPID);
  snprintf(g_state,sizeof g_state,"idle"); write_status(il_last);
  return rc?rc:rc2; }
static int watch(int secs){
  for (int i=0;i<secs && !g_stop;i++){
    long a=-1, aj=-1; const char *pa=P_CANALL, *pj=P_CANJSON;
    if (dry){ if (getenv("NDG_CANALL")) pa=getenv("NDG_CANALL"); if (getenv("NDG_CANJSON")) pj=getenv("NDG_CANJSON"); }
    char *all=slurp(pa,&a), *j=slurp(pj,&aj); char o[1400]=""; double v;
    if (j){ if (jok(j,"HEATW")&&jnum(j,"HEATW",&v)) snprintf(o+strlen(o),sizeof o-strlen(o),"heater %.0f W; ",v);
            if (jok(j,"SOC")&&jnum(j,"SOC",&v)) snprintf(o+strlen(o),sizeof o-strlen(o),"SoC %.1f; ",v);
            if (jok(j,"AMB")&&jnum(j,"AMB",&v)) snprintf(o+strlen(o),sizeof o-strlen(o),"amb %.0f C; ",v); }
    static const int ids[][2]={{0,0x55E},{0,0x57E},{0,0x57D},{0,0x55D},{0,0x227},{0,0x558},{0,0x2AD},{0,0x2FC},{0,0x25D},
      {0,0x0C7},{0,0x4ED},{0,0x0E8},{1,0x594},{1,0x595},{1,0x598},{1,0x599},{1,0x5D8},{1,0x523},{1,0x5DE}};
    for (size_t k=0;k<sizeof ids/sizeof ids[0];k++){ frame_t f=row(all,a,ids[k][0],ids[k][1]); if (!f.ok) continue;
      snprintf(o+strlen(o),sizeof o-strlen(o),"%d:%03X=",ids[k][0],ids[k][1]);
      for (int b=0;b<f.len;b++) snprintf(o+strlen(o),sizeof o-strlen(o),"%02X",f.d[b]);
      if (ids[k][1]==0x57D && f.len>6) snprintf(o+strlen(o),sizeof o-strlen(o),"(winter %d)",(f.d[6]>>1)&3);
      if (ids[k][1]==0x55E && f.len>4) snprintf(o+strlen(o),sizeof o-strlen(o),"(mode %d ind %d)",f.d[1]&3,(f.d[4]>>4)&3);
      snprintf(o+strlen(o),sizeof o-strlen(o),"@%lds ",f.age/1000); }
    logf_("watch %d/%d: %s",i+1,secs,o[0]?o:"no data");
    free(all); free(j); sleep_ms(1000); }
  return 0; }
/* newest-atime file per group in <dir>: groups v3_ v2_ v1_ v0_ (value digits), t_ (tenths), u_ (unit), f_ (flag) */
static int newest(const char *dir, const char *pfx, char *out, size_t on){
  DIR *d=opendir(dir); if (!d) return -1; struct dirent *e; struct timespec best={0,0}; int found=0;
  while ((e=readdir(d))){ if (strncmp(e->d_name,pfx,strlen(pfx))) continue; char p[512]; snprintf(p,sizeof p,"%s/%s",dir,e->d_name);
    struct stat st; if (stat(p,&st)<0) continue;
    if (!found || st.st_atim.tv_sec>best.tv_sec || (st.st_atim.tv_sec==best.tv_sec && st.st_atim.tv_nsec>best.tv_nsec)){ best=st.st_atim; snprintf(out,on,"%s",e->d_name+strlen(pfx)); found=1; } }
  closedir(d); return found?0:-1; }
static long num(const char *s, int base, int *ok){ char *e; errno=0; long v=strtol(s,&e,base); *ok=(e!=s && !*e && !errno); return v; }

static void on_sig(int s){ (void)s; g_stop=1; }
static int usage(void){ fprintf(stderr,"usage: CANService [--dry-run] [--log F] [--status F] [--rate HZ] send <id> <b0..b7> | cluster <value> <tenths> <unit> <flag> [--hold S] |\n"
  "       countdown <from_s> <unit> <flag> | cluster-clear | stop-all | check | watch <secs> | cluster-params <dir> [--hold S]\n"
  "       Inster: nav|nav-demo <man0-9> <meters> <street0-3> <eta_off_min> <dest_m> <destname0-2> [--hold S] | nav-params|nav-demo-params <dir> | nav-clear\n"
  "               precond <status1|2> <conn0-3> <km> <min> <period_s> <dur_s> [status_resend_s] | precond-params <dir> | precond-stop\n"
                  "               precond-timer <reqfile: conn min km token>\n"
  "               nav-follow [--for S]   (AA turn-by-turn -> cluster; FOLLOW interlock)   |   --dry-run nav-follow-probe <id> <b0..b7>\n"
  "               lanes <aa-lanes e.g. 2*|1|1> <meters> [--hold S] (parked)  |  lane-build <aa-lanes>  |  --dry-run lane-probe <tpid> <81 bytes>\n"); return 2; }

int main(int argc, char **argv){
  t_start=mono_ms(); int i=1, hold=-1;
  for (; i<argc && !strncmp(argv[i],"--",2); i++){
    if (!strcmp(argv[i],"--dry-run")) dry=1;
    else if (!strcmp(argv[i],"--log") && i+1<argc) logpath=argv[++i];
    else if (!strcmp(argv[i],"--status") && i+1<argc) p_status=argv[++i];
    else if (!strcmp(argv[i],"--rate") && i+1<argc){ rate_hz=atof(argv[++i]); if (rate_hz<2) rate_hz=2; if (rate_hz>5) rate_hz=5; }
    else return usage(); }
  if (i>=argc) return usage();
  if (dry && getenv("NDG_BUSNAME")) snprintf(g_busname,sizeof g_busname,"%s",getenv("NDG_BUSNAME"));   /* host tests: our bus name */
  if (logpath){ /* <stick>/logs/<ts>/CANTX_<ts>.log -> <stick> */
    snprintf(g_stick,sizeof g_stick,"%s",logpath); char *sl=strrchr(g_stick,'/'); if (sl) *sl=0; else g_stick[0]=0;
    sl=strrchr(g_stick,'/');
    if (sl){ *sl=0; char *s2=strrchr(g_stick,'/');
      if (!s2){ if (!strcmp(g_stick,"logs")) snprintf(g_stick,sizeof g_stick,"."); else *sl='/'; }
      else if (!strcmp(s2+1,"logs")) *s2=0; else *sl='/'; } }
  /* trailing --hold S for cluster / cluster-params */
  for (int k=i;k<argc-1;k++) if (!strcmp(argv[k],"--hold")){ hold=atoi(argv[k+1]); argc=k; break; }
  int for_s=0; for (int k=i;k<argc-1;k++) if (!strcmp(argv[k],"--for")){ for_s=atoi(argv[k+1]); if (for_s<1) for_s=1; argc=k; break; }
  g_mode=argv[i]; const char *m=argv[i]; char **a=argv+i+1; int na=argc-i-1;
  struct sigaction sa; memset(&sa,0,sizeof sa); sa.sa_handler=on_sig; sigaction(SIGTERM,&sa,NULL); sigaction(SIGINT,&sa,NULL); sigaction(SIGHUP,&sa,NULL);
  signal(SIGPIPE,SIG_IGN);

  if (!strcmp(m,"check")){
    il_t il; interlock(&il);
    printf("interlock: %s\n  %s\n", il.ok?"PARKED (TX would be allowed)":"REFUSED", il.why);
    printf("SoC %s%.1f %%  ambient %s%.1f C  heater %s%.0f W  (info only)\n", il.soc_ok?"":"?", il.soc, il.amb_ok?"":"?", il.amb, il.heat_ok?"":"?", il.heatw);
    printf("TX allowlist: " ALLOWED_TXT " (Inster IDs need CARFAM 2D + CARCODE AX: %s; 0x0C7 removed)\n", il.inster?"yes":"NO");
    if (logpath) logf_("check: %s | %s", il.ok?"PARKED":"REFUSED", il.why);
    snprintf(g_state,sizeof g_state,"check: %s",il.ok?"PARKED":"NOT PARKED"); write_status(il.why);
    return il.ok?0:4; }
  if (!strcmp(m,"watch")){ if (na<1) return usage(); return watch(atoi(a[0])>600?600:atoi(a[0])); }
  /* nav-follow takes the exclusive TX lock itself, only while it shows guidance (idle = no lock, no TX) */
  if (!strcmp(m,"nav-follow")){ if (na!=0) return usage(); int rc=nav_follow(for_s); if (dfd>=0) close(dfd); return rc; }
  /* precond-timer takes only the PC channel lock itself (runs alongside nav-follow's cluster guidance) */
  if (!strcmp(m,"precond-timer")){ if (na!=1) return usage(); int rc=pt_run(dry&&getenv("NDG_PTREQ")?getenv("NDG_PTREQ"):a[0]);
    snprintf(g_state,sizeof g_state,"idle rc=%d",rc); write_status(il_last); if (dfd>=0) close(dfd); return rc; }
  /* lane-build <aa-lanes>: print the lane TP we would send (no TX, no lock) */
  if (!strcmp(m,"lane-build")){
    if (na!=1) return usage(); uint8_t p[LANE_TP_N]; char desc[0xA0]; const char *why="";
    if (!lane_build(a[0],p,desc,&why)){ printf("REFUSED: %s\n",why); return 8; }
    puts(desc); for (int k=0;k<LANE_TP_N;k++) printf("%02X%s",p[k],k+1<LANE_TP_N?" ":"\n"); return 0; }
  /* --dry-run lane-probe <tpid> <bytes..>: one TP payload through the TP policy (host tests; NDG_PROBE_FOLLOW = nav-follow policy) */
  if (!strcmp(m,"lane-probe")){
    if (na<2 || !dry) return usage();
    int ok; long id=num(a[0],16,&ok); if (!ok || id<0 || id>0x7FF) return usage();
    uint8_t p[96]; int k=0; for (; k+1<na && k<96; k++){ long b=num(a[1+k],16,&ok); if (!ok||b<0||b>255) return usage(); p[k]=(uint8_t)b; }
    if (getenv("NDG_PROBE_FOLLOW")) g_follow=1;
    return tx_tp((uint16_t)id,p,k,"lane probe",1); }
  if (!strcmp(m,"nav-follow-probe")){
    if (!dry || na!=9) return usage();
    int ok; long id=num(a[0],16,&ok); if (!ok || id<0 || id>0x7FF) return usage();
    uint8_t d[8]; for (int k=0;k<8;k++){ long b=num(a[1+k],16,&ok); if (!ok||b<0||b>255) return usage(); d[k]=(uint8_t)b; }
    g_follow=1; return tx((uint16_t)id,d,"nav-follow probe",1); }

  /* everything below may transmit: exclusive lock + rate state + D-Bus */
  if (take_lock()<0){ logf_("BUSY: another CANService holds %s or %s (stop it first)",P_LOCK,P_LOCK_PC); return 6; }
  rate_load();
  int rc=2;
  /* D-Bus is opened lazily by tx(), only once a frame has passed every check */
  if (!strcmp(m,"send")){
    if (na!=9) return usage(); int ok; long id=num(a[0],16,&ok); if (!ok) return usage();
    uint8_t d[8]; for (int k=0;k<8;k++){ long b=num(a[1+k],16,&ok); if (!ok||b<0||b>255) return usage(); d[k]=(uint8_t)b; }
    if (id<0 || id>0x7FF){ logf_("REFUSED id=0x%lX: not an 11-bit ID in the hard-coded allowlist " ALLOWED_TXT,id); rc=3; }
    else rc=tx((uint16_t)id,d,"send (manual)",1);
  } else if (!strcmp(m,"cluster") || !strcmp(m,"cluster-params")){
    unsigned v,t,u,f; int ok=1, o2;
    if (!strcmp(m,"cluster")){
      if (na!=4) return usage();
      v=(unsigned)num(a[0],10,&o2); ok&=o2; t=(unsigned)num(a[1],10,&o2); ok&=o2; u=(unsigned)num(a[2],10,&o2); ok&=o2; f=(unsigned)num(a[3],16,&o2); ok&=o2;
    } else {
      if (na!=1) return usage(); char s[16]; unsigned dg[4];
      const char *g[4]={"v3_","v2_","v1_","v0_"};
      for (int k=0;k<4;k++){ if (newest(a[0],g[k],s,sizeof s)<0){ ok=0; break; } dg[k]=(unsigned)atoi(s); }
      v= ok ? dg[0]*1000+dg[1]*100+dg[2]*10+dg[3] : 0;
      if (ok && newest(a[0],"t_",s,sizeof s)==0) t=(unsigned)atoi(s); else ok=0;
      if (ok && newest(a[0],"u_",s,sizeof s)==0) u=(unsigned)atoi(s); else ok=0;
      if (ok && newest(a[0],"f_",s,sizeof s)==0) f=(unsigned)strtoul(s,NULL,16); else ok=0;
      if (!ok){ logf_("REFUSED cluster-params: parameter files missing in %s (run the prepare tap)",a[0]); return 2; }
      logf_("cluster-params from %s: value %u tenths %u unit %u flag %X",a[0],v,t,u,f);
    }
    if (!ok || v>65535 || t>9 || u>4 || !(f<=4 || f==0xF)){ logf_("REFUSED cluster: bad values (value 0..65535, tenths 0..9, unit 0..4, flag 0..4|F)"); return 8; }
    rc=display(v,t,u,f,hold<0?3:hold,0);
  } else if (!strcmp(m,"countdown")){
    if (na!=3) return usage(); int o1,o2,o3; unsigned v=(unsigned)num(a[0],10,&o1), u=(unsigned)num(a[1],10,&o2), f=(unsigned)num(a[2],16,&o3);
    if (!o1||!o2||!o3||v>HOLD_MAX_S||u>4||!(f<=4||f==0xF)) return usage();
    rc=display(v,0,u,f,(int)v+1,1);
  } else if (!strcmp(m,"cluster-clear")) rc=do_clear();
  else if (!strcmp(m,"stop-all")){ il_t il; interlock(&il);   /* 3D-High (opted in): the translated nav clear + the Ioniq 5 test-display clear */
    if (il.inster) rc = nav_clear(1); else if (il.car3d){ rc = nav_clear(1); int r2 = do_clear(); if (!rc) rc = r2; }
    else { logf_("stop-all: nothing to clear (not an Inster / no opt-in for this car)"); rc = 0; } }   /* never cancels precond: a real nav route may own it */
  else if (!strcmp(m,"nav") || !strcmp(m,"nav-demo")){
    if (na!=6) return usage(); int o[6]; long v[6]; for (int k=0;k<6;k++) v[k]=num(a[k],10,&o[k]);
    for (int k=0;k<6;k++) if (!o[k]) return usage();
    rc=nav_run((int)v[0],(unsigned)v[1],(int)v[2],(int)v[3],(unsigned)v[4],(int)v[5],hold<0?10:hold,!strcmp(m,"nav-demo")); }
  else if (!strcmp(m,"nav-params") || !strcmp(m,"nav-demo-params")){
    if (na!=1) return usage(); char x[16]; int ok=1; long g[12];
    const char *gr[12]={"nm_","nd3_","nd2_","nd1_","nd0_","ns_","ne_","nk2_","nk1_","nk0_","nn_","nh_"};
    for (int k=0;k<12;k++){ if (newest(a[0],gr[k],x,sizeof x)<0){ if (k==11){ g[k]=-1; continue; } ok=0; break; } g[k]=atol(x); }
    if (!ok){ logf_("REFUSED %s: parameter files missing in %s (tap Prepare)",m,a[0]); return 2; }
    static const int ETA[5]={0,5,15,30,60};
    unsigned meters=(unsigned)(g[1]*1000+g[2]*100+g[3]*10+g[4]); int eo=(g[6]>=0&&g[6]<=4)?ETA[g[6]]:0;
    unsigned dm = g[6]>0 ? (unsigned)((g[7]*100+g[8]*10+g[9])*1000) : 0;
    int hs = g[11]>0 ? (int)g[11] : 10;
    logf_("%s from %s: maneuver %ld, %u m, street %ld, dest %u m eta +%d min name %ld, hold %d s",m,a[0],g[0],meters,g[5],dm,eo,g[10],hs);
    rc=nav_run((int)g[0],meters,(int)g[5],eo,dm,(int)g[10],hold<0?hs:hold,!strcmp(m,"nav-demo-params")); }
  else if (!strcmp(m,"nav-clear")) rc=nav_clear(1);
  else if (!strcmp(m,"lanes")){   /* hand test (parked): the lane strip + its lane point for --hold S (default 10, max 120), then the clears */
    if (na!=2) return usage(); int ok; long mtr=num(a[1],10,&ok); if (!ok || mtr<0) return usage();
    uint8_t p[LANE_TP_N]; char desc[0xA0]; const char *why="";
    if (!lane_build(a[0],p,desc,&why)){ logf_("REFUSED lanes '%s': %s",a[0],why); rc=8; }
    else {
      int hs = hold<0 ? 10 : hold==0 ? 1 : hold>HOLD_MAX_S ? HOLD_MAX_S : hold;
      unsigned m2 = mtr>9999 ? 9999 : (unsigned)mtr; unsigned long whole=m2; unsigned unit=0, tenth=0;
      if (m2>900) km_disp(m2,&whole,&unit,&tenth);
      uint8_t f[8]={(uint8_t)(whole>>8),(uint8_t)whole,(uint8_t)((tenth<<4)|unit),0x00,0xFF,0xFF,0xFF,0x00};
      char w[220]; snprintf(w,sizeof w,"lanes hand test: lane point %lu%s",whole,unit?" km (+tenth)":" m");
      rc=tx(ID_BAR,f,w,1);
      if (!rc){
        snprintf(w,sizeof w,"lanes hand test: %s (from '%s'; icons from RE - verify on car)",desc,a[0]);
        rc=tx_lanes(p,w,1); long t1=mono_ms();
        if (!rc){
          while (!g_stop && mono_ms()-t1 < hs*1000L){ il_t il; interlock(&il); if (!il.ok){ logf_("lanes hand test: interlock lost (%s) - clearing",il.why); break; } sleep_ms(500); }
          tx(ID_BAR,BAR_NOLANE,"lanes hand test: lane point cleared (0x123 FF FF FF 00 FF FF FF 00, as AppNavi)",0);
          rc=tx_lanes(LANE_CLEAR,"lanes hand test: lanes cleared (F1 + 80 x 00, AppNavi's empty payload)",0); }
        else { tx(ID_BAR,BAR_NOLANE,"lanes hand test: lane point cleared (0x123 FF FF FF 00 FF FF FF 00, as AppNavi)",0);
               tx_lanes(LANE_CLEAR,"lanes hand test: lanes cleared (F1 + 80 x 00, AppNavi's empty payload)",0); } } } }
  else if (!strcmp(m,"precond")){
    if (na!=6 && na!=7) return usage(); int o[7]={1,1,1,1,1,1,1}; long v[7]={0};
    for (int k=0;k<na;k++){ v[k]=num(a[k],10,&o[k]); if (!o[k]) return usage(); }
    rc=pc_run((int)v[0],(int)v[1],(unsigned)v[2],(unsigned)v[3],(int)v[4],(int)v[5],na==7?(int)v[6]:0,NULL); }
  else if (!strcmp(m,"precond-params")){
    if (na!=1) return usage(); char x[16]; int ok=1; long g[13];
    const char *gr[13]={"ps_","pc_","pk3_","pk2_","pk1_","pk0_","pt3_","pt2_","pt1_","pt0_","pp_","pd_","pr_"};
    for (int k=0;k<13;k++){ if (newest(a[0],gr[k],x,sizeof x)<0){ ok=0; break; } g[k]=atol(x); }
    if (!ok){ logf_("REFUSED precond-params: parameter files missing in %s (tap Prepare)",a[0]); return 2; }
    unsigned km=(unsigned)(g[2]*1000+g[3]*100+g[4]*10+g[5]), mn=(unsigned)(g[6]*1000+g[7]*100+g[8]*10+g[9]);
    logf_("precond-params from %s: status %ld conn %ld %u km %u min period %ld s duration %ld min status-resend %ld s",a[0],g[0],g[1],km,mn,g[10],g[11],g[12]);
    rc=pc_run((int)g[0],(int)g[1],km,mn,(int)g[10],(int)g[11]*60,(int)g[12],a[0]); }
  else if (!strcmp(m,"precond-stop")) rc=pc_cancel(1);
  else if (!strcmp(m,"cond-start") || !strcmp(m,"cond-stop")){
    logf_("REFUSED %s: 0x0C7 battery-conditioning TX was removed (not an approved ID; preconditioning is dry-run only)",m); rc=3; }
  else return usage();
  snprintf(g_state,sizeof g_state,"idle rc=%d",rc); write_status(il_last);
  if (dfd>=0) close(dfd);
  return rc;
}
