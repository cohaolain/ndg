//! Apple Maps EV routing over CarPlay (charging stops, battery on arrival).
//!
//! The iPhone plans for an electric car when the identification says so (LIVI's vehicle
//! information/status groups: engine electric, charge plugs and their power) and the car answers
//! its 0xA100 StartVehicleStatusUpdates with 0xA101 updates that carry, next to LIVI's battery and
//! range fields, two JSON energy models: 26 the charging curve, 27 the consumption model.
//! The models and the field numbers are from KSubedi/ultimate-wireless-projection
//! (notes/carplay-ev.md, src/carplay-ev; driven and confirmed on a US Ioniq 5), which has them from
//! isaacwisdom/egmp-carplay-ev-routing and augard/evmaps (all GPL-3.0-or-later): its Ioniq 5
//! 77.4 kWh profile, with the EU plugs (CCS2 + Type 2) instead of CCS1 + J1772.
//!
//! LIVI's VehicleStatusUpdate has no 26/27, so `EvChannel` appends them to every 0xA101 on its
//! way out. The charge is the car's own: BMS_02 0x2FC xEV_SocDis (byte 7, 0.5 % steps; matched the
//! cluster 55 -> 54 % on the 2026-11-30 drive), which the bridge script's DLT keeper writes to
//! `ev_soc_file` as it sees it; `follow` passes every change on, and LIVI sends a 0xA101 for it
//! while the phone is subscribed. A fixed `ev_soc` (and `ev_range`) in the config replaces it.
//! The range is the charge at the model's 0.18 Wh/m (no range signal found on the HU's bus yet).

use std::future::Future;

use iap2_csm::put_param;
use livi_helper_stack::{ChannelError, ControlChannel};

use std::sync::Arc;
use std::time::Duration;

use livi_helper_stack::vehicle::Vehicle;

use crate::log;

pub const BATTERY_WH: u32 = 77_400;
/// LIVI's `Plugs::parse` names: CCS2 DC and Type 2 (Mennekes) AC with their peak power in W
pub const PLUGS: &str = "Combo2:235000,Mennekes:10900";

// The cars NDG knows: tooling/modules/ev-model/cars.json, the same file the Android Auto EV model is built from
// (gen_cars.py writes this table next to cars_gen.h).
include!("cars_gen.rs");

/// The car this bridge runs in, picked once from cars.json (`select`). Without one (no car type in the
/// config) everything below is the reference profile the models were made for: the Ioniq 5 77.4 kWh.
pub struct Profile {
    pub id: &'static str,
    pub why: String,
    pub battery_wh: u32,
    dc_w: u32,
    ac_w: u32,
    curve_kw: Option<&'static [u16; 101]>,
    /// this car's typical consumption and mass against the reference's: scale the consumption model's tables
    /// (both 1.0 when cars.json gives the car no wh_per_km)
    road_ratio: f64,
    mass_ratio: f64,
}
static PROFILE: std::sync::OnceLock<Profile> = std::sync::OnceLock::new();
const REFERENCE: &str = "ioniq5-lr-77400";

