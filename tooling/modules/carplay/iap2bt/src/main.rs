//! iap2bt - accessory side of wireless CarPlay's Bluetooth bootstrap for the Gen5W_L head unit.
//!
//!   iap2bt run       <conf>   the bridge (listens, runs iAP2 sessions until killed)
//!   iap2bt mfi-test  <conf>   read-only auth-chip probe
//!   iap2bt info-test <conf>   ask the car's CarPlay receiver for its identity (GET /info)
//!   iap2bt dbus-test <conf>   list vbtd's D-Bus objects and SerialPort attributes, change nothing
//!   iap2bt dhcpd     <conf>   DHCP server on the config's wifi_iface (the head unit has none)
//!   iap2bt hud-demo  <conf>   a made-up CarPlay route on the cluster/HUD (hud.rs), ~45 s
//!   iap2bt wlcmd <iface> <cmd...>   one bcmdhd private driver command, e.g. `COUNTRY DK` (no conf)
//!
//! Data path: phone -RFCOMM-> vbtd (patched to tee every received buffer into a FIFO) -> here ->
//! LIVI's iAP2 link + accessory state machine -> replies via vbtd's D-Bus SerialPort.SendData.
//! Everything is logged to stdout with a monotonic timestamp; the car script captures it.

mod conf;
mod dhcpd;
mod ev;
mod fifo;
mod hud;
mod mdns;
mod mfi;
mod navrec;
mod nowplaying;
mod phones;
mod receiver;
mod sniff;
mod tunnel;
mod vbtd;
mod wlcmd;

use std::collections::HashMap;
use std::sync::{Arc, LazyLock, OnceLock};
use std::time::{Duration, Instant};

use tokio::io::{AsyncReadExt, AsyncWriteExt, DuplexStream, ReadHalf, WriteHalf};
use tokio::sync::{mpsc, watch};
use zbus::Connection;

use iap2_link::LinkConfig;
use iap2_mfi::{AuthCoprocessor, NoCoprocessor};
use livi_helper_stack::bringup::{BringupEvent, CpConfig, run_accessory};
use livi_helper_stack::driver::spawn_link_stream;
use livi_helper_stack::ident::{Identity, Transport};
use livi_helper_stack::mfi_async::SharedCoprocessor;
use livi_helper_stack::vehicle::{Fuels, Plugs, Vehicle, VehicleFeed};
use livi_wifi::{Channel, OnAir, Security};

static START: LazyLock<Instant> = LazyLock::new(Instant::now);
static CONF: OnceLock<conf::Conf> = OnceLock::new();

#[macro_export]
macro_rules! log {
    ($($a:tt)*) => {
        println!("[{:9.3}] {}", $crate::START.elapsed().as_secs_f64(), format!($($a)*))
    };
}

fn hex(d: &[u8], max: usize) -> String {
    let s: String = d.iter().take(max).map(|b| format!("{b:02x}")).collect();
    if d.len() > max { format!("{s}..") } else { s }
}

/// Milestones, one per line, for the car script's summary.
fn state(stage: &str) {
    let Some(c) = CONF.get() else { return };
    use std::io::Write;
    if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(&c.state_file) {
        let _ = writeln!(f, "{:.1} {stage}", START.elapsed().as_secs_f64());
    }
}

fn tool(name: &str) -> String {
    ["/usr/sbin", "/sbin", "/usr/bin", "/bin"]
        .iter()
        .map(|d| format!("{d}/{name}"))
        .find(|p| std::path::Path::new(p).exists())
        .unwrap_or_else(|| name.to_string())
}

/// What the access point is really doing: wpa_supplicant's status, else `iw dev <if> info` (ssid +
/// channel), else the configured values if iw is missing and the interface is up. LIVI's bring-up
/// waits until this reports our SSID.
fn ap_on_air() -> Option<OnAir> {
    let c = CONF.get()?;
    // wpa_supplicant's own view first: this bcmdhd never prints a channel for an AP in `iw`
    // (run 4), and the AP is a wpa_supplicant mode=2 network - "mode=AP" + "wpa_state=COMPLETED"
    // the shared projection AP (projection-ap.sh) keeps its control socket in /run/ndg_projection_ap/ctrl; the stock
    // client supplicant uses /var/run/wpa_supplicant. Without the first, the car-side ConnectSPP after a Bluetooth
    // reconnect stayed "deferred: waiting for Wi-Fi AP" for the whole session (Sportage NQ5 260319).
    let st = ["/run/ndg_projection_ap/ctrl", "/var/run/wpa_supplicant"]
        .iter()
        .filter(|d| std::path::Path::new(&format!("{d}/{}", c.wifi_iface)).exists())
        .find_map(|d| {
            std::process::Command::new(tool("wpa_cli"))
                .args(["-p", d, "-i", &c.wifi_iface, "status"])
                .output()
                .ok()
                .map(|o| String::from_utf8_lossy(&o.stdout).to_string())
                .filter(|s| s.contains("wpa_state="))
        })
        .unwrap_or_default();
    let kv = |k: &str| st.lines().find_map(|l| l.strip_prefix(k)?.strip_prefix('=').map(str::to_string));
    if kv("mode").as_deref() == Some("AP") && kv("wpa_state").as_deref() == Some("COMPLETED") {
        let freq: u32 = kv("freq").and_then(|f| f.parse().ok()).unwrap_or(0);
        let ch = match freq {
            2484 => 14,
            2412..=2472 => (freq - 2407) / 5,
            5000..=5900 => (freq - 5000) / 5,
            _ => c.channel,
        };
        if let Some(ssid) = kv("ssid") {
            return Some(OnAir { ssid, channel: Channel::of_number(ch), security: Security::Wpa2 });
        }
    }
    let out = std::process::Command::new(tool("iw"))
        .args(["dev", &c.wifi_iface, "info"])
        .output()
        .ok()
        .map(|o| String::from_utf8_lossy(&o.stdout).to_string())
        .unwrap_or_default();
    let field = |k: &str| {
        out.lines().find_map(|l| l.trim().strip_prefix(k).map(|v| v.trim().to_string()))
    };
    // an AP that is really beaconing reports its channel; `ssid` alone can be stale (run 3: a killed
    // AP's SSID lingered with no channel line, and the phone was sent that dead network)
    if let Some(ssid) = field("ssid ") {
        let ch: u32 = field("channel ").and_then(|v| v.split_whitespace().next()?.parse().ok())?;
        return Some(OnAir { ssid, channel: Channel::of_number(ch), security: Security::Wpa2 });
    }
    if !out.trim().is_empty() {
        return None; // iw answered: interface known, not an AP on air
    }
    let up = std::fs::read_to_string(format!("/sys/class/net/{}/operstate", c.wifi_iface))
        .is_ok_and(|s| s.trim() == "up");
    up.then(|| OnAir {
        ssid: c.ssid.clone(),
        channel: Channel::of_number(c.channel),
        security: Security::Wpa2,
    })
}

fn identity(c: &conf::Conf) -> Identity {
    Identity {
        name: c.name.clone(),
        ssid: c.ssid.clone(),
        bt_mac: c.bt_mac,
        fuels: Fuels { electric: true, ..Default::default() },
        plugs: if c.ev { Plugs::parse(&ev::plugs()) } else { Plugs::default() },
        theme: None,
    }
}

fn cp_config(c: &conf::Conf) -> CpConfig {
    CpConfig {
        wifi_iface: c.wifi_iface.clone(),
        ssid: c.ssid.clone(),
        passphrase: c.passphrase.clone(),
        channel: Channel::of_number(c.channel),
        airplay_port: c.airplay_ports.first().copied().unwrap_or(7000),
        source_version: c.source_version.clone(),
        public_key: c.public_key.clone(),
        transport: Transport::Wireless,
        av_iface: None,
        av_address: None,
        av_iface_late: None,
        available_current_ma: 0,
        device_id: c.device_id.clone(),
        ap_mac: None,
        ap_on_air: Some(ap_on_air),
        on_cable: None,
        start_again: None,
        theme: None,
    }
}

fn open_mfi(c: &conf::Conf) -> Box<dyn AuthCoprocessor + Send> {
    match mfi::FixedCp::open(&c.mfi_dev, c.mfi_addr) {
        Ok((mut cp, how)) => {
            log!("MFi {} @0x{:02x} opened via {how}", c.mfi_dev, c.mfi_addr);
            match cp.selftest() {
                Ok(s) => {
                    log!("MFi self-test OK: {s}");
                    state("mfi_ok");
                }
                Err(e) => {
                    log!("MFi self-test FAILED: {e}");
                    state("mfi_fail");
                }
            }
            Box::new(cp)
        }
        Err(e) => {
            log!("MFi open FAILED: {e} - continuing without a coprocessor (auth will fail)");
            state("mfi_fail");
            Box::new(NoCoprocessor)
        }
    }
}

async fn bus(c: &conf::Conf) -> Option<Connection> {
    let addr = vbtd::session_address(&c.session_env);
    log!("session bus address: {addr:?} (from {})", c.session_env);
    let addr = addr?;
    for i in 0..30 {
        match vbtd::connect(&addr).await {
            Ok(conn) => {
                log!("connected to session bus as {:?}", conn.unique_name());
                return Some(conn);
            }
            Err(e) => {
                log!("bus connect attempt {i}: {e}");
                tokio::time::sleep(Duration::from_secs(2)).await;
            }
        }
    }
    None
}

async fn dump_objects(conn: &Connection, objs: &[vbtd::Obj]) {
    for o in objs {
        log!("  obj {} {} [{}] methods: {}", o.bus, o.path, o.iface, o.methods.join(","));
        if o.has("SendData") || o.has("ConnectSPP") {
            for a in ["getLocalUUIDAttribute", "getRemoteUUIDAttribute", "getDeviceAttribute",
                      "getStatusAttribute", "getServiceNameAttribute", "getInterfaceNameAttribute",
                      "getAddressAttribute", "getNameAttribute", "getConnectedAttribute"] {
                if o.has(a) {
                    log!("      {a} = {:?}", vbtd::attr(conn, o, a).await);
                }
            }
        }
    }
}

