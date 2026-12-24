//! NDG BUILD: this module only DECODES and LOGS the phone's guidance (and feeds navrec.rs). The micom
//! UART writer and the libhudshim flag below are removed: nothing is ever written to /dev/ttyS1 or any
//! other path from here, whatever hud_tty / hud_own say. The frame building stays for the log lines
//! and the tests; NDG's CANService builds the real cluster frames from the navrec record.
//!
//! CarPlay route guidance on the instrument cluster and head-up display.
//!
//! The phone sends Apple Maps' guidance over iAP2 (0x5201 RouteGuidanceUpdate, 0x5202 maneuvers,
//! 0x5204 lane sets; LIVI declares the route-guidance display and asks for them). This turns them
//! into the frames the head unit's built-in navigation sends to the cluster/HUD, decoded from this
//! car's own CAN log (built-in nav drive, 2026-11-29 17:11; layouts first published for an IONIQ 6
//! in JacobPantuso/numen-docs, docs/cluster-and-hud.md), and writes them to the micom UART the way
//! micommanager does:
//!   0x4CC maneuver   `<mode> 00 00 <arrow> <metres LE> 00 00` within 400 m (mode 0D turn, 1F
//!                    U-turn, 60+k/C0+k roundabout, 71 destination; arrow = clockwise angle in
//!                    7.5 degree steps), else `<HUD code> 00 00 ff <metres LE> f0 00`; 09/0A
//!                    calculating, 03 guidance ended
//!   0x63E distances  `00 00 <to this turn> <this -> next> <next -> the one after>` (metres LE)
//!   0x640 approach   `<metres to the turn LE> 00 00 ff ff ff <bar %>` (bar 90..10 over 400 m)
//!   0x4E8 destination `<tenths<<4 | unit> <ETA h> <ETA m> <arrow> <distance LE> 60 00`
//!   text, via the micom's own ISO-TP (`AA 04 03 <n> <id> <len> <msg> 00 <xor>`), on 0x6E7:
//!     F4 00 <destination>, F0 <street> 00 00, F2 <count> <3 HUD codes> <street> 00 00 00
//!   lanes, 0x680 + 0x681: F1 <count> 00 <colour per lane> ... <underlay, overlay arrow per lane>
//! While guiding, the flag file `own` is touched every second: libhudshim.so (hudshim/) in
//! micommanager then leaves the built-in nav's own frames for these ids out of the UART.
//! 0x0C7 and 0x4ED are never sent: at a route start the built-in nav sends the charger "station
//! event" there, which can request battery pre-conditioning.

use std::collections::BTreeMap;
use std::sync::mpsc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use iap2_csm::CsmMessage;
use iap2_csm::messages::device_notifications::DeviceTimeUpdate;
use iap2_csm::messages::route_guidance::{
    LaneGuidanceInformation, LaneInformation, RouteGuidanceManeuverUpdate, RouteGuidanceUpdate,
};

use crate::log;

const NEAR_M: u32 = 400; // the built-in nav switches from the far form to the turn arrow here
const NEAR_EXIT_M: u32 = 450; // hysteresis: return to far form only past 450 m
#[allow(dead_code)] // NDG: only the tests fill a queue (there is no UART writer)
const HUD_QUEUE_CAP: usize = 32;
const REFRESH: Duration = Duration::from_secs(1);
/// 0x4CC/0x4E8 again this often: while CarPlay navigates, the head unit's own nav still sends
/// "no guidance" (`08 00 00 <heading>`) on every heading change (31 times in 3 min, car 2026-11-29),
/// which blanks the cluster/HUD until our next copy
const REFRESH_FAST: Duration = Duration::from_millis(200);
const FAST_IDS_3GEN: [u16; 2] = [0x4CC, 0x4E8];
const FAST_IDS_2D: [u16; 2] = [0x115, 0x1E7];

/// Cluster CAN profile:
/// - `Gen3`: 3rd-gen / E-GMP (IONIQ 5/6, EV6): 0x4CC, 0x63E, 0x640, 0x4E8, TP 0x6E7, TP 0x680/0x681 (LE)
/// - `Classic2D`: classic 2D cluster (Hyundai Inster): 0x115, 0x123, 0x1E7, TP 0x49B (BE distances; never touches 0x4E8)
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Profile {
    Gen3,
    Classic2D,
}

impl Profile {
    pub fn name(self) -> &'static str {
        match self {
            Profile::Gen3 => "3gen",
            Profile::Classic2D => "2d",
        }
    }

    fn fast_ids(self) -> [u16; 2] {
        match self {
            Profile::Gen3 => FAST_IDS_3GEN,
            Profile::Classic2D => FAST_IDS_2D,
        }
    }

    fn tp_text_id(self) -> u16 {
        match self {
            Profile::Gen3 => 0x6E7,
            Profile::Classic2D => 0x49B,
        }
    }
}

/// Auto-detect cluster profile from explicit config, VBTConfig vehicle name, or live /proc cmdlines.
pub fn detect_profile(setting: &str, car_name: &str) -> (Profile, &'static str) {
    match setting.trim().to_ascii_lowercase().as_str() {
        "2d" | "classic" | "inster" | "pe02" => return (Profile::Classic2D, "config"),
        "3gen" | "egmp" | "ioniq5" | "ioniq6" => return (Profile::Gen3, "config"),
        _ => {}
    }
    if car_name.to_ascii_lowercase().contains("inster") {
        return (Profile::Classic2D, "auto: VBTConfig name");
    }
    if let Ok(entries) = std::fs::read_dir("/proc") {
        for e in entries.flatten() {
            let fname = e.file_name();
            if !fname.to_string_lossy().bytes().all(|b| b.is_ascii_digit()) {
                continue;
            }
            let Ok(raw) = std::fs::read(e.path().join("cmdline")) else { continue };
            let args: Vec<&str> = raw
                .split(|&b| b == 0)
                .filter_map(|s| std::str::from_utf8(s).ok())
                .filter(|s| !s.is_empty())
                .collect();
            let Some(exe) = args.first() else { continue };
            if exe.ends_with("/CANService") && args.last().copied() == Some("4") {
                return (Profile::Classic2D, "auto: CANService CAN_TYPE=4");
            }
            if (exe.ends_with("/AppNavi") || exe.ends_with("/AppProjection") || exe.ends_with("/AppHomeScreen"))
                && args.iter().any(|&a| a == "-vv:85")
            {
                return (Profile::Classic2D, "auto: -vv:85");
            }
        }
    }
    (Profile::Gen3, "auto: default 3gen")
}
const STALE: Duration = Duration::from_secs(30); // no guidance update for this long: blank
const ARRIVED_HOLD: Duration = Duration::from_secs(10);
const MAX_MANEUVERS: usize = 2048;
const MAX_LANES: usize = 2048;
// NDG: the UART writer (FRAME_GAP / TP_GAP pacing) and the libhudshim flag (OWN_TOUCH) are removed.

/// What goes to the micom: a CAN frame, or a text/lane message for the micom's ISO-TP (paced).
pub enum Out {
    Can(Vec<u8>),
    Tp(u16, Vec<u8>),
}
fn can(id: u16, d: &[u8; 8]) -> Out {
    Out::Can(wire_can(id, d))
}
fn tp(id: u16, msg: &[u8]) -> Out {
    Out::Tp(id, wire_tp(id, msg))
}

fn xor(b: &[u8]) -> u8 {
    b.iter().fold(0, |a, c| a ^ c)
}

/// One CAN frame in micommanager's wire form: AA 04 00 0B <id> 08 <d0..d7> <xor>.
pub fn wire_can(id: u16, d: &[u8; 8]) -> Vec<u8> {
    let mut b = vec![0xAA, 0x04, 0x00, 0x0B, (id >> 8) as u8, id as u8, 0x08];
    b.extend_from_slice(d);
    b.push(xor(&b));
    b
}

/// A multi-frame message handed to the micom, which does the ISO-TP itself:
/// AA 04 03 <n> <id> <len> <msg> 00 <xor>, n = everything from the id to the 00.
pub fn wire_tp(id: u16, msg: &[u8]) -> Vec<u8> {
    let mut body = vec![(id >> 8) as u8, id as u8, msg.len() as u8];
    body.extend_from_slice(msg);
    body.push(0);
    let mut b = vec![0xAA, 0x04, 0x03, body.len() as u8];
    b.extend_from_slice(&body);
    b.push(xor(&b));
    b
}

fn utf16(s: &str, max_chars: usize) -> Vec<u8> {
    s.chars().take(max_chars).collect::<String>().encode_utf16().flat_map(u16::to_le_bytes).collect()
}

pub fn text_street(s: &str) -> Vec<u8> {
    let mut m = vec![0xF0];
    m.extend(utf16(s, 60));
    m.extend([0, 0]);
    m
}
pub fn text_destination(s: &str) -> Vec<u8> {
    let mut m = vec![0xF4, 0x00];
    m.extend(utf16(s, 60));
    m
}
pub fn text_destination_2d(s: &str) -> Vec<u8> {
    let mut m = vec![0xF4, 0x00];
    m.extend(utf16(s, 36));
    m.extend([0, 0]);
    m
}
pub fn text_list(codes: &[u8], street: &str) -> Vec<u8> {
    let mut m = vec![0xF2, codes.len().min(3) as u8];
    m.extend((0..3).map(|i| codes.get(i).copied().unwrap_or(0)));
    m.extend(utf16(street, 60));
    m.extend([0, 0, 0]);
    m
}
const BLANK_STREET: [u8; 3] = [0xF0, 0, 0];
const BLANK_LIST: [u8; 3] = [0xF2, 0, 0];
const BLANK_DEST: [u8; 3] = [0xF4, 0, 0];

