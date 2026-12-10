# Gen5W (S5W_L) UI styles, split-screen gating and hidden widgets/apps — Inster (AX) vs Ioniq 5 (NE)

Sources: Inster `AX_E … 260820` rootfs (`work/rootfs_260820`) and Ioniq 5 `NE_E … 260128` rootfs
(`firmwares/ioniq5_firmwares_output/extracted/rootfs`). Both run the **same S5W_L system image**. The
behaviour differences come from per-vehicle launch arguments, not from different code.
Static analysis only (objdump plus strings). Nothing here was run on a car.

## 1. The per-vehicle "DB": AppLauncher's embedded car-option table

`/app/bin/AppLauncher` contains a CSV-like table with 129 vehicle rows (Korean header "저장위치" = "storage location").
For each car it builds the command-line arguments passed to **every** HMI app.
Full dump: [`applauncher_vehicle_table_260820.csv`](applauncher_vehicle_table_260820.csv).

| Column | Arg | Ioniq 5 (NE) | Inster (AX) | Meaning / effect |
|---|---|---|---|---|
| Vehicle Code | `-pvv` | 0x26 | 0x55 | car id (also "Parent Vehicle Code") |
| ECO | `-et` | EV → 8 | EV → 8 | powertrain: 0 ICE, 8 EV, 16 PHEV, 24 HEV |
| Buyer | `-by` | HMC → 0 | HMC → 0 | 0 Hyundai, 1 Kia |
| **GUI Type** | **`-gui`** | **ECO 3.0 → 3** | **NEW GUI → 1** | **0 none/disabled, 1 NEW GUI (`qml_new2.0`), 2 GENESIS (`qml_genesis`), 3 ECO 3.0 (`qml_eco3.0`)** |
| SWRC custom | `-sc` | o → 1 | o → 1 | steering-wheel-remote custom (★) key |
| Variation code | `-vc` | A → 65 | A → 65 | ASCII of variant letter |
| Keyboard touch | `-kt` | 0 | 0 | |
| **Day/Night** | **`-dn`** | **Day/Night → 0** | **Night Only → 2** | Ioniq 5 gets the light/day theme; Inster is dark-only |
| N-Mode type | `-nm` | 0 | 0 | N performance UI |
| Phone-projection split screen | `-p2s2` | 1 | 1 | CarPlay/AA in split |
| Emblem | `-ke` | na | new | Kia emblem old/new (n/a for Hyundai) |
| N-Mode | `-pf` | 0 | 0 | |
| OTA support / region | `-os` / `-osr` | 1 / 1 (EUR) | 1 / 9 (EUR/AUS) | |
| **UNECE** | **`-un`** | **0** | **1** | R155/R156 cybersecurity build. Inster is UNECE, Ioniq 5 (this row) is not |
| Radio key | `-er` | 0 | 1 | |
| ISR support | `-is` | 0 | 1 | "ISR" (probably Intelligent Speed Recognition; not checked) |

**GUI type across all 129 rows:** NEW GUI 124 · **ECO 3.0: only CV (EV6), NE (Ioniq 5), CE (Ioniq 6)** ·
GENESIS 2 (IK PE/PE2). All 12 other EVs, including **AX (Inster)**, SG2 EV, SK3 EV, OS EV (Kona), DE EV and AE PE EV,
are NEW GUI. So in practice ECO 3.0 means "the E-GMP UI".

### Override hooks inside AppLauncher (`ApplicationLoader`)
| Hook | Effect | Notes |
|---|---|---|
| `/app/bin/CarOption.csv` | `checkOptionFile` reads it in place of the embedded table. If the car type isn't in the file: "*file not contain this cartype, recovery default*" | Most likely a way to change `-gui` without patching a binary. `/app` is read-only on the car. **Untested** |
| `/app/bin/disable_gui` | forces `-gui:0` | can only disable, not choose ECO3 |
| `/app/bin/enable_gui` | goes back to the table value | |
| `/app/bin/enable_sc`, `disable_sc`, `/home/root/test_sc` | force `-sc` | |
| `/rw_data/applaunch-config.json` | replaces the app **launch-group** list (`makeAppGroupLaunchList`) | on the **writable** partition |
| `/tmp/no_unece` | **written** (not read) by AppLauncher when the chosen row has `-un:0` | its existence starts `supplicantmanager.service` (Wi-Fi client daemon) via `supplicantmanager.path`. So UNECE cars (Inster) never start the Wi-Fi daemon (§7) |

