//! NDG: the CarPlay guidance record for CANService nav-follow (config `nav_record=<path>`).
//!
//! The phone's iAP2 route guidance (0x5201 / 0x5202 / 0x5204, decoded in hud.rs) is written to a small
//! RAM JSON file. NDG's CANService (aa-cluster-tbt/follow.sh) reads it next to the Android Auto record
//! (/tmp/.ndg_aa_nav.json, written by aa_nav.so) and builds, checks, rate-limits and logs every cluster
//! frame itself. This binary never writes a cluster frame or touches a UART (hud.rs: output disabled).
//!
//! The record uses the Android Auto record's keys and numbering so one encoder serves both phones:
//!   src "carplay", active 1, state (iAP2 RouteGuidanceState: 0 none, 1 active, 2 arrived, 3 loading,
//!   4 locating, 5 rerouting, 6 proceed to route; -1 unknown), nsteps (maneuvers in the phone's current list),
//!   mv        next maneuver as the RICH Android Auto NavigationType (aa_nav_parse.h numbering:
//!             5/6 slight L/R, 7/8 L/R, 9/10 sharp, 11/12 U-turn, 3/4 keep, 21/22 off-ramp, 32-35 roundabouts,
//!             36 straight, 37 ferry, 39/41/42 destination; 0 = no Android Auto equivalent, -1 = none yet),
//!   angle     roundabout exit angle in the Android Auto convention (1..360, -1 = none),
//!   turn_side "L" / "R" / "" (from mv), distance_m (to the maneuver, -1 unknown), road (the road after it),
//!   dest_m / eta_s (remaining, -1 unknown), eta_hhmm (local, from the phone's time zone), dest_name,
//!   lanes     "shape[*][+shape[*]]|..." per lane, left to right, Android Auto LaneDirection shapes (1 straight,
//!             2/3 slight L/R, 4/5 L/R, 6/7 sharp L/R, 8/9 U-turn L/R), '*' = a shape the phone recommends;
//!             "!" = the phone's lanes cannot be shown (> 8 lanes, or a lane with 0 or > 3 shapes); "" = none,
//!   disp_e3 / disp_unit  the distance the phone displays x1000 and its unit in the Android Auto numbering
//!             (1 m, 2 km, 3 km with a decimal, 4 mi, 5 mi with a decimal, 7 yd; -1 unknown). The phone's own
//!             unit field is Apple's 0-based RouteGuidanceDisplayUnits (0 km, 1 mi, 2 m, 3 yd, 4 ft), mapped
//!             in `display`. Feet are given as yards (the cluster has none). When the phone sends metres and
//!             a unit but no text, the metres are given in that unit, small values in the built-in nav's
//!             steps of 10 (`rounded`),
//!   mv2 / angle2 / d2_m, mv3 / angle3 / d3_m  the two maneuvers after the next one (d = metres between),
//!   seq / end (write counter, equal when the record is whole), M (monotonic ms), T (wall-clock ms).
//! When guidance ends: {"src":"carplay","active":0,"cleared":1,...} (no names). Written to <path>.tmp and
//! renamed; rewritten on every change and at least every 2 s while guidance runs (CANService treats a
//! record older than 10 s as stale).
//!
//! The maneuver / angle / lane mapping reproduces the lost NDG patch (recovered from the shipped
//! 20261215 binary's code, 2026-12-17).

use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use iap2_csm::messages::route_guidance::{LaneGuidanceInformation, RouteGuidanceManeuverUpdate};
use serde_json::{Map, Value, json};

use crate::log;

const HEARTBEAT: Duration = Duration::from_secs(2);
const MAX_LANES: usize = 8;
const MAX_SHAPES: usize = 3;