/// What a CarPlay maneuver looks like here: the HUD's list code (also 0x4CC d0 when far), the
/// 0x4CC arrow (clockwise, 7.5 degree steps) and the 0x4CC mode when near.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Look {
    pub code: u8,
    pub arrow: u8,
    pub mode: u8,
}

/// Map signed iAP2 `exit_angle` (0 = straight ahead, + = right, - = left) to the 8 roundabout
/// sprites factory AppNavi (`FrameCluster::ConvertRGIcoidToClusterID`, 0x36deaf0) defines on a
/// 12-hour clock face (`k` in `{0, 1, 3, 4, 6, 8, 9, 11}`) plus the 7.5-degree `arrow`.
fn roundabout_octant(angle_deg: i16) -> (u8, u8) {
    let mut a = i32::from(angle_deg).rem_euclid(360);
    if a > 180 {
        a -= 360;
    }
    match a {
        -22..=22 => (0, 0x00),     // straight ahead (12 o'clock)
        23..=67 => (1, 0x06),      // slight right (~45 deg)
        68..=112 => (3, 0x0C),     // right (3 o'clock, 90 deg)
        113..=157 => (4, 0x12),    // sharp right (~135 deg)
        -67..=-23 => (11, 0x2A),   // slight left (~-45 deg)
        -112..=-68 => (9, 0x24),   // left (9 o'clock, -90 deg)
        -157..=-113 => (8, 0x1E),  // sharp left (~-135 deg)
        _ => (6, 0x18),            // U-turn (6 o'clock, +-180 deg)
    }
}

fn roundabout(exit_angle: Option<i16>, left_hand: bool) -> Look {
    let base = if left_hand { 0xC0 } else { 0x60 };
    let (k, arrow) = exit_angle.map_or((0, 0x00), roundabout_octant);
    let code = base + k;
    Look { code, arrow, mode: code }
}

/// CarPlay maneuver types (the numbering of LIVI's livi-aa-stack ManeuverType) to this car's look.
pub fn look(m: &RouteGuidanceManeuverUpdate) -> Look {
    let l = |code, arrow| Look { code, arrow, mode: 0x0D };
    let left_hand = m.driving_side == Some(1);
    let uturn = if left_hand { Look { code: 0x49, arrow: 0x0C, mode: 0x1F } } else { Look { code: 0x48, arrow: 0x24, mode: 0x1F } };
    let arrive = Look { code: 0x71, arrow: 0x00, mode: 0x71 };
    match m.maneuver_type.unwrap_or(0) {
        1 | 20 => l(0x46, 0x24),               // left, end of road left
        2 | 21 => l(0x43, 0x0C),               // right, end of road right
        4 | 18 | 26 => uturn,                  // U-turn, U-turn to route, U-turn when possible
        6 | 7 | 28..=46 => roundabout(m.exit_angle, left_hand),
        19 => roundabout(Some(180), left_hand), // roundabout U-turn
        8 | 23 => l(0xA4, 0x06),               // off ramp, off ramp right
        22 => l(0xA4, 0x2A),                   // off ramp left
        10 | 12 | 24 | 25 | 27 => arrive,      // end of navigation, arrived (left/right), end of directions
        13 | 52 => l(0x47, 0x2D),              // keep left, change highway left
        14 | 53 => l(0x42, 0x03),              // keep right, change highway right
        47 => l(0x45, 0x1E),                   // sharp left
        48 => l(0x44, 0x12),                   // sharp right
        49 => l(0x47, 0x2A),                   // slight left
        50 => l(0x42, 0x06),                   // slight right
        _ => l(0x41, 0x00),                    // straight, follow road, ramps on, ferries, ...
    }
}

/// One lane's arrow from its angle (degrees, 0 = straight, positive = right).
fn lane_arrow(a: i16) -> u8 {
    match a {
        -10..=10 => 0x01,
        11..=60 => 0x02,
        61..=120 => 0x03,
        121..=169 => 0x04,
        -60..=-11 => 0x08,
        -120..=-61 => 0x07,
        -169..=-121 => 0x06,
        _ => 0x05, // U-turn
    }
}

/// The F1 lane message (81 bytes): F1 <count> 00 <colour per lane, 16> then per lane
/// <underlay> <overlay> 00. Colour = overlay << 2 | underlay, 1 white (take this lane), 3 grey.
/// CarPlay lane status: 0 not good, 1 good, 2 preferred.
pub fn lanes_msg(g: &LaneGuidanceInformation) -> Vec<u8> {
    let mut m = vec![0u8; 81];
    m[0] = 0xF1;
    let lanes: Vec<&LaneInformation> = g.lanes.iter().take(16).collect();
    m[1] = lanes.len() as u8;
    for (i, l) in lanes.iter().enumerate() {
        let good = l.status.unwrap_or(0) >= 1;
        let mut angles: Vec<i16> = l.angles.clone();
        if angles.is_empty() {
            angles.extend(l.highlight_angle);
        }
        let arrows: Vec<u8> = angles.iter().map(|&a| lane_arrow(a)).collect();
        let pair = |a: u8, b: u8| arrows.contains(&a) && arrows.contains(&b);
        let combined = if arrows.len() < 2 {
            None
        } else if pair(0x01, 0x02) {
            Some((0x10, 0x13))
        } else if pair(0x01, 0x03) {
            Some((0x10, 0x12))
        } else if pair(0x01, 0x07) {
            Some((0x09, 0x0C))
        } else if pair(0x01, 0x08) {
            Some((0x09, 0x0D))
        } else if pair(0x01, 0x06) {
            Some((0x09, 0x0B))
        } else if pair(0x01, 0x05) {
            Some((0x09, 0x0A))
        } else if pair(0x07, 0x03) {
            Some((0x1F, 0x20))
        } else {
            None
        };
        let (under, over, colour) = match combined {
            Some((u, o)) => (u, o, if good { 0x05 } else { 0x0F }),
            None => {
                let a = l.highlight_angle.or(angles.first().copied()).map_or(0x01, lane_arrow);
                (a, 0x00, if good { 0x01 } else { 0x03 })
            }
        };
        m[3 + i] = colour;
        m[19 + 3 * i] = under;
        m[20 + 3 * i] = over;
    }
    m
}
const BLANK_LANES: [u8; 1] = [0xF1];

fn le(v: u32) -> [u8; 2] {
    (v.min(0xFFFE) as u16).to_le_bytes()
}

fn be(v: u32) -> [u8; 2] {
    (v.min(0xFFFE) as u16).to_be_bytes()
}

/// The approach bar: 90 at 400 m down to 10, as the built-in nav draws it; 0 farther out.
fn bar(dist: u32, near: bool) -> u8 {
    if !near { 0 } else { (dist.div_ceil(40) * 10).clamp(10, 90) as u8 }
}

/// 2D/Inster approach bar on 0x123 byte 7: ceil(m * 100 / 400) when near, 0 when far.
fn bar_2d(dist: u32, near: bool) -> u8 {
    if !near { 0 } else if dist == 0 { 1 } else { (dist * 100).div_ceil(NEAR_M).clamp(1, 100) as u8 }
}

#[derive(Default, Clone, PartialEq, Debug)]
pub struct Frames {
    pub can: Vec<(u16, [u8; 8])>,
    pub dest: Option<Vec<u8>>,
    pub street: Option<Vec<u8>>,
    pub list: Option<Vec<u8>>,
    pub lanes: Option<Vec<u8>>,
}

#[derive(Default)]
struct Route {
    state: Option<u8>,
    current: Vec<u16>,
    dist_to_maneuver: Option<u32>,
    /// NDG: what the phone displays for it (navrec.rs `display`)
    disp: Option<(i64, i64)>,
    /// NDG: the last distance text the phone sent, parsed, and the unit it counts in (both are kept: the
    /// phone leaves unchanged fields out of an update)
    disp_shown: Option<(i64, i64)>,
    disp_unit: Option<crate::navrec::PhoneUnit>,
    dist_remaining: Option<u32>,
    time_remaining: Option<u64>,
    road: Option<String>,
    dest: Option<String>,
    /// the navigation app's name (0x5201 source name)
    source: Option<String>,
    lane_index: Option<u16>,
    lanes_shown: bool,
    near: bool,
    maneuvers: BTreeMap<u16, RouteGuidanceManeuverUpdate>,
    lanes: BTreeMap<u16, LaneGuidanceInformation>,
}

impl Route {
    fn is_google_maps(&self) -> bool {
        self.source.as_deref().is_some_and(|s| s.to_ascii_lowercase().contains("google"))
    }

    /// The phone's current maneuver list without a leading "proceed to the route" stub (type 11) when a
    /// real maneuver follows it (`[0, 1]` at a route start).
    fn active_current(&self) -> &[u16] {
        let mut s = self.current.as_slice();
        while s.len() > 1 && self.maneuvers.get(&s[0]).and_then(|m| m.maneuver_type) == Some(11) {
            s = &s[1..];
        }
        s
    }

    /// `(the maneuver to show, the index the "next" maneuvers follow)` (addioCable a98ba24).
    /// The maneuver to show is always the first of the phone's list: it is the one the phone's distance
    /// counts down to, in Apple Maps and in Google Maps (with no list but a distance, the first maneuver
    /// known that is not the depart stub). Google Maps lists `[this turn, the next one]`, so the next
    /// maneuvers follow the first index. Apple Maps lists the parts of one junction together (`[a, b]`,
    /// each with a distance between) and goes on at `b + 1`, so there they follow the last index.
    fn primary_and_list_base(&self, arrived: bool) -> (Option<u16>, Option<u16>) {
        let active = self.active_current();
        if let Some(&first) = active.first() {
            let base = match active.last().copied() {
                Some(last)
                    if last > first
                        && !self.is_google_maps()
                        && self.maneuvers.get(&last).and_then(|m| m.distance_between).is_some() =>
                {
                    last
                }
                _ => first,
            };
            return (Some(first), Some(base));
        }
        if !arrived && self.dist_to_maneuver.is_some() {
            let fallback = self.maneuvers.iter().find(|(_, m)| m.maneuver_type != Some(11))
                .or_else(|| self.maneuvers.iter().next())
                .map(|(&i, _)| i);
            return (fallback, fallback);
        }
        (None, None)
    }
}