async fn wait_for_adapter(conn: &Connection) -> Vec<vbtd::Obj> {
    let deadline = Instant::now() + Duration::from_secs(180);
    let mut last = usize::MAX;
    loop {
        let pid = vbtd::vbtd_pid();
        let objs = match pid {
            Some(p) => vbtd::discover(conn, p).await,
            None => Vec::new(),
        };
        if objs.len() != last {
            log!("vbtd pid {pid:?}: {} D-Bus objects", objs.len());
            last = objs.len();
        }
        if objs.iter().any(|o| o.has("ListenSPP")) || Instant::now() > deadline {
            return objs;
        }
        // short: at boot vbtd starts auto-connecting the phone the moment its objects appear, and
        // our ListenSPP has to be in before the phone looks for the iAP2 record
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
}

/// Parse `GET /switch?addr=AA%3ABB%3A... HTTP/1.1` from the BluetoothHMI QML switcher button.
fn parse_switch_addr(req: &str) -> Option<String> {
    let line = req.lines().next()?;
    let path = line.split_whitespace().nth(1)?;
    let query = path.strip_prefix("/switch?")?;
    for pair in query.split('&') {
        if let Some(raw) = pair.strip_prefix("addr=") {
            let decoded = raw.replace("%3A", ":").replace("%3a", ":").trim().to_string();
            if decoded.len() >= 12 && decoded.len() <= 24 && decoded.bytes().all(|b| b.is_ascii_hexdigit() || b == b':' || b == b'-') {
                return Some(decoded);
            }
        }
    }
    None
}

fn mac_eq(a: &str, b: &str) -> bool {
    let mut ia = a.bytes().filter(|x| x.is_ascii_hexdigit()).map(|x| x.to_ascii_uppercase());
    let mut ib = b.bytes().filter(|x| x.is_ascii_hexdigit()).map(|x| x.to_ascii_uppercase());
    let mut n = 0usize;
    loop {
        match (ia.next(), ib.next()) {
            (Some(x), Some(y)) if x == y => n += 1,
            (None, None) => return n == 12,
            _ => return false,
        }
    }
}

/// Loopback HTTP trigger (`127.0.0.1:7099/switch?addr=<MAC>`) called by BluetoothHMI's QML
/// CarPlay button so the driver can switch wireless CarPlay between paired iPhones from the HU.
fn spawn_switch_server(tx: mpsc::Sender<String>, port: u16) {
    tokio::spawn(async move {
        let listener = match tokio::net::TcpListener::bind(("127.0.0.1", port)).await {
            Ok(l) => {
                log!("switch: listening on 127.0.0.1:{port} for BluetoothHMI CarPlay switcher");
                l
            }
            Err(e) => {
                log!("switch: bind 127.0.0.1:{port} failed ({e}) - UI switcher off");
                return;
            }
        };
        loop {
            let Ok((mut sock, _)) = listener.accept().await else { continue };
            let tx = tx.clone();
            tokio::spawn(async move {
                let mut buf = [0u8; 512];
                let n = match tokio::time::timeout(Duration::from_secs(1), sock.read(&mut buf)).await {
                    Ok(Ok(n)) if n > 0 => n,
                    _ => return,
                };
                let req = String::from_utf8_lossy(&buf[..n]);
                let body = if let Some(addr) = parse_switch_addr(&req) {
                    let _ = tx.try_send(addr);
                    "OK"
                } else {
                    "NO"
                };
                let resp = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}", body.len(), body);
                let _ = sock.write_all(resp.as_bytes()).await;
            });
        }
    });
}

async fn disconnect_spp_on(conn: &Connection, dev: &vbtd::Obj, uuid: &str) {
    if dev.has("DisconnectSPP") {
        let r = vbtd::call_i32(conn, dev, "DisconnectSPP", &(uuid,)).await;
        log!("DisconnectSPP({uuid}) on {}: {r:?}", dev.path);
    }
}

async fn wait_spp_closed(conn: &Connection, dev_path: &str, max_wait: Duration) {
    let prefix = format!("{dev_path}/");
    let deadline = Instant::now() + max_wait;
    tokio::time::sleep(Duration::from_millis(350)).await;
    while Instant::now() < deadline {
        if !serial_ports(conn).await.iter().any(|p| p.starts_with(&prefix)) {
            return;
        }
        tokio::time::sleep(Duration::from_millis(120)).await;
    }
}

/// Purge any leftover SPP records queued in `rec_rx` from a closed RFCOMM channel and clear the
/// active UIPC channel before opening a new `ConnectSPP` (must run AFTER `wait_spp_closed` and
/// BEFORE `ConnectSPP` so the new connection's `0xF0` open marker is never discarded).
fn drain_stale_rx(
    rec_rx: &mut mpsc::UnboundedReceiver<fifo::Rec>,
    chan_tx: &watch::Sender<Option<u16>>,
    known_ports: &mut Vec<String>,
    dev_prefix: &str,
) {
    let mut drained = 0usize;
    while rec_rx.try_recv().is_ok() {
        drained += 1;
    }
    let _ = chan_tx.send(None);
    known_ports.retain(|p| !p.starts_with(dev_prefix));
    if drained > 0 {
        log!("purged {drained} stale SPP FIFO record(s) from closed channel before ConnectSPP");
    }
}

/// ConnectSPP with automatic teardown of any stale/zombie RFCOMM SerialPort (fixes `Ok(6)` busy loop).
async fn connect_spp_clean(
    conn: &Connection,
    dev: &vbtd::Obj,
    uuid: &str,
    rec_rx: &mut mpsc::UnboundedReceiver<fifo::Rec>,
    chan_tx: &watch::Sender<Option<u16>>,
    known_ports: &mut Vec<String>,
) -> Result<i32, String> {
    let prefix = format!("{}/", dev.path);
    if serial_ports(conn).await.iter().any(|p| p.starts_with(&prefix)) {
        log!("stale SerialPort under {} - disconnecting before ConnectSPP", dev.path);
        disconnect_spp_on(conn, dev, uuid).await;
        wait_spp_closed(conn, &dev.path, Duration::from_millis(2000)).await;
        drain_stale_rx(rec_rx, chan_tx, known_ports, &prefix);
    }
    let r = vbtd::call_i32(conn, dev, "ConnectSPP", &(uuid, "iAP2")).await;
    if matches!(r, Ok(6)) {
        log!("ConnectSPP({uuid}) on {} returned Ok(6) (already connected) - forcing DisconnectSPP + retry", dev.path);
        disconnect_spp_on(conn, dev, uuid).await;
        wait_spp_closed(conn, &dev.path, Duration::from_millis(2000)).await;
        drain_stale_rx(rec_rx, chan_tx, known_ports, &prefix);
        let r2 = vbtd::call_i32(conn, dev, "ConnectSPP", &(uuid, "iAP2")).await;
        log!("ConnectSPP({uuid}) retry on {}: {r2:?}", dev.path);
        return r2;
    }
    log!("ConnectSPP({uuid}) on {}: {r:?}", dev.path);
    r
}

/// Car-side iAP2 connection: ConnectSPP(phone UUID) on every vbtd Device object.
async fn connect_phone(
    conn: &Connection,
    uuid: &str,
    rec_rx: &mut mpsc::UnboundedReceiver<fifo::Rec>,
    chan_tx: &watch::Sender<Option<u16>>,
    known_ports: &mut Vec<String>,
) {
    let Some(pid) = vbtd::vbtd_pid() else { return };
    for d in vbtd::discover(conn, pid).await.iter().filter(|o| o.has("ConnectSPP")) {
        let _ = connect_spp_clean(conn, d, uuid, rec_rx, chan_tx, known_ports).await;
    }
}

async fn serial_ports(conn: &Connection) -> Vec<String> {
    let Some(pid) = vbtd::vbtd_pid() else { return Vec::new() };
    vbtd::discover(conn, pid)
        .await
        .into_iter()
        .filter(|o| o.has("SendData"))
        .map(|o| o.path)
        .collect()
}

/// Our replies go to the TX thread the vbtd patch starts (D-Bus SerialPort.SendData is useless in
/// this build: it hands VBTSppManager an empty address, so every send ends in "Not connected"). Fixed
/// 1028-byte FIFO frames - u16 UIPC channel, u16 length, up to 1024 payload bytes - so each atomic
/// write is exactly one frame for the reader. The write end stays open for the whole session.
async fn tx_pump(mut rd: ReadHalf<DuplexStream>, mut chan: watch::Receiver<Option<u16>>, path: String) {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut fifo: Option<std::fs::File> = None;
    let mut buf = vec![0u8; 8192];
    loop {
        let n = match rd.read(&mut buf).await {
            Ok(0) | Err(_) => return,
            Ok(n) => n,
        };
        let data = buf[..n].to_vec();
        log!("TX len={n} {}", hex(&data, 48));
        let ch = match tokio::time::timeout(Duration::from_secs(3), chan.wait_for(Option::is_some)).await {
            Ok(Ok(v)) => v.unwrap_or(0),
            _ => {
                log!("TX: no UIPC channel known yet - DROPPED {n} bytes");
                state("tx_fail");
                continue;
            }
        };
        for chunk in data.chunks(1024) {
            let mut frame = [0u8; 1028];
            frame[..2].copy_from_slice(&ch.to_le_bytes());
            frame[2..4].copy_from_slice(&(chunk.len() as u16).to_le_bytes());
            frame[4..4 + chunk.len()].copy_from_slice(chunk);
            let mut ok = false;
            for attempt in 0..50 {
                if fifo.is_none() {
                    match std::fs::OpenOptions::new().write(true).custom_flags(libc::O_NONBLOCK).open(&path) {
                        Ok(f) => fifo = Some(f),
                        Err(e) => {
                            if attempt == 0 {
                                log!("TX: open {path}: {e} (is the vbtd TX thread reading?)");
                            }
                            tokio::time::sleep(Duration::from_millis(100)).await;
                            continue;
                        }
                    }
                }
                match fifo.as_mut().map(|f| f.write(&frame)) {
                    Some(Ok(1028)) => {
                        ok = true;
                        break;
                    }
                    Some(Err(e)) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        tokio::time::sleep(Duration::from_millis(20)).await
                    }
                    other => {
                        log!("TX: FIFO write failed: {other:?}");
                        fifo = None;
                    }
                }
            }
            if !ok {
                log!("TX: DROPPED {} bytes", chunk.len());
                state("tx_fail");
            }
        }
    }
}

fn event_stage(ev: &BringupEvent) -> Option<&'static str> {
    Some(match ev {
        BringupEvent::Identified => "identified",
        BringupEvent::Authenticated => "authenticated",
        BringupEvent::Subscribed => "subscribed",
        BringupEvent::WifiConfigSent => "wifi_config_sent",
        BringupEvent::CarPlayStartSent { .. } => "carplay_start_sent",
        BringupEvent::Failed(_) => "session_failed",
        BringupEvent::Closed => "session_closed",
        BringupEvent::Incoming { .. } => return None,
    })
}

fn iface_ipv4(iface: &str) -> Option<std::net::Ipv4Addr> {
    let out = std::process::Command::new(tool("ip")).args(["-4", "-o", "addr", "show", "dev", iface]).output().ok()?;
    let text = String::from_utf8_lossy(&out.stdout).to_string();
    let mut it = text.split_whitespace();
    it.find(|t| *t == "inet")?;
    it.next()?.split('/').next()?.parse().ok()
}

fn iface_mac_colon(iface: &str) -> Option<String> {
    let raw = std::fs::read_to_string(format!("/sys/class/net/{iface}/address")).ok()?;
    let mac = raw.trim().to_ascii_uppercase();
    let valid = mac.len() == 17
        && mac.split(':').count() == 6
        && mac.split(':').all(|b| b.len() == 2 && b.bytes().all(|c| c.is_ascii_hexdigit()))
        && mac != "00:00:00:00:00:00";
    valid.then_some(mac)
}

/// True while libcpaac.so is expected in AppProjection: the framework bind is in place and the shim's kill switch
/// (`cpaac.off`, next to `cpaac.pk`) is not set. NDG: the shim is optional (CP_AUDIO_SHIM=0, or reverted to stock
/// after a failed start), and without it there is never a `cpaac.pk` or a wlan0 deviceID in /info.
fn shim_expected(shim_pk: &str) -> bool {
    fw_shim_mounted() && !std::path::Path::new(shim_pk).with_file_name("cpaac.off").exists()
}

