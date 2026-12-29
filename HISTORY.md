# History

Append new entries; preserve earlier records.

## 2026-12-30 — Watcher lifecycle reliability (local review)

- Based on develop `a5b0bdca39504ae22aa39c35445edbf679ed738d`.
- Added a shared portable lifecycle helper and its core build-manifest inclusion.
- AA session watcher version 4 uses atomic ownership and bounded, identity-checked replacement.
- Explicit second-link down / toggle-off joins its supervisor before tearing down wlan1.
- Added a host harness covering ownership, replacement, safe stop, second-link Off, and helper packaging.
- No AA connection settings, projection AP behavior, live vehicle state, or release tags changed.

## 2026-12-30 — Identity-check review correction (local review)

- Independent review reproduced an unsafe basename-only process match; replaced it with canonical trusted script
  paths and recorded Linux process start ticks in owner tokens and PID records.
- Stop verifies the token when present and rechecks process identity before signalling. Unpinned legacy PID-only
  records refuse destructive Stop/replacement; same-version reuse remains possible at the trusted path.
- Added a real unrelated same-basename child test, PID-reuse coverage, and a process-stat parser fixture.
