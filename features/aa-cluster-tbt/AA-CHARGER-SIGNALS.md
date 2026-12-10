# Does Android Auto tell the head unit that a destination is a charger?

Research note, (aa-charger-research agent). Research and RE only. Nothing here was sent to the car or the VM.

## Answer

**Yes, at the AAP version we already run. No keyword list is needed.**

- In `0x8006` (NavigationState / "NavigationNotification"), each `destinations[]` entry has a
  **field 2, a charging-station sub-message**. Field 1 is the address string we already parse.
- Maps fills field 2 for a destination that is a charger, and for every **charging stop Maps added to the route**.
  The final, non-charger destination has no field 2.
- Contents (all varints):

  | field | name (AARE / Google AAOS proto) | unit | example from a real Ioniq 5 capture |
  |---|---|---|---|
  | `2.1` | `min_departure_energy_wh` | Wh: the charge Maps wants you to leave with | 33744, 77400 |
  | `2.2` | `max_rated_power_watts` | **W**: the charger's rated power, which gives the power class | 180000 (DC), 7000 (AC L2), 350000 |
  | `2.3` | `estimated_charging_time_seconds` | s; int64 **−1 = no charge planned** | −1, 1432, 600 |

- **What it takes:** the phone must see a head-unit version request of **≥ 1.6**. That is our one-byte patch
  (`AA_NAV_AAP16=1`), and it already works: the session got rich 0x8006/0x8007 and the phone answered 1.7.
  It almost certainly also needs the Vehicle Energy Model we already publish (sensor 23), because the values are EV-routing
  outputs (departure energy, charge time). Nothing else needs advertising: no new service, no new capability flag.
- **What we're missing:** our parser (`tooling/modules/aa-cluster-tbt/aa_nav_parse.h`, `nav_msg_state`) reads only field 1
  of each destination and skips field 2. This is a small parser change (spec below). The nav-cluster agent owns that file.

**Power class:** `2.2` is the charger's rated power in watts. For example, > 50 000 W means DC fast (the threshold the reference
project uses), and an AC charger reads 7000–22000. **Battery-at-arrival per stop** is *not* in 0x8006. It is only in **0x8008
VehicleEnergyForecast**, which the phone sends only to head units that request **≥ 5.1** (below).

## 1. Evidence: the field exists and Maps fills it

1. **Measured on a Gen5W car.** willemcvu/egmp-aa-ev-feat `docs/PRECONDITIONING.md` (commit 698cf3b) is on a 2022
   Ioniq 5 Gen5W (NEEV 260507). It requests AAP 1.6 (their Leafia hook changed 1.4 → 1.6) and publishes the same Google
   energy model we do. Test 1, parked, wired AA:

   | route | 0x8006 `destinations[]` | 0x8007 entries |
   |---|---|---|
   | DC fast charger | 1 dest, `.2 = {1: 33744, 2: 180000, 3: -1}` | 1 |
   | AC (Level 2) charger | 1 dest, `.2 = {1: 34999, 2: 7000, 3: -1}` | 1 |
   | long trip, Maps-planned stops | 3 dests: `{77400, 350000, 1432}`, `{61859, 240000, 600}`, then the destination with **no `.2`** | **1: the NEXT stop only** |
   | normal address | 1 dest, address only, **no `.2`** | 1 |

   They then shipped automatic battery preconditioning keyed purely on `.2.2 > 50 kW`, with **no name-matching fallback**, and
   verified it on the car (Off → Active → Off). Manually added charger stops were not tested.
2. **Field names, from an independent RE.** prototux/AARE (Gearhead 17.7 teardown, commit 04030d1),
   `aap/src/main/proto/aap_protobuf/service/navigationstatus/message/NavigationDestination.proto`:
   `NavigationDestination { 1 address; 2 ChargingStationDetails { 1 min_departure_energy_wh, 2 max_rated_power_watts,
   3 estimated_charging_time_seconds } }`. The layout matches Google's own Maps-automotive `ChargingStationInfo`
   (kangrio/CarService-AOSP `proto/energy_forecast.proto`, "Copyright 2020 Google").