/// Some(true) if a TCP socket listens on `port` (any address, IPv4 or IPv6), from /proc/net/tcp{,6};
/// None if neither table is readable.
fn tcp_listening(port: u16) -> Option<bool> {
    let want = format!(":{port:04X}");
    let mut seen = false;
    for t in ["/proc/net/tcp", "/proc/net/tcp6"] {
        let Ok(text) = std::fs::read_to_string(t) else { continue };
        seen = true;
        // "sl local_address rem_address st ...": st 0A = LISTEN
        if text.lines().skip(1).any(|l| {
            let mut f = l.split_whitespace();
            let local = f.nth(1).unwrap_or("");
            let st = f.nth(1).unwrap_or("");
            st == "0A" && local.ends_with(&want)
        }) {
            return Some(true);
        }
    }
    seen.then_some(false)
}

/// True once the car's AirPlay receiver in AppProjection listens on its RTSP port (:7000) and, when the shim is
/// expected (`need_pk`), libcpaac.so has written `cpaac.pk`: so CarPlayStartSession carries a valid key and the
/// iPhone does not hit `Connection refused` while AppManager starts or restarts AppProjection (reverse camera).
/// After addioCable f8d2758; NDG reads the listen state from /proc/net instead of connecting to the receiver.
async fn receiver_ready(ports: &[u32], shim_pk: &str, need_pk: bool) -> bool {
    if need_pk && shim_public_key(shim_pk).is_none() {
        return false;
    }
    let check_ports: &[u32] = if ports.is_empty() { &[7000] } else { ports };
    for &p in check_ports {
        let Ok(port) = u16::try_from(p) else { continue };
        let up = match tcp_listening(port) {
            Some(up) => up,
            None => matches!(
                tokio::time::timeout(Duration::from_millis(150), tokio::net::TcpStream::connect(("127.0.0.1", port))).await,
                Ok(Ok(_))
            ),
        };
        if up {
            return true;
        }
    }
    false
}

/// The receiver gate never holds a car-side ConnectSPP back for longer than this in one stretch (a receiver that
/// listens somewhere we cannot see must not stop CarPlay for good); a ready receiver resets it.
const RX_GATE_MAX_SECS: u64 = 60;

/// True = go ahead with ConnectSPP. `since` is when the receiver was first seen not ready (cleared when ready).
fn rx_gate(since: &mut Option<Instant>, ready: bool, now: Instant) -> bool {
    if ready {
        *since = None;
        return true;
    }
    let t0 = *since.get_or_insert(now);
    if now.saturating_duration_since(t0) >= Duration::from_secs(RX_GATE_MAX_SECS) {
        *since = None;
        return true;
    }
    false
}

/// True once `iface` has an IPv6 link-local (`fe80::`) address, which CarPlayStartSession needs.
fn iface_has_ll6(iface: &str) -> bool {
    let Ok(text) = std::fs::read_to_string("/proc/net/if_inet6") else {
        return false;
    };
    text.lines().any(|line| {
        let mut parts = line.split_whitespace();
        let addr = parts.next().unwrap_or("");
        let dev = parts.nth(4).unwrap_or("");
        dev == iface && addr.len() >= 4 && addr[..4].eq_ignore_ascii_case("fe80")
    })
}

/// A source_version set in the config (the script's 950.7.1) wins over what the receiver reports.
fn conf_srcvers() -> Option<String> {
    CONF.get().map(|c| c.source_version.clone()).filter(|v| !v.is_empty())
}

/// Fill CarPlayStartSession's receiver fields from the car's own receiver: its Bonjour TXT first
/// (this libAirPlay refuses GET /info when idle), then GET /info. Logs only when the outcome
/// changes. True once deviceid and pk are known.
/// The receiver's pairing public key as libcpaac.so wrote it ("pk=<64 hex>"): this SDK puts no pk in
/// its Bonjour record and /info, and LIVI's CarPlayStartSession always carries one (run 26: pk_len=0).
fn shim_public_key(path: &str) -> Option<String> {
    let text = std::fs::read_to_string(path).ok()?;
    let pk = text.lines().find_map(|l| l.strip_prefix("pk="))?.trim();
    (pk.len() == 64 && pk.bytes().all(|b| b.is_ascii_hexdigit())).then(|| pk.to_ascii_lowercase())
}

fn fw_shim_mounted() -> bool {
    std::fs::read_to_string("/proc/mounts")
        .map(|m| m.contains(" /app/lib/libCarPlayAppFramework.so "))
        .unwrap_or(false)
}

async fn fill_receiver(cp: &mut CpConfig, ports: &[u32], iface: &str, shim: &str, last: &mut String) -> bool {
    if cp.public_key.is_empty() {
        if let Some(pk) = shim_public_key(shim) {
            log!("receiver public key from libcpaac.so ({shim}): {}...", &pk[..16]);
            cp.public_key = pk;
        }
    }
    if cp.device_id.is_none() && shim_expected(shim) {
        if let Some(mac) = iface_mac_colon(iface) {
            cp.device_id = Some(mac);
        }
    }
    // Fast path: when libcpaac.so has written `cpaac.pk` and `wlan0` MAC is known (which matches the
    // `deviceID` libcpaac.so injects into `/info`), both fields CarPlayStartSession needs are ready
    // without blocking on mDNS timeouts or hitting libAirPlay's idle `455 Method Not Valid`.
    if !cp.public_key.is_empty() && cp.device_id.is_some() {
        let summary = format!(
            "receiver identity ready from shim + {iface}: port={} device_id={:?} pk={}...",
            cp.airplay_port,
            cp.device_id,
            &cp.public_key[..16.min(cp.public_key.len())]
        );
        if summary != *last {
            log!("{summary}");
            *last = summary;
        }
        state("receiver_info_ok");
        return true;
    }
    let ip = iface_ipv4(iface);
    let m = tokio::task::spawn_blocking(move || mdns::query(ip)).await.unwrap_or_else(|e| Err(e.to_string()));
    let (summary, ok) = match m {
        Ok(f) => {
            let s = format!("mDNS _airplay._tcp: instance={:?} port={:?} deviceid={:?} srcvers={:?} pk={:?} txt={:?}",
                            f.instance, f.port, f.device_id, f.source_version, f.public_key, f.txt);
            if let Some(p) = f.port {
                cp.airplay_port = p as u32;
            }
            if cp.device_id.is_none() {
                cp.device_id = f.device_id.clone();
            }
            if cp.public_key.is_empty() {
                cp.public_key = f.public_key.clone().unwrap_or_default();
            }
            if let Some(v) = f.source_version.filter(|_| conf_srcvers().is_none()) {
                cp.source_version = v;
            }
            (s, f.device_id.is_some() && f.public_key.is_some())
        }
        Err(me) => match receiver::fetch(ports).await {
            Ok(info) => {
                cp.airplay_port = info.port;
                if cp.device_id.is_none() {
                    cp.device_id = info.device_id.clone();
                }
                if cp.public_key.is_empty() {
                    cp.public_key = info.public_key.clone().unwrap_or_default();
                }
                if let Some(v) = info.source_version.as_ref().filter(|_| conf_srcvers().is_none()) {
                    cp.source_version = v.clone();
                }
                (format!("receiver /info: {info:?} (mDNS: {me})"), info.device_id.is_some() && info.public_key.is_some())
            }
            Err(ie) => (format!("receiver identity not available yet - mDNS: {me}; /info: {ie}"), false),
        },
    };
    if summary != *last {
        log!("{summary}");
        *last = summary;
    }
    if ok {
        state("receiver_info_ok");
    }
    ok
}

