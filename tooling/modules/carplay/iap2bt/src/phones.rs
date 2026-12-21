//! NDG: the paired-phone list behind the hub's CarPlay phone switcher, and the `iap2bt switch <MAC>` client.
//!
//! The bridge already polls vbtd's Device objects (paired phones) for Connected. With `phones_file` set it also keeps
//! two RAM files up to date: `<file>` (root, 0600) = "MAC\tname\tconnected" per phone, and `<file>.ui` (0644) =
//! "row\tname\tconnected" without addresses, which the hub page lists. A tap (carplay/switch.sh) maps the picked row back
//! to its address and calls `iap2bt switch <MAC>`, which sends it to the bridge's own 127.0.0.1 trigger (switch_port):
//! the bridge closes the current iAP2 session and opens iAP2 to that phone (main.rs, switch_rx). Nothing is logged.
use std::io::{Read, Write};

pub struct PhoneList {
    file: String,
    names: Vec<(String, String, String)>, // (object path, address, name)
    last: String,
}

/// one field of a list line: no tabs / line breaks / control characters, at most `max` characters
fn clean(s: &str, max: usize) -> String {
    s.chars().map(|c| if c.is_control() { ' ' } else { c }).collect::<String>().trim().chars().take(max).collect()
}

impl PhoneList {
    pub fn new(file: &str) -> Self {
        PhoneList { file: file.to_string(), names: Vec::new(), last: String::new() }
    }
    pub fn enabled(&self) -> bool {
        !self.file.is_empty()
    }
    /// true when the device objects differ from the ones the names were read for
    pub fn needs_names(&self, devs: &[crate::vbtd::Obj]) -> bool {
        devs.len() != self.names.len() || devs.iter().zip(&self.names).any(|(d, n)| d.path != n.0)
    }
    pub fn set_names(&mut self, named: Vec<(String, String, String)>) {
        self.names = named;
    }
    /// (path, connected) for each polled device; rewrites the files only when something changed
    pub fn update<'a>(&mut self, states: impl Iterator<Item = (&'a str, bool)>) {
        let conn: Vec<(&str, bool)> = states.collect();
        let (full, ui) = self.render(&conn);
        if full == self.last {
            return;
        }
        if write_atomic(&self.file, &full, 0o600).is_ok() && write_atomic(&format!("{}.ui", self.file), &ui, 0o644).is_ok() {
            self.last = full;
        }
    }
    fn render(&self, conn: &[(&str, bool)]) -> (String, String) {
        let (mut full, mut ui) = (String::new(), String::new());
        let mut row = 0;
        for (path, addr, name) in &self.names {
            let a = clean(addr, 17);
            if a.len() != 17 {
                continue;
            }
            row += 1;
            let on = conn.iter().any(|(p, c)| p == path && *c) as u8;
            let n = clean(name, 40);
            full.push_str(&format!("{a}\t{n}\t{on}\n"));
            ui.push_str(&format!("{row}\t{n}\t{on}\n"));
        }
        (full, ui)
    }
}

fn write_atomic(path: &str, body: &str, mode: u32) -> std::io::Result<()> {
    use std::os::unix::fs::PermissionsExt;
    let tmp = format!("{path}.new");
    std::fs::write(&tmp, body)?;
    std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(mode))?;
    if mode & 0o004 != 0 {
        smack_star(&tmp); // the hub page reads it from AppHomeScreen (another Smack label); best effort, no Smack = no-op
    }
    std::fs::rename(&tmp, path)
}

#[cfg(target_os = "linux")]
fn smack_star(path: &str) {
    if let Ok(c) = std::ffi::CString::new(path) {
        unsafe {
            let _ = libc::setxattr(c.as_ptr(), c"security.SMACK64".as_ptr(), b"*".as_ptr().cast(), 1, 0);
        }
    }
}
#[cfg(not(target_os = "linux"))]
fn smack_star(_: &str) {}

/// `iap2bt switch <MAC> [port]`: one GET to the running bridge's loopback trigger; returns its answer (OK / NO)
pub fn send_switch(addr: &str, port: u16) -> Result<String, String> {
    let ok = addr.len() == 17 && addr.bytes().enumerate().all(|(i, b)| if i % 3 == 2 { b == b':' } else { b.is_ascii_hexdigit() });
    if !ok {
        return Err("not a Bluetooth address".into());
    }
    let mut s = std::net::TcpStream::connect_timeout(&([127, 0, 0, 1], port).into(), std::time::Duration::from_secs(2))
        .map_err(|e| format!("bridge trigger 127.0.0.1:{port}: {e}"))?;
    let _ = s.set_read_timeout(Some(std::time::Duration::from_secs(3)));
    s.write_all(format!("GET /switch?addr={} HTTP/1.0\r\n\r\n", addr.replace(':', "%3A")).as_bytes()).map_err(|e| e.to_string())?;
    let mut r = String::new();
    let _ = s.read_to_string(&mut r);
    Ok(r.rsplit("\r\n\r\n").next().unwrap_or("").trim().to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn renders_rows_without_addresses_in_ui() {
        let mut l = PhoneList::new("/x");
        l.set_names(vec![
            ("/a".into(), "02:00:00:00:00:01".into(), "Phone\tOne\n".into()),
            ("/b".into(), "bad".into(), "skipped".into()),
            ("/c".into(), "AA:BB:CC:DD:EE:FF".into(), "Two".into()),
        ]);
        let (full, ui) = l.render(&[("/a", false), ("/c", true)]);
        assert_eq!(full, "02:00:00:00:00:01\tPhone One\t0\nAA:BB:CC:DD:EE:FF\tTwo\t1\n");
        assert_eq!(ui, "1\tPhone One\t0\n2\tTwo\t1\n");
        assert!(!ui.contains(':'));
    }
    #[test]
    fn switch_rejects_bad_address() {
        assert!(send_switch("00:11:22:33:44", 1).is_err());
        assert!(send_switch("00:11:22:33:44:5G", 1).is_err());
    }
}
