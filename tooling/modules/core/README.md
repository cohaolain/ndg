# payload-menu — runner, taps, settings, reload/revert tools

![Payloads](img/payloads.jpg)

- **`ndg_runner.sh`** (root daemon, single instance): writes `/tmp/.ndg_ui.json` (menu, RUN/RUNNING, live values),
  polls the atime of `/tmp/.ndg_tap/*` (strictatime tmpfs, 8 MiB) and runs the tapped script in the background, one
  instance per script. A tap during a run queues one re-run.
- **Settings:** `ndg-settings.conf` on the stick (`KEY=digits`, never executed). Missing keys take
  `ndg-settings.default.conf` values. `core/settings-apply.sh` saves hub choices (newest-atime choice file per key) and
  applies what it can live.
- **Tools page scripts:** `61` reload home screen, `63` restart projection (both via the vendor ApplicationLauncher
  D-Bus API; app id = the running app's `APPID` environment, fallback the launcher log, never guessed: on the car
  `/log_data/AppLauncher.log` does not exist, rc=5), `64` Reload NDG (settings + pages). `99` "Revert
  features" was retired (no page used it; unplug reverts everything).
- **User scripts:** the runner lists `payloads/*.sh` (tap name `u_<file>`, `"u":1` in MENU, rescanned every 30 s);
  the Payloads page shows only those. Module scripts are never "payloads": their pages run them.
- **`62` settings-apply is core** (every build): saves the hub's choices; its Android Auto / EV model / cluster parts are
  `# >>> mod:` blocks.
- **Retired:** `ndg_runner_menu.qml`, the older AppSetup menu (Settings › General › "NDG Payloads").
  It copied AppSetup's whole `qml_new2.0` tree to tmpfs (~14 s at boot) and restarted AppSetup. Neither build ships it;
  the hub tile is the one entry point (Payloads page in the full build). Kept in the tree for reference only.
- **Builds:** the runner, settings, 61/62/64 are `core` (both builds); 63/`android-auto/_aa_rearm.sh` are `android-auto`
  (both). The EV model is armed only when `/tmp/.ndg_car.conf` allows it (`EV_MODEL_OK`, written by `payload.sh`:
  Inster only; release also refuses on an unknown car type). See `../MODULES.conf`.

**Naming:** scripts are still `NN-name.sh`. The number is only a sort key and is never shown in the UI (titles come
from `# MENU-TITLE`). A move to `# MENU-GROUP`/`# MENU-ORDER` headers is planned (WORK-TRACKER).