async fn run(c: conf::Conf) {
    state("start");
    let auth = SharedCoprocessor::new(open_mfi(&c));

    let id = identity(&c);
    log!("identity: name={:?} bt_mac={} (from {}) ssid={:?}", id.name, hex(&id.bt_mac, 6),
         c.bt_mac_source, id.ssid);
    if id.bt_mac == [0; 6] {
        state("bt_mac_missing");
    }
    // Apple Maps EV routing: what the phone gets when it asks for the vehicle status (ev.rs)
    let vehicle = Arc::new(Vehicle::default());
    if c.ev {
        // a fixed charge from the config, else the car's last one and then every change of it
        let live = c.ev_soc.is_none().then(|| ev::read_soc(&c.ev_soc_file)).flatten();
        let st = ev::status(c.ev_soc.or(live), c.ev_range);
        log!("ev: EV routing on - plugs {}, charge {}, status {st}", ev::plugs(), match (c.ev_soc, live) {
            (Some(_), _) => "fixed from the config".to_string(),
            (None, Some(_)) => format!("last seen on the bus ({})", c.ev_soc_file),
            (None, None) => format!("not yet seen ({} empty)", c.ev_soc_file),
        });
        vehicle.push_status(&serde_json::from_str(&st).expect("ev status json"));
        if c.ev_soc.is_none() {
            tokio::spawn(ev::follow(vehicle.clone(), c.ev_soc_file.clone(), live));
        }
    } else {
        log!("ev: EV routing off (ev=0)");
    }
    let feed = |on: bool| if on { vehicle.feed() } else { VehicleFeed::quiet() };

    let Some(conn) = bus(&c).await else {
        log!("FATAL: no session bus");
        state("bus_fail");
        return;
    };
    let objs = wait_for_adapter(&conn).await;
    let adapters: Vec<_> = objs.iter().filter(|o| o.has("ListenSPP")).cloned().collect();
    if adapters.is_empty() {
        log!("FATAL: no vbtd object offers ListenSPP");
        state("no_adapter");
        return;
    }
    state("adapter_found");
    for (uuid, name) in &c.listen {
        for a in &adapters {
            // vbtd only refuses a repeat while an earlier call is still in flight (5 s), and it
            // answers at once, so retrying quickly is safe. At boot the first call can come ~0.1 s
            // before vbtd's SPP layer is enabled: Ok(7) (cold start 2026-11-28).
            for attempt in 0..120 {
                let r = vbtd::call_i32(&conn, a, "ListenSPP", &(uuid.as_str(), name.as_str())).await;
                if r == Ok(0) || attempt % 20 == 0 {
                    log!("ListenSPP({uuid}, {name}) on {} attempt {attempt}: {r:?}", a.path);
                }
                if r == Ok(0) {
                    state(&format!("listen_ok {name}"));
                    break;
                }
                tokio::time::sleep(Duration::from_millis(250)).await;
            }
        }
    }
    let listened = Instant::now();
    // the object dump and the receiver lookup (~1.5 s) come after ListenSPP: the phone may be
    // connecting already (start at boot)
    dump_objects(&conn, &objs).await;

    // the receiver may still be (re)starting; LIVI's default source version stands in until it answers
    let mut cp = cp_config(&c);
    if cp.source_version.is_empty() {
        cp.source_version = "320.17".to_string();
    }
    // one try now (the receiver may not be up yet at boot); the main loop keeps retrying without holding up advertising
    let mut last_rx_err = String::new();
    let mut have_receiver = fill_receiver(&mut cp, &c.airplay_ports, &c.wifi_iface, &c.shim_identity, &mut last_rx_err).await;
    if !have_receiver {
        state("receiver_info_pending");
    }
    log!("CarPlayStartSession will say: port={} device_id={:?} pk_len={} srcvers={}",
         cp.airplay_port, cp.device_id, cp.public_key.len(), cp.source_version);

    let (rec_tx, mut rec_rx) = mpsc::unbounded_channel();
    if let Err(e) = fifo::spawn(&c.fifo, rec_tx) {
        log!("FATAL: open {}: {e}", c.fifo);
        state("fifo_fail");
        return;
    }
    log!("reading {} - waiting for the iPhone", c.fifo);
    state("waiting_for_phone");

    let (ev_tx, mut ev_rx) = mpsc::channel::<BringupEvent>(64);
    let (end_tx, mut end_rx) = mpsc::unbounded_channel::<u64>();
    let mut session: Option<Sess> = None;
    let mut sid = 0u64;
    // A dead link while the phone is still connected would otherwise meet mid-stream bytes (run 5:
    // "peer does not speak iAP2" over and over). So a session started on an OLD connection is
    // gated: it sends the detect marker and drops input until the phone's own marker comes back.
    let mut fresh_conn = true;
    let mut resyncs = 0u32;
    let mut dropped_idle = 0usize;
    // UIPC channel of the current connection, from the tap's open marker (or the first data)
    let (chan_tx, chan_rx) = watch::channel::<Option<u16>>(None);
    let mut tx_confirmed = false;
    // receiver gate (rx_gate): when a deferred car-side ConnectSPP first found the receiver not ready
    let mut rx_wait: Option<Instant> = None;
    let mut connect_tick = tokio::time::interval(Duration::from_secs(30));
    connect_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    connect_tick.tick().await;
    let mut early: Vec<tokio::time::Instant> =
        c.connect_early.iter().map(|s| tokio::time::Instant::from_std(listened) + Duration::from_secs(*s)).collect();
    if !early.is_empty() {
        log!("car-side ConnectSPP {:?} s after ListenSPP unless the phone connects first", c.connect_early);
    }
    // the phone's Device objects (paired phones), polled for Connected while nothing is open. At
    // boot vbtd registers them only after its adapter (car log 2026-11-28: 0 at ListenSPP), so an
    // empty list is looked up again, once a second, for the first 2 minutes, and periodically while
    // idle thereafter so newly paired phones or walk-away reconnects are caught.
    let is_dev = |o: &vbtd::Obj| o.has("ConnectSPP") && o.has("getConnectedAttribute");
    let mut bt_devs: Vec<vbtd::Obj> = objs.iter().filter(|o| is_dev(o)).cloned().collect();
    let mut bt_watch = BtReconnectWatch::new(c.connect_after_bt);
    let mut bt_poll = tokio::time::interval(Duration::from_millis(500));
    bt_poll.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut bt_poll_slow = false;
    let mut bt_polls = 0u32;
    let mut phone_list = phones::PhoneList::new(&c.phones_file);
    if let Some(n) = c.connect_after_bt {
        log!("car-side ConnectSPP {n} s after the phone's Bluetooth connects unless it opens iAP2 first ({} device object(s))",
             bt_devs.len());
    } else {
        log!("car-side ConnectSPP after Bluetooth reconnect: armed after first session (default {} s, {} device object(s))",
             bt_watch.delay_secs(), bt_devs.len());
    }
    // LIVI's link opens by sending the iAP2 detect marker itself, so a session must start when vbtd
    // reports a new SPP connection, not only once the phone has sent something.
    let mut ports_tick = tokio::time::interval(Duration::from_millis(1500));
    ports_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut receiver_tick = tokio::time::interval(Duration::from_secs(10));
    receiver_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let mut known_ports = serial_ports(&conn).await;
    log!("SerialPort objects present at start (ignored): {known_ports:?}");
    let link = LinkConfig {
        max_outstanding: 4,
        control_version: 2,
        max_packet_len: c.link_max_packet,
        retransmit_timeout_ms: c.link_rto_ms,
        max_retransmits: c.link_retries,
        ..Default::default()
    };
    log!("iAP2 link: max_packet_len={} retransmit={} ms x {}", link.max_packet_len,
         link.retransmit_timeout_ms, link.max_retransmits);
    let np_path = std::path::Path::new(&c.tunnel_down)
        .parent()
        .map(|p| p.join("cpnp.down").to_string_lossy().into_owned())
        .unwrap_or_else(|| "/run/iap2bt/cpnp.down".to_string());
    let np = nowplaying::Bridge::open(&np_path);
    let start = |why: &str, cp: &CpConfig, sid: u64, gated: bool| -> Sess {
        log!("starting iAP2 session #{sid} ({why}){}", if gated { " - gated until the phone's detect marker" } else { "" });
        state(if gated { "session_resync" } else { "session_start" });
        let (ours, theirs) = tokio::io::duplex(1 << 16);
        let (rd, wr) = tokio::io::split(ours);
        let (channel, mut art_rx) = spawn_link_stream(theirs, link.clone(), false);
        let np_art = np.clone();
        tokio::spawn(async move {
            while let Some(data) = art_rx.recv().await {
                np_art.on_artwork(data);
            }
        });
        tokio::spawn(tx_pump(rd, chan_rx.clone(), c.tx_fifo.clone()));
        let (auth, id, cp, ev_tx, end_tx, vfeed) =
            (auth.clone(), id.clone(), cp.clone(), ev_tx.clone(), end_tx.clone(), feed(c.ev));
        // at boot the shim may write the receiver key only after our first lookup
        let mut cp = cp;
        if cp.public_key.is_empty() {
            if let Some(pk) = shim_public_key(&c.shim_identity) {
                log!("receiver public key from libcpaac.so ({}): {}...", c.shim_identity, &pk[..16]);
                cp.public_key = pk;
            }
        }
        // wlan0 MAC = the deviceID libcpaac.so puts in /info (cpaac.ids); only with the shim
        let with_shim = shim_expected(&c.shim_identity);
        if cp.device_id.is_none() && with_shim {
            if let Some(mac) = iface_mac_colon(&c.wifi_iface) {
                cp.device_id = Some(mac);
            }
        }
        let shim_id_path = c.shim_identity.clone();
        let wifi_if_name = c.wifi_iface.clone();
        tokio::spawn(async move {
            // If the phone initiated SPP inbound at very early cold boot before AppProjection finished
            // writing cpaac.pk, wait briefly (while link-layer SYN/ACK proceeds in spawn_link_stream)
            // so CarPlayStartSession never goes out with pk_len=0.
            if cp.public_key.is_empty() && with_shim && START.elapsed() < Duration::from_secs(35) {
                for _ in 0..48 {
                    tokio::time::sleep(Duration::from_millis(250)).await;
                    if cp.device_id.is_none() {
                        cp.device_id = iface_mac_colon(&wifi_if_name);
                    }
                    if let Some(pk) = shim_public_key(&shim_id_path) {
                        log!("receiver public key arrived during early session #{sid}: {}...", &pk[..16]);
                        cp.public_key = pk;
                        break;
                    }
                }
            }
            if cp.device_id.is_none() && with_shim {
                cp.device_id = iface_mac_colon(&wifi_if_name);
            }
            run_accessory(ev::EvChannel(channel), auth, id, cp, ev_tx, vfeed).await;
            let _ = end_tx.send(sid);
        });
        Sess { sid, ch: None, wr, gated, dropped: 0, start_sent: false, started_at: Instant::now() }
    };

    // iAP2 inside the CarPlay session (tunnel.rs): the shim's FIFOs exist only when the script set
    // them up; LIVI's tunnel link settings
    let tun_link = LinkConfig { max_outstanding: 4, control_version: 2, zero_ack: true, ..Default::default() };
    let (tun_tx, mut tun_rx) = mpsc::unbounded_channel::<tunnel::Up>();
    let (tev_tx, mut tev_rx) = mpsc::channel::<BringupEvent>(64);
    let mut tun_down: Option<mpsc::Sender<Vec<u8>>> = None;
    if std::path::Path::new(&c.tunnel_up).exists() && std::path::Path::new(&c.tunnel_down).exists() {
        match (tunnel::spawn_reader(&c.tunnel_up, tun_tx), tunnel::spawn_writer(&c.tunnel_down)) {
            (Ok(()), Ok(down)) => {
                log!("tunnel: iAP2 inside the CarPlay session via {} / {}", c.tunnel_up, c.tunnel_down);
                tun_down = Some(down);
            }
            (r, w) => log!("tunnel: FIFOs unusable ({:?} / {:?}) - off", r.err(), w.err()),
        }
    } else {
        log!("tunnel: no FIFOs ({}) - off", c.tunnel_up);
    }
    let mut tun: Option<WriteHalf<DuplexStream>> = None;
    let mut tun_n = 0u64;
    let mut hud = hud::Hud::new_for_car(&c.hud_tty, &c.hud_profile, &c.name);
    hud.navrec = navrec::NavRec::new(&c.nav_record);
    if !c.hud_own.is_empty() {
        log!("hud: hud_own={}: ignored - no libhudshim flag file in this build (NDG)", c.hud_own);
    }
    let mut hud_tick = tokio::time::interval(Duration::from_millis(200));
    hud_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    let (switch_tx, mut switch_rx) = mpsc::channel::<String>(8);
    if c.switch_port != 0 {
        spawn_switch_server(switch_tx, c.switch_port);
    } else {
        drop(switch_tx);
        log!("switch: phone switcher trigger off (switch_port=0)");
    }

    loop {
        let bt_idle = tun.is_none() && session.as_ref().is_none_or(|s| s.gated && s.ch.is_none());
        if !bt_idle {
            bt_watch.cancel_pending();
        }
        let bt_armed = bt_watch.is_enabled(sid, tun_n);
        let bt_due = bt_watch.pending_at();
        let sess_deadline = if tun.is_none() {
            session.as_ref().map(|s| {
                let limit = if s.start_sent {
                    BT_POST_START_TIMEOUT_SECS
                } else {
                    BT_BRINGUP_TIMEOUT_SECS
                };
                tokio::time::Instant::from_std(s.started_at + Duration::from_secs(limit))
            })
        } else {
            None
        };
        tokio::select! {
            biased;
            Some(rec) = rec_rx.recv() => {
                if rec.event != 3 {
                    // markers from the vbtd tap: 0xF0 = channel opened + RX-ready sent (offset field
                    // = ioctl result), 4 = RX_DATA_READY notification, anything else = other UIPC event
                    match rec.event {
                        0xF0 => {
                            log!("TAP: channel {} opened, RX_READY requested (ioctl result {})",
                                 rec.layer_specific, rec.offset);
                            let _ = chan_tx.send(Some(rec.layer_specific));
                            bt_watch.cancel_pending();
                            // a new RFCOMM connection: a session that already carried data (or a
                            // dead-link resync) belongs to the old one. An ungated session without
                            // data yet was started by this connection's SerialPort object, which can
                            // show up a moment before this marker (run 6).
                            if session.as_ref().is_some_and(|s| s.ch.is_some() || s.gated) {
                                if let Some(mut old) = session.take() {
                                    log!("new connection while session #{} runs - closing it", old.sid);
                                    let _ = old.wr.shutdown().await;
                                }
                                // start the new one now: the phone waits for us to speak first, and its
                                // SerialPort object keeps the old path, so the port poll never sees it
                                // as new (run 17: reconnect after CarPlay, no session, no CarPlay pop-up)
                                sid += 1;
                                session = Some(start(&format!("new connection on channel {}", rec.layer_specific), &cp, sid, false));
                            } else if let Some(s) = &session {
                                log!("channel opened for session #{} (no data yet) - keeping it", s.sid);
                            } else {
                                // walk-away / post-CarPlay reconnect when session is None and vbtd
                                // kept the old SerialPort path (so ports_tick cannot treat it as fresh)
                                sid += 1;
                                session = Some(start(&format!("new connection on channel {}", rec.layer_specific), &cp, sid, false));
                            }
                            fresh_conn = false;
                            resyncs = 0;
                            dropped_idle = 0;
                        }
                        0xF1 => {
                            if !tx_confirmed {
                                log!("TAP: vbtd sent our first frame on channel {} (BrcmSpp_send result {})",
                                     rec.layer_specific, rec.offset);
                                tx_confirmed = true;
                                state("tx_sent");
                            }
                            continue;
                        }
                        0xF2 => log!("TAP: vbtd TX thread running"),
                        4 => log!("TAP: RX_DATA_READY on channel {}", rec.layer_specific),
                        e => log!("TAP: UIPC event {e} on channel {}", rec.layer_specific),
                    }
                    state(&format!("tap_event {}", rec.event));
                    continue;
                }
                log!("RX ch={} ls=0x{:04x} ev={} len={} {}", rec.channel, rec.layer_specific,
                     rec.event, rec.data.len(), hex(&rec.data, 48));
                if chan_rx.borrow().is_none() {
                    let _ = chan_tx.send(Some(rec.layer_specific));
                }
                let marker = find(&rec.data, &DETECT_MARKER);
                if session.is_none() {
                    if marker.is_some() || fresh_conn {
                        state("bt_data");
                        sid += 1;
                        fresh_conn = false;
                        bt_watch.cancel_pending();
                        session = Some(start(&format!("data on uipc channel {}", rec.channel), &cp, sid, false));
                    } else if resyncs < MAX_RESYNCS {
                        resyncs += 1;
                        sid += 1;
                        session = Some(start(&format!("resync {resyncs}/{MAX_RESYNCS}: data from a dead link"), &cp, sid, true));
                    } else {
                        if dropped_idle == 0 {
                            log!("no session and resyncs used up - dropping data until a new connection");
                        }
                        dropped_idle += rec.data.len();
                        continue;
                    }
                }
                if let Some(s) = session.as_mut() {
                    let ch = *s.ch.get_or_insert(rec.channel);
                    if rec.channel != ch {
                        log!("(data on uipc channel {} ignored; session is on {ch})", rec.channel);
                        continue;
                    }
                    let mut data = &rec.data[..];
                    if s.gated {
                        match marker {
                            Some(pos) => {
                                log!("resync: the phone's detect marker arrived after {} dropped bytes", s.dropped);
                                s.gated = false;
                                data = &rec.data[pos..];
                            }
                            None => {
                                if s.dropped == 0 {
                                    log!("resync: dropping mid-stream data until the phone answers our detect");
                                }
                                s.dropped += data.len();
                                continue;
                            }
                        }
                    }
                    if let Err(e) = s.wr.write_all(data).await {
                        log!("link input closed: {e}");
                    }
                }
            }
            Some(up) = tun_rx.recv() => match up {
                tunnel::Up::Start => {
                    let Some(down) = tun_down.clone() else { continue };
                    if let Some(mut old) = tun.take() {
                        let _ = old.shutdown().await;
                    }
                    if session.as_ref().is_some_and(|s| s.gated) {
                        if let Some(mut old) = session.take() {
                            log!("tunnel started - closing idle BT resync session #{}", old.sid);
                            let _ = old.wr.shutdown().await;
                        }
                    }
                    np.reset();
                    bt_watch.on_tunnel_start();
                    tun_n += 1;
                    log!("tunnel: CarPlay session started - iAP2 session T{tun_n} inside it");
                    state("tunnel_start");
                    let (ours, theirs) = tokio::io::duplex(1 << 16);
                    let (mut rd, wr) = tokio::io::split(ours);
                    let (channel, mut art_rx) = spawn_link_stream(theirs, tun_link.clone(), true);
                    let np_art = np.clone();
                    tokio::spawn(async move {
                        while let Some(data) = art_rx.recv().await {
                            np_art.on_artwork(data);
                        }
                    });
                    tokio::spawn(async move {
                        let mut buf = vec![0u8; 65536];
                        let mut drops = 0u64;
                        while let Ok(n) = rd.read(&mut buf).await {
                            if n == 0 {
                                break;
                            }
                            let pkt = buf[..n].to_vec();
                            match tokio::time::timeout(Duration::from_millis(250), down.send(pkt)).await {
                                Ok(Ok(())) => {}
                                Ok(Err(_)) => break,
                                Err(_) => {
                                    drops += 1;
                                    if drops == 1 || drops % 100 == 0 {
                                        log!("tunnel: cptun.down stalled/full, dropped {drops} packet(s)");
                                    }
                                }
                            }
                        }
                    });
                    let (auth, id, cp, tev_tx, vfeed) = (auth.clone(), id.clone(), cp.clone(), tev_tx.clone(), feed(c.ev));
                    tokio::spawn(async move {
                        run_accessory(ev::EvChannel(channel), auth, id, cp, tev_tx, vfeed).await;
                        log!("tunnel: iAP2 session T{tun_n} ended");
                    });
                    tun = Some(wr);
                }
                tunnel::Up::Data(d) => match tun.as_mut() {
                    Some(wr) => {
                        if let Err(e) = wr.write_all(&d).await {
                            log!("tunnel: link input closed: {e}");
                            tun = None;
                            resyncs = 0;
                            dropped_idle = 0;
                            bt_watch.on_tunnel_end(Instant::now());
                        }
                    }
                    None => log!("tunnel: {} bytes from the phone with no tunnel session - dropped", d.len()),
                },
                tunnel::Up::End => {
                    if let Some(mut old) = tun.take() {
                        log!("tunnel: CarPlay session ended - closing iAP2 session T{tun_n}");
                        state("tunnel_end");
                        hud.end("the CarPlay session ended");
                        let _ = old.shutdown().await;
                        if let Some(mut old_sess) = session.take() {
                            log!("tunnel ended - closing stale BT session #{}", old_sess.sid);
                            let _ = old_sess.wr.shutdown().await;
                        }
                        resyncs = 0;
                        dropped_idle = 0;
                        bt_watch.on_tunnel_end(Instant::now());
                    }
                }
            },
            Some(ev) = ev_rx.recv() => {
                match &ev {
                    BringupEvent::Incoming { msg_id, frame } => {
                        log!("iAP2 <- 0x{msg_id:04X} ({} bytes)", frame.len());
                        hud.on_frame(frame);
                        np.on_frame(*msg_id, frame);
                    }
                    other => log!("BRINGUP: {other:?}"),
                }
                if matches!(ev, BringupEvent::Identified) {
                    resyncs = 0;
                }
                if matches!(ev, BringupEvent::CarPlayStartSent { .. }) {
                    if let Some(s) = session.as_mut() {
                        s.start_sent = true;
                    }
                }
                if let Some(s) = event_stage(&ev) {
                    state(s);
                }
            }
            Some(ev) = tev_rx.recv() => {
                match &ev {
                    BringupEvent::Incoming { msg_id, frame } => {
                        log!("tunnel iAP2 <- 0x{msg_id:04X} ({} bytes)", frame.len());
                        hud.on_frame(frame);
                        np.on_frame(*msg_id, frame);
                    }
                    other => log!("tunnel BRINGUP: {other:?}"),
                }
                if let Some(s) = event_stage(&ev) {
                    state(&format!("tunnel_{s}"));
                }
            }
            Some(g) = end_rx.recv() => {
                if session.as_ref().is_none_or(|s| s.sid != g) {
                    continue; // an older session, already replaced
                }
                let prev = session.take();
                let dropped = prev.as_ref().map_or(0, |s| s.dropped);
                let start_sent = prev.as_ref().is_some_and(|s| s.start_sent);
                log!("iAP2 session #{g} ended{}", if dropped > 0 { format!(" ({dropped} bytes dropped while gated)") } else { String::new() });
                if tun.is_none() {
                    if start_sent {
                        // CarPlayStartSession succeeded over BT: give the iPhone 15 s to join Wi-Fi
                        // before re-arming ConnectSPP as a fallback if Wi-Fi handover fails.
                        log!("CarPlayStartSession was sent - waiting up to {HANDOVER_WAIT_SECS} s for Wi-Fi tunnel");
                        bt_watch.on_cooldown(Instant::now(), HANDOVER_WAIT_SECS);
                    } else {
                        // Do NOT call DisconnectSPP asynchronously here (which races incoming packets
                        // on ChId:13); connect_spp_clean tears down any stale SerialPort synchronously
                        // right before the next ConnectSPP retry.
                        resyncs = 0;
                        dropped_idle = 0;
                        bt_watch.on_bringup_failed(Instant::now());
                    }
                }
                log!("ready for a new connection");
            }
            Some(target_addr) = switch_rx.recv() => {
                log!("switch: the hub asked for wireless CarPlay on another paired phone");
                if let Some(pid) = vbtd::vbtd_pid() {
                    let mut matched = None;
                    for d in vbtd::discover(&conn, pid).await.into_iter().filter(|o| o.has("ConnectSPP")) {
                        if let Some(addr) = vbtd::attr(&conn, &d, "getAddressAttribute").await {
                            if mac_eq(&addr, &target_addr) {
                                matched = Some(d);
                                break;
                            }
                        }
                    }
                    if let Some(d) = matched {
                        bt_watch.cancel_pending();
                        if let Some(mut old) = session.take() {
                            log!("switch: closing BT session #{} before switching to {}", old.sid, d.path);
                            let _ = old.wr.shutdown().await;
                        }
                        np.reset();
                        resyncs = 0;
                        dropped_idle = 0;
                        state("ui_switch");
                        let _ = connect_spp_clean(&conn, &d, &c.phone_uuid, &mut rec_rx, &chan_tx, &mut known_ports).await;
                    } else {
                        log!("switch: no paired vbtd device has that address");
                    }
                } else {
                    log!("switch: vbtd not running");
                }
            }
            _ = hud_tick.tick() => hud.tick(),
            _ = tokio::time::sleep_until(sess_deadline.unwrap_or_else(tokio::time::Instant::now)), if sess_deadline.is_some() => {
                if tun.is_none() {
                    if let Some(mut old) = session.take() {
                        log!("iAP2 session #{} stalled ({:.1} s, start_sent={}) without Wi-Fi tunnel - closing to allow retry",
                             old.sid, old.started_at.elapsed().as_secs_f32(), old.start_sent);
                        state("session_timeout");
                        let _ = old.wr.shutdown().await;
                        resyncs = 0;
                        dropped_idle = 0;
                        bt_watch.on_bringup_failed(Instant::now());
                    }
                }
            }
            // Background D-Bus / receiver polling runs ONLY while completely idle (no BT session and
            // no Wi-Fi tunnel) so D-Bus introspection can never starve incoming iAP2 packets or HUD ticks.
            _ = ports_tick.tick(), if session.is_none() && tun.is_none() => {
                let now = serial_ports(&conn).await;
                let fresh: Vec<_> = now.iter().filter(|p| !known_ports.contains(p)).cloned().collect();
                if !fresh.is_empty() {
                    log!("new SPP connection object(s): {fresh:?}");
                    state("spp_connected");
                    sid += 1;
                    fresh_conn = false;
                    bt_watch.cancel_pending();
                    session = Some(start(&format!("new SerialPort {fresh:?}"), &cp, sid, false));
                }
                known_ports = now;
            }
            _ = bt_poll.tick(), if bt_armed && bt_idle && bt_due.is_none() => {
                if !bt_poll_slow && listened.elapsed() > Duration::from_secs(120) {
                    bt_poll = tokio::time::interval(Duration::from_millis(1500));
                    bt_poll.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
                    bt_poll.tick().await;
                    bt_poll_slow = true;
                }
                bt_polls = bt_polls.wrapping_add(1);
                if (bt_devs.is_empty() && bt_polls % 2 == 1) || (!bt_devs.is_empty() && bt_polls % 20 == 0) {
                    if let Some(p) = vbtd::vbtd_pid() {
                        let fresh_devs: Vec<_> = vbtd::discover(&conn, p).await.into_iter().filter(|o| is_dev(o)).collect();
                        let changed = fresh_devs.len() != bt_devs.len()
                            || fresh_devs.iter().zip(&bt_devs).any(|(a, b)| a.path != b.path || a.bus != b.bus);
                        if changed {
                            log!("{} device object(s) {:.1} s after ListenSPP", fresh_devs.len(),
                                 listened.elapsed().as_secs_f32());
                        }
                        bt_devs = fresh_devs;
                    }
                }
                let mut states = Vec::with_capacity(bt_devs.len());
                for d in &bt_devs {
                    states.push((d, vbtd::attr_bool(&conn, d, "getConnectedAttribute").await));
                }
                if phone_list.enabled() {
                    if phone_list.needs_names(&bt_devs) {
                        let mut named = Vec::with_capacity(bt_devs.len());
                        for d in &bt_devs {
                            named.push((d.path.clone(),
                                        vbtd::attr(&conn, d, "getAddressAttribute").await.unwrap_or_default(),
                                        vbtd::attr(&conn, d, "getNameAttribute").await.unwrap_or_default()));
                        }
                        phone_list.set_names(named);
                    }
                    phone_list.update(states.iter().map(|(d, s)| (d.path.as_str(), s.unwrap_or(false))));
                }
                let now = Instant::now();
                if let Some((fire_at, d)) = bt_watch.observe(now, bt_idle, sid, tun_n, &states) {
                    let n = fire_at.saturating_duration_since(now).as_secs();
                    log!("phone Bluetooth connected ({}) {:.1} s after ListenSPP - car-side ConnectSPP in {n} s unless it opens iAP2 first",
                         d.path, listened.elapsed().as_secs_f32());
                    state("phone_bt_connected");
                }
            }
            _ = tokio::time::sleep_until(bt_due.map(tokio::time::Instant::from_std).unwrap_or_else(tokio::time::Instant::now)), if bt_due.is_some() => {
                if let Some(due) = bt_due {
                    let now = Instant::now().max(due);
                    if let Some(d) = bt_watch.take_due(now, bt_idle) {
                        let wifi_ready = ap_on_air().is_some() && iface_has_ll6(&c.wifi_iface);
                        let rx_up = receiver_ready(&c.airplay_ports, &c.shim_identity, shim_expected(&c.shim_identity)).await;
                        let rx_ready = rx_gate(&mut rx_wait, rx_up, now);
                        if rx_ready && !rx_up {
                            log!("receiver gate: AirPlay receiver still not seen ready after {RX_GATE_MAX_SECS} s - connecting anyway");
                        }
                        if !wifi_ready || !rx_ready {
                            log!("ConnectSPP deferred: waiting for Wi-Fi AP + link-local ({wifi_ready}) and AirPlay receiver :7000 + pk ({rx_ready})");
                            bt_watch.defer(now, d);
                        } else {
                            log!("no iAP2 connection from the phone - connecting from the car");
                            state("connect_after_bt");
                            let _ = connect_spp_clean(&conn, &d, &c.phone_uuid, &mut rec_rx, &chan_tx, &mut known_ports).await;
                            // the fixed timers stay as the backstop, but none sooner than 15 s from now
                            let min = tokio::time::Instant::now() + Duration::from_secs(15);
                            early = early.into_iter().map(|t| t.max(min)).collect();
                            early.dedup();
                        }
                    }
                }
            }
            _ = tokio::time::sleep_until(early.first().copied().unwrap_or_else(tokio::time::Instant::now)), if !early.is_empty() => {
                // only while the phone has opened nothing at all: no session, no channel
                if sid == 0 && chan_rx.borrow().is_none() {
                    let wifi_ready = ap_on_air().is_some() && iface_has_ll6(&c.wifi_iface);
                    let rx_up = receiver_ready(&c.airplay_ports, &c.shim_identity, shim_expected(&c.shim_identity)).await;
                    let rx_ready = rx_gate(&mut rx_wait, rx_up, Instant::now());
                    if rx_ready && !rx_up {
                        log!("receiver gate: AirPlay receiver still not seen ready after {RX_GATE_MAX_SECS} s - connecting anyway");
                    }
                    if !wifi_ready || !rx_ready {
                        early[0] = tokio::time::Instant::now() + Duration::from_secs(BT_DEFER_SECS);
                    } else {
                        early.remove(0);
                        log!("no iAP2 connection from the phone {} s after ListenSPP - connecting from the car",
                             listened.elapsed().as_secs());
                        state("connect_early");
                        connect_phone(&conn, &c.phone_uuid, &mut rec_rx, &chan_tx, &mut known_ports).await;
                    }
                } else {
                    early.clear();
                }
            }
            _ = connect_tick.tick(), if session.is_none() && tun.is_none() && c.connect_out => {
                connect_phone(&conn, &c.phone_uuid, &mut rec_rx, &chan_tx, &mut known_ports).await;
            }
            _ = receiver_tick.tick(), if !have_receiver && session.is_none() && tun.is_none() => {
                have_receiver = fill_receiver(&mut cp, &c.airplay_ports, &c.wifi_iface, &c.shim_identity, &mut last_rx_err).await;
            }
        }
    }
}