## 2. Style comparison (what `-gui` changes)

| | NEW GUI (`-gui:1`, Inster) | ECO 3.0 (`-gui:3`, Ioniq 5) |
|---|---|---|
| QML root | `/app/share/<App>/qml_new2.0` | `/app/share/<App>/qml_eco3.0` |
| Image set | `/system/new_gui/new2.0` | `/system/new_gui/eco3.0` |
| AppHomeScreen QML files | 588 (318 only in this style) | 365 (95 only in this style) |
| AppSetup QML files | 797 (22 only) | 791 (16 only) |
| EV menu | **`*_UX30UI20` ports of every ECO3 EV screen**: EnergyInfo/consumption, V2G discharging, Smart Regen, Trailer, Battery conditioning, Utility/Winter mode, Solar roof | originals |
| Energy-use split screen | **hidden** (AppSetup gate, §3) | offered |
| Climate screens | NEW variants | ECO3-only `AppClimate_3Zone`, `DATC_DUAL`, display-only variants, CO2 item, steering-wheel heat button |
| AppSetup extras only in ECO3 | — | `HUDARMatchAdjust` (AR HUD), `DigitalMirrorDistanceLine`, `IndiELSD`, `IndiMotorEV`, `Lights Custom2`, ActiveSound radio list |
| SystemPopup extras | — | `type_USM_Seat_Heat_Vent` |

So NEW GUI on an EV already contains all the EV screens, ported from ECO 3.0 (UX3.0/UI2.0). The Inster is missing very
little. The energy-use split screen is the clearest feature that is blocked only by the style.

## 3. Split-screen options and the rules that gate them (AppSetup)

AppSetup's per-item support check (fn @`0x5139c0` in the NE 260128 binary; jump table `0x9ee2d0`), item = `ENUM_DISPLAY_SS_*`.
Fields: `et` = `-et`, `gui` = `-gui`, `region` = E_CountryVariant (5 Europe, 7 Russia, 12 Australia),
`modem` = bool @0xe8, `navi` = bool @0x219 (**confirmed** in round 2: both come from the `-sv` system-variant bitfield, see §7), `nav2` = bool @0x3e0 (still unnamed).

| # | Option | Rule | Inster (et 8, gui 1, EU) | Ioniq 5 (et 8, gui 3, EU) |
|---|---|---|---|---|
| 0 | ECO (EV/PHEV/HEV page) | et∈{16,24} → yes. et==8: yes if gui≠3; if gui==3 and modem, only if navi (then relabelled "Charging station info") | ✅ "EV" | ✅ as Charging-station info |
| 1 | Map | navi && nav2 | ✅ (with nav) | ✅ |
| 2 | Media/Radio | always | ✅ | ✅ |
| 3 | Climate | **never** | ❌ | ❌ |
| 4 | Weather | (navi && nav2 && pcb_version check && region≠AU) ‖ modem | ✅ | ✅ |
| 5 | Connected car | **never** | ❌ | ❌ |
| 6 | N Mode | **never** (handled elsewhere) | ❌ | ❌ |
| 7 | Compass | navi && nav2 | ✅ | ✅ |
| 8 | Clock | always | ✅ | ✅ |
| 9 | Driver talk | vehicle flag (fn 0x374440) | likely ❌ | likely ❌ |
| 10 | Calendar | modem | ✅ if connected | ✅ |
| 11 | Sports (CCS) | modem && region≠AU | ✅ if connected | ✅ |
| 12 | Olympics | **never** | ❌ | ❌ |
| 13 | World Cup | **never** | ❌ | ❌ |
| 14 | Max output mode | custom-model flag (+0x108) | ❌ | ❌ (N / performance cars) |
| 15 | Charging station info | **never** as its own item (shown through slot 0 on ECO3) | ❌ | via slot 0 |
| **16** | **Energy consumption** | **gui==3 && modem && navi && region≠Russia** | **❌ gui=1** | ✅ |

