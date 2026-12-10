# Factory nav → chargers of 400 / 150 / 50 / 22 kW: what AppNavi sent and what the car did

**Source:** `<private recordings>`. `hu_can_tx.log` = the head unit's own
`SetCANMicomRecv` calls. This is the first session where the listen-only eavesdrop works (`session.log`: "eavesdrop policy loaded …
ReloadConfig"). The senders are resolved in `hu_can_tx.senders` (AppNavi = `:1.82`, pid 3196). `can_all.log` = every bus, receive-only.
Parser and state scripts: `tmp/precond_r3/{parse.py,state.py}`.

**Clocks:** `can_all` wall = hh:mm:ss (epoch in the header) + t. `hu_can_tx` wall = hh:mm:ss.s + uptime, from the session-start
line, which has 1-s resolution. The hu clock runs about **0.6 s late** against can_all: the AC drop below would otherwise come
before its own frame. Times below are hu-clock for frames and can-clock for the car.
The car was stationary (wheel speeds 0), Battery conditioning mode ON (0x55E d1&3 = 2 throughout), outside 12 °C.

## 1. Per charger (AppNavi frames, X; car response, C)

| # | Route to (the maintainer) | AppNavi 0x227 (hu time) | status / connector | 0x558 (km / min, cadence) | Car |
|---|---|---|---|---|---|
| – | (earlier guidance stops) | hh:mm:ss, hh:mm:ss, hh:mm:ss, hh:mm:ss, hh:mm:ss | **0/0** (cancel) each time | – | idle (0x4E2 d7 06) |
| 1 | **400 kW** | hh:mm:ss.s `FF 00 00 02 60 …` | **2 / 3 ultra** | `01 C0 78` = 14 km / 15 min, first +4.2 s after the 0x227, then every **5.0–5.3 s** (median 5.1) | **armed** hh:mm:ss.s (≈ 7.8 s after the frame with the 0.6 s offset; the night tests gave 7.6). Pump 0x4DE d0 ramps 0 → 145 in 3.6 s. **Heater** hh:mm:ss.s = arm + **60.16 s**: 0x4E2 0x59, 0x599 b2 = 1, 0x55E d4 b4 = 1, 2.7 kW (0x598 d3 = 27, 0x57E d6 = 27), pump 145 → 104 |
| 2 | **~150 kW** | hh:mm:ss.s `… 02 60 …` | **2 / 3 ultra** (≥ 150 kW is ultra, as §8d.1 predicts) | 13 km / 16 min, first +3.4 s, then 5 s | **no change**: kept heating (no re-arm, the 60 s timer did not restart). Pump back to 145 at hh:mm:ss (heater + 60 s, the same pattern as the night test) |
| 3 | **50 kW** | hh:mm:ss.s `… 02 40 …` | **2 / 2 DC** | 4 km / 8 min, first +1.6 s, then 5 s | **no change**: kept heating at 2.7 kW |
| 4 | **22 kW** | hh:mm:ss.s `… 02 20 …` | **2 / 1 AC**: status 2 with connector AC, **not** a cancel | 13 km / 21 min, every 5 s | **stops at once**: hh:mm:ss.s can-clock (≈ 0.05 s after the frame) 0x4E2 0x59 → 0x19 → 0x06, heater 0 W, 0x599 b2 0, 0x55E d4 0. Pump 104 → 0 after 10 s (hh:mm:ss.s). The car's response is identical to a cancel |
| – | guidance cancelled | hh:mm:ss.s 0x558 `FF FF F8` (invalid), **then** hh:mm:ss.s 0x227 **0/0** | 0/0 | – | already idle. 0x4E2 d7 06 → **04** at hh:mm:ss, 05 at hh:mm:ss, 04, **1F** at hh:mm:ss (end of log, power-down?): new values, meaning **U** |

Heating lasted 3 min 18 s. Coolant 13 → 24 °C (0x598 d6 / 0x4DE d1), hottest module 13 → 15 °C (0x5D6 d5). Every route change
sends exactly **ONE new 0x227 with no cancel in between**, preceded 3–9 s earlier by an AppNavi **0x1E8** pair
(`00 00 FF FF FF FF 00 00` then `FF FF FF FF FF FF 00 00`; a route-change cluster message, U). During the route change the
0x558 cadence pauses for 10–15 s. While parked the km/min stay constant (the nav does not count down when the car is not moving).

## 2. Answers
- **Connector rule confirmed (X):** 400 kW → 3, ~150 kW → 3, 50 kW → 2, 22 kW → 1. This matches `ConvertChargerLevelInfo`
  (≥ 150 ultra, 50–149 DC, < 50 AC).
- **Does the car reject AC (connector 1)? Yes (C).** Status 2 + connector 1 makes the BMS drop out of an active run within about
  0.1 s, exactly as for a cancel. Whether connector 1 is also refused from idle is not yet observed. It almost certainly is
  (the setting text says "shortening **DC** charging time"). The navigation still sends status 2 for AC chargers; it is the car
  that ignores them.
- **Connector 2 and 3 are treated alike by the car** (C: a 3 → 3 → 2 change kept heating with no interruption). For our
  page and the relay: **never send 1**; 2 and 3 are equivalent.
- **A route change with a new 0x227 does NOT restart the arm/heat timers** while the station stays DC/ultra. That is the same
  behaviour as our live UPDATE: no cancel, one new 0x227. This answers part of the "lock-out" question: with no cancel there is
  nothing to re-arm.
- **Vendor cancel order:** AppNavi sends 0x558 invalid **first**, then 0x227 0/0 0.16 s later. CANService sends the 0x227 first.
  This is harmless (the car is off within 0.1 s either way), but see spec item 5.

## 3. Charge-settings toggles: not in this capture
- `hu_can_tx.log` has **no AppSetup sender at all**, no 0x0E8 (AppHomeScreen PHEV charge settings) and no 0x227 setting pulse
  (`FF FF FF F7/EF FF 03 FF FF`). The capture ends at hh:mm:ss with a call from `:1.20` cut off mid-record (stick pulled; the
  sender was never resolved).
- On the bus nothing changed either: 0x55E targets (AC `((B3&0x3F)<<2)+(B4>>6)` = 180 → **90 %**, DC B5 = 200 → **100 %**) and
  the mode (d1&3 = 2) are constant for the whole session. The 0x56D remaining-charge-time changes at hh:mm:ss–06 and hh:mm:ss
  look like BMS re-estimates, not settings. **So the toggles were made after the stick was pulled.**
- **A gap to close (builds, payload.sh):** micommanager also exports `SetCANFixedMicomRecv`, `SetBCANMicomRecv` and
  `SetCCANMicomRecv` (AppSetup and AppHomeScreen string tables; AppSetup has `mmusSetCANFixedMicomRecvGenernal/3DH`). The
  eavesdrop policy and the match rules cover only `SetCANMicomRecv` / `SetCANTPMicomRecv`. If AppSetup's EV settings use the
  Fixed variant, they would be invisible even when captured in time. Proposal: extend the same root-only rule set (send + receive
  `eavesdrop="true"`) and the `dbus-monitor` match to those three members. This is still listen-only.
- **Does the "Charge settings · dry-run" tab show the right thing?** Partly:
  - AC/DC limit, current and winter mode are the **AppHomeScreen 0x0E8** (`PHEVHandle::HU_*`) builders. The Inster's charge-limit
    UI may live in AppSetup (`qml_new2.0/EVSetting/*`) instead. Not verified.
  - **Missing:** the Inster's **"Battery conditioning mode"**. That is AppSetup's **0x227 signal 1**: d3 = (v<<3)|0xE7, ON
    `FF FF FF F7 FF 03 FF FF`, OFF `… EF …`, then 120 ms later the default `FF FF FF FF FF 03 FF FF` (§1.1).
  - "Winter mode" (0x0E8 d2) is the older/other-car feature; on this firmware both QML screens exist (`Q_AppSettingEV_Wintermode`,
    `…BatteryConditionMode`), and which one the car shows depends on availability flags.
  - Recommendation for the NdgCanTx owner: add a dry-run row "Battery conditioning (AppSetup 0x227 sig 1)" next to Winter mode.
    Mark the 0x0E8 rows "AppHomeScreen builder; Inster sender unverified" until a capture shows the car's own frames. CANService
    keeps refusing the 0x227 setting layout.

## 4. Maps → preconditioning relay: "Testvale Plaza, Testvale" not recognised
CANTX log hh:mm:ss: `precond-relay: hold - … destination known 'Testvale Plaza, Testvale' (not a charger)`. `pc_is_charger`
only matches brand/keyword substrings. Testvale Plaza is a motorway service area with fast chargers, but its name has no keyword.

**What AA gives us (X, `aa_nav_parse.h`):**
- 0x8004/0x8005: step and turn data.
- AAP 1.6 0x8006: destination list, each item `{1 address}` (a **text label only**).
- 0x8007: per destination metres / ETA / seconds.
- **No latitude/longitude** in any field we parse. The discovery dump (`AA_NAV_DUMP`) is the only way to see unknown fields, but
  `RESULT_86…/aa_nav.log` was **empty** in this session and no 0x8006/0x8007 dump exists in any session so far. So "coordinates
  from AA" is unproven and probably absent (the public NavigationState proto carries only an address string). With several
  destinations (Maps adds charging stops as waypoints), `ndest` > 1 and `dests` lists them all in order.

> **SUPERSEDED (the maintainer rejected keyword/whitelist detection):** item 2 below (user substring list, offline site list,
> keywords) is NOT implemented. Shipped rule for `AA_PRECOND=1`: the phone's own charging-station field (AA destination field 2,
> `features/aa-cluster-tbt/AA-CHARGER-SIGNALS.md`), or a destination the user marked with "This destination is a charger"
> (whole-name match). See `features/aa-cluster-tbt/README.md`.