pub struct Hud {
    out: Option<mpsc::SyncSender<Vec<Out>>>,
    out_drops: u64,
    pub profile: Profile,
    route: Route,
    tz_min: i32,
    last_rx: Option<Instant>,
    arrived_at: Option<Instant>,
    sent: Frames,
    active: bool,
    last_refresh: Instant,
    last_fast: Instant,
    last_note: String,
    /// the clock for ETA (UTC seconds), replaceable in tests
    pub now_utc: fn() -> u64,
    /// the flag file for libhudshim.so ("" = none)
    pub own: String,
    owned_at: Option<Instant>,
    /// NDG: the guidance record for CANService (navrec.rs); None = off
    pub navrec: Option<crate::navrec::NavRec>,
}

fn system_utc() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_secs())
}

impl Hud {
    /// `tty` empty: guidance is decoded and logged, nothing is written.
    #[allow(dead_code)]
    pub fn new(tty: &str) -> Hud {
        Self::new_with_profile(tty, Profile::Gen3, "default")
    }

    pub fn new_for_car(tty: &str, profile_setting: &str, car_name: &str) -> Hud {
        let (profile, why) = detect_profile(profile_setting, car_name);
        Self::new_with_profile(tty, profile, why)
    }

    pub fn new_with_profile(tty: &str, profile: Profile, why: &str) -> Hud {
        // NDG: no raw UART output in this build. Any hud_tty is ignored and nothing is ever opened or
        // written here; CarPlay directions reach the cluster only through CANService (navrec.rs).
        if !tty.is_empty() {
            log!("hud: hud_tty={tty}: ignored - raw UART output is disabled in this build (NDG)");
        }
        log!(
            "hud: CarPlay directions on the cluster/HUD off (hud_tty empty) - decoded and logged only (profile={} [{}])",
            profile.name(),
            why
        );
        Hud {
            out: None,
            out_drops: 0,
            profile,
            route: Route::default(),
            tz_min: 0,
            last_rx: None,
            arrived_at: None,
            sent: Frames::default(),
            active: false,
            last_refresh: Instant::now(),
            last_fast: Instant::now(),
            last_note: String::new(),
            now_utc: system_utc,
            own: String::new(),
            owned_at: None,
            navrec: None,
        }
    }

    /// NDG: the guidance record for CANService nav-follow (navrec.rs), from the route as it is now.
    fn publish(&mut self) {
        if self.navrec.is_none() {
            return;
        }
        let r = &self.route;
        let guiding = matches!(r.state, Some(1) | Some(2) | Some(3) | Some(5) | Some(6))
            && self.last_rx.is_some_and(|t| t.elapsed() <= STALE);
        if !guiding {
            if let Some(n) = self.navrec.as_mut() {
                n.clear();
            }
            return;
        }
        let (cur_i, base) = r.primary_and_list_base(r.state == Some(2));
        let cur = cur_i.and_then(|i| r.maneuvers.get(&i));
        let next = |k: u16| base.and_then(|c| c.checked_add(k)).and_then(|i| r.maneuvers.get(&i));
        let left_hand = cur.is_some_and(|m| m.driving_side == Some(1));
        let eta_hhmm = r.time_remaining.map_or(String::new(), |s| {
            let t = ((self.now_utc)() as i64 + s.min(i64::MAX as u64 / 2) as i64 + i64::from(self.tz_min) * 60).rem_euclid(86400);
            format!("{:02}:{:02}", t / 3600, (t % 3600) / 60)
        });
        let road = cur.and_then(|m| m.after_maneuver_road_name.clone()).filter(|s| !s.is_empty())
            .or_else(|| r.road.clone()).unwrap_or_default();
        let lanes = if r.lanes_shown {
            r.lane_index.and_then(|i| r.lanes.get(&i)).map_or(String::new(), |g| crate::navrec::lanes(g, left_hand))
        } else {
            String::new()
        };
        let snap = crate::navrec::Snap {
            state: r.state,
            nsteps: r.current.len(),
            cur,
            next: [next(1), next(2)],
            dist_to_maneuver: r.dist_to_maneuver,
            disp: r.disp.unwrap_or((-1, -1)),
            dist_remaining: r.dist_remaining,
            time_remaining: r.time_remaining,
            eta_hhmm,
            road,
            dest: r.dest.clone().unwrap_or_default(),
            lanes,
        };
        let body = crate::navrec::active_body(&snap);
        if let Some(n) = self.navrec.as_mut() {
            n.active(body);
        }
    }

    /// Every iAP2 message from the phone (Bluetooth link or the CarPlay session's tunnel).
    pub fn on_frame(&mut self, frame: &[u8]) {
        self.on_frame_inner(frame);
        self.publish();
    }

    fn on_frame_inner(&mut self, frame: &[u8]) {
        if frame.len() < 6 {
            return;
        }
        match u16::from_be_bytes([frame[4], frame[5]]) {
            0x5201 => {
                let Ok(m) = RouteGuidanceUpdate::decode(frame) else { return };
                self.guidance(m);
            }
            0x5202 => {
                let Ok(m) = RouteGuidanceManeuverUpdate::decode(frame) else { return };
                let Some(i) = m.index else { return };
                log!("hud: maneuver #{i} type {:?} side {:?} junction {:?} exit angle {:?} angles {:?} after {:?} \
                      between {:?} m lanes {:?}", m.maneuver_type, m.driving_side, m.junction_type, m.exit_angle,
                     m.junction_element_angles, m.after_maneuver_road_name, m.distance_between, m.linked_lane_guidance);
                if i == 0 && self.route.state == Some(5) {
                    // a new maneuver table during a re-route in place (state 5 with no 0 / 3 before it):
                    // the old route's later indexes must not stay behind it
                    self.route.maneuvers.clear();
                }
                self.route.maneuvers.insert(i, m);
                let (cur, base) = self.route.primary_and_list_base(self.route.state == Some(2));
                while self.route.maneuvers.len() > MAX_MANEUVERS {
                    let evict_first = self.route.maneuvers.keys().next().copied()
                        .is_some_and(|first| cur.is_some_and(|c| first < c));
                    if evict_first {
                        self.route.maneuvers.pop_first();
                    } else {
                        self.route.maneuvers.pop_last();
                    }
                }
                let relevant = match (cur, base) {
                    (Some(c), Some(b)) => i >= c && i <= b.saturating_add(2),
                    _ => i <= 2 && self.route.dist_to_maneuver.is_some(),
                };
                if !relevant {
                    return;
                }
            }
            0x5204 => {
                let Ok(m) = LaneGuidanceInformation::decode(frame) else { return };
                let Some(i) = m.index else { return };
                let lanes: Vec<String> = m.lanes.iter()
                    .map(|l| format!("{:?}:{:?}/{:?}", l.status, l.angles, l.highlight_angle))
                    .collect();
                log!("hud: lane set #{i} {lanes:?} {:?}", m.description);
                self.route.lanes.insert(i, m);
                while self.route.lanes.len() > MAX_LANES {
                    let cur = self.route.lane_index;
                    let evict_first = self.route.lanes.keys().next().copied()
                        .is_some_and(|first| cur.is_some_and(|c| first < c));
                    if evict_first {
                        self.route.lanes.pop_first();
                    } else {
                        self.route.lanes.pop_last();
                    }
                }
                if !self.route.lanes_shown || self.route.lane_index != Some(i) {
                    return;
                }
            }
            0x4E0B => {
                if let Some(z) = DeviceTimeUpdate::decode(frame).ok().and_then(|m| m.time_zone_offset_minutes) {
                    self.tz_min = i32::from(z);
                    log!("hud: phone time zone UTC{:+} min (for the ETA)", self.tz_min);
                }
                return;
            }
            _ => return,
        }
        self.render(Refresh::No);
    }

