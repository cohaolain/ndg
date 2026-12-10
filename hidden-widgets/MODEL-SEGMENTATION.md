# Gen5W (S5W_L 260128/260820) model segmentation: EVs

Sources: AppLauncher's per-car table (`applauncher_vehicle_table_260820.csv`), AppEngineerMode's per-car variant lists
(`/app/share/AppEngineerMode/qml/Variant/AppEngineerMode_Variant_Vehicle_*.qml`, 143 files; each lists the car's
factory sub-variants), and the AppSetup split-screen gates (README §3). Everything below runs on the same system image;
the car is identified by the micom-reported vehicle code.

## 1. Launch-argument segmentation (what every HMI app is told about the car)

| Car (code) | Platform era | GUI `-gui` | Day theme `-dn` | Buyer | OTA `-os`/`-osr` | UNECE `-un` | ISR `-is` | Radio key `-er` | Touch kbd `-kt` | SWRC ★ `-sc` |
|---|---|---|---|---|---|---|---|---|---|---|
| **Inster** AX (0x55) | K1, 2024 | **NEW GUI** | **night only** | HMC | yes / EUR+AUS | **yes** | **yes** | yes | no | yes |
| **Ioniq 5** NE (0x26) | E-GMP, 2021 | **ECO 3.0** | **day+night** | HMC | yes / EUR | no | no | no | no | yes |
| **Ioniq 6** CE (0x37) | E-GMP, 2022 | **ECO 3.0** | **day+night** | HMC | yes / EUR+AUS | **yes** | **yes** | no | no | yes |
| **EV6** CV (0x1D) | E-GMP, 2021 | **ECO 3.0** | **day+night** | KMC | yes / EUR | no | no | yes | yes | yes |
| Kona EV OS (0x0D) | 1st-gen Kona | NEW GUI | night only | HMC | **no** | no | no | yes | no | no |
| Kona EV PE OS (0x24) | Kona facelift | NEW GUI | night only | HMC | **no** | no | no | yes | no | yes |
| Ioniq Electric AE PE (0x09) | Ioniq FL | NEW GUI | night only | HMC | **no** | no | no | yes | yes | no |
| Niro EV SG2 (0x1C) | Niro 2nd gen | NEW GUI | night only | KMC | yes / EUR+AUS | no | no | yes | yes | yes |
| Niro EV SG2 25MY (0x56) | Niro 25MY | NEW GUI | night only | KMC | yes / EUR+AUS | **yes** | **yes** | yes | yes | yes |
| Soul EV SK3 23MY (0x40) | Soul FL | NEW GUI | night only | KMC | yes / EUR | no | no | yes | no | yes |
| e-Niro DE 22MY (0x30) | Niro 1st gen | NEW GUI | night only | KMC | yes / EUR | no | no | yes | no | no |

Takeaways:
- **ECO 3.0 + day theme = exactly the three E-GMP cars.** Every other EV, including brand-new ones (Inster, Niro 25MY), is NEW GUI and night-only.
- **UNECE + ISR (EU 2024 GSR2/R155-era rules) = the newest homologations only:** Inster, Ioniq 6, Niro 25MY.
  UNECE also stops `supplicantmanager` (the Wi-Fi daemon) from starting (README §7.7).
- **OTA off** on the older Kona EV and Ioniq Electric rows.

## 2. Factory sub-variant options per car (AppEngineerMode variant lists, EU entries)

Tokens: `IN`/`EX` = internal amp vs external premium amp · `DAB` · `TMU` = telematics modem (Bluelink) · `RVM` rear
camera vs `SVM` surround view (`_B`/`_C`/`_LVDS` = camera interface) · `AV` = AV-only (no navigation) · `RHD` · `RDS`.

| Car | # variants (all regions) | Premium amp (EX) | Surround view (SVM) | AV-only (no nav) | RHD variant |
|---|---|---|---|---|---|
| **Inster** | 16 | ✗ (IN only) | ✓ | ✗ | ✗ (EU list) |
| **Ioniq 5** | 32 | ✓ | ✓ | ✓ | ✗ (EU list) |
| **Ioniq 6** | 25 | ✓ | ✓ | ✓ | ✗ |
| **EV6** | 40 | ✓ | ✓ | ✓ | ✓ |
| Kona EV / PE | 5 / 7 | ✓ only | ✗ | ✗ | ✗ |
| Ioniq Electric | 4 | ✓ | ✗ | ✗ | ✗ |
| Niro EV / 25MY | 18 / 22 | ✓ | ✗ (RVM only) | ✗ | ✗ |
| Soul EV 23MY | 4 | ✓ | ✗ | ✗ | ✗ |

(The meaning of `IN`/`EX` is inferred from LG naming, not confirmed.) The Inster is the only EV here with no premium-amp variant.

## 3. Features gated by GUI type or vehicle flags (found so far)

| Feature | Gate | Inster | Ioniq 5/6, EV6 | Others |
|---|---|---|---|---|
| **Energy consumption / Electricity use split screen** | AppSetup: `gui==3 && navi && modem && region≠RU` | hidden (unlockable, see VM-INSTER-ELECTRICITY-USE.md) | ✓ | hidden |
| Light **day theme** | `-dn` | ✗ | ✓ | ✗ |
| ECO 3.0 look (flat icons, scroll split screen, cyan accents) | `-gui:3` | ✗ (works if forced) | ✓ | ✗ |
| Max output mode split screen | custom-model flag | ✗ | ✗ | N / performance cars |
| Driver/Passenger talk split screen and home icon | vehicle flag | ✗ | ✗ | 3-row cars (LX2 Palisade, …) |
| Climate split screen, Connected car, Olympics, World Cup | always off in this build | ✗ | ✗ | ✗ |
| ECO3-only QML screens: AR-HUD match adjust, digital mirror lines, ELSD, 3-zone climate, steering-wheel heat button | only in `qml_eco3.0` | ✗ | ✓ (if hardware fitted) | ✗ |
| EV screens (energy info, V2G/V2L discharge, smart regen, battery conditioning, winter/utility mode) | NEW GUI has `_UX30UI20` ports | ✓ | ✓ | per vehicle |
| Wi-Fi daemon (`supplicantmanager`) | `-un:0` | ✗ (UNECE) | NE/EV6 ✓, Ioniq 6 ✗ | most ✓ |

## 4. Switching styles live (verified in VM)
No OS reboot needed: stop AppLauncher plus its child apps, change/remove `/app/bin/CarOption.csv`, then start
`/app/bin/AppLauncher 3` again with its original environment. GENESIS → NEW GUI took about 1.5 min; the kernel, weston,
D-Bus and the micom sim stayed up. (VM uptime unchanged.)