const MAX_RESYNCS: u32 = 5;
const DETECT_MARKER: [u8; 6] = [0xFF, 0x55, 0x02, 0x00, 0xEE, 0x10];
const DEFAULT_BT_RECONNECT_DELAY_SECS: u64 = 3;
const TUNNEL_END_COOLDOWN_SECS: u64 = 5;
const HANDOVER_WAIT_SECS: u64 = 15;
const BT_BRINGUP_TIMEOUT_SECS: u64 = 45;
const BT_POST_START_TIMEOUT_SECS: u64 = 60;
const BT_RETRY_MAX: u8 = 4;
const BT_RETRY_INTERVAL_SECS: u64 = 20;
const BT_DEFER_SECS: u64 = 3;

/// Tracks Bluetooth device connection transitions so the bridge issues bounded car-side
/// `ConnectSPP` attempts (up to `BT_RETRY_MAX` per BT connection episode, spaced by
/// `BT_RETRY_INTERVAL_SECS`) whenever no SPP session or Wi-Fi CarPlay tunnel is active.
/// Keeps working after the first session for walk-away / quick-stop / crash-recovery reconnects.
struct BtReconnectWatch {
    configured_delay: Option<u64>,
    cooldown_until: Option<Instant>,
    attempts: HashMap<String, (u8, Instant)>,
    pending: Option<(Instant, vbtd::Obj)>,
}