/// iAP2 maneuver type (LIVI numbering, as in hud.rs `look`) -> rich Android Auto NavigationType.
pub fn aa_mv(m: &RouteGuidanceManeuverUpdate) -> i64 {
    let lh = m.driving_side == Some(1);
    match m.maneuver_type.unwrap_or(0) {
        0 => 2,                              // no turn -> name change
        1 | 20 => 7,                         // left, end of road left
        2 | 21 => 8,                         // right, end of road right
        3 | 5 | 9 => 36,                     // straight, follow road, on ramp
        4 | 18 | 26 => if lh { 12 } else { 11 }, // U-turns
        6 | 7 | 19 | 28..=46 => {
            // roundabouts: clockwise (32/33) in left-hand traffic, counter-clockwise (34/35) otherwise;
            // the "angle" variant when the exit angle is known
            let base = if exit_angle(m).is_some() { 33 } else { 32 };
            if lh { base } else { base + 2 }
        }
        8 => if lh { 21 } else { 22 },       // off ramp
        10 | 12 | 27 => 39,                  // end of navigation, arrived, end of directions
        11 => 1,                             // proceed to route -> depart
        13 | 52 => 3,                        // keep left, change highway left
        14 | 53 => 4,                        // keep right, change highway right
        15..=17 => 37,                       // ferries
        22 => 21,                            // off ramp left
        23 => 22,                            // off ramp right
        24 => 41,                            // arrived on the left
        25 => 42,                            // arrived on the right
        47 => 9,                             // sharp left
        48 => 10,                            // sharp right
        49 => 5,                             // slight left
        50 => 6,                             // slight right
        _ => 0,                              // no Android Auto equivalent
    }
}

/// The roundabout exit angle the phone gives (iAP2: 0 = straight on, + = right), U-turn roundabout = 180.
fn exit_angle(m: &RouteGuidanceManeuverUpdate) -> Option<i16> {
    match m.maneuver_type.unwrap_or(0) {
        6 | 7 | 28..=46 => m.exit_angle,
        19 => Some(180),
        _ => None,
    }
}

/// -180 < a <= 180
fn norm(a: i16) -> i32 {
    let a = i32::from(a).rem_euclid(360);
    if a > 180 { a - 360 } else { a }
}

/// The Android Auto turn_angle for a roundabout (1..360), -1 = not a roundabout / no angle.
pub fn aa_angle(m: &RouteGuidanceManeuverUpdate) -> i64 {
    let Some(a) = exit_angle(m) else { return -1 };
    let a = norm(a);
    let c = if m.driving_side == Some(1) { 180 + a } else { 180 - a };
    i64::from(if c > 0 { c } else { 360 })
}

/// One lane angle -> Android Auto LaneDirection shape.
pub fn lane_shape(a: i16, left_hand: bool) -> u8 {
    match norm(a) {
        -10..=10 => 1,
        11..=60 => 3,
        61..=120 => 5,
        121..=169 => 7,
        -60..=-11 => 2,
        -120..=-61 => 4,
        -169..=-121 => 6,
        170..=179 => 9,
        180 => if left_hand { 9 } else { 8 },
        _ => 8,
    }
}

/// The lane string (see the module notes); "" when there are no lanes.
pub fn lanes(g: &LaneGuidanceInformation, left_hand: bool) -> String {
    if g.lanes.is_empty() {
        return String::new();
    }
    if g.lanes.len() > MAX_LANES {
        return "!".into();
    }
    let mut out = Vec::new();
    for l in &g.lanes {
        let src: Vec<i16> = if l.angles.is_empty() { l.highlight_angle.into_iter().collect() } else { l.angles.clone() };
        let mut shapes: Vec<u8> = Vec::new();
        for a in src {
            let s = lane_shape(a, left_hand);
            if !shapes.contains(&s) {
                shapes.push(s);
            }
        }
        if shapes.is_empty() || shapes.len() > MAX_SHAPES {
            return "!".into();
        }
        let good = l.status.unwrap_or(0) != 0;
        let hs = l.highlight_angle.map(|a| lane_shape(a, left_hand)).filter(|h| shapes.contains(h));
        let one: Vec<String> = shapes
            .iter()
            .map(|&s| format!("{s}{}", if good && hs.is_none_or(|h| h == s) { "*" } else { "" }))
            .collect();
        out.push(one.join("+"));
    }
    out.join("|")
}

/// The unit the phone counts a distance in.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum PhoneUnit {
    Km,
    Miles,
    Meters,
    Yards,
    Feet,
}

