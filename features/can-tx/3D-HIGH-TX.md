# 3D-High (Ioniq 5 / Ioniq 6 / EV6) transmit: the theory behind it

**Status: THEORY. Never sent from NDG on any car.** Built from static RE of the head unit's own navigation app (AppNavi,
fw 260128, same image on every Gen5W car) plus the public Ioniq 5 work of Fidel10 / WiCAN. On a 3D-High car NDG sends these
only with **two** opt-ins: `TRY_UNTESTED=1` and `TRY_3D_CAN=1` (hub: "Allow theory"). Every frame is logged to the stick
with a `3D-THEORY` line.

## Where the split is
AppNavi reads `SystemVariantData.canDBGen` and branches at **`< 2`** (2D and 3D-Low: the "classic" messages, the ones the
Inster uses) versus **`>= 2`** (3D-High and 3D-High-ext). So:

- **3D-Low cars use exactly the Inster's messages.** NDG treats them like another 2D car: one opt-in (`TRY_UNTESTED=1`).
- **3D-High cars get the same content under other IDs, with swapped byte / nibble order.**

`CANService` builds the Inster frame as always, checks it with the same payload rules, interlocks and rate limits, and
only then translates it (`to3g()` in `tooling/modules/can-tx/ndg_cantx.c`).

## The mapping (classic → 3D-High), from the decompiled senders

| Content | Inster / classic | 3D-High | Transformation | Source (AppNavi, file address) |
|---|---|---|---|---|
| Turn arrow, distance, bar | 0x115 | **0x4CC** | distance u16 little-endian (`d4↔d5`); km: `d3=0xFF`, unit in low nibble (`SWN(d6)`), tenths in high nibble (`SWN(d7)`); far metres: `d3=0xFF`, `d6=0xF0`, `d7=0x00`; near metres (`0x0D`/`0x1F`/`0x19`): `d6=d7=0x00`; idle/no-turn (`0x08`/`0x02`): `d7=0x00` | `sendClusterTurnData_3GEN_Linux` 0x223a560 + car-verified on IONIQ 5/6 |
| Lane-point distance, road event, bar | 0x123 | **0x640** | u16 fields little-endian (d0↔d1, d4↔d5), nibbles of d2 and d6 swapped, d3: 2-bit field to bits 0-1, 4-bit field to bits 4-7 | `sendClusterPatternDist_Linux` 0x2243cc0 (both branches) |
| Destination distance / ETA | 0x1E7 | **0x4E8** | d0 nibbles swapped, distance little-endian, d6 bit fields mirrored (2+2+4 → 4+2+2) | `sendClusterSubInfoData_Linux` 0x226fa80 (both branches) |
| Street / destination text (ISO-TP) | TP 0x49B | **TP 0x6E7** | same payload | `clusterInfoSendOnTimer` 0x2231b00 |
| Charger on route (preconditioning) | 0x227 | **0x0C7** | status from d3 b0-2 to d3 b5-7, connector from d4 b5-7 to d4 b0-2 | `sendHU_EV_Msg_Linux` 0x2234e00 (`features/power-charts/PRECONDITIONING.md` §3.1) |
| km / min to the charger | 0x558 | **0x4ED** | Motorola → Intel packing of the 11-bit km and 10-bit min | `sendHU_GW_07_Msg_Linux` 0x2235470 (§3.2) |

Independent checks:
- The 0x4E8 layout we derive (tenths<<4 | unit, distance little-endian, flag in d6 b0-3) is exactly Fidel10's WiCAN
  "cluster distance/flag" layout for the Ioniq 5.
- 0x227 status 2 / ultra-fast becomes `0x0C7 FF 00 00 40 03 …`: Fidel10's / WiCAN's START frame (apart from d0), and the
  invalid value `E0 07` is their IDLE frame.
- The worked examples in PRECONDITIONING.md (`0x558 … 03 20 90` = 25 km / 18 min → `0x4ED … 19 90 00`) come out of
  `to3g()` unchanged (host test `test_cantx.sh`).

## What is not covered
- **Lane guidance** (3D-High TP 0x680/0x681) is not built for any car yet.
- **The parked check** of the CAN TX test page reads the Inster's speed / brake / EPB messages, which a 3D-High car may
  not carry, so the hand tests can refuse there. The Maps follower and the preconditioning timer do not use it.
- **Receive side (feedback)**: 3D-High decodes come from the vendor's own 3D-High decoder (`ndg_canrx`, tag `3DH:`):
  SoC, power, climate, heater, range, odometer, charging, speed, and (theory) battery conditioning mode
  0x25D d5>>6 and indicator 0x2AD d1 b4-5. None of them has been seen on a real 3D-High car by us.