/// Pick the car as the Android Auto model does (ev_aa_model_shim.c pick_car / pick_variant): the MICOM car
/// type, else the PVV, else the fallback entry; then the variant whose band holds `cap_wh` (the hub's
/// battery size, 0 = auto), else the car's default one. A size equal to a variant's nominal size means
/// its usable capacity. Call once, before the identification is built; later calls change nothing.
pub fn select(cartype: &str, pvv: &str, cap_wh: u32) -> &'static Profile {
    PROFILE.get_or_init(|| pick(cartype, pvv, cap_wh))
}
fn pick(cartype: &str, pvv: &str, cap_wh: u32) -> Profile {
    let pvv = pvv.to_ascii_lowercase();
    let (car, mut why) = match CARS.iter().find(|v| !cartype.is_empty() && v.cartype.contains(&cartype)) {
        Some(v) => (v, format!("CARTYPE={cartype}")),
        None => match CARS.iter().find(|v| !pvv.is_empty() && v.pvv.contains(&pvv.as_str())) {
            Some(v) => (v, format!("PVV={pvv}")),
            None => (&CAR_FALLBACK, format!("no cars.json entry for CARTYPE={cartype} PVV={pvv}")),
        },
    };
    let same = || CARS.iter().filter(|v| v.car == car.car && car.car != "fallback");
    let default = same().find(|v| v.is_default).unwrap_or(car);
    let var = if cap_wh > 0 {
        same().find(|v| (v.band.0..=v.band.1).contains(&cap_wh) || v.nominal_wh == cap_wh).unwrap_or(default)
    } else {
        default
    };
    let battery_wh = match cap_wh {
        0 => var.capacity_wh,
        w if w == var.nominal_wh => var.capacity_wh,
        w if (10_000..=200_000).contains(&w) => w,
        _ => var.capacity_wh,
    };
    if cap_wh > 0 {
        why += &format!(", battery size {cap_wh} Wh from the hub");
    }
    let reference = CARS.iter().find(|v| v.id == REFERENCE);
    let (road_ratio, mass_ratio) = match reference {
        Some(r) if var.wh_per_km > 0 => (f64::from(var.wh_per_km) / f64::from(WH_PER_KM), f64::from(var.mass_kg) / f64::from(r.mass_kg)),
        _ => (1.0, 1.0),
    };
    Profile {
        id: var.id,
        why,
        battery_wh,
        dc_w: if var.dc_peak_w > 0 { var.dc_peak_w } else { 235_000 },
        ac_w: if var.obc_w > 0 { var.obc_w } else { 10_900 },
        curve_kw: var.curve_kw,
        road_ratio,
        mass_ratio,
    }
}
/// the battery size sent as batteryMaxWh
pub fn battery_wh() -> u32 {
    PROFILE.get().map_or(BATTERY_WH, |p| p.battery_wh)
}
/// the plugs for the identification (EU: CCS2 + Type 2) with this car's peak powers
pub fn plugs() -> String {
    plugs_for(PROFILE.get())
}
fn plugs_for(p: Option<&Profile>) -> String {
    match p {
        Some(p) => format!("Combo2:{},Mennekes:{}", p.dc_w, p.ac_w),
        None => PLUGS.to_string(),
    }
}
/// the charging model's power axis: this car's DC curve at the axis' states of charge, else the reference's
fn charge_axis_w(p: Option<&Profile>) -> String {
    match p.and_then(|p| p.curve_kw) {
        Some(c) => ENERGY_AXIS_WH
            .iter()
            .map(|e| (u64::from(c[((e * 100 + u64::from(BATTERY_WH) / 2) / u64::from(BATTERY_WH)).min(100) as usize]) * 1000).to_string())
            .collect::<Vec<_>>()
            .join(","),
        None => CHARGE_AXIS_W.to_string(),
    }
}
/// the consumption model for this car: the reference's tables scaled by the car's typical consumption
/// (per-speed values and the range figure) and by mass (the altitude terms). An estimate, not a measurement.
fn consumption() -> String {
    consumption_for(PROFILE.get())
}
fn consumption_for(p: Option<&Profile>) -> String {
    let Some(p) = p.filter(|p| p.road_ratio != 1.0 || p.mass_ratio != 1.0) else {
        return CONSUMPTION.to_string();
    };
    let mut j: serde_json::Value = serde_json::from_str(CONSUMPTION).expect("consumption model json");
    let vp = &mut j["vehicle_parameters"];
    let r3 = |x: f64| (x * 10_000.0).round() / 10_000.0;
    if let Some(a) = vp["vehicle_consumption_values_wh_per_m"].as_array_mut() {
        for v in a.iter_mut() {
            *v = serde_json::json!(r3(v.as_f64().unwrap_or(0.0) * p.road_ratio));
        }
    }
    for k in ["vehicle_altitude_gain_consumption_wh_per_m", "vehicle_altitude_loss_consumption_wh_per_m"] {
        vp[k] = serde_json::json!(r3(vp[k].as_f64().unwrap_or(0.0) * p.mass_ratio));
    }
    j.to_string()
}
/// Wh per km for the range figure when the config gives no range
fn wh_per_km() -> u32 {
    PROFILE.get().map_or(WH_PER_KM, |p| ((f64::from(WH_PER_KM) * p.road_ratio).round() as u32).max(80))
}
const STATUS_UPDATE: u16 = 0xA101;
const CHARGING_MODEL: u16 = 26;
const CONSUMPTION_MODEL: u16 = 27;
const CHARGING: &str = r#"{"model_id":12582922,"vehicle_parameters":{"vehicle_energy_axis_wh":[0,20000,38700,41022,61920,62694,65790,69660,73530,75852,77400],"vehicle_charge_axis_w":[230000,235000,228000,160000,160000,70000,48500,33500,25500,17000,12000],"energy_w_per_h":[0,3650,7350,11300,15100,18700,22600,26350,30150,34050,37850,41600,45400,49400,53050,57150,60950,64950,68750,72750,77050],"efficiency_factor":0.95}}"#;
const CONSUMPTION: &str = r#"{"model_id":12582921,"vehicle_parameters":{"vehicle_auxiliary_power_w":400.0,"vehicle_consumption_values_wh_per_m":[0.2254000186920166,0.18230000734329224,0.19320000410079957,0.21390001773834227,0.1721000075340271,0.1721000075340271,0.18310000896453857,0.2052000045776367,0.2266000032424927,0.25840001106262206],"vehicle_altitude_gain_consumption_wh_per_m":6.42,"vehicle_altitude_loss_consumption_wh_per_m":4.33}}"#;
/// The charging model's two energy tables (as in `CHARGING`); its power table does not depend on the size.
const ENERGY_AXIS_WH: [u64; 11] = [0, 20_000, 38_700, 41_022, 61_920, 62_694, 65_790, 69_660, 73_530, 75_852, 77_400];
const ENERGY_W_PER_H: [u64; 21] = [
    0, 3_650, 7_350, 11_300, 15_100, 18_700, 22_600, 26_350, 30_150, 34_050, 37_850, 41_600, 45_400, 49_400, 53_050,
    57_150, 60_950, 64_950, 68_750, 72_750, 77_050,
];
const CHARGE_AXIS_W: &str = "230000,235000,228000,160000,160000,70000,48500,33500,25500,17000,12000";