    fn guidance(&mut self, m: RouteGuidanceUpdate) {
        let r = &mut self.route;
        if m.state == Some(0) {
            *r = Route::default();
        } else if m.state == Some(3) && r.state != Some(3) {
            // a new route is being calculated: nothing of the route before it may stay. Not on state 5
            // (re-routing): the phone leaves unchanged fields out of its updates, so one that goes back
            // to state 1 on the same route carries no maneuver list and no distance (addioCable a98ba24)
            r.maneuvers.clear();
            r.lanes.clear();
            r.current.clear();
            r.dist_to_maneuver = None;
            r.disp = None;
            r.disp_shown = None;
            r.near = false;
        }
        let prev_primary = r.primary_and_list_base(r.state == Some(2)).0;
        let before = (r.state, r.current.clone(), r.lanes_shown, r.lane_index);
        r.state = m.state.or(r.state);
        if let Some(src) = m.source_name {
            r.source = Some(src);
        }
        if let Some(list) = m.current_maneuver_list.as_deref() {
            let parsed: Vec<u16> = list.chunks_exact(2).map(|b| u16::from_be_bytes([b[0], b[1]])).collect();
            // an empty list while guiding does not take the current maneuver away
            if !parsed.is_empty() || !matches!(r.state, Some(1) | Some(6)) {
                r.current = parsed;
            }
        }
        r.dist_to_maneuver = m.distance_to_maneuver.or(r.dist_to_maneuver);
        // NDG: the distance as the phone shows it. A text in this update is taken as it is; one kept from
        // an earlier update only while it still fits the metres; else the metres in the phone's unit.
        {
            use crate::navrec::{PhoneUnit, agrees, rounded, shown};
            let tlv = m.distance_to_maneuver_units.and_then(PhoneUnit::from_iap2);
            let fresh = m.distance_to_maneuver_display.as_deref()
                .and_then(|s| shown(s, tlv.or(r.disp_unit), r.dist_to_maneuver));
            if m.distance_to_maneuver_display.is_some() {
                r.disp_shown = fresh.map(|(e3, code, _)| (e3, code));
            } else if tlv.is_some() && tlv != r.disp_unit {
                r.disp_shown = None;
            }
            if let Some(u) = fresh.map(|f| f.2).or(tlv) {
                r.disp_unit = Some(u);
            }
            r.disp = match (r.dist_to_maneuver, r.disp_shown) {
                (Some(d), Some(s)) if fresh.is_some() || agrees(s, d) => Some(s),
                (Some(d), _) => r.disp_unit.map(|u| rounded(d, u)),
                (None, s) => s,
            };
        }
        if prev_primary != r.primary_and_list_base(r.state == Some(2)).0 {
            r.near = false;
        }
        if let Some(d) = r.dist_to_maneuver {
            r.near = if r.near { d <= NEAR_EXIT_M } else { d <= NEAR_M };
        } else {
            r.near = false;
        }
        r.dist_remaining = m.distance_remaining.or(r.dist_remaining);
        r.time_remaining = m.time_remaining.or(r.time_remaining);
        r.road = m.current_road_name.or(r.road.take());
        r.dest = m.destination_name.or(r.dest.take());
        r.lane_index = m.lane_guidance_index.or(r.lane_index);
        r.lanes_shown = m.lane_guidance_shown.unwrap_or(r.lanes_shown);
        if before != (r.state, r.current.clone(), r.lanes_shown, r.lane_index) {
            log!("hud: guidance state {:?} maneuver state {:?} current {:?} to it {:?} m, remaining {:?} m / {:?} s, \
                  eta {:?}, road {:?}, destination {:?}, lanes #{:?} shown {}", r.state, m.maneuver_state, r.current,
                 r.dist_to_maneuver, r.dist_remaining, r.time_remaining, m.eta, r.road, r.dest, r.lane_index, r.lanes_shown);
        }
        self.last_rx = Some(Instant::now());
        match r.state {
            Some(2) => {
                self.arrived_at.get_or_insert_with(Instant::now);
            }
            _ => self.arrived_at = None,
        }
    }

    /// Every 200 ms: re-send 0x4CC/0x4E8 (the head unit's own idle frames must not win), the other
    /// CAN frames once a second, and end a route the phone stopped talking about.
    pub fn tick(&mut self) {
        self.publish();   // NDG: heartbeat / staleness of the CANService record
        if !self.active {
            return;
        }
        if self.last_rx.is_some_and(|t| t.elapsed() > STALE) {
            self.end("no guidance from the phone for 30 s");
        } else if self.arrived_at.is_some_and(|t| t.elapsed() > ARRIVED_HOLD) {
            self.end("arrived");
        } else if self.last_refresh.elapsed() >= REFRESH {
            self.render(Refresh::All);
        } else if self.last_fast.elapsed() >= REFRESH_FAST {
            self.render(Refresh::Fast);
        }
    }

    /// The CarPlay session or the phone went away.
    pub fn end(&mut self, why: &str) {
        self.route = Route::default();
        self.arrived_at = None;
        if let Some(n) = self.navrec.as_mut() {
            n.clear();
        }
        if !self.active {
            return;
        }
        self.active = false;
        log!("hud: guidance ended ({why}) - cluster/HUD back to no guidance");
        self.disown();
        let out: Vec<Out> = match self.profile {
            Profile::Gen3 => {
                let mut v: Vec<Out> = [
                    (0x4CC, [0x03, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xF0]),
                    (0x4E8, [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]),
                    (0x640, [0xFF, 0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0xFF, 0x00]),
                    (0x63E, [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00]),
                    (0x4CC, [0x08, 0, 0, 0, 0, 0, 0, 0]),
                ]
                .iter()
                .map(|(id, d)| can(*id, d))
                .collect();
                v.push(tp(0x6E7, &BLANK_STREET));
                v.push(tp(0x6E7, &BLANK_LIST));
                v.push(tp(0x6E7, &BLANK_DEST));
                if self.sent.lanes.is_some() {
                    let mut z = vec![0u8; 81];
                    z[0] = BLANK_LANES[0];
                    v.push(tp(0x680, &z));
                    v.push(tp(0x681, &z));
                }
                v
            }
            Profile::Classic2D => {
                // Inster / 2D classic idle frames (never touch 0x4E8: that is radio text TP on 2D)
                let mut v: Vec<Out> = [
                    (0x115, [0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0]),
                    (0x123, [0xFF, 0xFF, 0xFF, 0xC0, 0xFF, 0xFF, 0xFF, 0x00]),
                    (0x1E7, [0xFF, 0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0xFF, 0x00]),
                    (0x115, [0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xF0]),
                ]
                .iter()
                .map(|(id, d)| can(*id, d))
                .collect();
                v.push(tp(0x49B, &BLANK_STREET));
                v.push(tp(0x49B, &BLANK_DEST));
                v
            }
        };
        self.sent = Frames::default();
        self.send(out);
    }

    /// What the cluster/HUD should show now; None while there is nothing to guide.
    pub fn frames(&self) -> Option<Frames> {
        let r = &self.route;
        match r.state {
            Some(1) | Some(2) | Some(3) | Some(5) | Some(6) => {}
            _ => return None,
        }
        let mut f = Frames::default();
        if matches!(r.state, Some(3) | Some(5)) {
            // loading / rerouting: the built-in nav's "calculating" frame
            let mode = if r.state == Some(5) { 0x0A } else { 0x09 };
            match self.profile {
                Profile::Gen3 => {
                    f.can.push((0x4CC, [mode, 0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0xFF, 0xF0]));
                    f.dest = r.dest.as_deref().map(text_destination);
                }
                Profile::Classic2D => {
                    f.can.push((0x115, [mode, 0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0xFF, 0xF0]));
                    f.dest = r.dest.as_deref().map(text_destination_2d);
                }
            }
            return Some(f);
        }
        let arrived = r.state == Some(2);
        let (cur, base) = r.primary_and_list_base(arrived);
        let m = cur.and_then(|i| r.maneuvers.get(&i));
        let lk = if arrived { Look { code: 0x71, arrow: 0, mode: 0x71 } } else { m.map(look)? };
        let dist = if arrived { 0 } else { r.dist_to_maneuver.unwrap_or(0) };
        let near = arrived || r.dist_to_maneuver.map_or(true, |_| r.near);
        let arrow = if near { lk.arrow } else { 0xFF };
        let (eh, em) = match r.time_remaining {
            Some(s) => {
                let t = ((self.now_utc)() as i64 + s as i64 + i64::from(self.tz_min) * 60).rem_euclid(86400);
                ((t / 3600) as u8, ((t % 3600) / 60) as u8)
            }
            None => (0xFF, 0xFF),
        };
        let rem = r.dist_remaining.unwrap_or(0);
        let street = m.and_then(|m| m.after_maneuver_road_name.clone()).filter(|s| !s.is_empty())
            .or_else(|| r.road.clone()).unwrap_or_default();

        match self.profile {
            Profile::Gen3 => {
                let d = le(dist);
                f.can.push((0x4CC, if near {
                    [lk.mode, 0, 0, lk.arrow, d[0], d[1], 0, 0]
                } else if dist < 1000 {
                    [lk.code, 0, 0, 0xFF, d[0], d[1], 0xF0, 0]
                } else {
                    let km = le(dist / 1000);
                    [lk.code, 0, 0, 0xFF, km[0], km[1], 0x01, (((dist % 1000) / 100) << 4) as u8]
                }));
                let next = |k: u16| base.and_then(|c| c.checked_add(k)).and_then(|i| r.maneuvers.get(&i));
                let gap = |k: u16| next(k).and_then(|n| n.distance_between).unwrap_or(0);
                let (g1, g2) = (le(gap(1)), le(gap(2)));
                f.can.push((0x63E, [0, 0, d[0], d[1], g1[0], g1[1], g2[0], g2[1]]));
                f.can.push((0x640, [d[0], d[1], 0, 0, 0xFF, 0xFF, 0xFF, bar(dist, near)]));
                f.can.push((0x4E8, if rem < 1000 {
                    let x = le(rem);
                    [0x00, eh, em, arrow, x[0], x[1], 0x60, 0]
                } else {
                    let x = le(rem / 1000);
                    [((((rem % 1000) / 100) as u8) << 4) | 0x01, eh, em, arrow, x[0], x[1], 0x60, 0]
                }));
                f.dest = r.dest.as_deref().filter(|s| !s.is_empty()).map(text_destination);
                f.street = (!street.is_empty()).then(|| text_street(&street));
                let mut codes = vec![lk.code];
                if !arrived {
                    codes.extend((1..3).filter_map(next).map(|n| look(n).code));
                }
                f.list = Some(text_list(&codes, &street));
                if r.lanes_shown && !arrived {
                    f.lanes = r.lane_index.and_then(|i| r.lanes.get(&i)).map(lanes_msg);
                }
            }
            Profile::Classic2D => {
                // 0x115 HU_CLU_PE_02: [type, 0, 0, dir, dist_hi, dist_lo, unit<<4, tenth] (BE)
                f.can.push((0x115, if near {
                    let d = be(dist);
                    [lk.mode, 0, 0, lk.arrow, d[0], d[1], 0x00, 0x00]
                } else if dist < 1000 {
                    let d = be(dist);
                    [lk.code, 0, 0, lk.arrow, d[0], d[1], 0x00, 0x00]
                } else {
                    let km = be(dist / 1000);
                    let tenth = ((dist % 1000) / 100) as u8;
                    [lk.code, 0, 0, lk.arrow, km[0], km[1], 0x10, tenth]
                }));
                // 0x123 HU_CLU_PE_07: bytes 0-2 = FF FF FF (no lane dist), byte 7 = bar %
                f.can.push((0x123, [0xFF, 0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0x00, bar_2d(dist, near)]));
                // 0x1E7 HU_CLU_PE_13: [unit<<4|tenth, HH, MM, 00, dist_hi, dist_lo, 09, 00] (BE)
                if eh != 0xFF || rem > 0 {
                    f.can.push((0x1E7, if rem < 1000 {
                        let x = be(rem);
                        [0x00, eh, em, 0x00, x[0], x[1], 0x09, 0x00]
                    } else {
                        let x = be(rem / 1000);
                        let tenth = ((rem % 1000) / 100) as u8;
                        [0x10 | tenth, eh, em, 0x00, x[0], x[1], 0x09, 0x00]
                    }));
                }
                f.dest = r.dest.as_deref().filter(|s| !s.is_empty()).map(text_destination_2d);
                f.street = (!street.is_empty()).then(|| text_street(&street));
            }
        }
        Some(f)
    }