**Spec for nav-cluster (`ndg_cantx.c` `pc_is_charger` / `pc_relay_step`):**
1. **Check every destination item, not only the last.** For `AA_PRECOND=1`, walk `dests` (" | "-separated, in route order) and
   take the **first item that is a charger**. Its distance/time come from the matching `wps` entry (`m/eta/s`). Use the first
   item's `next_m` when it is item 1. Send 0x558 to that stop, as AppNavi does for a charging waypoint (§8d.1, item 4). On
   arrival (the item disappears from the list) re-evaluate. This is the vendor rule "first not-yet-passed station waypoint wins".
2. **Better recognition, in order; the first hit wins; log which rule matched:**
   - (a) **User list** (most reliable): `<stick>/ndg-chargers.conf`, one entry per line, case-insensitive substring match
     against the address text, e.g. `Testvale Plaza`. Read once per route event, at most 200 lines of 80 bytes, from USB (allowed:
     USB I/O only). Plus a page action **"This destination is a charger"** (NdgAA): it appends the current `dest_name` to an
     in-RAM list `/tmp/.ndg_chargers.ram`, optionally copied to the stick by the runner. Next time it matches immediately.
   - (b) **Offline charger-site list** `<stick>/chargers-ie-uk.txt`: built off-car from an Open Charge Map export (title, town,
     address line 1, max kW). Match by **normalised token containment**: lowercase, punctuation → space, drop the stop-words
     "the, and, ltd, services, station". Hit when ≥ 2 tokens of a site title, or title + town, are all present in the AA address
     (Testvale Plaza / Testvale → title "Testvale Plaza" + town "Testvale"). The list also carries **max kW**: < 50 kW → do NOT
     arm (the car rejects AC, §2); otherwise connector 3 if ≥ 150 kW, else 2. That makes `AA_PRECOND_CONN` per-site and avoids
     sending an AC destination. Size about 2–4 k lines for IE/UK, < 300 kB.
   - (c) **Keywords**: the current brand list plus site-type words common at Irish/UK motorway hubs: `plaza`, `services`,
     `service area`, `motorway services`, `topaz`, `maxol`, `circle k`, `applegreen` (some already present). Tolerate false
     positives: the cost is about 3 kW of battery heating for at most the run, cancelled when the destination changes.
   - (d) Unchanged: `AA_PRECOND=2` (any destination).