/// The charging model for a status update whose batteryMaxWh (param 23) is `max_wh` (addioCable ddfe9ee).
/// Apple Maps shows the charge now from batteryPercentE3 but turns the energy it predicts on arrival into
/// a percentage on the model's energy axis: an axis longer than batteryMaxWh makes every arrival read low
/// by that ratio (about 6 points with 70.4 kWh usable on the 77.4 kWh axis). So the axis always ends at
/// the frame's own batteryMaxWh. `CHARGING` itself when that is 77.4 kWh or not in the frame.
fn charging_for(max_wh: Option<u32>) -> String {
    charging_with(PROFILE.get(), max_wh)
}
fn charging_with(p: Option<&Profile>, max_wh: Option<u32>) -> String {
    let own_curve = p.is_some_and(|p| p.curve_kw.is_some());
    let Some(cap) = max_wh.or(own_curve.then_some(BATTERY_WH)).filter(|&w| w >= 10_000 && (w != BATTERY_WH || own_curve)) else {
        return CHARGING.to_string();
    };
    let scale = |t: &[u64]| -> Vec<String> {
        t.iter().map(|v| ((v * u64::from(cap) + u64::from(BATTERY_WH) / 2) / u64::from(BATTERY_WH)).to_string()).collect()
    };
    let mut axis = scale(&ENERGY_AXIS_WH);
    if let Some(last) = axis.last_mut() {
        *last = cap.to_string();
    }
    format!(
        r#"{{"model_id":12582922,"vehicle_parameters":{{"vehicle_energy_axis_wh":[{}],"vehicle_charge_axis_w":[{}],"energy_w_per_h":[{}],"efficiency_factor":0.95}}}}"#,
        axis.join(","),
        charge_axis_w(p),
        scale(&ENERGY_W_PER_H).join(","),
    )
}