## 4. Widget plugins: what ships vs what's reachable

AssistantWindow (the split-screen host) `awPluginName` IDs, and per-car ordering tables
(`stData_AW_SK3_EU`, `SK3_EV_EU`, `LX2`, `LX2_EV`). **ElectricityUsePlugin (41) is in every ordering table.** The
gate is only in AppSetup's menu, not in the host.

| Plugin dir (`/app/plugins`) | AW id | Shown on Inster? | Why / hidden by |
|---|---|---|---|
| ElectricityUseWidget | 41 | ❌ | §3 #16: needs ECO3 GUI |
| OlympicsWidget | — | ❌ | §3 #12 always false (seasonal; art + plugin shipped) |
| WorldCupWidget | — | ❌ | §3 #13 always false (seasonal) |
| CCSSportsWidget / CcsWeatherWidget | 35 / 33 | connected only | modem/region |
| CalendarWidget | 32 | connected only | modem |
| DriverTalkWidget | (LX2 tables) | ❌ | vehicle flag. Large 3-row cars (LX2 Palisade, …) |
| NModeAwWidget | 28 | ❌ | N cars only |
| PHEVWidget / PHEVVehicleWidget / PHEVVehicleOSDWidget | 39/40 | EV page | eco page / OSD, varies by eco type |
| ClimateWidget | 3 | ❌ in split list | §3 #3 |
| VRWidget, VoiceMemoWidget, CPCallWidget, CallWidget, AVOff, Media, Radio, BTAudio, Navi, Compass, Clock, Weather | various | context / always | normal |
| *DrvModePlugin* | 18 | — | id mapped, **no plugin dir shipped** |

## 5. Apps

| Category | Apps |
|---|---|
| In AppLauncher's registry but **not shipped** in this image (other markets/powertrains) | AppClimate, AppFCEV (hydrogen), AppPHEV, AppRSPA (remote smart parking), AppCarLife (Baidu), AppMirrorLink, AppMobileTV (DMB), AppXMAudio/XMData (SiriusXM), AppHDData, AppRadio, AppGPS, AppTestAgent, tmsbgapp |
| **Shipped but not in the normal launch registry** (hidden / started on demand) | **AppEngineerMode** (engineering/dealer menu; also launched from `/tmp/app/bin/AppEngineerMode`, see root-exec-sinks), **AppMPAutoTest** + `mpautotest.sh` (factory auto-test), `AppTestAgent.sh`, **AppLogExtractor**, AppAutoKey, AppSDS, MediaBrowser, MOFManager, NaviUpdateApp, TmsRemoteApp, AppUpgrade |

## 6. Ways to unhide on the Inster (none tested)

1. **`CarOption.csv`**: put a copy of the table with the AX row set to `-gui:3` in `/app/bin` (needs root and `/app` rw).
   This changes the **whole** HMI to the ECO3 theme, possibly with mismatched assets for the Inster.
2. **Patch AppSetup case 16**: drop the `gui==3` test. This only exposes the menu item. The widget then renders under new2.0
   (that theme has 12 of the 24 widget images, so some art may be missing).
3. **Persisted list**: AssistantWindow doesn't gate id 41. It loads whatever is in the persisted
   `APP_SETTING_ADVANCED_SPLIT_SCREEN` list, so writing 41 into that setting could load the widget with no binary change.
   AppSetup's `correctListModelSS` may "correct" it back.
