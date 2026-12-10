# NDG modules — one directory per feature

Each directory has a README (what you see, how it works, what it changes, races, status) with VM screenshots.
**Which build ships what (NDG full / NDG release): [`MODULES.conf`](MODULES.conf)**, the single source of truth read by
`../builds/ndgbuild.py` (`../deploy-to-stick.sh`, `../builds/build.sh`). Generated table + how to add/flip a module in
[`../builds/README.md`](../builds/README.md). A module not in a build leaves no trace in it: files, settings keys, hub
pages/cards (`ndg_nav.json`) and `# >>> mod:NAME` blocks are all removed, and the build fails on any leftover string.
What every module changes on the car, and when: `../PATCHES.md`. Settings: `../USAGE.md`. Boot timeline:
`../analysis/payload_timeline.py`.

| Module | What it is | Runs |
|---|---|---|
| [startup-confirm](startup-confirm/README.md) | presses the boot safety notice's Confirm as soon as the car enables it | auto, first step |
| [homescreen-pages](homescreen-pages/README.md) | the NDG hub: Settings tile + all pages | auto |
| [can-rx](can-rx/README.md) | receive-only CAN decoding, CAN Explorer (full), recording (full on / release off) | auto |
| [power-charts](power-charts/README.md) | Battery page + split-screen kW widget (widget: full only) | auto |
| [aa-wireless](aa-wireless/README.md) | wireless Android Auto via the factory receiver, AA size (DPI) | auto (setting) / tap |
| [ev-model](ev-model/README.md) | EV range + charging model for Google Maps | auto (setting) |
| [aa-cluster-tbt](aa-cluster-tbt/README.md) | AA guidance on the cluster + Maps → battery preconditioning (both builds; owns the follower `58` + `aa-cluster-tbt/_cantx.sh`) | auto (settings) |
| [can-tx](can-tx/README.md) | CAN TX test page: parked-only hand tests (full only); source of `bin/CANService` | tap |
| [precond](precond/README.md) | Battery preconditioning: tells the car a fast charger is ahead and counts down (both builds; owns `bin/CANService`) | tap |
| [n-sound](n-sound/README.md) | N Sound: a virtual engine sound through the media audio (both builds) | tap / auto (setting) |
| [screen](screen/README.md) | screen video + snapshots | tap |
| [recon](recon/README.md) | telemetry check (auto) + full recon (tap) | auto / tap |
| [payload-menu](payload-menu/README.md) | runner, tap channel, settings, reload/revert tools (old AppSetup menu retired) | auto |
| [sinon-entry](sinon-entry/README.md) | hide/show the SINON row (persistent, allowed; both builds) | tap |
| [ssh-enablement](ssh-enablement/README.md) | SSH (inline in payload.sh, full only; needs `ndg-private.conf`) | auto |
| [attic](attic/README.md) | superseded scripts | never |