/// batteryMaxWh (param 23, 4 bytes) of an iAP2 message, if it has one
fn frame_max_wh(frame: &[u8]) -> Option<u32> {
    let mut p = frame.get(6..)?;
    while p.len() >= 4 {
        let n = u16::from_be_bytes([p[0], p[1]]) as usize;
        if n < 4 || n > p.len() {
            return None;
        }
        if u16::from_be_bytes([p[2], p[3]]) == 23 {
            return <[u8; 4]>::try_from(&p[4..n]).ok().map(u32::from_be_bytes);
        }
        p = &p[n..];
    }
    None
}

/// range from the charge when the config gives none: 77.4 kWh at the model's 0.18 Wh/m
const WH_PER_KM: u32 = 180;

/// the status for LIVI's `Vehicle::push_status`: battery size always, charge and range with a charge.
/// batteryWh is the percentage of batteryMaxWh and nothing else (not a measured energy on another scale):
/// Apple Maps needs batteryWh / batteryMaxWh to be batteryPercentE3 (see `charging_for`).
pub fn status(soc: Option<f64>, range_km: Option<u16>) -> String {
    let max_wh = battery_wh();
    let mut s = format!(r#"{{"batteryMinWh":0,"batteryMaxWh":{max_wh}"#);
    if let Some(soc) = soc.filter(|p| (0.0..=100.0).contains(p)) {
        let e3 = (soc * 1000.0).round() as u32;
        let wh = (max_wh as u64 * e3 as u64 / 100_000) as u32;
        let range = range_km.unwrap_or((wh / wh_per_km()) as u16);
        s += &format!(r#","batteryWh":{wh},"batteryPercentE3":{e3},"range":{range},"rangeWarning":{}"#, e3 <= 20_000);
        if e3 > 0 {
            let full = (range as u64 * 100_000 / e3 as u64).min(1999);
            s += &format!(r#","rangeMaxElectric":{full}"#);
        }
    }
    s + "}"
}

/// the charge the DLT keeper last saw on the bus ("55.5"), if the file holds one
/// Also reads NDG's CAN state file (a JSON object): its "SOC" while "SOC_OK" is 1.
pub fn read_soc(path: &str) -> Option<f64> {
    let t = std::fs::read_to_string(path).ok()?;
    let t = t.trim();
    if t.starts_with('{') {
        return soc_from_can_json(t);
    }
    t.parse().ok().filter(|p| (0.0..=100.0).contains(p))
}
fn soc_from_can_json(t: &str) -> Option<f64> {
    let num = |k: &str| -> Option<f64> {
        let i = t.find(&format!("\"{k}\":"))? + k.len() + 3;
        let r = &t[i..];
        r[..r.find(|c: char| !(c.is_ascii_digit() || c == '.' || c == '-')).unwrap_or(r.len())].parse().ok()
    };
    // as the Android Auto model: not older than 30 s, unless the source only sends on change (3D-High cluster)
    let on_change = t.contains("\"SOC_SRC\":\"3DH");
    if num("SOC_AGE").is_some_and(|a| a < 0.0 || (!on_change && a > 30_000.0)) {
        return None;
    }
    (num("SOC_OK") == Some(1.0)).then(|| num("SOC")).flatten().filter(|p| (0.0..=100.0).contains(p))
}

const FOLLOW_EVERY: Duration = Duration::from_secs(5);

/// passes every change of the charge in `path` on to the phone's status updates
pub async fn follow(vehicle: Arc<Vehicle>, path: String, mut last: Option<f64>) {
    loop {
        tokio::time::sleep(FOLLOW_EVERY).await;
        let soc = read_soc(&path);
        if soc.is_some() && soc != last {
            let st = status(soc, None);
            log!("ev: charge {} % from the car -> status {st}", soc.unwrap_or_default());
            vehicle.push_status(&serde_json::from_str(&st).expect("ev status json"));
            last = soc;
        }
    }
}

/// a 0xA101 with the charging and consumption models appended; other frames unchanged
pub fn with_models(mut frame: Vec<u8>) -> Vec<u8> {
    if frame.len() < 6 || frame[..2] != [0x40, 0x40] || u16::from_be_bytes([frame[4], frame[5]]) != STATUS_UPDATE {
        return frame;
    }
    let (charging, consumption) = (charging_for(frame_max_wh(&frame)), consumption());
    for (id, json) in [(CHARGING_MODEL, charging.as_str()), (CONSUMPTION_MODEL, consumption.as_str())] {
        let mut text = json.as_bytes().to_vec();
        text.push(0);
        put_param(&mut frame, id, &text);
    }
    let len = frame.len() as u16;
    frame[2..4].copy_from_slice(&len.to_be_bytes());
    frame
}

/// LIVI's control channel with the EV models added to the status updates
pub struct EvChannel<C>(pub C);

impl<C: ControlChannel + Send> ControlChannel for EvChannel<C> {
    fn send(&mut self, frame: Vec<u8>) -> impl Future<Output = Result<(), ChannelError>> + Send {
        let frame = with_models(frame);
        if frame.len() >= 6 && u16::from_be_bytes([frame[4], frame[5]]) == STATUS_UPDATE {
            log!("ev: vehicle status -> phone ({} bytes, with the charging + consumption models)", frame.len());
        }
        self.0.send(frame)
    }
    fn recv(&mut self) -> impl Future<Output = Option<Vec<u8>>> + Send {
        self.0.recv()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // cars.json through cars_gen.rs: the same choice as the Android Auto model's
    #[test]
    fn car_profiles() {
        let p = pick("AX", "", 0);
        assert_eq!((p.id, p.battery_wh), ("inster-lr", 49_000));
        assert_eq!(plugs_for(Some(&p)), "Combo2:80000,Mennekes:10500".replace("80000", &p.dc_w.to_string()).replace("10500", &p.ac_w.to_string()));
        assert!(p.dc_w < 150_000 && p.road_ratio < 1.0 && p.mass_ratio < 1.0);
        assert_eq!(pick("AX", "", 42_000).id, "inster-sr");
        assert_eq!(pick("", "0X55", 0).id, "inster-lr");
        // the nominal size selects the usable capacity
        let n = pick("NE", "", 72_600);
        assert_eq!((n.id, n.battery_wh), ("ioniq5-lr-72600", 68_000));
        // the reference car: every model byte as before
        let r = pick("NE", "", 0);
        assert_eq!((r.id, r.battery_wh), (REFERENCE, BATTERY_WH));
        assert_eq!(consumption_for(Some(&r)), CONSUMPTION);
        assert_eq!(plugs_for(None), PLUGS);
        assert_eq!(charging_with(None, None), CHARGING);
        assert_eq!(charging_with(None, Some(BATTERY_WH)), CHARGING);
        // an unknown car: the fallback entry, reference consumption
        let f = pick("ZZ", "0xff", 0);
        assert_eq!(f.id, "fallback");
        assert_eq!(consumption_for(Some(&f)), CONSUMPTION);
    }

    #[test]
    fn inster_models() {
        let p = pick("AX", "", 0);
        let c: serde_json::Value = serde_json::from_str(&charging_with(Some(&p), Some(p.battery_wh))).unwrap();
        let vp = &c["vehicle_parameters"];
        let e: Vec<u64> = vp["vehicle_energy_axis_wh"].as_array().unwrap().iter().map(|v| v.as_u64().unwrap()).collect();
        let w: Vec<u64> = vp["vehicle_charge_axis_w"].as_array().unwrap().iter().map(|v| v.as_u64().unwrap()).collect();
        assert_eq!((e.len(), w.len(), *e.last().unwrap()), (11, 11, 49_000));
        assert!(e.windows(2).all(|x| x[0] < x[1]));
        // the car's own DC curve: never above its peak, tapering at the top
        assert!(w.iter().all(|&x| x > 0 && x <= u64::from(p.dc_w) + 5_000) && w[10] < w[1]);
        let k: serde_json::Value = serde_json::from_str(&consumption_for(Some(&p))).unwrap();
        let r: serde_json::Value = serde_json::from_str(CONSUMPTION).unwrap();
        let v = |j: &serde_json::Value| j["vehicle_parameters"]["vehicle_consumption_values_wh_per_m"].as_array().unwrap().iter().map(|x| x.as_f64().unwrap()).collect::<Vec<_>>();
        assert_eq!(v(&k).len(), 10);
        assert!(v(&k).iter().zip(v(&r)).all(|(a, b)| *a < b && *a > 0.1));
        assert!(k["vehicle_parameters"]["vehicle_altitude_gain_consumption_wh_per_m"].as_f64().unwrap() < 6.42);
    }

    #[test]
    fn soc_from_the_can_state() {
        assert_eq!(soc_from_can_json(r#"{"T":1,"SOC":63.5,"SOC_OK":1,"SOC_AGE":200}"#), Some(63.5));
        assert_eq!(soc_from_can_json(r#"{"SOC":63.5,"SOC_OK":0}"#), None);
        assert_eq!(soc_from_can_json(r#"{"SOC0":10,"X":1}"#), None);
        assert_eq!(soc_from_can_json(r#"{"SOC":63.5,"SOC_OK":1,"SOC_AGE":45000}"#), None);
        assert_eq!(soc_from_can_json(r#"{"SOC":63.5,"SOC_OK":1,"SOC_AGE":45000,"SOC_SRC":"3DH_x"}"#), Some(63.5));
    }
    use iap2_csm::CsmMessage;
    use iap2_csm::messages::vehicle_status::VehicleStatusUpdate;
    use livi_helper_stack::vehicle::{Fuels, VehicleStatus};

    fn params(frame: &[u8]) -> Vec<(u16, Vec<u8>)> {
        let mut out = Vec::new();
        let mut p = &frame[6..];
        while p.len() >= 4 {
            let n = u16::from_be_bytes([p[0], p[1]]) as usize;
            out.push((u16::from_be_bytes([p[2], p[3]]), p[4..n].to_vec()));
            p = &p[n..];
        }
        out
    }

    #[test]
    fn a_status_update_carries_battery_range_and_both_models() {
        let mut st = VehicleStatus::default();
        st.merge(&serde_json_value(&status(Some(56.0), Some(250))));
        let frame = with_models(st.update(Fuels { electric: true, ..Default::default() }).encode());
        assert_eq!(u16::from_be_bytes([frame[2], frame[3]]) as usize, frame.len());
        let p = params(&frame);
        let get = |id| p.iter().find(|(i, _)| *i == id).map(|(_, v)| v.clone()).unwrap();
        assert_eq!(get(22), 43_344u32.to_be_bytes()); // 56 % of 77.4 kWh
        assert_eq!(get(23), BATTERY_WH.to_be_bytes());
        assert_eq!(get(24), 56_000u32.to_be_bytes());
        assert_eq!(get(11), 250u16.to_be_bytes());
        assert_eq!(get(30), 446u16.to_be_bytes());
        assert_eq!(get(26), [CHARGING.as_bytes(), &[0]].concat());
        assert_eq!(get(27), [CONSUMPTION.as_bytes(), &[0]].concat());
        // the decoder still reads LIVI's fields with ours appended
        assert_eq!(VehicleStatusUpdate::decode(&frame).unwrap().displayed_battery_percentage_e3, Some(56_000));
    }

    #[test]
    fn the_charging_models_energy_axis_ends_at_the_frames_battery_size() {
        // the tables spelled out above are the ones in CHARGING
        let c = serde_json_value(CHARGING);
        let arr = |v: &serde_json::Value, k: &str| -> Vec<u64> {
            v["vehicle_parameters"][k].as_array().unwrap().iter().map(|x| x.as_u64().unwrap()).collect()
        };
        assert_eq!(arr(&c, "vehicle_energy_axis_wh"), ENERGY_AXIS_WH);
        assert_eq!(arr(&c, "energy_w_per_h"), ENERGY_W_PER_H);
        assert_eq!(arr(&c, "vehicle_charge_axis_w").iter().map(u64::to_string).collect::<Vec<_>>().join(","), CHARGE_AXIS_W);
        assert_eq!(charging_for(None), CHARGING);
        assert_eq!(charging_for(Some(BATTERY_WH)), CHARGING);

        // what this build sends: batteryWh / batteryMaxWh is batteryPercentE3, and the axis ends at batteryMaxWh
        for soc in [0.5, 12.5, 56.0, 68.0, 99.5, 100.0] {
            let st = serde_json_value(&status(Some(soc), None));
            let (wh, max, e3) = (st["batteryWh"].as_u64().unwrap(), st["batteryMaxWh"].as_u64().unwrap(), st["batteryPercentE3"].as_u64().unwrap());
            assert_eq!(wh, max * e3 / 100_000, "{soc} %");
            let mut vs = VehicleStatus::default();
            vs.merge(&st);
            let frame = with_models(vs.update(Fuels { electric: true, ..Default::default() }).encode());
            let p = params(&frame);
            let chg = &p.iter().find(|(i, _)| *i == CHARGING_MODEL).unwrap().1;
            let m = serde_json_value(std::str::from_utf8(&chg[..chg.len() - 1]).unwrap());
            assert_eq!(arr(&m, "vehicle_energy_axis_wh").last().copied(), Some(max));
        }

        // a status update with another batteryMaxWh (a usable capacity of 70.5 kWh, 68 %): the axis follows it
        let mut pkt = vec![0x40, 0x40, 0, 0, 0xA1, 0x01];
        put_param(&mut pkt, 22, &47_940u32.to_be_bytes());
        put_param(&mut pkt, 23, &70_500u32.to_be_bytes());
        put_param(&mut pkt, 24, &68_000u32.to_be_bytes());
        let len = pkt.len() as u16;
        pkt[2..4].copy_from_slice(&len.to_be_bytes());
        assert_eq!(frame_max_wh(&pkt), Some(70_500));
        let out = with_models(pkt);
        assert_eq!(u16::from_be_bytes([out[2], out[3]]) as usize, out.len());
        let p = params(&out);
        let chg = &p.iter().find(|(i, _)| *i == CHARGING_MODEL).unwrap().1;
        let m = serde_json_value(std::str::from_utf8(&chg[..chg.len() - 1]).unwrap());
        let axis = arr(&m, "vehicle_energy_axis_wh");
        assert_eq!(axis.len(), 11);
        assert_eq!((axis[0], axis[1], axis[10]), (0, 18_217, 70_500));
        assert!(axis.windows(2).all(|w| w[0] < w[1]));
        let per_h = arr(&m, "energy_w_per_h");
        assert_eq!((per_h.len(), per_h[20]), (21, 70_181));
        assert_eq!(arr(&m, "vehicle_charge_axis_w"), arr(&c, "vehicle_charge_axis_w"), "the power curve is not scaled");
        assert_eq!(m["vehicle_parameters"]["efficiency_factor"], c["vehicle_parameters"]["efficiency_factor"]);
        // a damaged parameter list is left alone
        assert_eq!(frame_max_wh(&[0x40, 0x40, 0, 10, 0xA1, 0x01, 0, 2, 0, 23]), None);
        assert_eq!(frame_max_wh(&[0x40, 0x40, 0, 6, 0xA1, 0x01]), None);
    }

    #[test]
    fn without_a_charge_only_the_battery_size_and_models_go_out() {
        let mut st = VehicleStatus::default();
        st.merge(&serde_json_value(&status(None, None)));
        assert!(!st.is_empty());
        let p = params(&with_models(st.update(Fuels { electric: true, ..Default::default() }).encode()));
        let ids: Vec<u16> = p.iter().map(|(i, _)| *i).collect();
        assert_eq!(ids, [21, 23, 26, 27]);
        assert_eq!(status(Some(40.0), None).contains(r#""range":172"#), true); // 30960 Wh / 180
    }

    #[test]
    fn the_charge_file_holds_the_bus_value_or_nothing() {
        let d = std::env::temp_dir().join(format!("ev-soc-{}", std::process::id()));
        let p = d.to_str().unwrap();
        std::fs::write(&d, "55.5\n").unwrap();
        assert_eq!(read_soc(p), Some(55.5));
        std::fs::write(&d, "127.5\n").unwrap();
        assert_eq!(read_soc(p), None);
        std::fs::remove_file(&d).unwrap();
        assert_eq!(read_soc(p), None);
    }

    #[test]
    fn other_frames_pass_unchanged() {
        let f = vec![0x40, 0x40, 0, 6, 0xA1, 0x00];
        assert_eq!(with_models(f.clone()), f);
    }

    fn serde_json_value(s: &str) -> serde_json::Value {
        serde_json::from_str(s).unwrap()
    }
}
