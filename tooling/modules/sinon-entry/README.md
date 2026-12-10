# sinon-entry — hide / show the SINON row in Software information (PERSISTENT, allowed)

`90` removes and `91` re-adds the "SINON" row that SINON's installer adds to Settings › General › Software
information. It mirrors SINON's own installer/uninstaller exactly (the marker line in
`Q_AppSettingSysInfoVersion.qml`). It works on an unshadowed view of `/`, saves originals to the stick, refuses on any
structural surprise, and writes via temp file + rename, then `/` goes back to read-only. **This is the one persistent
change NDG makes**, explicitly allowed because it returns the system closer to stock.

##
- **On-car hh:mm: "FAILED on … (left untouched)" for all 3 screens, 0 changed.** Cause: `open_rw` bind-mounted `/` while
  `/` was still read-only and only then remounted `/` rw; a bind mount keeps its own ro flag. Fixed: `/` rw first, then
  the bind, then the bind itself is remounted rw if needed, and a write test refuses early. Not yet re-run on the car.
- Hub: Tweaks › System (full build only: it is the one persistent change, and the release promises nothing written to the car).