const M_PER_MILE: f64 = 1609.344;
const M_PER_YARD: f64 = 0.9144;
const M_PER_FOOT: f64 = 0.3048;
/// from here (about 995 yd) yards would need four digits: miles
const YARDS_MAX_M: u32 = 910;

impl PhoneUnit {
    /// Apple iAP2 RouteGuidanceDisplayUnits (0x5201 params 9 and 12, 0x5202 param 7): 0 km, 1 mi, 2 m,
    /// 3 yd, 4 ft. NOT Android Auto's unit numbers (1 m, 2/3 km, 4/5 mi, 6 ft, 7 yd): read as those, a
    /// UK / US iPhone's miles (1) and yards (3) would come out as metres and kilometres.
    pub fn from_iap2(u: u8) -> Option<PhoneUnit> {
        match u {
            0 => Some(PhoneUnit::Km),
            1 => Some(PhoneUnit::Miles),
            2 => Some(PhoneUnit::Meters),
            3 => Some(PhoneUnit::Yards),
            4 => Some(PhoneUnit::Feet),
            _ => None,
        }
    }

    /// The unit a distance text ends in ("200 yd", "0.5 mi", "1.2 km"), if it names one.
    fn from_suffix(tail: &str) -> Option<PhoneUnit> {
        match tail {
            "km" | "kilometer" | "kilometers" | "kilometre" | "kilometres" => Some(PhoneUnit::Km),
            "mi" | "mile" | "miles" => Some(PhoneUnit::Miles),
            "m" | "meter" | "meters" | "metre" | "metres" => Some(PhoneUnit::Meters),
            "yd" | "yds" | "yard" | "yards" => Some(PhoneUnit::Yards),
            "ft" | "foot" | "feet" => Some(PhoneUnit::Feet),
            _ => None,
        }
    }
}

/// Small distances (metres or yards) in the built-in navigation's steps: ..., 30, 20, 10, 5, 0.
pub fn quantize_small(v: u32) -> u32 {
    match v {
        0..=2 => 0,
        3..=7 => 5,
        _ => v.saturating_add(5) / 10 * 10,
    }
}

/// A distance text of the phone -> (value x1000, record unit, the phone's unit): ("1.3", km) ->
/// (1300, 3, Km); ("250", m) -> (250000, 1, Meters). A unit the text itself names wins over `unit`;
/// with neither, a bare number that is the metres in miles or in kilometres (from 600 m) says which.
/// Feet become yards in steps of 10. None when the text has no usable number or no unit can be told.
pub fn shown(s: &str, unit: Option<PhoneUnit>, dist_m: Option<u32>) -> Option<(i64, i64, PhoneUnit)> {
    let t = s.trim();
    let num: String = t.chars().take_while(|c| c.is_ascii_digit() || *c == '.' || *c == ',').collect();
    if !num.chars().any(|c| c.is_ascii_digit()) {
        return None;
    }
    let rev: String = t.chars().rev().take_while(char::is_ascii_alphabetic).collect();
    let tail: String = rev.chars().rev().collect::<String>().to_ascii_lowercase();
    let decimal = num.replace(',', ".");
    let ratio = || {
        let v = decimal.parse::<f64>().ok().filter(|v| *v > 0.2)?;
        let r = f64::from(dist_m.filter(|d| *d >= 600)?) / v;
        if (1350.0..=1900.0).contains(&r) {
            Some(PhoneUnit::Miles)
        } else if (850.0..=1150.0).contains(&r) {
            Some(PhoneUnit::Km)
        } else {
            None
        }
    };
    let u = PhoneUnit::from_suffix(&tail).or(unit).or_else(ratio)?;
    let (v, dec) = match u {
        // whole numbers only: a '.' or ',' in them groups thousands ("1,000 ft")
        PhoneUnit::Meters | PhoneUnit::Yards | PhoneUnit::Feet => {
            (num.replace(['.', ','], "").parse::<f64>().ok()?, false)
        }
        PhoneUnit::Km | PhoneUnit::Miles => (decimal.parse::<f64>().ok()?, decimal.contains('.')),
    };
    if !(0.0..=2_000_000.0).contains(&v) {
        return None;
    }
    let e3 = (v * 1000.0).round() as i64;
    Some(match u {
        PhoneUnit::Km => (e3, if dec { 3 } else { 2 }, u),
        PhoneUnit::Miles => (e3, if dec { 5 } else { 4 }, u),
        PhoneUnit::Meters => (e3, 1, u),
        PhoneUnit::Yards => (e3, 7, u),
        PhoneUnit::Feet => {
            let yd = (v * M_PER_FOOT / M_PER_YARD).round().min(2_000_000.0) as u32;
            (i64::from(quantize_small(yd)) * 1000, 7, u)
        }
    })
}