3. **No coordinates are needed** for (a)–(c). If a future dump shows lat/long in 0x8006, add (e): match against (b)'s
   coordinates within 150 m. The car's own GPS (LocationManager / AppNavi) does not help with the *destination's* position.
4. **Never send connector 1 from the relay.** If (b) says < 50 kW, log "AC-only charger: the car ignores AC (test),
   not armed".
5. Optional, vendor-exact: on cancel send **0x558 invalid first, then 0x227 0/0 about 160 ms later** (AppNavi order). This
   applies to `pc_cancel` and `pc_relay_cancel`.
6. Tests: add `dests` = `"Testvale Plaza, Testvale"` with a conf entry → GO with conn 3. Multi-dest `"IONITY Testvale | Home"` →
   0x558 uses item 1's metres. List entry `< 50 kW` → hold, no 0x227. The order of cancel frames.

## 5. Open
- The 0x4E2 d7 values 0x04 / 0x05 / 0x1F after the run (post-heat states? power-down?).
- AC (1) and none (0) **from idle** (not tested; expected: no arm).
- The settings toggles: repeat with the stick in, after the eavesdrop covers the Fixed/BCAN/CCAN members.
- AA discovery dumps of 0x8006/0x8007 (aa_nav.log was empty this session) to settle whether AA carries coordinates.