    fn render(&mut self, refresh: Refresh) {
        let Some(f) = self.frames() else {
            if self.active && self.route.state == Some(0) {
                self.end("the phone ended guidance");
            }
            return;
        };
        let fast_ids = self.profile.fast_ids();
        let tp_id = self.profile.tp_text_id();
        let mut out = Vec::new();
        for (id, d) in &f.can {
            let again = refresh == Refresh::All || (refresh == Refresh::Fast && fast_ids.contains(id));
            if again || !self.sent.can.contains(&(*id, *d)) {
                out.push(can(*id, d));
            }
        }
        // text only when it changes; the list is blanked first, as the built-in nav does
        if f.dest != self.sent.dest {
            out.push(tp(tp_id, f.dest.as_deref().unwrap_or(&BLANK_DEST)));
        }
        if f.street != self.sent.street {
            out.push(tp(tp_id, f.street.as_deref().unwrap_or(&BLANK_STREET)));
        }
        if self.profile == Profile::Gen3 && f.list != self.sent.list {
            out.push(tp(0x6E7, &BLANK_LIST));
            if let Some(l) = &f.list {
                out.push(tp(0x6E7, l));
            }
        }
        if self.profile == Profile::Gen3 && f.lanes != self.sent.lanes {
            let z = {
                let mut z = vec![0u8; 81];
                z[0] = BLANK_LANES[0];
                z
            };
            let l = f.lanes.clone().unwrap_or(z);
            out.push(tp(0x680, &l));
            out.push(tp(0x681, &l));
        }
        if !self.active {
            log!("hud: guidance started - CarPlay directions on the cluster/HUD ({})", self.profile.name());
            self.active = true;
        }
        self.touch_own();
        let id_tag = match self.profile { Profile::Gen3 => "4CC", Profile::Classic2D => "115" };
        let note = format!("{id_tag} {} | list {} | lanes {}",
            f.can.first().map_or(String::new(), |(_, d)| crate::hex(&d[..6], 6)),
            f.list.as_deref().map_or(String::new(), |l| crate::hex(&l[..5], 5)),
            if f.lanes.is_some() { "on" } else { "off" });
        if note != self.last_note {
            log!("hud: -> {note} ({} m)", self.route.dist_to_maneuver.unwrap_or(0));
            self.last_note = note;
        }
        self.sent = f;
        if refresh == Refresh::All {
            self.last_refresh = Instant::now();
        }
        if refresh != Refresh::No {
            self.last_fast = Instant::now();
        }
        if !out.is_empty() {
            self.send(out);
        }
    }

    fn touch_own(&mut self) {
        // NDG: no libhudshim in micommanager, so no flag file is ever written (hud_own is ignored)
    }

    fn disown(&mut self) {
        if self.owned_at.take().is_some() && !self.own.is_empty() {
            let _ = std::fs::remove_file(&self.own);
        }
    }

