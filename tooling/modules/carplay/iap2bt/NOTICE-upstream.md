# Notices and attribution

- **LIVI** — https://github.com/f-io/LIVI (GPL-3.0-or-later): the iAP2 stack used by `iap2bt`
  (`livi-helper-stack`, `iap2-link`, `iap2-csm`, `iap2-mfi`, `livi-wifi`).
- **ioniq5-mods iap2-bridge share** (GPL-3.0-or-later) — external reference for the shared-`vbtd`
  bridge approach, the SPP/iAP2 FIFO record format and the projection orchestration. It is **not**
  vendored in this repository; only this LIVI-derived `iap2bt` worker and its docs are committed here.
  Its `SHARE-NOTES.md` (what the upstream share replaced or left out, 2026-12-01) is kept alongside this
  file for attribution. The car firmware inputs it expects are Hyundai/LG files and are **not** included;
  collect them from your own unit.
- **Apple CarPlay / AirPlay frameworks** referenced in the documentation are the car's own vendor
  files; they are not redistributed in this repository.

Files that are deliberately **not** committed: `AP.txt`/WPA passphrase, `iap2bt`, `libcpaac.so`,
patched `vbtd`, the unit's framework libraries and firmware, `unit-bin/`, `logs/`, build outputs.