/// Metres in the phone's unit, for when it sends no text: (value x1000, record unit). Metric: metres in
/// steps of 10 below 1 km (at most 990), else km with one decimal. Imperial: miles with one decimal when
/// the phone counts in miles, or from about 995 yd; else yards in steps of 10 (at most 990).
pub fn rounded(dist_m: u32, unit: PhoneUnit) -> (i64, i64) {
    match unit {
        PhoneUnit::Meters | PhoneUnit::Km => {
            if dist_m < 1000 {
                (i64::from(quantize_small(dist_m).min(990)) * 1000, 1)
            } else {
                (i64::from(dist_m / 100) * 100, 3)
            }
        }
        PhoneUnit::Yards | PhoneUnit::Feet if dist_m < YARDS_MAX_M => {
            let yd = (f64::from(dist_m) / M_PER_YARD).round() as u32;
            (i64::from(quantize_small(yd).min(990)) * 1000, 7)
        }
        _ => ((f64::from(dist_m) / (M_PER_MILE / 10.0)).round() as i64 * 100, 5),
    }
}

/// Whether a distance text kept from an earlier update still fits the metres now: within one step of
/// what it shows (0.1 or 1 km / mile; a quarter of the distance, at least 20 m, for metres and yards).
pub fn agrees(disp: (i64, i64), dist_m: u32) -> bool {
    let (per, step) = match disp.1 {
        1 => (1.0, None),
        2 => (1000.0, Some(1000.0)),
        3 => (1000.0, Some(100.0)),
        4 => (M_PER_MILE, Some(M_PER_MILE)),
        5 => (M_PER_MILE, Some(M_PER_MILE / 10.0)),
        6 => (M_PER_FOOT, None),
        7 => (M_PER_YARD, None),
        _ => return false,
    };
    let d = f64::from(dist_m);
    let tol = step.unwrap_or((d / 4.0).max(20.0));
    (disp.0 as f64 / 1000.0 * per - d).abs() <= tol
}

/// What the phone displays, from one update alone: its text (`shown`) with the iAP2 unit field, else the
/// metres in that unit (`rounded`); (-1, -1) when neither can be told. hud.rs does the same across
/// updates (it keeps the text and the unit); this form is for the tests.
#[cfg(test)]
pub fn display(s: Option<&str>, unit: Option<u8>, dist_m: Option<u32>) -> (i64, i64) {
    let u = unit.and_then(PhoneUnit::from_iap2);
    if let Some((e3, code, _)) = s.and_then(|s| shown(s, u, dist_m)) {
        return (e3, code);
    }
    match (dist_m, u) {
        (Some(d), Some(u)) => rounded(d, u),
        _ => (-1, -1),
    }
}

fn side(mv: i64) -> &'static str {
    const S: [u8; 43] = [0, 0, 0, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 1, 2, 0, 0, 0, 1, 1, 2, 2, 0, 0, 0, 0, 0, 1, 2];
    match usize::try_from(mv).ok().and_then(|i| S.get(i)) {
        Some(1) => "L",
        Some(2) => "R",
        _ => "",
    }
}

/// The route as hud.rs holds it, for one record.
pub struct Snap<'a> {
    pub state: Option<u8>,
    pub nsteps: usize,
    pub cur: Option<&'a RouteGuidanceManeuverUpdate>,
    pub next: [Option<&'a RouteGuidanceManeuverUpdate>; 2],
    pub dist_to_maneuver: Option<u32>,
    pub disp: (i64, i64),
    pub dist_remaining: Option<u32>,
    pub time_remaining: Option<u64>,
    pub eta_hhmm: String,
    pub road: String,
    pub dest: String,
    pub lanes: String,
}