    fn send(&mut self, frames: Vec<Out>) {
        let Some(tx) = &self.out else { return };
        match tx.try_send(frames) {
            Ok(()) => {}
            Err(mpsc::TrySendError::Full(_)) => {
                self.out_drops = self.out_drops.saturating_add(1);
                if self.out_drops == 1 || self.out_drops % 100 == 0 {
                    log!("hud: UART queue full, dropped {} refresh batch(es)", self.out_drops);
                }
            }
            Err(mpsc::TrySendError::Disconnected(_)) => {
                log!("hud: UART writer disconnected");
                self.out = None;
            }
        }
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Refresh {
    No,
    Fast,
    All,
}

/// A made-up route through the same path as the phone's messages (`iap2bt hud-demo <conf>`): a
/// right turn with lanes from 600 m, then a left turn, then arrival. For the VM's micom emulator
/// and a parked car test without CarPlay.
pub fn demo_route() -> Vec<(u64, Vec<u8>)> {
    let man = |i: u16, kind: u8, road: &str, between: u32, lanes: Option<u16>| RouteGuidanceManeuverUpdate {
        display_component_id: Some(0),
        index: Some(i),
        description: None,
        maneuver_type: Some(kind),
        after_maneuver_road_name: Some(road.into()),
        distance_between: Some(between),
        distance_between_display: None,
        distance_between_units: None,
        driving_side: Some(0),
        junction_type: None,
        junction_element_angles: Vec::new(),
        exit_angle: None,
        linked_lane_guidance: lanes,
        exit_info: None,
    }
    .encode();
    let lane = |i: u16, status: u8, angles: &[i16]| LaneInformation {
        index: Some(i),
        status: Some(status),
        angles: angles.to_vec(),
        highlight_angle: angles.last().copied(),
    };
    let lanes = LaneGuidanceInformation {
        display_component_id: Some(0),
        index: Some(0),
        lanes: vec![lane(0, 0, &[-90]), lane(1, 0, &[0]), lane(2, 1, &[0, 90]), lane(3, 2, &[90])],
        description: None,
    }
    .encode();
    let upd = |cur: u16, to: u32, rem: u32, secs: u64, state: u8, shown: bool| RouteGuidanceUpdate {
        display_component_id: Some(0),
        state: Some(state),
        maneuver_state: Some(2),
        current_road_name: Some("Demo Vej".into()),
        destination_name: Some("HUD demo".into()),
        eta: None,
        time_remaining: Some(secs),
        distance_remaining: Some(rem),
        distance_remaining_display: None,
        distance_remaining_units: None,
        distance_to_maneuver: Some(to),
        distance_to_maneuver_display: None,
        distance_to_maneuver_units: None,
        current_maneuver_list: Some(cur.to_be_bytes().to_vec()),
        maneuver_count: Some(3),
        visible_in_app: Some(true),
        lane_guidance_index: shown.then_some(0),
        lane_guidance_count: Some(1),
        lane_guidance_shown: Some(shown),
        source_name: Some("Maps".into()),
        source_supports_route_guidance: Some(true),
        destination_time_zone_offset_minutes: None,
    }
    .encode();
    let mut v = vec![
        (0, man(0, 2, "Testvej", 0, Some(0))),
        (0, man(1, 1, "Prøve Allé", 300, None)),
        (0, man(2, 12, "HUD demo", 120, None)),
        (0, lanes),
    ];
    for d in (0..=600).rev().step_by(25) {
        v.push((700, upd(0, d, d + 420, 120, 1, d <= 300)));
    }
    for d in (0..=300).rev().step_by(25) {
        v.push((700, upd(1, d, d + 120, 60, 1, false)));
    }
    for d in (0..=120).rev().step_by(30) {
        v.push((700, upd(2, d, d, 20, 1, false)));
    }
    v.push((700, upd(2, 0, 0, 0, 2, false)));
    v.push((3000, upd(2, 0, 0, 0, 0, false)));
    v
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unhex(s: &str) -> Vec<u8> {
        s.split_whitespace().map(|h| u8::from_str_radix(h, 16).unwrap()).collect()
    }

    // messages the built-in nav handed to the micom on the 2026-11-29 17:11 drive
    #[test]
    fn text_is_byte_for_byte_what_the_built_in_nav_sends() {
        assert_eq!(wire_tp(0x6E7, &text_destination("Circle K")),
                   unhex("aa 04 03 16 06 e7 12 f4 00 43 00 69 00 72 00 63 00 6c 00 65 00 20 00 4b 00 00 e5"));
        assert_eq!(wire_tp(0x6E7, &text_street("Fyrrelunden")),
                   unhex("aa 04 03 1d 06 e7 19 f0 46 00 79 00 72 00 72 00 65 00 6c 00 75 00 6e 00 64 00 65 00 6e 00 00 00 00 fa"));
        assert_eq!(wire_tp(0x6E7, &BLANK_LIST), unhex("aa 04 03 07 06 e7 03 f2 00 00 00 ba"));
        assert_eq!(wire_tp(0x6E7, &text_list(&[0x48, 0x43, 0x46], "Fyrrelunden")),
                   unhex("aa 04 03 22 06 e7 1e f2 03 48 43 46 46 00 79 00 72 00 72 00 65 00 6c 00 75 00 6e 00 64 00 65 00 6e 00 00 00 00 00 8e"));
        // and a CAN frame the head unit wrote (checksum rule)
        assert_eq!(*wire_can(0x4D8, &[0xff, 0x13, 0xff, 0xff, 0x7f, 0xff, 0xff, 0xff]).last().unwrap(), 0x1D);
    }

    #[test]
    fn lanes_left_left_straight_right_as_the_built_in_nav() {
        let lane = |status, angles: &[i16]| LaneInformation { index: None, status: Some(status), angles: angles.to_vec(), highlight_angle: None };
        let g = LaneGuidanceInformation {
            display_component_id: None,
            index: Some(0),
            lanes: vec![lane(1, &[-90]), lane(1, &[-90]), lane(0, &[0, 90])],
            description: None,
        };
        let mut want = unhex("f1 03 00 01 01 0f 00 00 00 00 00 00 00 00 00 00 00 00 00 07 00 00 07 00 00 10 12");
        want.resize(81, 0);
        assert_eq!(lanes_msg(&g), want);
        assert_eq!(*wire_tp(0x680, &want).last().unwrap(), 0xd0);
    }

    fn hud() -> Hud {
        let mut h = Hud::new("");
        h.now_utc = || 17 * 3600 + 12 * 60; // 17:12 UTC
        h
    }

    #[test]
    fn a_route_from_the_phone_becomes_the_built_in_navs_frames() {
        let mut h = hud();
        for (_, f) in demo_route().into_iter().take(4) {
            h.on_frame(&f);
        }
        assert!(h.frames().is_none(), "no guidance update yet");
        let upd = |to: u32, rem: u32, shown: bool| {
            let mut u = RouteGuidanceUpdate::decode(&demo_route()[4].1).unwrap();
            u.distance_to_maneuver = Some(to);
            u.distance_remaining = Some(rem);
            u.lane_guidance_shown = Some(shown);
            u.lane_guidance_index = Some(0);
            u.time_remaining = Some(3 * 60);
            u.encode()
        };
        h.tz_min = 60;
        h.on_frame(&upd(600, 1020, false));
        let f = h.frames().unwrap();
        // far: the HUD code (43 right) in d0, 600 m; 300 m on to the next turn
        assert_eq!(f.can[0], (0x4CC, [0x43, 0, 0, 0xFF, 0x58, 0x02, 0xF0, 0]));
        assert_eq!(f.can[1], (0x63E, [0, 0, 0x58, 0x02, 0x2C, 0x01, 0x78, 0x00]));
        assert_eq!(f.can[2], (0x640, [0x58, 0x02, 0, 0, 0xFF, 0xFF, 0xFF, 0]));
        // 1.0 km to go, ETA 18:15 (17:12 UTC + 3 min, UTC+1)
        assert_eq!(f.can[3], (0x4E8, [0x01, 18, 15, 0xFF, 1, 0, 0x60, 0]));
        assert_eq!(f.street, Some(text_street("Testvej")));
        assert_eq!(f.dest, Some(text_destination("HUD demo")));
        assert_eq!(f.list, Some(text_list(&[0x43, 0x46, 0x71], "Testvej")));
        assert_eq!(f.lanes, None);

        h.on_frame(&upd(250, 670, true));
        let f = h.frames().unwrap();
        assert_eq!(f.can[0], (0x4CC, [0x0D, 0, 0, 0x0C, 0xFA, 0, 0, 0]), "near: turn, arrow right, 250 m");
        assert_eq!(f.can[2].1[7], 70, "approach bar");
        assert_eq!(f.can[3], (0x4E8, [0x00, 18, 15, 0x0C, 0x9E, 0x02, 0x60, 0]), "670 m in metres, arrow");
        let l = f.lanes.expect("lanes");
        assert_eq!(&l[..7], &[0xF1, 4, 0, 0x03, 0x03, 0x05, 0x01], "lanes 3 and 4 to take");
        assert_eq!(&l[19..31], &[0x07, 0, 0, 0x01, 0, 0, 0x10, 0x12, 0, 0x03, 0, 0]);
    }

    #[test]
    fn u_turn_arrival_and_the_end() {
        let mut h = hud();
        let man = |i: u16, kind: u8| RouteGuidanceManeuverUpdate {
            display_component_id: None, index: Some(i), description: None, maneuver_type: Some(kind),
            after_maneuver_road_name: Some("Fyrrelunden".into()), distance_between: None, distance_between_display: None,
            distance_between_units: None, driving_side: None, junction_type: None, junction_element_angles: Vec::new(),
            exit_angle: None, linked_lane_guidance: None, exit_info: None,
        }.encode();
        h.on_frame(&man(0, 4));
        h.on_frame(&man(1, 12));
        let mut u = RouteGuidanceUpdate::decode(&demo_route()[4].1).unwrap();
        u.current_maneuver_list = Some(vec![0, 0]);
        u.distance_to_maneuver = Some(5);
        h.on_frame(&u.encode());
        assert_eq!(h.frames().unwrap().can[0], (0x4CC, [0x1F, 0, 0, 0x24, 5, 0, 0, 0]), "U-turn as the built-in nav sends it");
        u.current_maneuver_list = Some(vec![0, 1]);
        u.distance_to_maneuver = Some(30);
        h.on_frame(&u.encode());
        assert_eq!(h.frames().unwrap().can[0], (0x4CC, [0x71, 0, 0, 0, 0x1E, 0, 0, 0]), "destination in 30 m");
        assert!(h.active);
        u.state = Some(0);
        h.on_frame(&u.encode());
        assert!(!h.active, "the phone ended guidance");
        assert!(h.frames().is_none());
    }

    #[test]
    fn roundabout_and_lane_angles() {
        // RHT (counter-clockwise 0x60 + k, quantized to factory AppNavi octants)
        assert_eq!(roundabout(None, false), Look { code: 0x60, arrow: 0x00, mode: 0x60 });
        assert_eq!(roundabout(Some(0), false), Look { code: 0x60, arrow: 0x00, mode: 0x60 });
        assert_eq!(roundabout(Some(45), false), Look { code: 0x61, arrow: 0x06, mode: 0x61 });
        assert_eq!(roundabout(Some(55), false), Look { code: 0x61, arrow: 0x06, mode: 0x61 });
        assert_eq!(roundabout(Some(90), false), Look { code: 0x63, arrow: 0x0C, mode: 0x63 });
        assert_eq!(roundabout(Some(135), false), Look { code: 0x64, arrow: 0x12, mode: 0x64 });
        assert_eq!(roundabout(Some(180), false), Look { code: 0x66, arrow: 0x18, mode: 0x66 });
        assert_eq!(roundabout(Some(-135), false), Look { code: 0x68, arrow: 0x1E, mode: 0x68 });
        assert_eq!(roundabout(Some(-90), false), Look { code: 0x69, arrow: 0x24, mode: 0x69 });
        assert_eq!(roundabout(Some(-45), false), Look { code: 0x6B, arrow: 0x2A, mode: 0x6B });

        // LHT (clockwise 0xC0 + k, e.g. Australia / UK)
        assert_eq!(roundabout(Some(0), true), Look { code: 0xC0, arrow: 0x00, mode: 0xC0 });
        assert_eq!(roundabout(Some(90), true), Look { code: 0xC3, arrow: 0x0C, mode: 0xC3 });
        assert_eq!(roundabout(Some(-90), true), Look { code: 0xC9, arrow: 0x24, mode: 0xC9 });

        let rb_man = |i: u16, kind: u8, side: Option<u8>, angle: Option<i16>, road: &str| RouteGuidanceManeuverUpdate {
            display_component_id: Some(0),
            index: Some(i),
            description: None,
            maneuver_type: Some(kind),
            after_maneuver_road_name: Some(road.into()),
            distance_between: (i > 0).then_some(200),
            distance_between_display: None,
            distance_between_units: None,
            driving_side: side,
            junction_type: None,
            junction_element_angles: Vec::new(),
            exit_angle: angle,
            linked_lane_guidance: None,
            exit_info: None,
        };
        assert_eq!(look(&rb_man(0, 19, Some(1), None, "U")), Look { code: 0xC6, arrow: 0x18, mode: 0xC6 });
        assert_eq!(look(&rb_man(0, 19, Some(0), None, "U")), Look { code: 0x66, arrow: 0x18, mode: 0x66 });

        let upd_near = |cur: u16, to: u32| {
            let mut u = RouteGuidanceUpdate::decode(&demo_route()[4].1).unwrap();
            u.current_maneuver_list = Some(cur.to_be_bytes().to_vec());
            u.distance_to_maneuver = Some(to);
            u.encode()
        };

        // Gen3 near roundabout (103 m): 0x4CC keeps 0xC0 (not 0x0D), list sends [0xC0, 0xC3]
        let mut h3 = hud();
        h3.on_frame(&rb_man(0, 29, Some(1), Some(0), "The Broadway").encode());
        h3.on_frame(&rb_man(1, 28, Some(1), Some(90), "Next Rd").encode());
        h3.on_frame(&upd_near(0, 103));
        let f3 = h3.frames().unwrap();
        assert_eq!(f3.can[0], (0x4CC, [0xC0, 0, 0, 0x00, 0x67, 0x00, 0x00, 0x00]));
        assert_eq!(f3.can[2].1[7], 30);
        assert_eq!(f3.list, Some(text_list(&[0xC0, 0xC3], "The Broadway")));

        // Classic 2D near roundabout (103 m): 0x115 keeps 0xC0 (not 0x0D)
        let mut h2 = Hud::new_with_profile("", Profile::Classic2D, "test");
        h2.now_utc = || 12 * 3600;
        h2.on_frame(&rb_man(0, 29, Some(1), Some(0), "The Broadway").encode());
        h2.on_frame(&upd_near(0, 103));
        let f2 = h2.frames().unwrap();
        assert_eq!(f2.can[0], (0x115, [0xC0, 0, 0, 0x00, 0x00, 0x67, 0x00, 0x00]));

        assert_eq!([lane_arrow(0), lane_arrow(45), lane_arrow(90), lane_arrow(-90), lane_arrow(180)], [1, 2, 3, 7, 5]);
    }

    #[test]
    fn inster_2d_profile_frames_match_ndg_spec() {
        assert_eq!(detect_profile("auto", "Inster").0, Profile::Classic2D);
        assert_eq!(detect_profile("2d", "IONIQ 6").0, Profile::Classic2D);
        assert_eq!(detect_profile("3gen", "Inster").0, Profile::Gen3);

        let mut h = Hud::new_with_profile("", Profile::Classic2D, "test");
        h.now_utc = || 12 * 3600; // 12:00 UTC
        h.on_frame(&RouteGuidanceManeuverUpdate {
            display_component_id: Some(0),
            index: Some(0),
            description: None,
            maneuver_type: Some(2), // right turn
            after_maneuver_road_name: Some("R132".into()),
            distance_between: None,
            distance_between_display: None,
            distance_between_units: None,
            driving_side: None,
            junction_type: None,
            junction_element_angles: Vec::new(),
            exit_angle: None,
            linked_lane_guidance: None,
            exit_info: None,
        }.encode());
        h.on_frame(&RouteGuidanceUpdate {
            display_component_id: Some(0),
            state: Some(1),
            maneuver_state: None,
            current_road_name: None,
            destination_name: Some("Home".into()),
            eta: None,
            time_remaining: Some(1800), // 12:30
            distance_remaining: Some(1500),
            distance_remaining_display: None,
            distance_remaining_units: None,
            distance_to_maneuver: Some(82),
            distance_to_maneuver_display: None,
            distance_to_maneuver_units: None,
            current_maneuver_list: Some(0u16.to_be_bytes().to_vec()),
            maneuver_count: None,
            visible_in_app: None,
            lane_guidance_index: None,
            lane_guidance_count: None,
            lane_guidance_shown: None,
            source_name: None,
            source_supports_route_guidance: None,
            destination_time_zone_offset_minutes: None,
        }.encode());
        let f = h.frames().unwrap();
        // 0x115: BE 82m (0x0052), right turn 0x0C, near mode 0x0D
        assert_eq!(f.can[0], (0x115, [0x0D, 0, 0, 0x0C, 0x00, 0x52, 0x00, 0x00]));
        // 0x123: FF FF FF (no lane dist), bar = ceil(82*100/400) = 21 = 0x15
        assert_eq!(f.can[1], (0x123, [0xFF, 0xFF, 0xFF, 0x00, 0xFF, 0xFF, 0x00, 0x15]));
        // 0x1E7: 1.5 km -> byte0 = 0x15, 12:30, BE 1 km (0x0001), 0x09 0x00
        assert_eq!(f.can[2], (0x1E7, [0x15, 12, 30, 0x00, 0x00, 0x01, 0x09, 0x00]));
        assert!(f.can.iter().all(|(id, _)| *id != 0x4E8), "never emit 0x4E8 on 2D");
        assert!(f.list.is_none());
        assert!(f.lanes.is_none());
    }

    #[test]
    fn long_route_over_60_maneuvers_keeps_current_maneuver() {
        let mut h = hud();
        for i in 0..100u16 {
            h.on_frame(&RouteGuidanceManeuverUpdate {
                display_component_id: Some(0),
                index: Some(i),
                description: None,
                maneuver_type: Some(if i == 3 { 6 } else { 2 }),
                after_maneuver_road_name: Some(format!("Road {i}")),
                distance_between: None,
                distance_between_display: None,
                distance_between_units: None,
                driving_side: None,
                junction_type: None,
                junction_element_angles: Vec::new(),
                exit_angle: (i == 3).then_some(0),
                linked_lane_guidance: None,
                exit_info: None,
            }.encode());
        }
        let mut u = RouteGuidanceUpdate::decode(&demo_route()[4].1).unwrap();
        u.current_maneuver_list = Some(3u16.to_be_bytes().to_vec());
        u.distance_to_maneuver = Some(250);
        u.distance_remaining = Some(166_000);
        h.on_frame(&u.encode());
        let f = h.frames().expect("current maneuver #3 must not be evicted on long routes");
        assert_eq!(f.street, Some(text_street("Road 3")));
    }

    #[test]
    fn near_far_hysteresis_on_gen3_and_classic_2d() {
        let man = |i: u16, kind: u8| {
            RouteGuidanceManeuverUpdate {
                display_component_id: Some(0),
                index: Some(i),
                description: None,
                maneuver_type: Some(kind),
                after_maneuver_road_name: Some("Testvej".into()),
                distance_between: None,
                distance_between_display: None,
                distance_between_units: None,
                driving_side: None,
                junction_type: None,
                junction_element_angles: Vec::new(),
                exit_angle: None,
                linked_lane_guidance: None,
                exit_info: None,
            }
            .encode()
        };
        let upd = |cur: u16, to: u32| {
            let mut u = RouteGuidanceUpdate::decode(&demo_route()[4].1).unwrap();
            u.current_maneuver_list = Some(cur.to_be_bytes().to_vec());
            u.distance_to_maneuver = Some(to);
            u.encode()
        };

        for profile in [Profile::Gen3, Profile::Classic2D] {
            let mut h = Hud::new_with_profile("", profile, "test");
            h.now_utc = || 12 * 3600;
            h.on_frame(&man(0, 2)); // right turn: far code 0x43, near mode 0x0D
            h.on_frame(&man(1, 1)); // left turn: far code 0x46, near mode 0x0D

            let is_near = |h: &Hud| {
                let f = h.frames().unwrap();
                match profile {
                    Profile::Gen3 => f.can[0].1[0] == 0x0D && f.can[2].1[7] > 0,
                    Profile::Classic2D => f.can[0].1[0] == 0x0D && f.can[1].1[7] > 0,
                }
            };

            h.on_frame(&upd(0, 450));
            assert!(!is_near(&h), "{profile:?}: 450 m starts far");
            h.on_frame(&upd(0, 401));
            assert!(!is_near(&h), "{profile:?}: 401 m stays far");
            h.on_frame(&upd(0, 400));
            assert!(is_near(&h), "{profile:?}: 400 m enters near");
            h.on_frame(&upd(0, 425));
            assert!(is_near(&h), "{profile:?}: 425 m stays near (hysteresis)");
            h.on_frame(&upd(0, 450));
            assert!(is_near(&h), "{profile:?}: 450 m boundary stays near");
            h.on_frame(&upd(0, 451));
            assert!(!is_near(&h), "{profile:?}: 451 m exits to far");
            h.on_frame(&upd(0, 425));
            assert!(!is_near(&h), "{profile:?}: 425 m stays far until <= 400 m");
            h.on_frame(&upd(0, 350));
            assert!(is_near(&h), "{profile:?}: 350 m re-enters near");
            // Advancing to the next maneuver resets hysteresis
            h.on_frame(&upd(1, 425));
            assert!(!is_near(&h), "{profile:?}: new maneuver at 425 m starts far");
        }
    }

    #[test]
    fn send_drops_when_queue_full_without_disconnecting() {
        let mut h = hud();
        let (tx, rx) = mpsc::sync_channel(HUD_QUEUE_CAP);
        h.out = Some(tx);

        for _ in 0..HUD_QUEUE_CAP + 10 {
            h.send(vec![can(0x4CC, &[0; 8])]);
        }
        assert!(h.out.is_some(), "full queue must not disconnect UART sender");
        assert_eq!(h.out_drops, 10);

        drop(rx);
        h.send(vec![can(0x4CC, &[0; 8])]);
        assert!(h.out.is_none(), "disconnected receiver must clear self.out");
    }
    // ---- turn order, re-routes and the phone's units (made-up routes) ----

    fn step(i: u16, kind: u8, side: u8, angle: Option<i16>, between: Option<u32>) -> Vec<u8> {
        RouteGuidanceManeuverUpdate {
            display_component_id: Some(0),
            index: Some(i),
            description: None,
            maneuver_type: Some(kind),
            after_maneuver_road_name: Some(format!("Road {i}")),
            distance_between: between,
            distance_between_display: None,
            distance_between_units: None,
            driving_side: Some(side),
            junction_type: None,
            junction_element_angles: Vec::new(),
            exit_angle: angle,
            linked_lane_guidance: None,
            exit_info: None,
        }
        .encode()
    }

    fn update(list: Option<&[u16]>, to: Option<u32>, state: Option<u8>, app: Option<&str>) -> RouteGuidanceUpdate {
        RouteGuidanceUpdate {
            display_component_id: Some(0),
            state,
            maneuver_state: None,
            current_road_name: None,
            destination_name: None,
            eta: None,
            time_remaining: None,
            distance_remaining: None,
            distance_remaining_display: None,
            distance_remaining_units: None,
            distance_to_maneuver: to,
            distance_to_maneuver_display: None,
            distance_to_maneuver_units: None,
            current_maneuver_list: list.map(|l| l.iter().flat_map(|v| v.to_be_bytes()).collect()),
            maneuver_count: None,
            visible_in_app: None,
            lane_guidance_index: None,
            lane_guidance_count: None,
            lane_guidance_shown: None,
            source_name: app.map(Into::into),
            source_supports_route_guidance: None,
            destination_time_zone_offset_minutes: None,
        }
    }

    fn record(h: &mut Hud, tag: &str) -> std::path::PathBuf {
        let p = std::env::temp_dir().join(format!("iap2bt-hud-{tag}-{}", std::process::id()));
        h.navrec = crate::navrec::NavRec::new(p.to_str().unwrap());
        p
    }

    fn read(p: &std::path::Path) -> serde_json::Value {
        serde_json::from_str(&std::fs::read_to_string(p).unwrap()).unwrap()
    }

    #[test]
    fn the_first_listed_maneuver_is_shown_and_the_next_ones_follow_it() {
        // an app that lists [this turn, the next one] (left-hand traffic): depart stub, left, two
        // roundabouts, two right turns; no distances between them
        let g = Some("Google Maps");
        let mut h = hud();
        let p = record(&mut h, "order");
        h.on_frame(&update(None, None, Some(3), g).encode());
        h.on_frame(&step(0, 11, 1, None, None));
        h.on_frame(&step(1, 1, 1, None, None));
        h.on_frame(&step(2, 30, 1, Some(90), None));
        h.on_frame(&step(3, 29, 1, Some(0), None));
        h.on_frame(&step(4, 2, 1, None, None));
        h.on_frame(&step(5, 2, 1, None, None));
        let codes = |h: &Hud| h.frames().unwrap().list.map(|l| l[..5].to_vec());

        // route start [0, 1]: the depart stub is skipped, the left turn #1 is the one shown
        h.on_frame(&update(Some(&[0, 1]), Some(0), Some(1), g).encode());
        assert_eq!(h.frames().unwrap().can[0], (0x4CC, [0x0D, 0, 0, 0x24, 0, 0, 0, 0]));
        assert_eq!(codes(&h), Some(vec![0xF2, 0x03, 0x46, 0xC3, 0xC0]));
        assert_eq!(read(&p)["mv"], 7);

        // [1, 2] at 40 m: still the left turn #1, not the roundabout #2 with #1's distance
        h.on_frame(&update(Some(&[1, 2]), Some(40), Some(1), g).encode());
        assert_eq!(h.frames().unwrap().can[0], (0x4CC, [0x0D, 0, 0, 0x24, 40, 0, 0, 0]));
        assert_eq!(codes(&h), Some(vec![0xF2, 0x03, 0x46, 0xC3, 0xC0]));
        let v = read(&p);
        assert_eq!((&v["mv"], &v["distance_m"], &v["mv2"], &v["mv3"]), (&json(7), &json(40), &json(33), &json(33)));

        // [2, 3] at 100 m: the roundabout #2 (exit to the right), then #3, then the right turn #4
        h.on_frame(&update(Some(&[2, 3]), Some(100), Some(1), g).encode());
        assert_eq!(h.frames().unwrap().can[0], (0x4CC, [0xC3, 0, 0, 0x0C, 100, 0, 0, 0]));
        assert_eq!(codes(&h), Some(vec![0xF2, 0x03, 0xC3, 0xC0, 0x43]));
        let v = read(&p);
        assert_eq!((&v["mv"], &v["angle"], &v["mv2"], &v["mv3"]), (&json(33), &json(270), &json(33), &json(8)));

        // [3] -> [3, 4] at 500 m: stays on #3 (and far again: a new maneuver starts far)
        h.on_frame(&update(Some(&[3]), Some(500), Some(1), g).encode());
        let far3 = (0x4CC, [0xC0, 0, 0, 0xFF, 0xF4, 0x01, 0xF0, 0x00]);
        assert_eq!(h.frames().unwrap().can[0], far3);
        h.on_frame(&update(Some(&[3, 4]), Some(500), Some(1), g).encode());
        assert_eq!(h.frames().unwrap().can[0], far3);
        assert_eq!(codes(&h), Some(vec![0xF2, 0x03, 0xC0, 0x43, 0x43]));

        // a quick re-route: state 5, then back to 1 with no list and no distance (unchanged fields are
        // left out): the maneuver and its distance are still there
        h.on_frame(&update(None, None, Some(5), None).encode());
        assert_eq!(h.frames().unwrap().can[0].1[0], 0x0A);
        h.on_frame(&update(None, None, Some(1), None).encode());
        assert_eq!(h.frames().unwrap().can[0], far3);
        let v = read(&p);
        assert_eq!((&v["state"], &v["mv"], &v["distance_m"], &v["mv2"]), (&json(1), &json(33), &json(500), &json(8)));
        // an empty list while guiding changes nothing either
        h.on_frame(&update(Some(&[]), None, Some(1), None).encode());
        assert_eq!(h.frames().unwrap().can[0], far3);
        let _ = std::fs::remove_file(&p);
    }

    fn json(v: i64) -> serde_json::Value {
        serde_json::json!(v)
    }

    #[test]
    fn a_double_junction_shows_its_first_part_and_lists_what_comes_after_it() {
        // Apple Maps lists both parts of one junction, [4, 5] (right, then left at once), each with a
        // distance between; #6 follows 150 m later
        let mut h = hud();
        let p = record(&mut h, "double");
        h.on_frame(&step(4, 2, 0, None, Some(1000)));
        h.on_frame(&step(5, 1, 0, None, Some(1000)));
        h.on_frame(&step(6, 49, 0, None, Some(150)));
        h.on_frame(&update(Some(&[4, 5]), Some(979), Some(1), Some("Maps")).encode());
        let f = h.frames().unwrap();
        assert_eq!(f.can[0], (0x4CC, [0x43, 0, 0, 0xFF, 0xD3, 0x03, 0xF0, 0x00]), "the right turn #4, not #5");
        assert_eq!(f.can[1], (0x63E, [0, 0, 0xD3, 0x03, 0x96, 0x00, 0, 0]));
        assert_eq!(f.list.as_ref().map(|l| l[..5].to_vec()), Some(vec![0xF2, 0x02, 0x43, 0x47, 0x00]));
        let v = read(&p);
        assert_eq!((&v["mv"], &v["turn_side"], &v["mv2"], &v["d2_m"]), (&json(8), &serde_json::json!("R"), &json(5), &json(150)));
        assert!(v.get("mv3").is_none());
        // the same list from an app that lists [this turn, the next one]: #5 is the next one
        h.on_frame(&update(None, None, None, Some("Google Maps")).encode());
        assert_eq!(read(&p)["mv2"], 7);
        let _ = std::fs::remove_file(&p);
    }

    #[test]
    fn a_new_route_leaves_nothing_of_the_old_one() {
        let mut h = hud();
        for i in 0..6 {
            h.on_frame(&step(i, 1, 0, None, Some(200)));
        }
        h.on_frame(&update(Some(&[4]), Some(300), Some(1), None).encode());
        assert!(h.frames().is_some());
        // a fresh calculation (state 3): maneuvers, list and distance go
        h.on_frame(&update(None, None, Some(3), None).encode());
        assert!(h.route.maneuvers.is_empty() && h.route.current.is_empty());
        assert_eq!((h.route.dist_to_maneuver, h.route.disp), (None, None));
        // repeated state 3 updates do not wipe what arrived since
        h.on_frame(&step(0, 2, 0, None, None));
        h.on_frame(&update(None, None, Some(3), None).encode());
        assert_eq!(h.route.maneuvers.len(), 1);

        // a re-route in place (state 5, then a new table from index 0): the old tail goes
        let mut h = hud();
        for i in 0..6 {
            h.on_frame(&step(i, 1, 0, None, Some(200)));
        }
        h.on_frame(&update(Some(&[4]), Some(300), Some(1), None).encode());
        h.on_frame(&update(None, None, Some(5), None).encode());
        h.on_frame(&step(0, 2, 0, None, Some(80)));
        h.on_frame(&step(1, 12, 0, None, Some(90)));
        assert_eq!(h.route.maneuvers.keys().copied().collect::<Vec<u16>>(), [0, 1]);

        // no list but a distance: the first maneuver that is not the depart stub
        let mut h = hud();
        h.on_frame(&step(0, 11, 0, None, None));
        h.on_frame(&step(1, 2, 0, None, None));
        h.on_frame(&update(None, Some(250), Some(1), None).encode());
        assert_eq!(h.route.primary_and_list_base(false), (Some(1), Some(1)));
        assert_eq!(h.frames().unwrap().can[0], (0x4CC, [0x0D, 0, 0, 0x0C, 250, 0, 0, 0]));
        // arrived: nothing is made up
        assert_eq!(h.route.primary_and_list_base(true), (None, None));
        // the last index of the table does not overflow the look-ahead
        let mut h = hud();
        h.on_frame(&step(u16::MAX, 2, 0, None, None));
        h.on_frame(&update(Some(&[u16::MAX]), Some(900), Some(1), None).encode());
        assert!(h.frames().is_some());
    }

    #[test]
    fn a_uk_iphones_miles_and_yards_reach_the_record_as_such() {
        let mut h = hud();
        let p = record(&mut h, "units");
        h.on_frame(&step(0, 2, 1, None, None));
        // far: 805 m shown as "0.5", iAP2 unit 1 = miles
        let mut u = update(Some(&[0]), Some(805), Some(1), Some("Maps"));
        u.distance_to_maneuver_display = Some("0.5".into());
        u.distance_to_maneuver_units = Some(1);
        h.on_frame(&u.encode());
        let v = read(&p);
        assert_eq!((&v["disp_e3"], &v["disp_unit"], &v["distance_m"]), (&json(500), &json(5), &json(805)));
        // the next update carries the metres only (text and unit unchanged): still 0.5 mi
        h.on_frame(&update(None, Some(790), None, None).encode());
        assert_eq!(h.route.disp, Some((500, 5)));
        // the kept text no longer fits the metres: the metres, in the phone's unit
        h.on_frame(&update(None, Some(480), None, None).encode());
        assert_eq!(h.route.disp, Some((300, 5)));
        // near: 153 m shown as "170", iAP2 unit 3 = yards
        let mut u = update(None, Some(153), None, None);
        u.distance_to_maneuver_display = Some("170".into());
        u.distance_to_maneuver_units = Some(3);
        h.on_frame(&u.encode());
        let v = read(&p);
        assert_eq!((&v["disp_e3"], &v["disp_unit"]), (&json(170_000), &json(7)));
        h.on_frame(&update(None, Some(150), None, None).encode());
        assert_eq!(h.route.disp, Some((170_000, 7)));
        h.on_frame(&update(None, Some(101), None, None).encode());
        assert_eq!(h.route.disp, Some((110_000, 7)), "110.5 yd, in steps of 10");
        // the unit changes with no text: the old text goes
        let mut u = update(None, Some(95), None, None);
        u.distance_to_maneuver_units = Some(2);
        h.on_frame(&u.encode());
        assert_eq!(h.route.disp, Some((100_000, 1)));
        // a phone that sends neither text nor unit: the record says so (CANService rounds itself)
        let mut h = hud();
        h.on_frame(&step(0, 2, 0, None, None));
        h.on_frame(&update(Some(&[0]), Some(153), Some(1), None).encode());
        assert_eq!(h.route.disp, None);
        let _ = std::fs::remove_file(&p);
    }
}