4. Whatever the route, the widget is only useful if the Inster's CAN bus sends `DATC_ClmtPwrCnsmptn_W`, `LDC_PwrMonVal`,
   MCU motor power and BMS heater power. Not yet verified. Test in the VM, then on the car's CAN bus.

## Not yet done
- Home-screen (not split-screen) widget gating: AppHomeScreen `creatListWidgetSettingAdv` → `[VARIANT CHECKING] Skip adding item`
  (fn 0x7036b0, item ids 0x20e–0x21b, 0x3f1). Not yet decoded.
- Naming the bool fields @0xe8/@0x219/@0x3e0 for certain (Qt meta property table).

---

## 7. Round 2: override files, the stored list, field names, live-VM evidence

### 7.1 `CarOption.csv`: confirmed as a full table replacement
`ApplicationLoader` ctor (AppLauncher @0x37fd7): it loads the built-in default launch-group JSON and the built-in
car table, then calls `checkOptionFile` (@0x37b20). If `/app/bin/CarOption.csv` exists, `checkOptionFile` uses
**`readAll()` + `fromUtf8` to replace the whole table text**. The parser (@0x37780) splits on `END`, then on `,`. It finds
the `Vehicle Code` column, formats the micom-reported `-vv` as `0x%02x`, compares case-insensitively, and copies the `-x:`
cells of the matching row. If no row matches, it logs "*file not contain this cartype, recovery default*".
- Ready-made file: [`CarOption_AX_eco3.csv`](CarOption_AX_eco3.csv). It is a byte-exact copy of the built-in table
  ([`CarOption.csv.embedded-original`](CarOption.csv.embedded-original)) with only the AX row changed: `NEW GUI`→`ECO 3.0`,
  `-gui:1`→`-gui:3`. `-dn:2` (night-only) was left alone; change it to `-dn:0` for the light theme.
- Needs root, `/app` remounted rw, and an AppLauncher restart (= HMI restart). **Untested on hardware.**

### 7.2 The row is chosen by the vehicle code the micom reports, as seen in the live VM
The live VM runs **Inster firmware (260128)**, but its micom simulator reports vehicle code 38 = **0x26 (Ioniq 5)**.
`/proc/<pid>/cmdline` for AppSetup/AppHomeScreen/ApplicationManager shows
`-vv:38 … -gui:3 … -dn:0 … -pvv:0x26 -un:0`. So the Inster image is running the Ioniq 5 row. Screenshot:
[`vm_inster_fw_on_NE_row_eco3.png`](vm_inster_fw_on_NE_row_eco3.png) shows the ECO 3.0 light theme and the E-GMP car render
(the "Switching to user mode…" modal is the known micom-sim limitation). This shows the Inster build renders ECO 3.0
without trouble. Only the table row decides.

### 7.3 `-sv` system-variant bitfield (AppSetup `loadSetting` @0x2d75db)
| bit | meaning | AppSetup field |
|---|---|---|
| 0 | **SUPPORT NAVI** | model +0x219 (`navi` in §3) |
| 1 | **SUPPORT MODEM** | model +0xe8 (`modem` in §3) |
| 8 | **RHD** (right-hand drive) | |

In the VM, `-sv:1298` = 0x512 means navi=0, modem=1, RHD=1. That's why, even under ECO 3.0, the VM's Settings dropped Energy,
Map and Compass from the split-screen list.

### 7.4 The stored split-screen list (GENIVI persistence, key `APP_SETTING_ADVANCED_SPLIT_SCREEN`)
Stored in `/Data/mnt-wt/shared/public/wt.itz` (factory default in `/Data/mnt-c/shared/public/default-data.itz`).
Format, confirmed from both AppSetup `initListModelSSFromDB` and AW `aw_loadWidgetListOrder`:
**the value's position = split-screen item (enum 0–16); hex value & 0x3f = display order; bit 0x40 = unchecked.**
(This corrects §6.3: what gets stored is split-screen item 16, not plugin id 41, and bit 0x40 means *off*.)