fn opt<T: Into<i64>>(v: Option<T>) -> Value {
    json!(v.map_or(-1, Into::into))
}

pub fn active_body(s: &Snap) -> Map<String, Value> {
    let arrived = s.state == Some(2);
    let mut m = Map::new();
    m.insert("src".into(), json!("carplay"));
    m.insert("active".into(), json!(1));
    m.insert("state".into(), json!(s.state.map_or(-1, i64::from)));
    let Some(cur) = s.cur else {
        // loading / rerouting / arrived with no maneuver list yet
        m.insert("mv".into(), json!(if arrived { 39 } else { -1 }));
        m.insert("distance_m".into(), json!(if arrived { 0 } else { -1 }));
        m.insert("dest_m".into(), opt(s.dist_remaining));
        m.insert("eta_s".into(), json!(s.time_remaining.map_or(-1, |t| t.min(i64::MAX as u64) as i64)));
        m.insert("dest_name".into(), json!(s.dest));
        return m;
    };
    let mut mv = aa_mv(cur);
    if arrived && mv < 39 {
        mv = 39;
    }
    m.insert("mv".into(), json!(mv));
    m.insert("angle".into(), json!(aa_angle(cur)));
    m.insert("turn_side".into(), json!(side(mv)));
    m.insert("distance_m".into(), if arrived { json!(0) } else { opt(s.dist_to_maneuver) });
    m.insert("road".into(), json!(s.road));
    m.insert("dest_m".into(), opt(s.dist_remaining));
    m.insert("eta_s".into(), json!(s.time_remaining.map_or(-1, |t| t.min(i64::MAX as u64) as i64)));
    m.insert("eta_hhmm".into(), json!(s.eta_hhmm));
    m.insert("dest_name".into(), json!(s.dest));
    m.insert("lanes".into(), json!(if arrived { String::new() } else { s.lanes.clone() }));
    m.insert("disp_e3".into(), json!(s.disp.0));
    m.insert("disp_unit".into(), json!(s.disp.1));
    m.insert("nsteps".into(), json!(s.nsteps));
    if !arrived {
        for (k, n) in s.next.iter().enumerate() {
            let Some(n) = n else { break };
            let i = k + 2;
            m.insert(format!("mv{i}"), json!(aa_mv(n)));
            m.insert(format!("angle{i}"), json!(aa_angle(n)));
            m.insert(format!("d{i}_m"), opt(n.distance_between));
        }
    }
    m
}

fn cleared_body() -> Map<String, Value> {
    let mut m = Map::new();
    m.insert("src".into(), json!("carplay"));
    m.insert("active".into(), json!(0));
    m.insert("cleared".into(), json!(1));
    m
}

fn mono_ms() -> i64 {
    let mut t = libc::timespec { tv_sec: 0, tv_nsec: 0 };
    // SAFETY: a valid timespec out-pointer
    unsafe { libc::clock_gettime(libc::CLOCK_MONOTONIC, &mut t) };
    t.tv_sec * 1000 + t.tv_nsec / 1_000_000
}

fn wall_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

pub struct NavRec {
    path: String,
    seq: u64,
    last: Option<Map<String, Value>>,
    last_write: Option<Instant>,
    live: bool,
    complained: bool,
}

impl NavRec {
    /// `path` empty = no record.
    pub fn new(path: &str) -> Option<NavRec> {
        if path.is_empty() {
            return None;
        }
        log!("navrec: CarPlay guidance -> {path} (read by CANService nav-follow; cluster frames only via CANService)");
        let _ = std::fs::remove_file(path);
        Some(NavRec { path: path.to_string(), seq: 0, last: None, last_write: None, live: false, complained: false })
    }

    /// Guidance is running: write when it changed or the heartbeat is due.
    pub fn active(&mut self, body: Map<String, Value>) {
        let due = self.last_write.is_none_or(|t| t.elapsed() >= HEARTBEAT);
        if self.live && !due && self.last.as_ref() == Some(&body) {
            return;
        }
        if !self.live {
            log!("navrec: CarPlay guidance record {} (active)", self.path);
        }
        self.live = true;
        self.write(body);
    }