3. **The field has existed since at least Android Auto 15.9.** mrmees/open-android-auto (commit 61eab61)
   `oaa/navigation/NavigationNotificationMessage.proto` maps the same field 2 in AA 15.9/16.1/16.2 (classes vph/vwz/vwl). Its
   guessed names `{connector_count, available_count, max_power_kw}` are **wrong**: the real values (180000, 7000, −1) only
   make sense as Wh / W / s. Don't copy that naming.
4. **The older public schema doesn't have it.** opencardev/aasdk `protobuf/aap_protobuf/.../NavigationDestination.proto`
   (commit 9bf6adf) has only `1 address`. That is why the earlier note in `README.md` ("one string, no charger
   field") was wrong.

There is **no** POI category / place-type enum anywhere in the projected nav messages: field 2 is present or absent, plus its
power. The AAOS cluster proto (`android.car.cluster.navigation.NavigationStateProto`, in kangrio `proto/navigation_state.proto`)
has title/address/LatLng/traffic per destination, but no charger flag either.

### What we already have on our car
- **<recording>** (all four 86 runs): only the old 0x8003/0x8004/0x8005 (295 × 0x8004, 293 × 0x8005). There was no 0x8006/0x8007,
  because the version patch was not deployed yet. **There's no charger evidence in these runs.**
- **<recording>** (`RESULT_86-…-<time>`): `aa_nav.log` is **0 bytes** (being investigated separately), so there are no
  DUMP lines. The surviving `aa_nav_record.json` shows:
  - `"aap":"1.7"` and `"fmt":2`;
  - `n=[29,0,0,767,767]`: 0x8006 and 0x8007 flowing, and **no** legacy 0x8004/0x8005 once ≥ 1.6 was requested;
  - `bad=17`: 17 messages were dropped as malformed (worth checking once the log is back);
  - **two destination strings in 0x8006 but one entry in 0x8007** (`ndest=1`, `wps` has one item).

  That is exactly the shape of a route with a stop (see the table above). Whether that first destination carried `.2` can't
  be told: the parser drops field 2, and the DUMP is lost. **The next 86 run with a working log answers it directly.**

### Side finding: a likely bug for multi-stop routes (nav-cluster agent)
0x8007 carries **only the next stop** (willemcvu Test 1, matching our ndest=1 versus two names). Our parser takes the *last*
0x8007 item as the final destination, so on a route with a stop `dest_m` / `eta` (sent in **0x1E7**) are the distance and ETA
to the **stop**, while the destination name (TP F4) is the **final** destination. Fix: pair 0x8007 entry *i* with 0x8006
destination *i*, which in practice means entry 0 = `destinations[0]`. Label the cluster with that destination, or show
"charging stop" when it has `.2`.

## 2. Parser spec (for the owner of `aa_nav_parse.h`; not changed here)

In `nav_msg_state`, inside the `f==2 && w==2` destination loop, add:
```
else if (f2==2 && w2==2) {            /* ChargingStationDetails */
   sub-fields: 1 varint min_departure_energy_wh
               2 varint max_rated_power_watts
               3 varint int64 estimated_charging_time_seconds (sx64; -1 = none)
   per destination: chg=1, kw = watts/1000, dep_wh, chg_s
}
```
Record, per destination in order: `is_charger`, `kw`, `dep_wh`, `chg_s`. Then add `chg` (e.g. `"-|180|-"`), plus
`next_is_charger` / `next_kw` for `destinations[0]`, to `/tmp/.ndg_aa_nav.json`, and add them to the NAV log line.

Then a "Maps → preconditioning" relay can trigger on **`destinations[0]` has `.2` and `kw > 50`**, with the km/min from 0x8007
entry 0. This is the exact rule the reference project verified. The keyword list can be deleted, or kept only as a logged
cross-check. Caveat: Maps can only flag stops it knows are chargers. A charger the user added as a free-text address may not
carry `.2`; that case is untested.

## 3. Energy-model feedback: 0x8008 VehicleEnergyForecast (requires a ≥ 5.1 request)

- **Message:** phone → HU on the navigation-status channel, id **0x8008**. The body is a proto2 wrapper `{1 bytes}` around a
  proto3 `VehicleEnergyForecast` (mrmees/open-android-auto `oaa/navigation/VehicleEnergyForecastMessage.proto`; AARE
  `NavigationRawVehicleEnergyForecast.proto`). Inner fields (same as Google's `maps.automotive.vehicle_energy`):
  - `1 energy_at_next_stop {1 distance_m, 2 arrival_battery_energy_wh, 4 time_to_arrival_s}` (deprecated)
  - `2 distance_to_empty`
  - `3 forecast_quality`
  - `4 next_charging_stop {1 min_departure_wh, 2 max_rated_power_w, 3 charging_time_s}` (deprecated)
  - **`5 repeated stop_details {1 expected_arrival_energy {…}, 2 charging_info {…}}`**: per stop, arrival energy plus charger
    info if you charge there
  - `6 data_authorizations`
- **This is the only place the phone reports battery at arrival per stop.** Divide by our published usable capacity to get
  SoC%, as openautolink does to show "Arrive 42%" on its cluster.
- **Gate:** Gearhead sends it only if the head unit *requested* **≥ 5.1** (`ija.java:1101-1117` in AA 17.3, per
  open-android-auto `analysis/reports/gal-version-gates-above-4.3.md`). Requesting 5.x also switches on:
  - 4.3: the UiConfig display policy;
  - 5.0: **ackless audio** and extended AV start indications;
  - 5.1: standalone audio MediaOptions `0x8014`.

  Our 2016-era 1.5 receiver library implements none of these. Raising the request to 5.1 would very likely break audio. Even
  then, `NavigationStatusMessageId_IsValid` in our library accepts only 0x8001–0x8005, so 0x8008 would need our own handler
  in the shim. **Not worth it:** 0x8006 `.2` already gives "is a charger + power + planned charge time".
- openautolink (mossyhub, `docs/experimental-gal6.md`) requests 5.1/6.0 on a modern stack and receives 0x8008
  in-vehicle. aa-proxy-rs `src/mitm.rs` also handles 0x8008.
- **No "precondition now" message exists in projected AA.** Ford's Mach-E / F-150 Lightning Android Auto preconditioning
  ("when a DC charger is picked or a route includes a charging stop") is **car-side logic fed by this nav data**, the same
  way willemcvu did it. Google's AAOS (built-in) equivalent is Maps publishing `VehicleEnergyForecast` to the car through a
  content provider (`content://google_maps_energy/forecast`). No standard VHAL "precondition" property was found.

## 4. Our 260128 binaries (libreceiver-lib "receiver-lib/1.5", projectionprotocol 0.6.9)
- **Navigation protobufs compiled in:** only `NavigationStatus`, `NavigationNextTurnEvent`, `NavigationNextTurnDistanceEvent`,
  `NavigationStatusStart/Stop`, `NavigationStatusService(+ImageOptions)` and `InstrumentClusterInput` (HU→phone cluster keys:
  UP/DOWN/LEFT/RIGHT/ENTER/BACK/CALL).
- `NavigationStatusMessageId_IsValid` (0x114aa0) accepts **0x8001..0x8005 only**. `NavigationStatusEnum_IsValid` (0x146770)
  accepts **0..2**: no REROUTING (3), which the phone sends only to ≥ 1.6 head units.
- **No** NavigationState/CurrentPosition/Destination/Lane/charging/energy/forecast strings. liblinux-head-unit's callbacks
  cover only status, next turn and distance.
- EV pieces it does know: `SensorSourceService.supported_ev_connector_types` (EvConnectorType 0..9 + OTHER), `FuelType`, and
  phone `BatteryStatusNotification` (the *phone's* battery). No sensor 23 / energy model: that is our shim.
- So **everything ≥ 1.6 is decoded only by our shim** (the routeMessage hook sees the raw 0x8006/0x8007 before the factory
  code ignores them), and the factory code gives us nothing to reuse.

## 5. AAP (GAL) protocol version changelog

The head unit sends a version request (major.minor). The phone (Gearhead 17.x) **always answers 1.7 for any request ≤ 1.7,
and 6.1 for anything higher**, but it gates features on the **raw requested** number. That is why our 1.6 request came back
as "1.7" (AARE `docs/research/gearhead-notes.md` §2.3; open-android-auto `docs/interactions/02-version-ssl-auth.md`). Public
sources are thin below 1.6: Google never published a changelog, so the early rows are inferred from schemas and head-unit
libraries.

| Requested version | What changes (navigation first) | When / evidence | Confidence |
|---|---|---|---|
| 1.0–1.1 | Base protocol (2015 launch): control, AV, input, sensors, BT, phone status, media status. Nav-status channel: 0x8001 START, 0x8002 STOP (HU→phone), 0x8003 NavigationStatus {ACTIVE/INACTIVE/UNAVAILABLE}, 0x8004 NextTurnEvent {road, turn_side, event, image PNG, turn_number, turn_angle}, 0x8005 NextTurnDistanceEvent {m, s, display_e3, unit}. aasdk/OpenAuto still hard-code a **1.1** request. | aasdk `ControlServiceChannel` 1.1; open-android-auto `docs/phone-side-debug.md` (1.1 request → 1.7 reply) | Medium: message set from schemas; exact per-minor additions unknown |
| 1.4 | Unknown phone-side gate (`hna.java:1347 >= 1.4`). Stock Gen5W US receiver (infobank, NEEV) requests 1.4. | open-android-auto 02-version doc; willemcvu PRECONDITIONING.md | Low |
| **1.5 (factory, ours)** | Our 260128 libreceiver-lib ("receiver-lib/1.5") sends `00 01 00 05`. It gets only the legacy 0x8003/4/5 and InstrumentClusterInput; NavigationStatus has no REROUTING. **Observed on our car (<recording>): only 0x8003/0x8004/0x8005.** | our binary (0xf2e73 `c6 40 05 05`); our logs | High |
| **1.6 (our patch)** | **Rich navigation:** 0x8006 NavigationState {steps (maneuver + roundabout exit number/angle, road, lanes {shape, highlighted}, cue), **destinations {address, charging-station details}**} and 0x8007 NavigationCurrentPosition {step distance + time, per-destination distance/ETA string/seconds, current road}. Legacy 0x8004/0x8005 are no longer sent (**our <recording> data: 0 of them**). REROUTING (3) is allowed in 0x8003. The version response gains a WireConfig/ping-config trailer, and the SDP request gains PhoneInfo (field 6, needed by wireless). | open-android-auto nav.md ("CarInfo PDK ≥ 1.6"), AARE gearhead-notes §2.3; MurzzZ and willemcvu run 1.6 on Gen5W | High |
| 1.7 | The phone's preferred *response* value. **No feature gate found at exactly 1.7.** Requesting 1.7 instead of 1.6 adds nothing known. | open-android-auto `iyk.java:24-26`; AARE | Medium-high |
| 4.3 | `AdditionalVideoConfig` resize actions + hidden UI elements (clock, battery, signal, native-UI affordance, **cluster turn card**); `UpdateUiConfigRequest` handling. | AA 17.3 `itt.java:277-299` | High (static) |
| 4.5 | KEYCODE_TEL launches the dialer directly. No new wire message. | `xbz.java:74-95` | High (static) |
| 5.0 | Ackless audio; audio start indication carries session type + media config; single video codec per display. | `ipq.java`, `ipe.java` | High (static) |
| **5.1** | **0x8008 VehicleEnergyForecast** (arrival energy per stop, distance to empty, charging info per stop); audio MediaOptions 0x8014. | `ija.java:1101-1117`, `ipe.java:541-551`; openautolink in-vehicle | High |
| 6.0 / 6.1 | Modern media-options/video path, conditional H.265, 2 s keyframes. 6.1 is the phone's maximum response, with no exact 6.1 gate. | 17.3 `iky/itq/its.java`; openautolink verified in-vehicle | High |
| 7.0 (newer phones) | **0x8009** on the nav channel: a wrapped `RouteInfo` blob (unmodelled). AARE says the phone sends it to head units at ≥ 7.0, but Gearhead 17.3/17.7 cap their response at 6.1, so this is forward-looking. Its contents (route geometry? stop list?) are unknown. | AARE `NavigationStatusMessageId.proto` comment | Low |

Version dates: the AA phone app versions analysed are 15.9 → 16.2 (early 2026, open-android-auto), 17.3 (analysis dated
) and 17.7 (AARE, Nov 2026). The charger field in 0x8006 is present in all of them. When each *head-unit* version
number first appeared is not public.

**What a version above 1.6 would add for us:** only per-stop arrival energy and distance-to-empty (0x8008, needs ≥ 5.1, with
the audio/AV side effects above), plus a possible future route-info blob (≥ 7.0). **The charger flag and power class come at
1.6**, which we already request.

## Sources
- opencardev/aasdk: https://github.com/opencardev/aasdk (`protobuf/aap_protobuf/service/navigationstatus/`), commit 9bf6adf
- mrmees/open-android-auto: https://github.com/mrmees/open-android-auto. See `oaa/navigation/NavigationNotificationMessage.proto`,
  `oaa/navigation/VehicleEnergyForecastMessage.proto`, `docs/channels/nav.md`, `docs/interactions/02-version-ssl-auth.md`,
  `analysis/reports/gal-version-gates-above-4.3.md`, `analysis/reports/proto-verification/navigation.md`
- prototux/AARE: https://github.com/prototux/AARE. See `docs/research/gearhead-notes.md` (§2.3, §4.5) and
  `aap/src/main/proto/aap_protobuf/service/navigationstatus/`
- willemcvu/egmp-aa-ev-feat: https://github.com/willemcvu/egmp-aa-ev-feat. See `docs/PRECONDITIONING.md` (on-car capture of
  `.2`, Gen5W Ioniq 5) and `docs/RESEARCH.md`
- mossyhub/openautolink: https://github.com/mossyhub/openautolink. See `docs/experimental-gal6.md` (0x8008 in-vehicle at 5.1+)
- aa-proxy/aa-proxy-rs: https://github.com/aa-proxy/aa-proxy-rs. See `src/mitm.rs` (0x8008 handling)
- kangrio/CarService-AOSP (Google Maps-automotive protos): https://github.com/kangrio/CarService-AOSP. See
  `proto/energy_forecast.proto`, `proto/navigation_state.proto`, `proto/ev_trip_settings.proto`
- Ford, Maps preconditioning over Android Auto:
  https://www.ford.com/support/how-tos/electric-vehicles/public-charging/how-do-i-precondition-my-battery-for-dc-fast-charging ,
  https://9to5google.com/2024/10/28/android-auto-ford-ev-updates-google-maps/
- Google, EV trip planning for Android Auto EVs:
  https://blog.google/products-and-platforms/products/maps/google-maps-simplifies-battery-predictions-and-trip-planning-for-350-android-auto-ev-models/
- Ours: `firmwares/.../rootfs/app/lib/libreceiver-lib.so` (260128) and `<private recordings>`, `<recording>`