| item | 0 ECO | 1 Map | 2 Media | 3 Clim | 4 Wthr | 5 CC | 6 N | 7 Comp | 8 Clock | 9 DTalk | 10 Cal | 11 Sport | 12 Oly | 13 WC | 14 MaxOut | 15 Chg | **16 Energy** |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| factory default | 0 | 5 | 6 | off | 8 | off | off | 0e | 0f | 10 | 0d | 0c | 0a | 0b | 4 | off | **2 (on)** |
| live VM after correction | off | off | 6 | off | 8 | off | off | off | 0f | off | 0d | 0c | off | off | off | off | **off (0x42)** |

AW maps item 16 → widget type 23 → plugin id 41 (`ElectricityUsePlugin`) and **does not check GUI type**. It shows any
item without 0x40. AppSetup removes unsupported items in `correctListModelSS` (and during profile apply,
`onRequestApplyProfileInfo`) by setting 0x40 on them. So writing `…​.2.` at position 16 would make AW load the widget until AppSetup
next corrects the list. That makes it useful for a one-off test, not as a permanent fix. The permanent options are 7.1 or patching AppSetup case 16.

### 7.5 `applaunch-config.json` (`/rw_data`, writable)
Same format as the built-in default:
`{"0":[{"appName":"ApplicationManager"},{"appName":"UserProfileManager"}],"1":[AppCamera,AppStandbyClock],"2":[AppOSDManager,AppHomeScreen,AppDMClient],"3":[AppNavi,AppGPS,AppProjection,NotificationManager],"4":[AppMediaPlayer,AppRadio,AppMobileTV,AppEURadio,AppXMAudio,BluetoothHMI,AppMirrorLink,AppCarLife],"5":[tmsbgapp,TmsFgApp,AppAssistantWindow,AppVH,TmsGuiApp],"6":[AppXMData,AppHDData,AppSetup,AppFCEV,AppRSPA,AppPHEV],"7":[AppTestAgent,LocationManager,TmsVcrmApp]}`.
Names resolve against AppLauncher's fixed `/app/bin/<App>` registry. AppLauncher also checks signatures on what it launches (`.sign` section, `CheckSign`).
So the file can only reorder or drop known apps, not add arbitrary binaries.

### 7.6 Home-screen menu icons (AppHomeScreen variant check @0x7036b0)
Item IDs recovered from the static item tables: 401 USB music, 402 USB video, 407 BT audio, 412 CarPlay, 413 Android Auto,
501 Navigation, 502 Sound, 503 Display, 504 Phone connection, 507 Data network, 513 Settings button, 518 General, 519 VR,
529 User profile, 1006 Theme/Layout, 1007 EV. The gated IDs are 522 (Weather?), 526 (N Mode?), 528, 534 (Driver talk?), 536–539 and 1009.
They're checked against model flags +0x2ab/+0x2ba/+0x2c4 (N-mode / variant bytes), +0x1b1 and +0x40c (2 or 3 → skip). Only partly named,
and they are Settings-menu icons, not widgets. The VM's runtime DBs (`/app/data/AppHomeScreen/{Variant,SetupDB,CustomLayoutDB}`) are keyed by
(vehicleVariant 38, region 5, ecoType 1), so the HMI rebuilds its home layout per vehicle code.

### 7.7 UNECE side effect
Inster (`-un:1`) → `/tmp/no_unece` is never created → `supplicantmanager` (Wi-Fi client / "ACC Mode" daemon) is never started.
Non-UNECE rows (Ioniq 5 `-un:0`) get it. On a rooted Inster, `touch /tmp/no_unece` would start it (root service, `Restart=always`).

## 8. Demonstrated in a VM
Inster UI (AX row, NEW GUI) running the 260128 firmware, with the **Electricity use** split screen enabled through an
`ld.so.preload` shim that patches AppSetup's support gate in memory. No signed binary was changed. Full write-up,
file mods and screenshots: [`VM-INSTER-ELECTRICITY-USE.md`](VM-INSTER-ELECTRICITY-USE.md).