    /// Guidance ended: one cleared record (only if an active one was written).
    pub fn clear(&mut self) {
        if !self.live {
            return;
        }
        self.live = false;
        log!("navrec: CarPlay guidance record {} (cleared)", self.path);
        self.write(cleared_body());
    }

    fn write(&mut self, body: Map<String, Value>) {
        self.seq += 1;
        let mut m = body.clone();
        m.insert("seq".into(), json!(self.seq));
        m.insert("end".into(), json!(self.seq));
        m.insert("M".into(), json!(mono_ms()));
        m.insert("T".into(), json!(wall_ms()));
        let mut text = Value::Object(m).to_string();
        text.push('\n');
        let tmp = format!("{}.tmp", self.path);
        let r = std::fs::write(&tmp, text.as_bytes()).and_then(|()| std::fs::rename(&tmp, &self.path));
        match r {
            Ok(()) => self.complained = false,
            Err(e) => {
                if !self.complained {
                    log!("navrec: cannot write {}: {e} - the cluster follower gets no CarPlay guidance", self.path);
                    self.complained = true;
                }
                let _ = std::fs::remove_file(&tmp);
            }
        }
        self.last = Some(body);
        self.last_write = Some(Instant::now());
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use iap2_csm::messages::route_guidance::LaneInformation;

    fn man(kind: u8, side: Option<u8>, exit: Option<i16>) -> RouteGuidanceManeuverUpdate {
        RouteGuidanceManeuverUpdate {
            display_component_id: None, index: Some(0), description: None, maneuver_type: Some(kind),
            after_maneuver_road_name: None, distance_between: Some(120), distance_between_display: None,
            distance_between_units: None, driving_side: side, junction_type: None,
            junction_element_angles: Vec::new(), exit_angle: exit, linked_lane_guidance: None, exit_info: None,
        }
    }

    #[test]
    fn maneuvers_map_to_the_android_auto_numbering() {
        assert_eq!(aa_mv(&man(1, None, None)), 7);
        assert_eq!(aa_mv(&man(2, None, None)), 8);
        assert_eq!(aa_mv(&man(4, None, None)), 11);
        assert_eq!(aa_mv(&man(4, Some(1), None)), 12);
        assert_eq!(aa_mv(&man(6, Some(0), None)), 34);
        assert_eq!(aa_mv(&man(6, Some(0), Some(90))), 35);
        assert_eq!(aa_mv(&man(28, Some(1), Some(-90))), 33);
        assert_eq!(aa_mv(&man(19, Some(1), None)), 33, "roundabout U-turn has an angle (180)");
        assert_eq!(aa_mv(&man(8, None, None)), 22);
        assert_eq!(aa_mv(&man(8, Some(1), None)), 21);
        assert_eq!(aa_mv(&man(12, None, None)), 39);
        assert_eq!(aa_mv(&man(24, None, None)), 41);
        assert_eq!(aa_mv(&man(49, None, None)), 5);
        assert_eq!(aa_mv(&man(53, None, None)), 4);
        assert_eq!(aa_mv(&man(16, None, None)), 37);
        assert_eq!(aa_mv(&man(51, None, None)), 0);
        assert_eq!(aa_mv(&man(0, None, None)), 2);
    }

    #[test]
    fn roundabout_angles() {
        assert_eq!(aa_angle(&man(1, None, Some(90))), -1, "not a roundabout");
        assert_eq!(aa_angle(&man(6, Some(0), None)), -1);
        assert_eq!(aa_angle(&man(6, Some(0), Some(0))), 180, "straight on");
        assert_eq!(aa_angle(&man(6, Some(0), Some(90))), 90, "right exit, counter-clockwise");
        assert_eq!(aa_angle(&man(6, Some(0), Some(-90))), 270);
        assert_eq!(aa_angle(&man(6, Some(1), Some(-90))), 90, "left exit, clockwise");
        assert_eq!(aa_angle(&man(6, Some(0), Some(180))), 360);
        assert_eq!(aa_angle(&man(19, None, None)), 360);
    }

    #[test]
    fn lane_strings() {
        let lane = |st: u8, angles: Vec<i16>, hl: Option<i16>| LaneInformation {
            index: None, status: Some(st), angles, highlight_angle: hl,
        };
        let g = |lanes: Vec<LaneInformation>| LaneGuidanceInformation {
            display_component_id: None, index: Some(0), lanes, description: None,
        };
        assert_eq!(lanes(&g(vec![]), false), "");
        let s = lanes(&g(vec![lane(0, vec![-90], None), lane(1, vec![0, 90], Some(90)), lane(2, vec![90], None)]), false);
        assert_eq!(s, "4|1+5*|5*");
        assert_eq!(lanes(&g(vec![lane(1, vec![], Some(-45))]), false), "2*");
        assert_eq!(lanes(&g(vec![lane(1, vec![0, 45, 90, 135], None)]), false), "!");
        assert_eq!(lanes(&g((0..9).map(|_| lane(0, vec![0], None)).collect()), false), "!");
        assert_eq!(lane_shape(180, false), 8);
        assert_eq!(lane_shape(180, true), 9);
        assert_eq!(lane_shape(-175, true), 8);
    }

    #[test]
    fn displayed_distance() {
        assert_eq!(display(Some("1.3"), Some(0), None), (1300, 3));
        assert_eq!(display(Some("12"), Some(0), None), (12000, 2));
        assert_eq!(display(Some("250"), Some(2), None), (250000, 1));
        assert_eq!(display(Some("0,5"), Some(1), None), (500, 5));
        assert_eq!(display(None, Some(2), None), (-1, -1));
        assert_eq!(display(Some("x"), Some(2), None), (-1, -1));
        assert_eq!(display(Some("250"), None, Some(250)), (-1, -1), "no unit and nothing to tell it by");
    }

    #[test]
    fn iphone_units_are_apples_zero_based_numbers_not_android_autos() {
        // record units: 1 m, 2 km, 3 km with a decimal, 4 mi, 5 mi with a decimal, 7 yd
        assert_eq!(PhoneUnit::from_iap2(0), Some(PhoneUnit::Km));
        assert_eq!(PhoneUnit::from_iap2(1), Some(PhoneUnit::Miles));
        assert_eq!(PhoneUnit::from_iap2(2), Some(PhoneUnit::Meters));
        assert_eq!(PhoneUnit::from_iap2(3), Some(PhoneUnit::Yards));
        assert_eq!(PhoneUnit::from_iap2(4), Some(PhoneUnit::Feet));
        assert_eq!(PhoneUnit::from_iap2(5), None);
        // a UK / US iPhone: unit 1 is miles (Android Auto's 1 is metres), unit 3 is yards (there: km)
        assert_eq!(display(Some("0.5"), Some(1), Some(805)), (500, 5));
        assert_eq!(display(Some("12"), Some(1), Some(19312)), (12000, 4));
        assert_eq!(display(Some("170"), Some(3), Some(153)), (170_000, 7));
        // a unit the text names wins over the field, also with a no-break space before it
        assert_eq!(display(Some("200\u{a0}yd"), None, Some(183)), (200_000, 7));
        assert_eq!(display(Some("0.5 mi"), Some(0), Some(805)), (500, 5));
        assert_eq!(display(Some("1.2 km"), None, None), (1200, 3));
        assert_eq!(display(Some("90\u{a0}m"), None, None), (90_000, 1));
        // a bare number and no unit field: the metres say whether it is miles or kilometres
        assert_eq!(display(Some("1.0"), None, Some(1609)), (1000, 5));
        assert_eq!(display(Some("1.6"), None, Some(1609)), (1600, 3));
        assert_eq!(display(Some("300"), None, Some(300)), (-1, -1));
        // feet: yards in steps of 10 (the cluster has no feet); a thousands separator is not a decimal
        assert_eq!(display(Some("500 ft"), None, None), (170_000, 7));
        assert_eq!(display(Some("1,000"), Some(4), None), (330_000, 7));
        assert_eq!(display(Some("1.000"), Some(2), None), (1_000_000, 1));
    }

    #[test]
    fn small_distances_round_in_the_built_in_navs_steps() {
        assert_eq!([0, 2, 3, 5, 7, 8, 14, 15, 103, 247, 996].map(quantize_small), [0, 0, 5, 5, 5, 10, 10, 20, 100, 250, 1000]);
        assert_eq!(quantize_small(u32::MAX) % 10, 0);
        // the phone sent metres and a unit but no text
        assert_eq!(display(None, Some(2), Some(153)), (150_000, 1));
        assert_eq!(display(None, Some(2), Some(4)), (5000, 1));
        assert_eq!(display(None, Some(2), Some(1)), (0, 1));
        assert_eq!(display(None, Some(0), Some(996)), (990_000, 1), "never four digits of metres");
        assert_eq!(display(None, Some(0), Some(1349)), (1300, 3));
        assert_eq!(display(None, Some(2), Some(12_345)), (12_300, 3));
        assert_eq!(display(None, Some(3), Some(153)), (170_000, 7), "167.3 yd -> 170 yd");
        assert_eq!(display(None, Some(3), Some(152)), (170_000, 7), "1 m of GPS jitter does not tick");
        assert_eq!(display(None, Some(4), Some(247)), (270_000, 7));
        assert_eq!(display(None, Some(3), Some(950)), (600, 5), "past 995 yd: miles");
        assert_eq!(display(None, Some(1), Some(805)), (500, 5));
        assert_eq!(display(None, Some(1), Some(1931)), (1200, 5));
        assert_eq!(display(None, Some(1), Some(50)), (0, 5), "the phone counts in miles: miles");
    }

    #[test]
    fn a_kept_distance_text_must_still_fit_the_metres() {
        assert!(agrees((250_000, 1), 262));
        assert!(!agrees((250_000, 1), 100));
        assert!(agrees((1300, 3), 1349) && agrees((1300, 3), 1250) && !agrees((1300, 3), 900));
        assert!(agrees((500, 5), 760) && !agrees((500, 5), 300));
        assert!(agrees((12_000, 2), 12_400) && !agrees((12_000, 2), 9000));
        assert!(agrees((170_000, 7), 153) && !agrees((170_000, 7), 60));
        assert!(agrees((10_000, 1), 0) && !agrees((-1, -1), 100));
    }

    #[test]
    fn record_written_cleared_and_heartbeat() {
        let p = std::env::temp_dir().join(format!("iap2bt-navrec-{}", std::process::id()));
        let path = p.to_str().unwrap().to_string();
        let mut r = NavRec::new(&path).unwrap();
        let cur = man(2, Some(0), None);
        let n2 = man(28, Some(0), Some(-90));
        let snap = Snap {
            state: Some(1), nsteps: 3, cur: Some(&cur), next: [Some(&n2), None], dist_to_maneuver: Some(250),
            disp: (250000, 1), dist_remaining: Some(4200), time_remaining: Some(600), eta_hhmm: "18:15".into(),
            road: "Main St".into(), dest: "Home".into(), lanes: "1|5*".into(),
        };
        r.active(active_body(&snap));
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&p).unwrap()).unwrap();
        assert_eq!(v["src"], "carplay");
        assert_eq!(v["mv"], 8);
        assert_eq!(v["turn_side"], "R");
        assert_eq!(v["distance_m"], 250);
        assert_eq!(v["mv2"], 35);
        assert_eq!(v["angle2"], 270);
        assert_eq!(v["d2_m"], 120);
        assert!(v.get("mv3").is_none());
        assert_eq!(v["seq"], v["end"]);
        let seq = v["seq"].as_u64().unwrap();
        r.active(active_body(&snap));
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&p).unwrap()).unwrap();
        assert_eq!(v["seq"].as_u64().unwrap(), seq, "unchanged and not due: not rewritten");
        r.clear();
        let v: Value = serde_json::from_str(&std::fs::read_to_string(&p).unwrap()).unwrap();
        assert_eq!(v["active"], 0);
        assert_eq!(v["cleared"], 1);
        assert!(v.get("dest_name").is_none(), "no names once cleared");
        let _ = std::fs::remove_file(&p);
    }
}
