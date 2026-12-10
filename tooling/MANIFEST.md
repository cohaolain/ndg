# sinon-payloads — manifest & deploy set

## Source layout (feature-grouped) → on-car layout (flat)
**: the authoritative file list is now `modules/MODULES.conf`** (which build ships what; `builds/README.md`).
This page is the older narrative inventory. Retired: `ndg_runner_menu.qml` + `ndg_power_panel.qml` (AppSetup menu).
Source is grouped by workstream under `modules/<feature>/`; `deploy-to-stick.sh` assembles the FLAT layout
the car needs (the menu's FolderListModel + `_common.sh` sourcing require a flat `payloads/`). Map:
```
dev/tooling/
  payload.sh                         -> USB:/payload.sh   (runs on plug: MENU first, then Wi-Fi+SSH, then ALL recon)
  modules/_common.sh                 -> USB:/payloads/_common.sh   (helper sourced by menu features; hidden from menu)
  modules/core/   ndg_runner.sh, ndg_runner_menu.qml     -> USB:/ (root)
                          core/revert-all.sh                       -> USB:/payloads/   (menu entry)
  modules/power-widget/   ndg_power_panel.qml                    -> USB:/ (root; menu "Live power panel")
                          power-widget/widget.sh                  -> USB:/payloads/   (menu entry)
                          power-widget/roll_our_own_aw_panel.qml              -> USB:/payloads/   (used by 65)
  modules/android-auto/    attic/75-aa-wireless.sh (superseded)               -> USB:/payloads/   (menu entry)
                          60-projection-readiness.sh             -> NOT deployed (same as payload.sh 7d)
  modules/ev-model/       ev-model/arm.sh                      -> USB:/payloads/   (menu entry); .c/build NOT deployed
  modules/recon/          10,20,30,40,50,80,90,95                -> NOT deployed (each is a payload.sh section; SSH re-run copies)
  modules/attic/          70-projection-dryrun, aa_wireless.sh   -> NOT deployed (superseded ConnMan method)
  bin/{dropbear,dropbearkey,tcpdump,ev_aa_model.so}             -> USB:/bin/
```
**Menu = `payloads/[0-9]*.sh`.** Each shows the `# MENU-TITLE:` / `# MENU-DESC:` lines from its header.
Tap channel: the menu *reads* `/tmp/.ndg_tap/<script>` (our strictatime tmpfs); the runner sees the atime move.

Each workstream's docs: `dev/features/<name>/README.md`. All RAM-only / reboot-reversible.

---


Everything here is **RAM-only / reboot-reversible** on the car (no writes to /app /rw_data /etc /log_data
/Data; only tmpfs, /proc-mem patches, bind-mount overlays over RO /app, and output to the USB).

## Top-level (deploy to USB root)
| File | What | Status |
|---|---|---|
| `payload.sh` | Runs on plug. Section 0 = menu bootstrap (re-entrant, own unplug watchdog); then Wi-Fi+SSH; then all read-only recon. Single-instance for the recon part. | working |
| `ndg_runner.sh` | Root daemon: passive SoC/range → `/tmp/.ndg_ui.json` + on-tap runner (watches `/tmp/.ndg_tap/*` atime). Logs to `logs/*/runner.log`. | VM-validated |
| `ndg_runner_menu.qml` | Menu (Q_BoderMain over FG/523). Power-panel row + one row per `payloads/[0-9]*.sh` with MENU-TITLE/DESC. | VM-validated |
| `ndg_power_panel.qml` | Live panel over the e-manual slot (487). kW source still missing. | VM-validated |

## payloads/ (= the on-screen menu)
| File | Menu title | Changes | Needs |
|---|---|---|---|
| `power-widget/widget.sh` | Power graph in split-screen | bind over CompassWidget gui=1 screen | place Compass widget |
| `attic/75-aa-wireless.sh (superseded)` | Wireless Android Auto test | wlan0 AP mode, ~2 min, self-reverts | parked + phone BT-paired |
| `ev-model/arm.sh` | AA: EV range in Google Maps | LD_PRELOAD shim via /tmp envfile; restarts AppProjection | AA connected |
| `core/revert-all.sh` | Revert features (keep menu) | undoes 65 + 85 | — |
| `_common.sh` | (hidden helper) | — | — |
| `power-widget/roll_our_own_aw_panel.qml` | (QML used by 65) | — | — |

## bin/ (deploy to USB bin/)
| File | What |
|---|---|
| `dropbear` / `dropbearkey` | Patched dropbear (checkpubkeyperms skipped). v2026.94 static-musl. |
| `tcpdump` | For the TCPDUMP section. |
| `ev_aa_model.so` | EV energy-model LD_PRELOAD shim (GLIBC ≤2.17, no main). Loaded by `85`. |
| `ev_aa_model_shim.c` / `build_ev_aa_model.sh` | shim source + docker build (not deployed). |

## Run flow on car
1. Plug in → payload runs: WiFi+SSH up (shell fix), recon, then MENU bootstrap (Settings›General → "NDG Payloads").
2. SSH: `ssh -i id_ed25519_ndg root@<car-ip>` (ESP) or `…0.251` (home AP).
3. Run a module: tap it in the hub, or over SSH `setsid sh .../modules/<module>/<action>.sh &`.
4. `75-aa` (parked+phone, BT-paired) seizes wlan0 → drops SSH; read `RESULT_*/log.txt` on USB.
5. Once AA connected (wired USB easiest): `ev-model/arm.sh` → EV range/charge in Maps.

Deploy with `deploy-to-stick.sh` (`BUILD=full|release`, `--to DIR` dry run); both zips: `builds/build.sh` (-> `builds/out/`).
See evidence/ for the RE write-ups (ssh-setup-and-findings, aa-*, roll-our-own-splitscreen-widget, …).