impl BtReconnectWatch {
    fn new(configured_delay: Option<u64>) -> Self {
        Self {
            configured_delay,
            cooldown_until: None,
            attempts: HashMap::new(),
            pending: None,
        }
    }

    fn is_enabled(&self, sid: u64, tun_n: u64) -> bool {
        self.configured_delay.is_some() || tun_n > 0 || sid > 0
    }

    fn delay_secs(&self) -> u64 {
        self.configured_delay.unwrap_or(DEFAULT_BT_RECONNECT_DELAY_SECS)
    }

    fn pending_at(&self) -> Option<Instant> {
        self.pending.as_ref().map(|(at, _)| *at)
    }

    fn cancel_pending(&mut self) {
        self.pending = None;
    }

    fn on_tunnel_start(&mut self) {
        self.pending = None;
        self.cooldown_until = None;
        self.attempts.clear();
    }

    fn on_tunnel_end(&mut self, now: Instant) {
        self.on_cooldown(now, TUNNEL_END_COOLDOWN_SECS);
    }

    fn on_cooldown(&mut self, now: Instant, secs: u64) {
        self.pending = None;
        self.attempts.clear();
        self.cooldown_until = Some(now + Duration::from_secs(secs));
    }

    /// Called when an SPP bring-up fails or stalls before `CarPlayStartSession`.
    /// Preserves the per-device `attempts` count (capping total retries at `BT_RETRY_MAX` so a
    /// non-CarPlay BT phone never loops forever) while allowing the next retry right after the
    /// 5 s cooldown.
    fn on_bringup_failed(&mut self, now: Instant) {
        self.pending = None;
        let retry_at = now + Duration::from_secs(TUNNEL_END_COOLDOWN_SECS);
        for (_, next_at) in self.attempts.values_mut() {
            if *next_at > retry_at {
                *next_at = retry_at;
            }
        }
        self.cooldown_until = Some(retry_at);
    }

    fn observe(
        &mut self,
        now: Instant,
        idle: bool,
        sid: u64,
        tun_n: u64,
        states: &[(&vbtd::Obj, Option<bool>)],
    ) -> Option<(Instant, vbtd::Obj)> {
        if !idle || !self.is_enabled(sid, tun_n) {
            self.pending = None;
            return None;
        }
        if self.pending.is_some() {
            return None;
        }
        if self.cooldown_until.is_some_and(|until| now < until) {
            for (dev, connected) in states {
                if !matches!(connected, Some(true)) {
                    self.attempts.remove(&dev.path);
                }
            }
            return None;
        }
        self.cooldown_until = None;

        let delay = self.delay_secs();
        let mut scheduled = None;
        for (dev, connected) in states {
            match connected {
                Some(true) => {
                    if scheduled.is_none() {
                        match self.attempts.get(&dev.path) {
                            None => {
                                let fire_at = now + Duration::from_secs(delay);
                                self.pending = Some((fire_at, (*dev).clone()));
                                scheduled = Some((fire_at, (*dev).clone()));
                            }
                            Some(&(count, next_at)) if count < BT_RETRY_MAX && now >= next_at => {
                                self.pending = Some((now, (*dev).clone()));
                                scheduled = Some((now, (*dev).clone()));
                            }
                            _ => {}
                        }
                    }
                }
                Some(false) | None => {
                    self.attempts.remove(&dev.path);
                }
            }
        }
        scheduled
    }

    fn take_due(&mut self, now: Instant, idle: bool) -> Option<vbtd::Obj> {
        if !idle {
            self.pending = None;
            return None;
        }
        let (fire_at, _) = self.pending.as_ref()?;
        if now < *fire_at {
            return None;
        }
        let (_, dev) = self.pending.take()?;
        let next_at = now + Duration::from_secs(BT_RETRY_INTERVAL_SECS);
        let entry = self.attempts.entry(dev.path.clone()).or_insert((0, next_at));
        entry.0 = entry.0.saturating_add(1);
        entry.1 = next_at;
        Some(dev)
    }

