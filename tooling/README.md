# dev/tooling — on-car payload framework

The USB tooling for the Inster, **grouped by workstream** under `modules/<feature>/`. The car runs a FLAT
layout; `deploy-to-stick.sh` assembles it. Start points:
- **`DEV-GUIDE.md`** — how it's built. **`USAGE.md`** — how to run it. **`MANIFEST.md`** — file map.
- Per-workstream docs/status: `../features/<name>/README.md` (ssh-enablement, payload-menu, power-charts,
  aa-wireless, dual-projection, ev-model-publishing).
- Deploy: `./deploy-to-stick.sh` (full build, stick on the server); `BUILD=release` for the release; `--to DIR` = dry run.
  What ships in which build: `modules/MODULES.conf` · `builds/README.md` (both zips: `builds/build.sh`).
