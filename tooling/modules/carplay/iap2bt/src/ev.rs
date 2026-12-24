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
    let Some(cap) = max_wh.filter(|&w| w >= 10_000 && w != BATTERY_WH) else {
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
        r#"{{"model_id":12582922,"vehicle_parameters":{{"vehicle_energy_axis_wh":[{}],"vehicle_charge_axis_w":[{CHARGE_AXIS_W}],"energy_w_per_h":[{}],"efficiency_factor":0.95}}}}"#,
        axis.join(","),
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
    let mut s = format!(r#"{{"batteryMinWh":0,"batteryMaxWh":{BATTERY_WH}"#);
    if let Some(soc) = soc.filter(|p| (0.0..=100.0).contains(p)) {
        let e3 = (soc * 1000.0).round() as u32;
        let wh = (BATTERY_WH as u64 * e3 as u64 / 100_000) as u32;
        let range = range_km.unwrap_or((wh / WH_PER_KM) as u16);
        s += &format!(r#","batteryWh":{wh},"batteryPercentE3":{e3},"range":{range},"rangeWarning":{}"#, e3 <= 20_000);
        if e3 > 0 {
            let full = (range as u64 * 100_000 / e3 as u64).min(1999);
            s += &format!(r#","rangeMaxElectric":{full}"#);
        }
    }
    s + "}"
}

/// the charge the DLT keeper last saw on the bus ("55.5"), if the file holds one
pub fn read_soc(path: &str) -> Option<f64> {
    std::fs::read_to_string(path).ok()?.trim().parse().ok().filter(|p| (0.0..=100.0).contains(p))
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
    let charging = charging_for(frame_max_wh(&frame));
    for (id, json) in [(CHARGING_MODEL, charging.as_str()), (CONSUMPTION_MODEL, CONSUMPTION)] {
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