    /// Re-queue a ConnectSPP that was deferred because Wi-Fi AP / link-local was not ready yet,
    /// without consuming a retry attempt.
    fn defer(&mut self, now: Instant, dev: vbtd::Obj) {
        if let Some(entry) = self.attempts.get_mut(&dev.path) {
            if entry.0 <= 1 {
                self.attempts.remove(&dev.path);
            } else {
                entry.0 -= 1;
            }
        }
        self.pending = Some((now + Duration::from_secs(BT_DEFER_SECS), dev));
    }
}

/// One iAP2 session over the SPP channel: input end of LIVI's link, and whether its input is still
/// gated (dropped) until the phone's detect marker shows up.
struct Sess {
    sid: u64,
    ch: Option<u8>,
    wr: WriteHalf<DuplexStream>,
    gated: bool,
    dropped: usize,
    start_sent: bool,
    started_at: Instant,
}

fn find(hay: &[u8], needle: &[u8]) -> Option<usize> {
    hay.windows(needle.len()).position(|w| w == needle)
}

#[tokio::main(flavor = "multi_thread", worker_threads = 2)]
async fn main() {
    LazyLock::force(&START);
    let args: Vec<String> = std::env::args().collect();
    let mode = args.get(1).map(String::as_str).unwrap_or("run");
    if mode == "wlcmd" {
        let iface = args.get(2).map(String::as_str).unwrap_or("wlan0");
        let cmd = args[3.min(args.len())..].join(" ");
        match wlcmd::run(iface, &cmd) {
            Ok((rc, reply)) => println!("wlcmd {iface} '{cmd}' -> rc={rc} reply='{reply}'"),
            Err(e) => {
                println!("wlcmd {iface} '{cmd}' -> FAILED: {e}");
                std::process::exit(1);
            }
        }
        return;
    }
    if mode == "switch" {
        // NDG hub (carplay/switch.sh): hand a paired phone's address to the running bridge's trigger
        let addr = args.get(2).map(String::as_str).unwrap_or("");
        let port: u16 = args.get(3).and_then(|s| s.parse().ok()).unwrap_or(7099);
        match phones::send_switch(addr, port) {
            Ok(r) => println!("switch -> {r}"),
            Err(e) => {
                println!("switch: FAILED: {e}");
                std::process::exit(1);
            }
        }
        return;
    }
    if mode == "sniff" {
        let iface = args.get(2).map(String::as_str).unwrap_or("wlan0");
        let out = args.get(3).map(String::as_str).unwrap_or("/tmp/iap2-udp.pcap");
        let secs = args.get(4).and_then(|s| s.parse().ok()).unwrap_or(900);
        match sniff::run(iface, out, secs) {
            Ok((n, b)) => println!("sniff {iface}: {n} UDP datagrams, {b} bytes -> {out}"),
            Err(e) => {
                println!("sniff {iface}: FAILED: {e}");
                std::process::exit(1);
            }
        }
        return;
    }
    let path = args.get(2).map(String::as_str).unwrap_or("/run/iap2bt/ndg.conf");
    log!("iap2bt {} mode={mode} conf={path} pid={} uid={} smack={:?}", env!("CARGO_PKG_VERSION"),
         std::process::id(), unsafe { libc::getuid() },
         std::fs::read_to_string("/proc/self/attr/current").ok().map(|s| s.trim().to_string()));
    let c = match conf::Conf::load(path) {
        Ok(c) => c,
        Err(e) => {
            log!("FATAL: config: {e}");
            std::process::exit(2);
        }
    };
    log!("config: {c:?}");
    if c.ev && !(c.ev_cartype.is_empty() && c.ev_pvv.is_empty() && c.ev_cap_wh == 0) {
        let p = ev::select(&c.ev_cartype, &c.ev_pvv, c.ev_cap_wh);
        log!("ev: car {} ({}), battery {} Wh, plugs {}", p.id, p.why, p.battery_wh, ev::plugs());
    }
    let _ = CONF.set(c.clone());

    match mode {
        "run" => run(c).await,
        "mfi-test" => drop(open_mfi(&c)),
        "hud-demo" => {
            let mut hud = hud::Hud::new_for_car(&c.hud_tty, &c.hud_profile, &c.name);
            hud.navrec = navrec::NavRec::new(&c.nav_record);
            for (ms, frame) in hud::demo_route() {
                tokio::time::sleep(Duration::from_millis(ms)).await;
                hud.on_frame(&frame);
                hud.tick();
            }
            tokio::time::sleep(Duration::from_secs(2)).await; // let the writer finish
            log!("hud-demo done");
        }
        "dhcpd" => {
            // the interface's own address: `ip -4 -o addr show dev <if>` -> "... inet 10.42.0.1/24 ..."
            let out = std::process::Command::new(tool("ip"))
                .args(["-4", "-o", "addr", "show", "dev", &c.wifi_iface])
                .output()
                .map(|o| String::from_utf8_lossy(&o.stdout).to_string())
                .unwrap_or_default();
            let cidr = out.split_whitespace().skip_while(|t| *t != "inet").nth(1).unwrap_or("");
            let parsed = cidr.split_once('/').and_then(|(a, p)| Some((a.parse().ok()?, p.parse().ok()?)));
            let Some((addr, prefix)) = parsed else {
                log!("FATAL: dhcpd: no IPv4 address on {}", c.wifi_iface);
                std::process::exit(2);
            };
            if let Err(e) = dhcpd::serve(&c.wifi_iface, addr, prefix) {
                log!("FATAL: dhcpd: {e}");
                std::process::exit(2);
            }
        }
        "info-test" => match receiver::fetch(&c.airplay_ports).await {
            Ok(i) => log!("receiver /info: {i:?}"),
            Err(e) => log!("receiver /info FAILED: {e}"),
        },
        "dbus-test" => {
            let Some(conn) = bus(&c).await else { return };
            let pid = vbtd::vbtd_pid();
            log!("vbtd pid {pid:?}");
            if let Some(p) = pid {
                dump_objects(&conn, &vbtd::discover(&conn, p).await).await;
            }
        }
        other => log!("unknown mode {other}"),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dev(path: &str) -> vbtd::Obj {
        vbtd::Obj {
            bus: "com.lge.car.vbt".to_string(),
            path: path.to_string(),
            iface: "com.lge.car.vbt.Device".to_string(),
            methods: vec!["ConnectSPP".to_string(), "getConnectedAttribute".to_string()],
        }
    }

    #[test]
    fn shim_public_key_reads_64_hex() {
        let p = std::env::temp_dir().join(format!("iap2bt-pk-{}", std::process::id()));
        std::fs::write(&p, "pk=000102030405060708090A0B0C0D0E0F101112131415161718191a1b1c1d1e1f\npi=x\n").unwrap();
        let path = p.to_str().unwrap();
        assert_eq!(super::shim_public_key(path).as_deref(), Some("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"));
        std::fs::write(&p, "pk=0102\n").unwrap();
        assert_eq!(super::shim_public_key(path), None);
        let _ = std::fs::remove_file(&p);
        assert_eq!(super::shim_public_key(path), None);
    }

    #[test]
    fn bt_reconnect_cold_boot_fires_once_without_spam() {
        let mut watch = BtReconnectWatch::new(Some(3));
        let phone = dev("/dev/iphone1");
        let t0 = Instant::now();

        // Phone initially disconnected
        assert!(watch.observe(t0, true, 0, 0, &[(&phone, Some(false))]).is_none());
        assert!(watch.pending_at().is_none());

        // Phone connects BT -> schedules ConnectSPP in 3 s
        let (fire_at, target) = watch
            .observe(t0 + Duration::from_secs(1), true, 0, 0, &[(&phone, Some(true))])
            .expect("should schedule ConnectSPP on initial BT connect");
        assert_eq!(target.path, phone.path);
        assert_eq!(fire_at, t0 + Duration::from_secs(4));

        // Not due before 3 s elapses; polling again while pending does not reschedule
        assert!(watch.take_due(t0 + Duration::from_secs(3), true).is_none());
        assert!(watch.observe(t0 + Duration::from_secs(2), true, 0, 0, &[(&phone, Some(true))]).is_none());

        // Fires once at t = 4 s
        let fired = watch.take_due(t0 + Duration::from_secs(4), true).expect("should fire at deadline");
        assert_eq!(fired.path, phone.path);
        assert!(watch.pending_at().is_none());

        // Phone stays BT-connected without starting CarPlay -> must NOT spam ConnectSPP
        for dt in 5..15 {
            assert!(watch.observe(t0 + Duration::from_secs(dt), true, 0, 0, &[(&phone, Some(true))]).is_none());
            assert!(watch.pending_at().is_none());
        }
    }

    #[test]
    fn bt_reconnect_walk_away_and_return_fires_again() {
        let mut watch = BtReconnectWatch::new(None);
        let phone = dev("/dev/iphone1");
        let t0 = Instant::now();

        // Manual `on` mode (`connect_after_bt = None`) stays opt-in before any session occurs
        assert!(!watch.is_enabled(0, 0));
        assert!(watch.observe(t0, true, 0, 0, &[(&phone, Some(true))]).is_none());

        // First wireless CarPlay session starts (`sid = 1`, `tun_n = 1`) -> clears seen_connected
        watch.on_tunnel_start();
        assert!(watch.is_enabled(1, 1));
        assert!(watch.observe(t0 + Duration::from_secs(10), false, 1, 1, &[(&phone, Some(true))]).is_none());

        // User walks away -> tunnel ends at t = 100 s (5 s cooldown) and BT drops out of range
        let t_end = t0 + Duration::from_secs(100);
        watch.on_tunnel_end(t_end);
        assert!(watch.observe(t_end + Duration::from_secs(6), true, 1, 1, &[(&phone, Some(false))]).is_none());

        // User walks back at t = 300 s -> BT reconnects -> default 3 s delay fires ConnectSPP!
        let t_back = t0 + Duration::from_secs(300);
        let (fire_at, target) = watch
            .observe(t_back, true, 1, 1, &[(&phone, Some(true))])
            .expect("should schedule ConnectSPP on walk-back BT reconnect");
        assert_eq!(target.path, phone.path);
        assert_eq!(fire_at, t_back + Duration::from_secs(DEFAULT_BT_RECONNECT_DELAY_SECS));

        let fired = watch.take_due(fire_at, true).expect("should fire ConnectSPP");
        assert_eq!(fired.path, phone.path);

        // Phone stays BT-connected while ignoring SPP -> no spam
        assert!(watch.observe(fire_at + Duration::from_secs(2), true, 1, 1, &[(&phone, Some(true))]).is_none());

        // Phone briefly drops (attr None or false) and reconnects -> re-arms once
        assert!(watch.observe(fire_at + Duration::from_secs(10), true, 1, 1, &[(&phone, None)]).is_none());
        let (fire2, _) = watch
            .observe(fire_at + Duration::from_secs(12), true, 1, 1, &[(&phone, Some(true))])
            .expect("should re-arm after attribute None");
        assert!(watch.take_due(fire2, true).is_some());
    }

    #[test]
    fn bt_reconnect_tunnel_ends_with_bt_already_connected_respects_cooldown_and_fires_once() {
        let mut watch = BtReconnectWatch::new(Some(3));
        let phone = dev("/dev/iphone1");
        let t0 = Instant::now();

        // Boot connect saw phone before CarPlay started
        assert!(watch.observe(t0, true, 0, 0, &[(&phone, Some(true))]).is_some());
        assert!(watch.take_due(t0 + Duration::from_secs(3), true).is_some());

        // CarPlay tunnel starts -> clears seen_connected
        watch.on_tunnel_start();
        let t_end = t0 + Duration::from_secs(60);
        watch.on_tunnel_end(t_end);

        // BT is already connected when tunnel ends -> held off during 5 s cooldown
        assert!(watch.observe(t_end, true, 1, 1, &[(&phone, Some(true))]).is_none());
        assert!(watch.observe(t_end + Duration::from_secs(4), true, 1, 1, &[(&phone, Some(true))]).is_none());
        assert!(watch.pending_at().is_none());

        // After cooldown expires -> schedules once (fire_at = t_end + 5 + 3)
        let t_after_cd = t_end + Duration::from_secs(TUNNEL_END_COOLDOWN_SECS);
        let (fire_at, _) = watch
            .observe(t_after_cd, true, 1, 1, &[(&phone, Some(true))])
            .expect("should schedule once cooldown expires");
        assert_eq!(fire_at, t_after_cd + Duration::from_secs(3));
        assert!(watch.take_due(fire_at, true).is_some());

        // Remains connected afterwards -> does not spam
        assert!(watch.observe(fire_at + Duration::from_secs(5), true, 1, 1, &[(&phone, Some(true))]).is_none());
    }

    #[test]
    fn bt_reconnect_session_start_cancels_pending_connect() {
        let mut watch = BtReconnectWatch::new(Some(3));
        let phone = dev("/dev/iphone1");
        let t0 = Instant::now();

        let (fire_at, _) = watch
            .observe(t0, true, 1, 1, &[(&phone, Some(true))])
            .expect("should schedule");
        assert!(watch.pending_at().is_some());

        // Phone opened SPP itself (`0xF0`) -> session starts -> cancels pending ConnectSPP
        watch.cancel_pending();
        assert!(watch.pending_at().is_none());
        assert!(watch.take_due(fire_at, true).is_none());

        // Even if session becomes non-idle before cancel, take_due rejects non-idle
        watch.observe(t0 + Duration::from_secs(10), true, 2, 1, &[(&phone, Some(false))]);
        let (fire2, _) = watch
            .observe(t0 + Duration::from_secs(11), true, 2, 1, &[(&phone, Some(true))])
            .expect("should schedule");
        assert!(watch.take_due(fire2, false).is_none());
        assert!(watch.pending_at().is_none());
    }

    #[test]
    fn bt_reconnect_bounded_retries_and_defer_without_burning_attempts() {
        let mut watch = BtReconnectWatch::new(Some(3));
        let phone = dev("/dev/iphone1");
        let t0 = Instant::now();

        // Initial schedule at t0 + 3 s
        let (fire1, _) = watch.observe(t0, true, 0, 0, &[(&phone, Some(true))]).expect("attempt 1");
        let d1 = watch.take_due(fire1, true).expect("due 1");

        // Wi-Fi AP not ready yet -> defer by 3 s without consuming attempt #1
        watch.defer(fire1, d1);
        let fire1_deferred = fire1 + Duration::from_secs(BT_DEFER_SECS);
        assert!(watch.take_due(fire1 + Duration::from_secs(2), true).is_none());
        assert!(watch.take_due(fire1_deferred, true).is_some(), "attempt 1 fires after defer");

        // Before 20 s retry interval -> no spam
        assert!(watch.observe(fire1_deferred + Duration::from_secs(19), true, 0, 0, &[(&phone, Some(true))]).is_none());

        // Attempt 2 at +20 s
        let t2 = fire1_deferred + Duration::from_secs(BT_RETRY_INTERVAL_SECS);
        let (fire2, _) = watch.observe(t2, true, 0, 0, &[(&phone, Some(true))]).expect("attempt 2");
        assert!(watch.take_due(fire2, true).is_some());

        // Attempt 3 at +40 s
        let t3 = t2 + Duration::from_secs(BT_RETRY_INTERVAL_SECS);
        let (fire3, _) = watch.observe(t3, true, 0, 0, &[(&phone, Some(true))]).expect("attempt 3");
        assert!(watch.take_due(fire3, true).is_some());

        // Attempt 4 at +60 s
        let t4 = t3 + Duration::from_secs(BT_RETRY_INTERVAL_SECS);
        let (fire4, _) = watch.observe(t4, true, 0, 0, &[(&phone, Some(true))]).expect("attempt 4");
        assert!(watch.take_due(fire4, true).is_some());

        // After BT_RETRY_MAX (4) attempts -> stops until BT disconnects or tunnel starts/ends
        let t5 = t4 + Duration::from_secs(BT_RETRY_INTERVAL_SECS + 10);
        assert!(watch.observe(t5, true, 0, 0, &[(&phone, Some(true))]).is_none());
    }

    #[test]
    fn bt_bringup_failure_retries_after_5s_cooldown_and_caps_at_max() {
        let mut watch = BtReconnectWatch::new(Some(3));
        let phone = dev("/dev/iphone1");
        let mut t = Instant::now();

        // Attempt 1 fires at t + 3 s
        let (f1, _) = watch.observe(t, true, 0, 0, &[(&phone, Some(true))]).expect("attempt 1");
        assert!(watch.take_due(f1, true).is_some());
        t = f1 + Duration::from_secs(10);

        // Session #1 fails before CarPlayStartSession -> 5 s cooldown, then retries immediately
        watch.on_bringup_failed(t);
        assert!(watch.observe(t + Duration::from_secs(4), true, 1, 0, &[(&phone, Some(true))]).is_none());
        let (f2, _) = watch
            .observe(t + Duration::from_secs(TUNNEL_END_COOLDOWN_SECS), true, 1, 0, &[(&phone, Some(true))])
            .expect("attempt 2 after 5s cooldown");
        assert!(watch.take_due(f2, true).is_some());

        // Fail attempts 2, 3, 4 -> capped at BT_RETRY_MAX (4), no infinite loop!
        t = f2 + Duration::from_secs(8);
        watch.on_bringup_failed(t);
        let (f3, _) = watch
            .observe(t + Duration::from_secs(TUNNEL_END_COOLDOWN_SECS), true, 2, 0, &[(&phone, Some(true))])
            .expect("attempt 3");
        assert!(watch.take_due(f3, true).is_some());

        t = f3 + Duration::from_secs(8);
        watch.on_bringup_failed(t);
        let (f4, _) = watch
            .observe(t + Duration::from_secs(TUNNEL_END_COOLDOWN_SECS), true, 3, 0, &[(&phone, Some(true))])
            .expect("attempt 4");
        assert!(watch.take_due(f4, true).is_some());

        t = f4 + Duration::from_secs(8);
        watch.on_bringup_failed(t);
        assert!(
            watch.observe(t + Duration::from_secs(30), true, 4, 0, &[(&phone, Some(true))]).is_none(),
            "must stop after BT_RETRY_MAX so non-CarPlay phones never loop forever"
        );
    }

    #[test]
    fn drain_stale_rx_purges_old_fifo_records_and_known_ports() {
        let (tx, mut rx) = mpsc::unbounded_channel();
        let (chan_tx, chan_rx) = watch::channel(Some(13u16));
        let mut known_ports = vec![
            "/dev_02_00_00_00_00_01/serial_00000000_deca_fade_deca_deafdecacafe".to_string(),
            "/dev_AA_BB_CC_DD_EE_FF/serial_other".to_string(),
        ];
        tx.send(fifo::Rec { event: 3, channel: 13, offset: 0, layer_specific: 13, data: vec![0xff, 0x5a] }).unwrap();
        tx.send(fifo::Rec { event: 5, channel: 13, offset: 0, layer_specific: 13, data: vec![] }).unwrap();

        super::drain_stale_rx(&mut rx, &chan_tx, &mut known_ports, "/dev_02_00_00_00_00_01/");
        assert!(rx.try_recv().is_err());
        assert_eq!(*chan_rx.borrow(), None);
        assert_eq!(known_ports, vec!["/dev_AA_BB_CC_DD_EE_FF/serial_other".to_string()]);
    }

    #[test]
    fn switch_http_parser_and_mac_matching() {
        assert_eq!(
            super::parse_switch_addr("GET /switch?addr=AA%3ABB%3ACC%3ADD%3AEE%3AFF HTTP/1.1\r\nHost: 127.0.0.1\r\n"),
            Some("AA:BB:CC:DD:EE:FF".to_string())
        );
        assert_eq!(
            super::parse_switch_addr("GET /switch?addr=aa%3abb%3acc%3add%3aee%3aff HTTP/1.1\r\n"),
            Some("aa:bb:cc:dd:ee:ff".to_string())
        );
        assert_eq!(super::parse_switch_addr("GET /other?addr=AA:BB:CC:DD:EE:FF HTTP/1.1\r\n"), None);
        assert_eq!(super::parse_switch_addr("GET /switch?addr=bad! HTTP/1.1\r\n"), None);
        assert!(super::mac_eq("AA:BB:CC:DD:EE:FF", "aabbccddeeff"));
        assert!(super::mac_eq("aa-bb-cc-dd-ee-ff", "AA:BB:CC:DD:EE:FF"));
        assert!(!super::mac_eq("02:00:00:00:00:7F", "02:00:00:00:00:80"));
    }

    #[tokio::test]
    async fn receiver_ready_requires_pk_with_the_shim_and_a_listening_port() {
        let pk_file = std::env::temp_dir().join(format!("iap2bt-pk-test-{}", std::process::id()));
        let pk = pk_file.to_str().unwrap();
        let _ = std::fs::remove_file(&pk_file);
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let port = listener.local_addr().unwrap().port() as u32;

        // listening, shim expected but no cpaac.pk yet -> not ready; without the shim the port is enough
        assert!(!super::receiver_ready(&[port], pk, true).await);
        assert!(super::receiver_ready(&[port], pk, false).await);

        std::fs::write(&pk_file, "pk=f6ac9e3cfd1484100123456789abcdef0123456789abcdef0123456789abcdef\n").unwrap();
        assert!(super::receiver_ready(&[port], pk, true).await);

        // AppProjection gone (AppManager restarts it for the reverse camera) -> not ready, key or not
        drop(listener);
        assert!(!super::receiver_ready(&[port], pk, true).await);
        assert!(!super::receiver_ready(&[port], pk, false).await);
        let _ = std::fs::remove_file(&pk_file);
    }

    #[test]
    fn rx_gate_holds_back_then_gives_up_after_the_cap() {
        let t0 = Instant::now();
        let mut since = None;
        assert!(!super::rx_gate(&mut since, false, t0));
        assert!(!super::rx_gate(&mut since, false, t0 + Duration::from_secs(super::RX_GATE_MAX_SECS - 1)));
        assert!(super::rx_gate(&mut since, false, t0 + Duration::from_secs(super::RX_GATE_MAX_SECS)));
        // the cap starts over after it fired, and a ready receiver clears it
        assert!(!super::rx_gate(&mut since, false, t0 + Duration::from_secs(super::RX_GATE_MAX_SECS + 1)));
        assert!(super::rx_gate(&mut since, true, t0 + Duration::from_secs(super::RX_GATE_MAX_SECS + 2)));
        assert_eq!(since, None);
    }
}
