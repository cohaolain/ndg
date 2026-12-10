# MICOM D-Bus write/command reference — `com.lge.car.micom` (Inster S5W_L, fw 260128)

**Method: static only.** Sources: the car's own introspection
(`<private recordings>`); Ghidra decompile of
`app/bin/micommanager_userspace` (all 250 handlers mapped to their MICOM wire command); string and `lea` cross-references
over every ELF in the 260128 rootfs; the on-car DLT tails already on disk; Fidel10 and MurzzZ docs (read only).
Nothing was called on the car or the VM. Addresses: micommanager_userspace is PIE, so **Ghidra addr = file addr + 0x100000**.
Vendor-app call-site addresses are objdump/file addresses.

Confidence tags: **(V)** verified in binary or log · **(I)** inferred · **(U)** unknown.

---

## 0. TL;DR

- **Every** MICOM method is one D-Bus call. `micommanager_userspace` turns it into a UART frame
  `AA id_hi id_lo L payload… XOR` on `/dev/ttyS1`. The **D-Bus `ay` becomes the MICOM payload byte for byte**: the
  handler does `QVariant((int)(char)b)` for each byte (V, e.g. `FUN_00120a30`). micommanager does not interpret or
  validate the bytes. The only exceptions are the CAN-frame helpers in §2. The MICOM firmware decides what happens.
- **The raw CAN TX surface** (V, wire id loaded as an immediate in each handler):

  | D-Bus method (`/Can`, `com.lge.car.micom.can`) | wire cmd | bus (by naming + RX mirror) | length rule in micommanager |
  |---|---|---|---|
  | `SetCANMicomRecv(ay)` | **0x400** | **M-CAN / MM-CAN** (multimedia; carries all HU_*/GW_HU_* traffic) | any; 11 or 13 enables fixed-field merge |
  | `SetCANFixedMicomRecv(ay canid, i startbit, i size, i value)` | 0x400 | M-CAN | canid must be 2 or 4 bytes |
  | `SetCANTPMicomRecv(ay)` | 0x403 | M-CAN ISO-TP | none |
  | `SetExtMMCanTxReq(ay)` | 0x480 | M-CAN, extended frame | **must be exactly 13 bytes** |
  | `SetBCANMicomRecv(ay)` | **0x700** | **B-CAN (body)** | none |
  | `SetCCANMicomRecv(ay)` | **0x800** | **C-CAN** | none |
  | `SetExtICanTxReq(ay)` | 0x880 | I-CAN, extended | must be 13 bytes; **no caller in firmware** |
  | `SetCANTPSENDMsg(ay)` | 0x189 | ISO-TP / UDS through MICOM | none |

- **Caller check** = D-Bus sender → `servicePid` → `/proc/<pid>/exe` → `QFileInfo::canonicalFilePath()` → `fileName()`.
  The basename must be in an 87-name hard-coded list that includes `CANService`, `AppEngineerMode` and `AppHomeScreen`.
  argv[0] and comm are irrelevant, and a **symlink does not pass** because the path is canonicalised. Use a **real copy** of
  `dbus-send` named `CANService`. The car has already **rejected our payload's plain `dbus-send`**: the car DLT shows
  `Dose not listed in binary_list : dbus-send` (§2.3).
- **Rejection is silent.** A fire-and-forget `Set*` still gets a normal empty method_return. An `Ask*` never gets a reply,
  so it ends in `NoReply`. That is exactly what `micom_getters.txt` recorded on the car on.
- **4 methods have NO allowlist check at all**: `SetHWPeripheralReset` (0x164, reboot/reset), `SetSecureMode`
  (0x1ac), `SetSysDebuggingMode` (0x107), `SetETCCPUWDTReset` (0x1aa). The 8 `TestNotify*` local event injectors
  are also unchecked. The only remaining gates are D-Bus policy (root only) and SMACK (`_` → `App::micommanager rwx`).
- Counts (251 bus-exposed methods, standard freedesktop interfaces excluded):
  **79 read/query** (`Ask*`, one of which, `AskDTCClearRequest`, is really a write) and **172 write/command**.
  By risk: **37 brick-risk · 15 safety-relevant · 7 actuation · 77 comfort · 36 harmless-display/local**
  (+ `AskDTCClearRequest`).

---

## 1. Transport, in one picture

```
 caller (root, SMACK '_' or App::*)  --D-Bus system bus-->  micommanager_userspace (root, App::micommanager)
     dest=com.lge.car.micom, obj /Can|/Ihu|/Tmu|/Eng|/Hdr|/Radio|/Tmc|/com/lge/car/micom(audio)
                                                         |
          allowlist check FUN_0010b1e0  (per call, cached by PID)        <-- §2
                                                         |
     Set*  "fire-and-forget": FUN_0010ec60(mgr, CMD, msg)  -> immediate empty D-Bus reply
     Ask*/some Set*  "ask": setDelayedReply; FUN_0010f400(mgr, CMD, ...) -> reply only when MICOM sends CMD|0x8000
                                                         |
          FUN_0010de00: AA | CMD>>8 | CMD&FF | L=len(ay) | ay[0..L-1] | XOR  -> /dev/ttyS1 115200 8N1 raw
                                                         |
                                       MICOM (companion MCU) -> M-CAN / B-CAN / C-CAN / I-CAN / internal
```

- The framing and the |0x8000 reply rule come from the sibling contract `extras/ioniq-5-Reverse-Engineering/evidence/vm-bringup/micom-contract.md`
  §1.5/§2.2. That contract left "how is `ay` flattened" open (its §6 row 3). **This document closes it: one wire byte per
  `ay` element**, from the handler loops `QVariant::QVariant(v,(int)*(char*)(ba+i)); msg << v;` (V, every handler).
- **RX mirror (for orientation):** MICOM→HU frames carry `CMD|0x8000`. The kernel `micom` driver routes 0x8801/0x828A
  to can1 (I-CAN), 0x8701 to can2, 0x8881/0x8882 (ext-I) to can1 and everything else to can0 (M-CAN)
  (`dev/features/power-charts/CAN-INVENTORY.md` §3a). That matches the TX families: 0x4xx = M-CAN, 0x7xx = B-CAN,
  0x8xx = C/I-CAN (I).
- **Wire-command families** (V): 0x10x factory/identity · 0x11x audio · 0x12x radio · 0x13x RDS/TMC/DAB · 0x14x TMU ·
  0x15x HD radio · 0x16x HU hardware · 0x17x autotest/SXM · 0x18x CAN-init/DTC/TP · 0x19x–0x1cx ETC (system) ·
  0x2xx Ask replies · 0x4xx M-CAN · 0x6xx engineering/MICOM self-flash · 0x7xx B-CAN · 0x8xx C/I-CAN · 0x9999 (stub).
  Two ids are shared: 0x182 (`SetPGSInitialRequest`, `SetGreenCarInitialRequest`) and 0x19b (`SetVehicleInfoMsg`,
  `SetETCMPAUTOModeTestMsg`).
- micommanager has **no timer or repeat** on the TX path. The only QTimers are reply-timeout bookkeeping
  (`[replyDbusConnection] Timer started!`). One D-Bus call is **one UART frame**.

---

## 2. Access control — how the "CANService" check really works

### 2.1 Layers, outermost first
1. **D-Bus policy** `etc/dbus-1/system.d/com.lge.car.micom.conf`: `<policy user="root"><allow send_destination="com.lge.car.micom"/>`.
   `system.conf` default policy is `deny send_type="method_call"`, so **the caller must be uid 0** (V).
2. **SMACK** (`etc/smack/accesses.d/*`): 21 subjects may write `App::micommanager`, among them **`_ App::micommanager rwx`**.
   A root shell on the floor label passes. Others: App::home, App::setup, App::tms, App::projection, App::camera,
   App::navi, App::vh, App::upgrade (`rwxa`), App::engineermode, App::mpautotest, App::bluetooth, App::mediaplayer,
   App::euradio, App::locationmanager, App::standbyclock, App::userprofilemanager, App::watchdogd, App::dlt,
   App::logextractor, App::manager (V). On this legacy (non-UNECE) unit SMACK is effectively permissive anyway.
3. **micommanager process allowlist** `FUN_0010b1e0` (Ghidra 0x10b1e0), called at the top of 239 handlers (V).

### 2.2 The allowlist algorithm (V, decompiled `FUN_0010b1e0`, list built in `FUN_0010a370`)
```
if !bus.isConnected(): reconnect; return false
if binary_list.empty(): reload list (FUN_0010a370); return false          # first call after (re)start can fail once
pid  = bus.interface().servicePid( msg.service() )                         # D-Bus unique name -> pid (from dbus-daemon)
if pid in pid_cache: return true                                           # cached approval, keyed only by PID
fi   = QFileInfo("/proc/" + pid + "/exe")
if !fi.isSymLink(): log "File is not a symbolic link"; return false
real = QFileInfo(fi.canonicalFilePath())                                   # resolves the exe link fully
if !real.exists(): log "Target file does not exist"; return false
name = real.fileName().trimmed()                                           # BASENAME of the real executable file
if name not in binary_list: DLT(ERROR) "Dose not listed in binary_list : <name>"; return false
if name already cached under an older pid: drop the old pid                # "delete old process id"
cache pid<->name; DLT(INFO) "got binary_list and insert - <name>"; return true
```
**`binary_list`** (88 entries, 87 unique, string table at file 0x4f3d1–0x4f89f): AppAutoKey, AppCamera, AppDMClient, AppEURadio,
**AppEngineerMode**, **AppHomeScreen**, AppLauncher, AppLogExtractor, AppMPAutoTest, AppMediaPlayer, AppOSDManager,
AppProjection, AppSDS, AppScomoUpgrade, AppSetup, AppStandbyClock, AppTestAgent, AppUpgrade, AppVH, ApplicationManager,
BluetoothHMI, CryptoService, LocationManager, MOFManager, MediaBrowser, NaviUpdateApp, NotificationManager,
SoundHoundServiceFramework, TestCrypto, TmsFgApp, TmsGuiApp, TmsRemoteApp, TmsVcrmApp, UserProfileManager,
abl/adp/amp/ccprrc/dmb_dab/emmc/gps/hdradio/jf/lcd/micom/mkbd/modem/vess/vrfix `_fw_updater`, modem_fw_updaterFota, btsco,
credmanctl, iAP2Service-2.0, kcei, lgdms, lightmediascannerd, mdnsd, mediamanager, micommanager_userspace, playerengine,
supplicantmanager, thumbnail_extractor, usb-automount, vbtd, vbtd-51, vbtd-63, AppEarlyCamera, AudioManager, connmand,
pers_admin_svc, credmand, ofonod, watchdogd, TimeManager, NodeStateManager, AppNavi, **CANService**, AppScomoDM,
AppFumoUpgrade, AppScomoUpgrade (listed twice), amp/adp/vess/mkbd `_fw_updater_FUMO` / `_SCOMO`.
`CANService`, `AppNavi`, `AppTestAgent`, `kcei` and `TestCrypto` **do not exist in this rootfs**. `CANService` is a reserved
name that nothing ships, which is why Fidel10 borrowed it.

**Consequences:**
- What counts is the **file name of the executed binary after symlink resolution**. `comm`, `argv[0]`,
  `prctl(PR_SET_NAME)` and the D-Bus well-known name are all ignored.
- `ln -s /usr/bin/dbus-send /tmp/CANService` **fails**: `/proc/pid/exe` already points at `/usr/bin/dbus-send`.
- A **shell script** named CANService **fails**: its exe is busybox/sh.
- A **copy** (`cp /usr/bin/dbus-send /tmp/CANService`), a **hardlink** on the same fs, or your **own compiled binary**
  named `CANService` passes. A bind mount should also pass (exe shows the mount-point path) (I).
- PID cache: once a pid is approved, later calls from that pid skip the check. A recycled PID inherits approval (minor TOCTOU).
- MurzzZ keeps "a copy of the factory D-Bus client at sender/AppEngineerMode". Same trick, different allowlisted name.
- Fidel10 forks `micom-send` with `argv0="CANService"`, but the argv0 is cosmetic. What passes is their real file
  `/rw_data/battery/bin/CANService`, a dbus-send copy (`battery_daemon.c:233-238`, `micom_test()` at :2506).

### 2.3 On-car evidence (V)
- `<private recordings>`
  (app MMUS): **`Dose not listed in binary_list : dbus-send`**. Our payload's Ask* probes were refused.
- Same run, `micom_getters.txt`: every `/Ihu Ask*` → `org.freedesktop.DBus.Error.NoReply`. This is the expected
  symptom: Ask handlers call `setDelayedReply(true)` **before** the check and simply never reply when it fails
  (`FUN_001250f0` AskSocLevel).
- `NET_<time>/.../dlt_offlinetrace...tail`: `got binary_list and insert - AppUpgrade`, a legitimate caller being cached.

### 2.4 Methods with NO allowlist check (V: handler never calls `FUN_0010b1e0`)
| Method | Wire | Handler (Ghidra) | Note |
|---|---|---|---|
| `/Ihu SetHWPeripheralReset(ay)` | 0x164 | 0x11fdd0 | Reset/reboot. `ay=[00]` system (AppUpgrade), `[05,00]` modem (modem_fw_updater) |
| `/Ihu SetSecureMode(ay)` | 0x1ac | 0x121520 | Only AppMPAutoTest uses it |
| `/Ihu SetSysDebuggingMode(ay)` | 0x107 | 0x120a30 | ApplicationManager |
| `/Ihu SetETCCPUWDTReset(ay)→ay` | 0x1aa | 0x1271c0 | Delayed reply |
| `/Can TestNotifyKey{FrontPannel,CCP,RRC,SWRC,REAR,FrontSpecial}Event(ay)` | local | 0x1312b0… | Injects a fake key event (id 0x8370 …) into the dispatcher, re-emitted as `NotifyKey*Event`. HU-local only |
| `/Tmu TestNotifyTMURMKEYEvent(ay)`, `/Eng TestNotifyMPAutoModeTestEvent(ay)` | local | 0x118730, 0x136e40 | Fake events |

Not exposed on D-Bus (they are not in the adaptor XML or the introspection) but present as impl slots: `SystemShutdown`
(`systemctl halt`), `/Eng commandExecution`/`getCommandExecutionResult` (QProcess `sh -c <arg>`). Nothing on the bus reaches them (V: absent from the
adaptor metaobjects at 0x282e40/0x2835a0).

---

## 3. RECIPE — send one CAN frame via MICOM (for the test-app agent)

> ⚠ Read §7 first. Every frame below makes MICOM **transmit on a live vehicle bus**. No frame has been
> validated on the Inster (2D / gen-2 CAN DB). Fidel10's IDs are Ioniq 5 (3D/CAN-FD) and MurzzZ's are another car.
> Standing rule in `dev/AGENTS.md`: **CAN = read-only; never call MICOM `Set*`/`Request*`**. This recipe is reference
> material and needs the maintainer's explicit go-ahead before anyone uses it.

**Method:** `com.lge.car.micom` `/Can` `com.lge.car.micom.can.SetCANMicomRecv`, signature `(ay)`, no return value.

**Payload layout** (V from micommanager's merge code `FUN_00132450`, data offset 3 for len 11 and 5 for len 13; matches Fidel10 and the
VM-sim log `SetCANMicomRecv(ay 11B = 0122080af3ff…)`):
```
standard 11-bit:  [ID_hi, ID_lo, DLC, d0, d1, d2, d3, d4, d5, d6, d7]                 (11 bytes, big-endian ID)
29-bit/extended:  [ID_b3, ID_b2, ID_b1, ID_b0, DLC, d0 … d7]                          (13 bytes)  (I for byte order)
```
`DLC` is always 0x08 in every vendor and reference caller. Unused/"no request" signals are **0xFF** by Hyundai
convention (e.g. AppCamera's AVM frame `00 33 08 FF FF FF FF FF FF FF <opt>`, TmsRemoteApp's charge-door "arm" frame `04 A2 08 FF×8`).

**Caller name:** the executing file must be named `CANService` (or any other allowlisted basename, §2.2).

```sh
# root shell, label '_' (our SSH/dropbear shell qualifies). Non-persistent: tmpfs copy.
cp /usr/bin/dbus-send /tmp/CANService          # a COPY. A symlink is rejected (canonicalFilePath)
/tmp/CANService --system --type=method_call --print-reply --reply-timeout=1000 \
    --dest=com.lge.car.micom /Can com.lge.car.micom.can.SetCANMicomRecv \
    array:byte:0x04,0xE8,0x08,0x00,0x00,0x00,0x00,0x01,0x00,0x01,0x00
```
(The bytes above are Fidel10's own `--micom-test` frame for Ioniq 5 cluster ID 0x4E8, shown only as a format example.)

- **Success is not observable from the reply.** Accepted and rejected calls both return an empty `method return`.
  To verify acceptance, read DLT (app id `MMUS`): `got binary_list and insert - CANService` means accepted (INFO level),
  `Dose not listed in binary_list : …` means rejected (ERROR level). A sniffer on the target bus is the only proof that the frame left MICOM.
- **One-shot vs periodic:** micommanager writes exactly **one** UART frame per call (V). What MICOM then does is in
  MICOM firmware (U), but vendor behaviour points to MICOM **latching** the value of an HU-owned periodic message (I).
  AppHomeScreen logs `send HU_Graphreset_Info = 0 after sending HU_Graphreset_Info = 1 in 1 second`, and TmsRemoteApp's window
  logic sends a "signal low" frame to end a command after 2 s/10 s timers. Both explicitly reset values instead of
  letting them lapse. Fidel10 still re-sends 0x4E8 every 100 ms and bursts 0x0C7 3+3 frames at 40 ms.
  **Assume the last value may persist on the bus until you send a reset/idle frame.**
- **Which bus:** `SetCANMicomRecv` lands on **M-CAN**. On the Inster (2D decoder family) every HU→vehicle message
  the vendor sends this way is an M-CAN HU_*/USM/DATC message. Use `SetBCANMicomRecv` (0x700) for B-CAN and
  `SetCCANMicomRecv` (0x800) for C-CAN. Payload layout is the same (I: TmsRemoteApp builds them with the same helpers).
- **Bit-field alternative:** `SetCANFixedMicomRecv(ay canid, int startbit, int size, int value)`, e.g.
  `array:byte:0x04,0xF1 int32:<startbit> int32:<size> int32:<value>`. micommanager keeps a cached 8-byte frame per ID
  (initialised all-ones (I)), sets the field, and sends the whole frame via 0x400. TmsFgApp/TmsVcrmApp use this for
  `HU_GW_PE_02 (0x4F1)`. **The cache survives until micommanager restarts.** Later `SetCANMicomRecv` for that ID are
  merged with the cached field (V: `FUN_0012e100`/`FUN_0012e400` lookup in `SetCANMicomRecv`).
- **Better-suited alternatives?** `SetExtMMCanTxReq` (0x480) takes 13 bytes only and is used for "General" EV
  charge/climate schedule frames on extended IDs. `SetExtICanTxReq` (0x880) has no vendor caller. `SetCANIDMsgRequest`
  (0x1b5) is **not** a TX call: AppSetup uses it to configure MICOM ("write value SetCANIDMsgRequest to micom"). For a single
  standard frame, `SetCANMicomRecv` is the right call and the one every vendor app uses.

---

## 4. Per-method reference (every write/command method)

Column legend: **Wire id** = the MICOM UART command micommanager emits. *fire-and-forget* means an immediate empty
D-Bus reply; *waits for reply* means the D-Bus reply comes only when MICOM answers `id|0x8000`. **Gate** = allowlist
(§2.2) or NONE. **Vendor callers** = functions in the vendor binaries whose code loads this method's name literal
(UTF-16 `QStringLiteral` or ASCII) in a `lea`, labelled with the nearest `Q_FUNC_INFO` or log string. The label is a
proximity heuristic (±0x1500 bytes), so a generic log string can appear in place of the function name.
**Name present only** = the method name exists in that binary (usually a generated proxy class or moc table) but no app-code call site was resolved.
**Risk**: harmless-display < comfort < actuation < safety-relevant < brick-risk.

### `/Can` — `com.lge.car.micom.can` (37 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `NavigationTxMessageRequest` | `(ay)` | 0x18f (fire-and-forget) | allowlist | Navigation → cluster TX message (TBT). No caller found in this firmware; AppNavi is in the allowlist but its binary is not in this rootfs. | M-CAN (0x18f) | **harmless-display** | _no caller found_ |  |
| `SetAVMInitialRequest` | `()` | 0x183 (fire-and-forget) | allowlist | Initial-state request for the surround-view (AVM) unit (AppCamera CInitalData::request_AVMInitialData). | resync (0x183) | **harmless-display** | AppCamera[void CAMERA::CInitalData::request_AVMInitialData()] | AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetAutoTestKeyControl` | `(ay)` | 0x171 (fire-and-forget) | allowlist | Factory auto-test: simulate key presses in MICOM. No direct caller found. | 0x171 | **comfort** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetAutoTestWIPIDControl` | `(ay)` | 0x172 (fire-and-forget) | allowlist | Factory auto-test: WIPID control (AppMPAutoTest). | 0x172 | **comfort** | AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)] | AppCamera, AppEngineerMode, AppHomeScreen, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetBCANMicomRecv` | `(ay)` | 0x700 (fire-and-forget) | allowlist | Raw frame TX on B-CAN (body). TmsRemoteApp uses it for remote door lock/unlock, hazard/panic and the remote-start crank command (0x178). | B-CAN — wire cmd 0x700 | **actuation** | TmsFgApp[void viHandlerC::updatePowerState(int, int) / void viHandlerC::updateTextLanguage(int)]<br>TmsRemoteApp[[RDO]BCan send Lock Signal LOW / [RDO]BCan send UnLock Signal HIGH / [RDO]BCan send UnLock Signal LOW] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetCANAMP_HU_P_01Request` | `()` | 0x18e (fire-and-forget) | allowlist | Requests/sends the HU→AMP message HU_P_01 for the external amplifier (AppSetup USMHandleSetCANAMP_HU_P_01Request). | M-CAN (0x18e) | **comfort** | AppSetup[void AppSetting_USMHandle::USMHandleSetCANAMP_HU_P_01Request()] | AppMPAutoTest, AppVH, LocationManager |
| `SetCANFixedMicomRecv` | `(ay,i,i,i)` | 0x400 (fire-and-forget) | allowlist | Sets ONE signal (startbit,size,value) inside a HU-owned frame. micommanager keeps a per-ID cached frame (CanFrameManager) and re-sends the whole merged frame via 0x400. Later SetCANMicomRecv for that ID are merged with the cached fixed fields. | M-CAN — wire cmd 0x400 | **safety-relevant** | AppCamera[void CAMERA::CInitalData::sendFixedCanSignalByMMUS(QByteArray&, int, int, int)]<br>AppEURadio[void RadioDbusMicomCan::sendCANFixedMicomRecv(int)]<br>AppHomeScreen[void AppHomeEngine::sendCanMessageThemeType(int) / void PHEVHandle::sendInitialValueToMicomForEVUseCan3Hight()]<br>AppMediaPlayer[void ExtDBusInterface::mmusSetCANFixedMicomRecv3DH(int, int, int) / void ExtDBusInterface::mmusSetCANFixedMicomRecvGenernal(int, int, int)]<br>AppProjection[void CEngineMain::onMmusSetCANFixedMicomRecv(int)]<br>AppScomoDM[[%s][%s()][%d] ota status : %s]<br>AppSetup[void AppSetting_USMHandle::mmusSetCANFixedMicomRecv3DH(int, int, int) / void AppSetting_USMHandle::mmusSetCANFixedMicomRecvGenernal(int, int, int)]<br>AppStandbyClock[void MMUSControl::mmusLanguageCluster(int) / void MMUSControl::mmusSetCANFixedMicomRecv3DH(int, int, int) / void MMUSControl::mmusSetCANFixedMicomRecvGenernal(int, int, int)]<br>ApplicationManager[1onFinishedSlot(int, int, QProcess::ExitStatus) / MicomInterfaceM::askLcdInfo(): File exist / PlatformUtils::isProvistionFlag() can not open file : %1]<br>BluetoothHMI[void BluetoothAppEngine::setCANFixedMicomRecv()]<br>MOFManager[[%s : %d][%s] use default sig name: %s]<br>TmsFgApp[[ ProvisionApp ][%1] CETwoModem: canId %2 startBit %3 bitSize %4 value %5 / void bus_MMUSMgr::SetHuGwPe02(int)]<br>TmsGuiApp[void HMI_Event_handler::sendCanMessageThemeType()]<br>TmsRemoteApp[[BOOT]request ROA OFF default signal / [OBC_WakeUP]MCAN_2GEN_HU_IG3_REQUEST_OFF(0x0174) OFF / [OBC_WakeUP]MCAN_2GEN_HU_IG3_REQUEST_ON(0x174) ON]<br>TmsVcrmApp[[mic][%1] HU_GW_PE_02(0x4F1) Send failed]<br>UserProfileManager[void CanInterface::sendCanMessageFixedMicomRecv(int, int, quint64)] | AppEngineerMode, AppUpgrade |
| `SetCANIDMsgRequest` | `(ay)` | 0x1b5 (fire-and-forget) | allowlist | Configures MICOM's per-CAN-ID message handling. AppSetup logs 'write value SetCANIDMsgRequest to micom'. Probably the RX-forward/TX list config. | MICOM config (0x1b5); TX effect unknown | **safety-relevant** | _no caller found_ | AppHomeScreen, AppMPAutoTest, AppSetup, AppVH, LocationManager |
| `SetCANMicomRecv` | `(ay)` | 0x400 (fire-and-forget) | allowlist | Raw frame TX request. MICOM puts [ID,DLC,data] on M-CAN (the multimedia CAN). The generic 'send a HU_* message' path used by most apps: cluster pop-ups, USM settings, climate, V2L/V2G, charge door, remote services. | M-CAN (MM-CAN) — wire cmd 0x400 | **safety-relevant** | AppCamera[void CAMERA::CInitalData::sendCanSignalByMMUS(QByteArray&, bool)]<br>AppEURadio[void RadioDbusMicomCan::sendCANData(quint8, quint16, bool) / void RadioDbusMicomCan::sendModuleDTCErrorCheck(quint8)]<br>AppEngineerMode[void CanDataBindEng::sendCanSignalByMMUS(QByteArray&)]<br>AppHomeScreen[void AppClimateModel::mmusSetUSMCANMicomRecv2D(int, int, int) / void AppHomeModel::sendDVRSOnSignal() / void AppHomeScreen_NModeHandle::USMHandleRequestExternalClockMStatus(int)]<br>AppMediaPlayer[void ClusterWorker::sendClusterOpState(bool) / void ClusterWorker::sendClusterOpState(int, int, int, int)]<br>AppProjection[void CEngineMain::onSendAAVRSessionToDATC(bool) / void CEngineMain::onSendHuILMsg(E_CLUSTER_OP_STATE, E_HU_USER_INPUT_VALUE) / void CEngineMain::onSendHuILMsg3rdGenHigh(E_CLUSTER_OP_STATE, E_HU_USER_INPUT_VALUE)]<br>AppSetup[void AppSetting_USMHandle::USMHandleRequestExternalClockMStatus(int) / void MMUSControl::mmusSetCANMicomRecv(int)]<br>AppStandbyClock[void MMUSControl::mmusTimeCluster(int, int, int, int, int, int, int, int, int, bool)]<br>AppVH[[%1::%2(%3)]  %4]<br>ApplicationManager[[AppManager]isRearMonitorEnable : %1]<br>BluetoothHMI[void BluetoothAppEngine::setCANMicomRecv(ENUM::E_CLUSTER_OP_STATE, bool)]<br>LocationManager[void LocationManager::onSendGPS3DFixDate(quint8, quint8, quint8) / void LocationManager::onSendGPS3DFixTime(quint8, quint8, quint8, quint8, quint8, quint8) / void LocationManager::onSendPosition(qint32, qint32)]<br>TmsFgApp[void phoneDbusMicom::SetCANMicomRecv(uint, char) / void provTwoModem::sendCanSignal(uint, QByteArray)]<br>TmsGuiApp[void TmsWeatherDbusMgr::sendClusterWeatherData()]<br>TmsRemoteApp[[#### Remote_process][RWO][End Thread - Detail Window Can signal Timer] / [#### Remote_process][RWO][Start Thread - Detail Window Can signal Timer] / [Charging]EVRemoteChargeDoorClose() signalMode[%d]]<br>UserProfileManager[void CanInterface::sendCanMessage(int, int, quint64)] | AppMPAutoTest, AppUpgrade, TimeManager |
| `SetCANTPMicomRecv` | `(ay)` | 0x403 (fire-and-forget) | allowlist | ISO-TP (multi-frame) payload. MICOM segments it onto M-CAN. Used for cluster/HUD text: track titles, BT caller name, radio station, and (MurzzZ) TBT street names on TP 0x49B. | M-CAN ISO-TP — wire cmd 0x403 | **harmless-display** | AppEURadio[void RadioDbusMicomCan::sendCANTPClear(quint8) / void RadioDbusMicomCan::sendCANTPData(quint8, QString)]<br>AppEngineerMode[void AppEngineerModeEngine::endAirConditionerScreen() / void CanDataBindEng::sendCANTPDbus(QByteArray)]<br>AppMPAutoTest[void ATCmdParser::ReqKeyboardVersion()]<br>AppSetup[void MMUSControl::mmusSetETCFactorySetting(int)]<br>BluetoothHMI[void BluetoothAppEngine::setCANTPMicomRecv(int, QString)]<br>jf_fw_updater[[%s] error !!  / [JF_UPDATER]Cannot open jf upgrade file] | AppMediaPlayer, AppUpgrade, AppVH, LocationManager, ccprrc_fw_updater |
| `SetCANTPSENDMsg` | `(ay)` | 0x189 (fire-and-forget) | allowlist | Generic ISO-TP send through MICOM. Used for digital-key traffic (TmsFgApp dksCanTpHandler), UDS firmware download to CAN ECUs (amp/adp/vess/mkbd/jf *_fw_updater), cluster TP text, AppDMClient. | M-CAN ISO-TP/UDS — wire cmd 0x189 | **brick-risk** | AppDMClient[MicomInterface::setMKBDBinVer(size(%d)) : 0x%X/0x%X/0x%X/0x%X  / void AppDMClientEngine::sendTPMsgToMicom(int, QByteArray)]<br>AppMediaPlayer[void ClusterWorker::sendClusterTpMessage(int, QString) / void ClusterWorker::sendClusterTpMessage(int, QString, QString)]<br>AppProjection[void CEngineMain::onSend3rdClearTpMsg(bool) / void CEngineMain::onSendAAVRSessionToDATC(bool) / void CEngineMain::onSendClearTpMsg(bool)]<br>AppScomoDM[[%s][%s()][%d] connection Error !!]<br>BluetoothHMI[void BluetoothAppEngine::setCANTPSENDMsg(int, QString, QString)]<br>TmsFgApp[void dksCanTpHandler::sendSetCANTPSENDMsg(QByteArray&)]<br>adp_fw_updater[[send error] !]<br>adp_fw_updater_FUMO[[send error] !]<br>adp_fw_updater_SCOMO[MicomInterface::setMKBDBinVer(size(%d)) : 0x%X/0x%X/0x%X/0x%X ]<br>amp_fw_updater[[send error] !]<br>amp_fw_updater_FUMO[[send error] !]<br>amp_fw_updater_SCOMO[MicomInterface::setMKBDBinVer(size(%d)) : 0x%X/0x%X/0x%X/0x%X ]<br>mkbd_fw_updater[[send error] !]<br>mkbd_fw_updater_FUMO[[send error] !]<br>mkbd_fw_updater_SCOMO[MicomInterface::setMKBDBinVer(size(%d)) : 0x%X/0x%X/0x%X/0x%X ]<br>vess_fw_updater[[send error] !]<br>vess_fw_updater_FUMO[[send error] !]<br>vess_fw_updater_SCOMO[MicomInterface::setMKBDBinVer(size(%d)) : 0x%X/0x%X/0x%X/0x%X ] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetCARSETInitialRequest` | `()` | 0x181 (fire-and-forget) | allowlist | Initial-state request for car settings (N-mode/USM). | resync (0x181) | **harmless-display** | AppHomeScreen[void AppHomeScreen_NModeHandle::NmodeHandleSetCARSETInitialRequest()] | AppCamera, AppEngineerMode, AppMPAutoTest, AppProjection, AppSetup, AppUpgrade, AppVH, BluetoothHMI, LocationManager, UserProfileManager |
| `SetCCANMicomRecv` | `(ay)` | 0x800 (fire-and-forget) | allowlist | Raw frame TX on C-CAN. TmsRemoteApp uses it for TMU11/TMU_01_200MS remote-climate set/stop. | C-CAN — wire cmd 0x800 | **safety-relevant** | TmsFgApp[void viHandlerC::updatePowerState(int, int) / void viHandlerC::updateTextLanguage(int)]<br>TmsRemoteApp[[RSC]GEN3 SetControlOffSettings() - TMU_01_200MS_Set_OFF / [RSC]GEN3 TMU11_TempSet Signal Send [%x], [%x], [%x], [%x], [%x], [%x], [%x], [%x] / [RSC]SetControlOffSettings() - TMU11_Set_OFF] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetClusterInitialRequest` | `()` | 0x184 (fire-and-forget) | allowlist | Initial-state request for the cluster. No direct caller found; the string is only present in proxies. | resync (0x184) | **harmless-display** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetDATCInitialRequest` | `()` | 0x180 (fire-and-forget) | allowlist | Asks MICOM to (re)send the initial/cached state of the climate controller (DATC). AppHomeScreen calls it on IGN change and from its CAN listener. | MICOM-internal resync (0x180); may emit a request frame (unverified) | **harmless-display** | AppHomeScreen[virtual void QCANControllerListener::run() / void AppClimateModel::setIgnStatus(int)] | AppCamera, AppEngineerMode, AppMPAutoTest, AppProjection, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetDTCRequest` | `(ay) → ay` | 0x18c (waits for reply) | allowlist | DTC test request with a reply (ApplicationManager DtcInterface::DtcTestLVDS_device). | 0x18c (ask) | **comfort** | ApplicationManager[int DtcInterface::DtcTestLVDS_device(int)] | AppEURadio, AppMPAutoTest, AppVH, LocationManager |
| `SetDTCSendMsg` | `(ay)` | 0x18a (fire-and-forget) | allowlist | Reports a head-unit DTC (fault) status to MICOM, which stores it for UDS diagnostic readout. Called by many apps on self-test failures: camera, GPS antenna, BT, radio module, watchdog, projection. | MICOM DTC store (0x18a); no direct bus frame | **comfort** | AppCamera[void AppCameraEngine::setDTCSendMsg(int)]<br>AppEURadio[void RadioDbusMicomCan::sendModuleDTCErrorCheck(quint8)]<br>AppEngineerMode[void AppEngineerModeEngine::startDTCReq(int)]<br>AppProjection[void CEngineMain::onSendDTCMessage()]<br>AppSetup[void AppSettingEngine::doSendDTCMsg()]<br>ApplicationManager[[%1:%2]#]<br>BluetoothHMI[virtual bool IPCInterface::callIPCMethod(const char*, QGenericReturnArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument) / void BluetoothAppEngine::doSendDTCMsg(int)]<br>LocationManager[void LocationManager::setDTCSendMsg(int, int) / void LocationManager::setDTCSendMsgAccel(int, int)]<br>ofonod[[P/MICOM] %s: %s  - retry get_adc_state / [P/MICOM] modem_info.sw_ver:%s]<br>watchdogd[[%s] diagreg = %d] | AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppUpgrade, AppVH, UserProfileManager |
| `SetDVRSInitialRequest` | `()` | 0x18d (fire-and-forget) | allowlist | Initial-state request for the dash-cam (DVRS). No direct caller found. | resync (0x18d) | **harmless-display** | _no caller found_ | AppVH, LocationManager |
| `SetEDTAUXMICSTARTMsg` | `(ay)` | 0x18b (fire-and-forget) | allowlist | End-of-line/diagnostic test: start the AUX/MIC test (ApplicationManager). | 0x18b | **comfort** | ApplicationManager[[%1:%2]#] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetEtcMmCanEnable` | `(ay)` | 0x1b7 (fire-and-forget) | allowlist | Enables/disables MICOM's M-CAN (MM-CAN) participation. AppSetup calls it from mmusSetBlindSpotView. | M-CAN node on/off (0x1b7) | **safety-relevant** | AppSetup[void AppSetting_USMHandle::mmusSetBlindSpotView(int)] |  |
| `SetExtICanTxReq` | `(ay)` | 0x880 (fire-and-forget) | allowlist | Frame TX on I-CAN. The handler REQUIRES exactly 13 bytes. No caller found in firmware. | I-CAN — wire cmd 0x880 | **safety-relevant** | _no caller found_ |  |
| `SetExtMMCanTxReq` | `(ay)` | 0x480 (fire-and-forget) | allowlist | Frame TX on M-CAN. The handler REQUIRES exactly 13 bytes; otherwise it logs 'Data length is not 13' and drops the call. Probably [ID 4B BE][DLC][8 data], for extended IDs. | M-CAN — wire cmd 0x480 | **safety-relevant** | AppCamera[void CAMERA::CInitalData::sendFixedCanSignalByMMUS(QByteArray&, int, int, int)]<br>AppHomeScreen[void AppClimateModel::mmusSetUSMCANMicomRecv2D(int, int, int) / void PHEVHandle::mmusSetChargeAndClimatePHEVCANMicomRecvGeneral(int, int, int)]<br>AppSetup[void AppSetting_USMHandle::USMHandleRequestExternalClockMStatus(int)] | AppEngineerMode, UserProfileManager |
| `SetExternalClockInitialRequest` | `()` | 0x186 (fire-and-forget) | allowlist | Initial-state request for the external (dash) clock (AppSetup/AppHomeScreen USMHandleRequestExternalClockMStatus). | resync (0x186) | **harmless-display** | AppHomeScreen[void AppHomeScreen_NModeHandle::USMHandleRequestExternalClockMStatus(int)]<br>AppSetup[void AppSetting_USMHandle::USMHandleRequestExternalClockMStatus(int)] | AppMPAutoTest, AppVH, LocationManager, UserProfileManager |
| `SetGreenCarInitialRequest` | `(ay)` | 0x182 (fire-and-forget) | allowlist | Initial-state request for EV ('green car') data (PHEVHandle::PHEVHandleSetGreenCarInitialRequest(uchar)). The ay selects the generation/variant. | resync (0x182) | **harmless-display** | AppHomeScreen[void PHEVHandle::PHEVHandleSetGreenCarInitialRequest(unsigned char)] | AppVH, LocationManager |
| `SetLevelGearInitialRequest` | `()` | 0x188 (fire-and-forget) | allowlist | Initial-state request for the gear lever position (AppProjection/LocationManager requestLatestLeverGearInfo). | resync (0x188) | **harmless-display** | AppProjection[void CEngineMain::requestLatestLeverGearInfo()]<br>LocationManager[void LocationManager::requestLatestLeverGearInfo()] | AppMPAutoTest, AppVH |
| `SetLowFuelWarnningRequest` | `()` | 0x187 (fire-and-forget) | allowlist | Low-fuel warning request (ICE nav feature). No direct caller found. | 0x187 | **harmless-display** | _no caller found_ | AppMPAutoTest, AppVH, LocationManager |
| `SetPGSInitialRequest` | `()` | 0x182 (fire-and-forget) | allowlist | Initial-state request for parking guidance (PGS). Shares wire id 0x182 with SetGreenCarInitialRequest. | resync (0x182) | **harmless-display** | _no caller found_ | AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppProjection, AppSetup, AppVH, LocationManager, UserProfileManager |
| `SetSXMRADIOID` | `(ay)` | 0x173 (fire-and-forget) | allowlist | Sets the SiriusXM radio ID (US only). No direct caller found. | 0x173 | **comfort** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppProjection, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetTPIDMsgRequest` | `(ay)` | 0x1b6 (fire-and-forget) | allowlist | Configures the ISO-TP ID used by MICOM (AppSetup mmusSetTPIDMsgRequest(int)). | MICOM config (0x1b6) | **comfort** | AppSetup[void MMUSControl::mmusSetTPIDMsgRequest(int)] | AppHomeScreen, AppMPAutoTest, AppUpgrade, AppVH, LocationManager |
| `SetUSMInitialRequest` | `()` | 0x185 (fire-and-forget) | allowlist | Initial-state request for USM (user-settings) values (AppSetup USMHandleSetUSMInitialRequest). | resync (0x185) | **harmless-display** | AppSetup[void AppSetting_USMHandle::USMHandleSetUSMInitialRequest()] | AppHomeScreen, AppMPAutoTest, AppVH, LocationManager, UserProfileManager |
| `SetVehicleInfoMsg` | `(ay)` | 0x19b (fire-and-forget) | allowlist | Digital key: vehicle-info message (TmsFgApp dksServiceStatus::SetVehicleInfoMsg(int)). | 0x19b | **actuation** | TmsFgApp[void dksServiceStatus::SetVehicleInfoMsg(int)] |  |
| `TestNotifyKeyCCPEvent` | `(ay)` | local | **NONE** | As above, fake CCP (centre controller) key. NO allowlist check. | HU-local only | **harmless-display** | _no caller found_ | AppAutoKey, AppMPAutoTest, AppVH, LocationManager |
| `TestNotifyKeyFrontPannelEvent` | `(ay)` | local | **NONE** | Injects a fake front-panel key event into micommanager's dispatcher (id 0x8370). Re-emitted as the NotifyKey* signal. NO allowlist check. | HU-local only, no CAN | **harmless-display** | _no caller found_ | AppAutoKey, AppMPAutoTest, AppVH, LocationManager |
| `TestNotifyKeyFrontSpecialEvent` | `(ay)` | local | **NONE** | As above, fake special key. NO allowlist check. | HU-local only | **harmless-display** | _no caller found_ | AppMPAutoTest, AppVH, LocationManager |
| `TestNotifyKeyREAREvent` | `(ay)` | local | **NONE** | As above, fake rear key. NO allowlist check. | HU-local only | **harmless-display** | _no caller found_ | AppVH |
| `TestNotifyKeyRRCEvent` | `(ay)` | local | **NONE** | As above, fake rear remote key. NO allowlist check. | HU-local only | **harmless-display** | _no caller found_ | AppAutoKey, AppMPAutoTest, AppVH, LocationManager |
| `TestNotifyKeySWRCEvent` | `(ay)` | local | **NONE** | As above, fake steering-wheel key. NO allowlist check. | HU-local only | **harmless-display** | _no caller found_ | AppAutoKey, AppMPAutoTest, AppVH, LocationManager |

### `/Ihu` — `com.lge.car.micom.ihu` (61 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `SetCameraBrightness` | `(ay)` | 0x1a7 (fire-and-forget) | allowlist | Rear-camera picture brightness (AppCamera). | 0x1a7 | **harmless-display** | AppCamera[void AppCameraEngine::sendPictureValueMicom()] | AppMPAutoTest, AppSetup, LocationManager |
| `SetCameraSetting` | `(ay)` | 0x1ad (fire-and-forget) | allowlist | Keep rear camera on, and similar settings (AppCamera, AppSetup). | 0x1ad | **safety-relevant** | AppCamera[void AppCameraEngine::setKeepRearCameraMicom(bool)]<br>AppSetup[void MMUSControl::mmusSetETCUSMModeSetting(int, bool)] |  |
| `SetControlKeyLock` | `(ay)` | 0x1a4 (fire-and-forget) | allowlist | Hard-key lock (AppSetup mmusSetControlKeylock, ApplicationManager KeyLock). | MICOM (0x1a4) | **comfort** | AppSetup[void MMUSControl::mmusSetControlKeylock(int)]<br>ApplicationManager[[AppManager]isRearMonitorEnable : %1] | AppHomeScreen, AppMPAutoTest, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetControlMicomSleep` | `(ay) → ay` | 0x1a6 (waits for reply) | allowlist | Blocks (0x00) or allows (0x01) MICOM sleep, e.g. during an update (AppUpgrade, AppDMClient). Leaving it blocked drains the 12 V battery. | MICOM power (0x1a6, ask) | **brick-risk** | AppDMClient[[1][DMCL]] | AppMPAutoTest, AppUpgrade, LocationManager |
| `SetControlOtaUpgradeMsg` | `(ay)` | 0x1c0 (fire-and-forget) | allowlist | OTA control message (AppUpgrade). | MICOM (0x1c0) | **brick-risk** | _no caller found_ | AppUpgrade |
| `SetControlTimeFormat` | `(ay)` | 0x1a8 (fire-and-forget) | allowlist | 12/24 h format, relayed to the cluster (AppSetup). | 0x1a8 | **harmless-display** | AppSetup[void MMUSControl::mmusSetControlTimeFormat(int)] | AppHomeScreen, AppMPAutoTest, AppVH, LocationManager, UserProfileManager |
| `SetControlVehicleOtaUpgrade` | `(ay)` | 0x1c2 (fire-and-forget) | allowlist | Vehicle-OTA (other ECUs) control (AppUpgrade). | MICOM→vehicle (0x1c2) | **brick-risk** | _no caller found_ | AppUpgrade |
| `SetCustomSetting` | `(ay)` | 0x1a3 (fire-and-forget) | allowlist | Custom setting (beep etc.). | MICOM NVM (0x1a3) | **comfort** | _no caller found_ | AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppUpgrade, AppVH, LocationManager, UserProfileManager |
| `SetDIDInfo` | `(ay)` | 0x1b0 (fire-and-forget) | allowlist | Writes UDS DID identity data to MICOM: SW version, part number, BT address, GPS firmware, manufacture date and serial. Many apps call it at boot. | MICOM NVM (0x1b0) | **brick-risk** | AppEngineerMode[void AppEngineerModeEngine::setMPpartNumInfo()]<br>AppLauncher[void AskCipherInterface::init()]<br>AppMPAutoTest[[RFT] %s() bcmdhd is found. / bool ATCmdParser::OnReceivedCmdReq(unsigned int, QByteArray)]<br>AppSetup[void MMUSControl::setDIDManufactureDateECUAndSerialNumber()]<br>AppVH[[%1::%2(%3)]  %4]<br>BluetoothHMI[bool CDid::SendBTAddress() / bool CDid::SendDidinformation()]<br>LocationManager[void LocationManager::onSendFrimwareVersion(quint8, quint8, quint8, quint8, quint8, quint8, quint8, quint8)]<br>ofonod[[P/MICOM] No Modem So Send DID with 0x20 / [P/MICOM] nad sw ver. is null, does not sent did nad sw ver] | AppLogExtractor, UserProfileManager |
| `SetDMBCASID` | `(ay)` | 0x1b3 (fire-and-forget) | allowlist | DMB CAS ID (Korea). | MICOM NVM (0x1b3) | **brick-risk** | AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)] | LocationManager |
| `SetDiagAdvanceSeedData` | `(ay)` | 0x1bb (fire-and-forget) | allowlist | Diagnostic 'advanced security' seed/key material (AppLauncher AskCipherInterface::init). | MICOM security (0x1bb) | **brick-risk** | AppLauncher[void AskCipherInterface::init()] |  |
| `SetETCAdmSettingValue` | `(ay)` | 0x193 (fire-and-forget) | allowlist | ADM (auto-dimming?) setting value (AppSetup). | MICOM (0x193) | **comfort** | AppSetup[void MMUSControl::mmusSetAudioVolume(int, QVariant)] |  |
| `SetETCAppBootComplete` | `(ay)` | 0x191 (fire-and-forget) | allowlist | Boot-complete handshake to MICOM (ApplicationManager/AppCamera/AppHomeScreen). | MICOM (0x191) | **comfort** | AppCamera[void AppCameraEngine::SendBootCompleteToMicom()]<br>AppHomeScreen[void AppPHEVModel::mmusSetETCAppBootComplete(unsigned char)]<br>ApplicationManager[[AppManager]isRearMonitorEnable : %1] | AppEngineerMode, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCBTMACAddrStore` | `(ay)` | 0x19f (fire-and-forget) | allowlist | Stores the BT MAC in MICOM. | MICOM NVM (0x19f) | **comfort** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCCPUAliveMsg` | `(ay)` | 0x19a (fire-and-forget) | allowlist | SoC heartbeat to MICOM (ApplicationManager CpuAliveThread). If it stops, MICOM resets the SoC. | MICOM WDT (0x19a) | **brick-risk** | ApplicationManager[CpuAliveThread::run() setCpuAliveInfo()failed!!!] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCCPUBIOSWDTCNTCLR` | `(ay)` | 0x1a0 (fire-and-forget) | allowlist | Clears the CPU BIOS watchdog counter (AppMPAutoTest). | MICOM (0x1a0) | **brick-risk** | AppMPAutoTest[[To Micom] Request Clear WDT Count ---------------->] | AppCamera, AppEngineerMode, AppHomeScreen, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCCPUECALLSTATUS` | `(ay)` | 0x1a2 (fire-and-forget) | allowlist | E-call status (AppStandbyClock returnValue2Micom). | 0x1a2 | **safety-relevant** | AppStandbyClock[void AppStandbyClockEngine::returnValue2Micom(int)] | AppMPAutoTest, AppMediaPlayer, AppUpgrade, LocationManager |
| `SetETCCPUWDTReset` | `(ay) → ay` | 0x1aa (waits for reply) | **NONE** | CPU watchdog reset. NO allowlist check. | MICOM WDT (0x1aa, ask) | **brick-risk** | _no caller found_ | AppEngineerMode, AppMPAutoTest, LocationManager |
| `SetETCEmergencyConditionMsg` | `(ay)` | 0x19c (fire-and-forget) | allowlist | Emergency-condition (e-call) message. | MICOM (0x19c) | **safety-relevant** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCFactorySetting` | `(ay)` | 0x192 (fire-and-forget) | allowlist | Factory reset of MICOM-held settings (AppSetup 'reset all', AppEngineerMode/AppMPAutoTest requestFactoryResetMicom). | MICOM NVM (0x192) | **brick-risk** | AppEngineerMode[void SystemProxyMethodEng::requestFactoryResetMicom()]<br>AppMPAutoTest[void SystemProxyMethod::requestFactoryResetMicom()]<br>AppSetup[void MMUSControl::mmusSetETCFactorySetting(int)] | AppCamera, AppHomeScreen, AppMediaPlayer, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCGUIMode` | `(ay)` | 0x190 (fire-and-forget) | allowlist | Stores the last GUI mode (ApplicationManager). | MICOM (0x190) | **comfort** | ApplicationManager[[%1] LastGuiMode : %2] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCLanguageInfoSet` | `(ay)` | 0x197 (fire-and-forget) | allowlist | Language to MICOM, which relays it to the cluster (AppSetup/AppStandbyClock mmusLanguageInfo). | MICOM→CAN (0x197) | **harmless-display** | AppSetup[void MMUSControl::mmusLanguageInfo(int)]<br>AppStandbyClock[void MMUSControl::mmusLanguageInfo(int)] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCMPAUTOModeTestMsg` | `(ay)` | 0x19b (fire-and-forget) | allowlist | Factory MP auto-test message. Shares wire id 0x19b with SetVehicleInfoMsg. | 0x19b | **comfort** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCMainChannelVolumeKeyLock` | `(ay)` | 0x1ae (fire-and-forget) | allowlist | Volume-key lock. No caller found. | 0x1ae | **comfort** | _no caller found_ |  |
| `SetETCNaviSCCDataSend` | `(ay)` | 0x199 (fire-and-forget) | allowlist | Navigation map data for map-based smart cruise control (NSCC). | MICOM→CAN (0x199) | **safety-relevant** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCOptionSet` | `(ay) → ay` | 0x9999 (waits for reply) | allowlist | Option set. Wire id is the placeholder 0x9999 and it uses a delayed reply, so the call is probably a dead stub. | 0x9999 | **brick-risk** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCSleepConfirm` | `(ay)` | 0x194 (fire-and-forget) | allowlist | Confirms the sleep request so MICOM can power the SoC down (ApplicationManager SleepInterface). | MICOM power FSM (0x194) | **brick-risk** | ApplicationManager[SleepInterface::writeFile( [%1] Error not open] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetETCUSMMode` | `(ay)` | 0x196 (fire-and-forget) | allowlist | USM-mode setting, e.g. camera/radio USM values (AppSetup mmusSetETCUSMModeSetting, AppEURadio). | MICOM (0x196) | **comfort** | AppEURadio[void EURadioEngManager::setUSMSettingValue(quint8)]<br>AppSetup[void MMUSControl::mmusSetETCUSMModeSetting(int, bool)] |  |
| `SetEtcNaviOutermostRegion` | `(ay)` | 0x1c3 (fire-and-forget) | allowlist | Navigation outermost-region (country) code. No caller found. | 0x1c3 | **comfort** | _no caller found_ |  |
| `SetHWBTPowerControl` | `(ay)` | 0x169 (fire-and-forget) | allowlist | BT chip power. | MICOM (0x169) | **comfort** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWCameraPowerControl` | `(ay)` | 0x167 (fire-and-forget) | allowlist | Rear-camera power (AppCamera ControlDirectCamPower). | MICOM (0x167) | **safety-relevant** | AppCamera[void AppCameraEngine::ControlDirectCamPower(bool)] | AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWDiscIndicationLEDControl` | `(ay)` | 0x168 (fire-and-forget) | allowlist | Disc LED. | MICOM (0x168) | **harmless-display** | AppMPAutoTest[[Disc] LED Lamp OFF ----------------> / [Disc] LED Lamp ON ---------------->]<br>AppMediaPlayer[void ExtDBusInterface::setHWDiscIndicationLEDControl(const bool&)] | AppCamera, AppEngineerMode, AppHomeScreen, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWFanControl` | `(ay)` | 0x163 (fire-and-forget) | allowlist | Head-unit cooling-fan control. | MICOM (0x163) | **comfort** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWLCDBackLightControl` | `(ay)` | 0x161 (fire-and-forget) | allowlist | Head-unit LCD backlight on/off (ApplicationManager DHAVN_PowerManager). | MICOM GPIO (0x161) | **comfort** | ApplicationManager[[%1] LastGuiMode : %2 / [AppManager]rearLeft : %1 / rearRight[%2]] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWLCDPWMControl` | `(ay)` | 0x162 (fire-and-forget) | allowlist | Head-unit LCD brightness PWM (AppSetup mmusSendDisplay). | MICOM (0x162) | **harmless-display** | AppMediaPlayer[void ClusterWorker::sendClusterOpState(bool) / void ClusterWorker::sendClusterOpState(int, int, int, int) / void ClusterWorker::sendClusterTpMessage(int, QString)]<br>AppSetup[void MMUSControl::mmusSendDisplay(int, QVariant)] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWLcdThemaInfoControl` | `(ay) → ay` | 0x16e (waits for reply) | allowlist | Display theme info (AppSetup/UserProfileManager). | MICOM (0x16e, ask) | **harmless-display** | AppSetup[void MMUSControl::mmusSetHWLcdThemaInfoControl(int)]<br>UserProfileManager[void MMUSControl::mmusSetHWLcdThemaInfoControl(int)] |  |
| `SetHWMicControl` | `(ay)` | 0x165 (fire-and-forget) | allowlist | Microphone power/path (BT hands-free, TMS e-call). | MICOM (0x165) | **comfort** | BluetoothHMI[void BluetoothAppEngine::setHWMicControl(bool)]<br>TmsFgApp[void phoneDbusMicom::setHWMicControl(bool)] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWPeripheralPowerControl` | `(ay)` | 0x1a1 (fire-and-forget) | allowlist | Peripheral power rails. | MICOM (0x1a1) | **brick-risk** | _no caller found_ | AppMPAutoTest, AppMediaPlayer, AppUpgrade, LocationManager |
| `SetHWPeripheralReset` | `(ay)` | 0x164 (fire-and-forget) | **NONE** | Resets a peripheral or the whole head unit. The first byte selects the target: AppUpgrade 0x00 = system reboot; modem_fw_updater 0x05,0x00 = modem. Also camera/DAB/modem resets. NO allowlist check. | MICOM reset lines (0x164) | **brick-risk** | AppCamera[void AppCameraEngine::sendCameraResetMicom()]<br>AppEURadio[void DABAppEngine::reqModuleResetEvent()]<br>AppEngineerMode[void EngAutoTestRefactor::resetSystem() / void SystemProxyMethodEng::resetSystem()]<br>AppMPAutoTest[void SystemProxyMethod::resetSystem()]<br>AppSetup[void MMUSControl::mmusSetSysFactoryModeSetEng(bool)]<br>ApplicationManager[[%1] LastGuiMode : %2]<br>NotificationManager[void AppSystemPopupEngine::requestReboot()]<br>TmsFgApp[void AppGlobalParam::StartModemResetOnce()]<br>TmsGuiApp[void TmsEngModel_Status_Info::setRecordModemSound(bool)]<br>ofonod[[P/LGEIVI] reset case : Modem Reset (cnt=%d) / [P/UDEV] Modem HW Reset] | AppHomeScreen, AppMediaPlayer, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWPowerKeyControl` | `(ay)` | 0x160 (fire-and-forget) | allowlist | Head-unit power-key behaviour (enable/disable, AppSetup mmusSetHWPowerKeyControl / ApplicationManager key lock). | MICOM (0x160) | **comfort** | AppSetup[void MMUSControl::mmusSetHWPowerKeyControl(int)]<br>ApplicationManager[[AppManager]KeyLock] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetHWRTCSet` | `(ay)` | 0x166 (fire-and-forget) | allowlist | Sets MICOM's RTC. | MICOM (0x166) | **comfort** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, TimeManager, UserProfileManager, micom_fw_updater |
| `SetHwLcd2SensorNotSupportPwmControl` | `(ay)` | 0x16d (fire-and-forget) | allowlist | Display brightness, no light sensor (AppSetup). | MICOM (0x16d) | **harmless-display** | AppSetup[void MMUSControl::mmusSetHwLcd2SensorNotSupportPwmControl(int, QVariant)] | UserProfileManager |
| `SetHwLcd2SensorSupportPwmControl` | `(ay)` | 0x16c (fire-and-forget) | allowlist | Display brightness curve, sensor-equipped variant (AppSetup). | MICOM (0x16c) | **harmless-display** | AppSetup[void MMUSControl::mmusSetHwLcd2SensorSupportPwmControl(QByteArray) / void MMUSControl::mmusSetHwLcd2SensorSupportPwmControl(int, QVariant, QVariant, QVariant, QVariant)] | UserProfileManager |
| `SetMMCANEnable` | `(ay)` | 0x1a9 (fire-and-forget) | allowlist | Enables/disables MICOM's MM-CAN (multimedia CAN) node. | M-CAN on/off (0x1a9) | **safety-relevant** | _no caller found_ | AppMPAutoTest, LocationManager |
| `SetMainImageUpgrade` | `(ay)` | 0x198 (fire-and-forget) | allowlist | Tells MICOM that a main-image (SoC) upgrade is in progress (AppUpgrade). | MICOM (0x198) | **brick-risk** | _no caller found_ | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetRecoveryMode` | `(ay)` | 0x1ab (fire-and-forget) | allowlist | Puts the unit into recovery mode on the next boot. | MICOM boot flag (0x1ab) | **brick-risk** | _no caller found_ | AppMPAutoTest, AppUpgrade, LocationManager |
| `SetSYSVariantOptionSet` | `(ay) → ay` | 0x101 (waits for reply) | allowlist | Writes variant coding (vehicle options), EOL only (AppMPAutoTest). | MICOM NVM (0x101, ask) | **brick-risk** | AppMPAutoTest[bool ATCmdParser::OnReceivedCmdReq(unsigned int, QByteArray)] | AppCamera, AppEngineerMode, AppHomeScreen, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, LocationManager, UserProfileManager, micom_fw_updater |
| `SetScheduledUpdateInfo` | `(ay) → ay` | 0x1a5 (waits for reply) | allowlist | Schedules an OTA wake-up time in MICOM (AppDMClient setMicomReserveTime / cancelScheduledUpdateTime). | MICOM RTC alarm (0x1a5, ask) | **brick-risk** | AppDMClient[void AppDMClientEngine::cancelScheduledUpdateTime() / void SystemInfo::setMicomReserveTime(int)] | AppMPAutoTest, AppUpgrade, LocationManager |
| `SetSecureMode` | `(ay)` | 0x1ac (fire-and-forget) | **NONE** | Secure/debug mode flag (AppMPAutoTest only). NO allowlist check. | MICOM NVM (0x1ac) | **brick-risk** | AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)] | AppEngineerMode, LocationManager |
| `SetSerialNumber` | `(ay)` | 0x1b2 (fire-and-forget) | allowlist | Unit serial number (AppMPAutoTest). | MICOM NVM (0x1b2) | **brick-risk** | AppMPAutoTest[bool ATCmdParser::OnReceivedCmdReq(unsigned int, QByteArray)] | LocationManager |
| `SetSettingValueStatusMsg` | `(ay)` | 0x19d (fire-and-forget) | allowlist | Settings status (ApplicationManager). | 0x19d | **comfort** | ApplicationManager[[%1] LastGuiMode : %2] | AppCamera, AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppUpgrade, AppVH, BluetoothHMI, LocationManager, UserProfileManager, micom_fw_updater |
| `SetSysDebuggingMode` | `(ay)` | 0x107 (fire-and-forget) | **NONE** | Debugging-mode flag in MICOM (ApplicationManager). NO allowlist check. | MICOM NVM (0x107) | **brick-risk** | ApplicationManager[MicomInterfaceM::askSettingInfoValue():iface is VALID] |  |
| `SetSysDspTypeReset` | `(ay)` | 0x106 (fire-and-forget) | allowlist | DSP type reset (EngineerMode). | 0x106 | **brick-risk** | _no caller found_ | AppEngineerMode |
| `SetSysFactoryModeSetEng` | `(ay)` | 0x104 (fire-and-forget) | allowlist | Factory/user mode switch (AppEngineerMode setUserMode, AppSetup). This is what the 'Switching to user mode' modal waits on. | MICOM NVM (0x104) | **brick-risk** | AppEngineerMode[void EngAutoTestRefactor::setUserMode(int)]<br>AppMPAutoTest[[RFT] %s() bcmdhd is found.]<br>AppSetup[void MMUSControl::mmusSetCameraSetting(bool)] | AppHomeScreen |
| `SetSysPartNumberInfo` | `(ay)` | 0x102 (fire-and-forget) | allowlist | Part number (AppMPAutoTest). | MICOM NVM (0x102) | **brick-risk** | AppMPAutoTest[void ATCmdParser::ReqKeyboardVersion()] | LocationManager |
| `SetSysUPMSet` | `(ay) → ay` | 0x103 (waits for reply) | allowlist | UPM (user profile memory) slot select/set (UserProfileManager, AppStandbyClock, TmsFgApp, TmsRemoteApp). | MICOM (0x103, ask) | **comfort** | AppStandbyClock[void MMUSControl::mmusSetSysUPMSet(int)]<br>TmsFgApp[[%1] sendSetSysUPMSet to: %2]<br>TmsRemoteApp[[SVN]Current Vehicle Status Send Fail(No Service) PSVN[%d]]<br>UserProfileManager[void MMUSControl::mmusSetSysUPMSet(int)] |  |
| `SetSysUpmReset` | `(ay) → ay` | 0x105 (waits for reply) | allowlist | UPM reset (AppSetup). | MICOM (0x105, ask) | **comfort** | AppSetup[void MMUSControl::mmusSetSysUpmReset(int, int)] |  |
| `SetTraceDate` | `(ay)` | 0x1b1 (fire-and-forget) | allowlist | Factory trace date (AppMPAutoTest). | MICOM NVM (0x1b1) | **brick-risk** | AppMPAutoTest[bool ATCmdParser::OnReceivedCmdReq(unsigned int, QByteArray)] | LocationManager |
| `SetUpdateTouchICControl` | `(ay) → ay` | 0x16a (waits for reply) | allowlist | Touch-IC firmware update / raw-data mode (AppEngineerMode reqTouchRawData). | MICOM (0x16a, ask) | **brick-risk** | AppEngineerMode[void SysInfoEng::reqTouchRawData(int)]<br>AppMPAutoTest[[RFT] %s() bcmdhd is found.] |  |
| `SetValetModeSet` | `(ay)` | 0x195 (fire-and-forget) | allowlist | Valet mode on/off (AppStandbyClock setValetToMicom). MICOM may broadcast the state on CAN. | MICOM (0x195) | **comfort** | AppStandbyClock[void AppStandbyClockEngine::setValetToMicom(int)] |  |
| `SetVolumeTuneKeySwapCtrl` | `(ay) → ay` | 0x1af (waits for reply) | allowlist | Swaps the volume and tune knobs (AppSetup). | 0x1af (ask) | **comfort** | AppSetup[void MMUSControl::mmusSetVolumeTuneKeySwapCtrl(int, int&)] |  |

### `/Tmu` — `com.lge.car.micom.tmu` (13 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `SetTMUAppBootComplete` | `(ay)` | 0x144 (fire-and-forget) | allowlist | TMS boot-complete handshake (TmsFgApp). | 0x144 | **comfort** | TmsFgApp[[TMS_VRM]  / void MainDbusMgr::notifyBootComplete(char)] | AppHomeScreen, AppMPAutoTest, AppSetup, AppUpgrade, AppVH |
| `SetTMUDIAGVINInform` | `()` | 0x14c (fire-and-forget) | allowlist | VIN to MICOM/TMU (MOFManager). | 0x14c | **comfort** | MOFManager[[%s : %d][%s] elapsed time %d msec / [%s : %d][%s] fail to make Method Msg / [%s : %d][%s] use default sig name: %s] | AppMPAutoTest, AppUpgrade |
| `SetTMUOBCWakeUp` | `(ay)` | 0x146 (fire-and-forget) | allowlist | Wakes the on-board charger (IG3 request) for remote charging/climate. TmsRemoteApp pairs it with HU_IG3_REQUEST 0x174 (gen2) / 0x4F1 (gen3). | CAN wake (0x146) | **actuation** | AppMPAutoTest[[RFT] %s() bcmdhd is found. / bool ATCmdParser::OnReceivedCmdReq(unsigned int, QByteArray)]<br>TmsRemoteApp[[DBUS]systembus create ok / [OBC_WakeUP]MCAN_2GEN_HU_IG3_REQUEST_OFF(0x0174) OFF / [OBC_WakeUP]MCAN_3GEN_HU_IG3_REQUEST_OFF(0x04F1) OFF] | AppUpgrade |
| `SetTMUProvisionInfo` | `(ay)` | 0x141 (fire-and-forget) | allowlist | Telematics provisioning state (TmsFgApp, e.g. 'NA Deprovisioned'). | MICOM NVM (0x141) | **comfort** | TmsFgApp[[ ProvisionApp ][%1] To MICOM, NA Deprovisioned] | AppHomeScreen, AppMPAutoTest, AppSetup, AppUpgrade, AppVH |
| `SetTMURemoteCANWakeUp` | `(ay)` | 0x145 (fire-and-forget) | allowlist | Wakes the vehicle CAN network for a remote service (TmsRemoteApp SetActionList, TmsFgApp dksServiceManager::tryCANwakeup). | CAN wake (0x145) | **actuation** | TmsFgApp[void dksServiceManager::tryCANwakeup(bool)]<br>TmsRemoteApp[[RSC]SetActionList() ActionList[%x]] | AppMPAutoTest, AppUpgrade |
| `SetTMUServiceControl` | `(ay)` | 0x140 (fire-and-forget) | allowlist | Telematics service control. TmsRemoteApp uses it for 'Micom Sleep Block ON/OFF' while a remote service runs; TmsFgApp uses it for provisioning and stolen-vehicle tracking start/stop. | MICOM power/TMU (0x140) | **actuation** | TmsFgApp[[ ProvisionApp ][%1] FirstID : 0x02(fixed) / int svrAppMgmntC::getSvrmode() / void phoneDbusMicom::setTMUServiceControl(char, char)]<br>TmsRemoteApp[[RSC]SetActionList() ActionList[%x] / [StopLamp]ExtLamp_StpLmpLftOpnSta[%d], Lamp_StpLmpLftOpnSta[%d] / [TMU_01_200MS]climate cancel] | AppHomeScreen, AppMPAutoTest, AppSetup, AppUpgrade, AppVH |
| `SetTMUVCRMRequest` | `(ay)` | 0x143 (fire-and-forget) | allowlist | VCRM diagnostic gather: sends UDS SID/sub-function (tpId, sel, sid, subfunc) to ECUs through MICOM (TmsVcrmApp). | UDS over CAN (0x143) | **safety-relevant** | TmsVcrmApp[[mic][%1]Send Data : %2 / [mic][%1]tpId : %2 sel : %3, sid : %4, subfunc1 : %5, subfunc2 : %7] | AppHomeScreen, AppMPAutoTest, AppSetup, AppUpgrade, AppVH |
| `SetTMUVRMRequest` | `(ay)` | 0x142 (fire-and-forget) | allowlist | Vehicle-relationship-management data request (TmsFgApp/TmsVcrmApp): MICOM gathers ECU data. | MICOM→diag (0x142) | **comfort** | TmsFgApp[void bus_MMUSMgr::SetTMUVRMRequest(unsigned int, char)]<br>TmsVcrmApp[[mic][%1]Send Data : %2] | AppHomeScreen, AppMPAutoTest, AppSetup, AppUpgrade, AppVH |
| `SetTmuAvoidExtDiagByVcrm` | `(ay)` | 0x14d (fire-and-forget) | allowlist | Blocks external diagnostics while VCRM runs (TmsVcrmApp). | 0x14d | **safety-relevant** | TmsVcrmApp[[mic][%1]Send Data : %2] |  |
| `SetTmuBattSocShutDownRequest` | `(ay)` | 0x148 (fire-and-forget) | allowlist | Shutdown on low 12 V SoC (TmsRemoteApp). | MICOM power (0x148) | **actuation** | TmsRemoteApp[[BOOT]request ROA OFF default signal / [BOOT]start watchsigal / [EVC][%d] service end] | AppUpgrade |
| `SetTmuPowerConditionRequest` | `(ay)` | 0x14f (fire-and-forget) | allowlist | Power-condition query/request (TmsFgApp/TmsVcrmApp). | 0x14f | **comfort** | TmsFgApp[void bus_MMUSMgr::SetTmuPowerConditionRequest()]<br>TmsVcrmApp[[mic][%1]] |  |
| `SetTmuShutDownReqeust` | `(ay)` | 0x147 (fire-and-forget) | allowlist | TMU shutdown request at the end of a remote service (TmsRemoteApp). | MICOM power (0x147) | **actuation** | TmsRemoteApp[[BOOT]request ROA OFF default signal / [BOOT]start watchsigal / [EVC][%d] service end] | AppUpgrade |
| `TestNotifyTMURMKEYEvent` | `(ay)` | local | **NONE** | Injects a fake TMU remote-key event locally. NO allowlist check. | HU-local | **harmless-display** | _no caller found_ | AppUpgrade |

### `/Eng` — `com.lge.car.micom.eng` (24 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `SetAMPUpgrade` | `(ay)` | 0x657 (fire-and-forget) | allowlist | External amplifier firmware upgrade. | 0x657 | **brick-risk** | _no caller found_ | AppMPAutoTest |
| `SetDiagnosticInfoRequest` | `(ay)` | 0x610 (fire-and-forget) | allowlist | Radio/tuner diagnostic info request (AppEURadio). | 0x610 | **comfort** | AppEURadio[void RadioDbusMicomEng::sendDBusMessage(int, QByteArray)] | AppMPAutoTest, micom_fw_updater |
| `SetDisPlayRheostatValueCtrl` | `(ay) → ay` | 0x675 (waits for reply) | allowlist | Rheostat (illumination) value. | 0x675 (ask) | **harmless-display** | _no caller found_ | AppEngineerMode |
| `SetDisPlayUserSettingValueCtrl` | `(ay) → ay` | 0x676 (waits for reply) | allowlist | Display user-setting value. | 0x676 (ask) | **harmless-display** | _no caller found_ | AppEngineerMode |
| `SetEngineerModeCameraBrightness` | `(ay)` | 0x673 (fire-and-forget) | allowlist | Camera/LCD brightness from engineering mode or camera. | 0x673 | **harmless-display** | AppCamera[void AppCameraEngine::sendLCDBrightValueMicom(bool) / void AppCameraEngine::setCameraModetoMicom(int)]<br>AppSetup[void AppSetting_ModelUsm::SetEngineerModeCameraBrightness(int)] |  |
| `SetEnginnerModeEntryCheck` | `(ay) → ay` | 0x662 (waits for reply) | allowlist | Engineering-mode entry check (AppSetup). | 0x662 (ask) | **comfort** | AppSetup[bool AppSetting_Model::isWifiChipsetSupport()] |  |
| `SetFMQualityWeightSet` | `(ay) → ay` | 0x632 (waits for reply) | allowlist | FM quality weights. | 0x632 (ask) | **comfort** | _no caller found_ | AppEURadio, AppMPAutoTest, micom_fw_updater |
| `SetHDRadioEngineerModeCommand` | `(ay)` | 0x622 (fire-and-forget) | allowlist | HD-radio engineering command. | 0x622 | **comfort** | _no caller found_ | AppEURadio, AppMPAutoTest, micom_fw_updater |
| `SetKeyPWMTest` | `(ay) → ay` | 0x671 (waits for reply) | allowlist | Key back-light PWM test. | 0x671 (ask) | **harmless-display** | _no caller found_ | AppEngineerMode |
| `SetMPAutoTestModeCtrl` | `(ay)` | 0x640 (fire-and-forget) | allowlist | Factory auto-test mode (AppMPAutoTest). | 0x640 | **brick-risk** | AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)] | AppEURadio, micom_fw_updater |
| `SetMPAutoTestVolumeCtrl` | `(ay) → ay` | 0x641 (waits for reply) | allowlist | Factory test volume. | 0x641 (ask) | **comfort** | _no caller found_ | AppMPAutoTest |
| `SetMPModeInfoRequest` | `(ay) → ay` | 0x660 (waits for reply) | allowlist | MP (factory) mode info / steering-wheel mode (AppEngineerMode). | 0x660 (ask) | **brick-risk** | AppEngineerMode[[After setMPMode] AccMode :  / [After setSteerWheelMode] AccMode : ] | AppMPAutoTest |
| `SetMsgSelfEPV` | `(ay) → ay` | 0x602 (waits for reply) | allowlist | MICOM self-flash step: EPV. | 0x602 (ask) | **brick-risk** | _no caller found_ | AppMPAutoTest, micom_fw_updater |
| `SetMsgSelfErase` | `(ay) → ay` | 0x603 (waits for reply) | allowlist | MICOM self-flash: ERASE. | 0x603 (ask) | **brick-risk** | _no caller found_ | AppMPAutoTest, micom_fw_updater |
| `SetMsgSelfGO` | `(ay) → ay` | 0x601 (waits for reply) | allowlist | MICOM self-reprogramming: enter bootloader (micom_fw_updater). | MICOM flash (0x601, ask) | **brick-risk** | _no caller found_ | AppMPAutoTest, micom_fw_updater |
| `SetMsgSelfProgEnd` | `(ay) → ay` | 0x605 (waits for reply) | allowlist | MICOM self-flash: end. | 0x605 (ask) | **brick-risk** | _no caller found_ | AppMPAutoTest, micom_fw_updater |
| `SetMsgSelfProgram` | `(ay) → ay` | 0x604 (waits for reply) | allowlist | MICOM self-flash: PROGRAM block. | 0x604 (ask) | **brick-risk** | _no caller found_ | AppMPAutoTest, micom_fw_updater |
| `SetMsgSelfReset` | `(ay) → ay` | 0x606 (waits for reply) | allowlist | MICOM self-flash: reset. | 0x606 (ask) | **brick-risk** | _no caller found_ | AppMPAutoTest, micom_fw_updater |
| `SetRadioAntennaSet` | `(ay) → ay` | 0x620 (waits for reply) | allowlist | Antenna setup (engineering). | 0x620 (ask) | **comfort** | _no caller found_ | AppEURadio, AppMPAutoTest, micom_fw_updater |
| `SetSaturnGpioCtrl` | `(ay) → ay` | 0x608 (waits for reply) | allowlist | HD-radio (Saturn) chip GPIO, used while flashing (hdradio_fw_updater). | 0x608 (ask) | **brick-risk** | hdradio_fw_updater[[Read Firmware] flash header[%d] = %x(hex) / [SPI TEST] transfer tx len=%d] | AppMPAutoTest |
| `SetSoundSrcScaleCtrl` | `(ay)` | 0x666 (fire-and-forget) | allowlist | Per-source audio scaling (factory). | 0x666 | **comfort** | AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)] | AppEngineerMode |
| `SetSubTunerCommand` | `(ay) → ay` | 0x624 (waits for reply) | allowlist | Sub-tuner command (AppEURadio DAB). | 0x624 (ask) | **comfort** | AppEURadio[void RadioDbusMicomEng::sendDBusMessage(int, QByteArray)] | AppMPAutoTest |
| `SetSubTunerFreqSet` | `(ay) → ay` | 0x631 (waits for reply) | allowlist | Sub-tuner frequency. | 0x631 (ask) | **comfort** | _no caller found_ | AppEURadio, AppMPAutoTest, micom_fw_updater |
| `TestNotifyMPAutoModeTestEvent` | `(ay)` | local | **NONE** | Injects a fake MP-auto-test event locally. NO allowlist check. | HU-local | **harmless-display** | _no caller found_ |  |

### `/com/lge/car/micom` — `com.lge.car.micom.audio` (10 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `SetAudioClusterAnimationCtrl` | `(ay) → ay` | 0x11a (waits for reply) | allowlist | Welcome/goodbye sound synchronised with the cluster animation (ApplicationManager). | 0x11a (ask) | **harmless-display** | ApplicationManager[2finished(int, int, QProcess::ExitStatus)] |  |
| `SetAudioLastMemory` | `(ay) → ay` | 0x119 (waits for reply) | allowlist | Audio last memory. | 0x119 (ask) | **comfort** | _no caller found_ | AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppVH, BluetoothHMI, libStatusbar.so.1.0.0 |
| `SetAudioMainCHChange` | `(ay)` | 0x110 (fire-and-forget) | allowlist | Switches the main audio channel/source (AudioManager routing plugin, ApplicationManager). | MICOM audio DSP (0x110) | **comfort** | AppMPAutoTest[[RFT] %s() bcmdhd is found.]<br>ApplicationManager[1onFinishedSlot(int, int, QProcess::ExitStatus) / 2finished(int, int, QProcess::ExitStatus) / AudioController::SetAudioMainCHChange(): Audio[%1] mute[%2]]<br>libPluginRoutingInterfaceDbus.so[CAmRoutingSenderDbus::getListEarlyAudio return( / CAmRoutingSenderDbus::getSysBootMode return(] | AppEngineerMode, AppHomeScreen, AppMediaPlayer, AppSetup, AppStandbyClock, AppVH, BluetoothHMI, libStatusbar.so.1.0.0 |
| `SetAudioMixingCHChange` | `(ay)` | 0x112 (fire-and-forget) | allowlist | Mixing channel: navigation prompt, CarPlay bell (AudioManager, AppProjection). | 0x112 | **comfort** | AppMPAutoTest[bool ATCmdParser::OnReceivedCmdReq(unsigned int, QByteArray)]<br>AppProjection[[[%1]] Request CarPlay Alert Audio : CPBell]<br>ApplicationManager[MicomInterfaceM::SetAudioMixingCHChange():iface is VALID]<br>libPluginRoutingInterfaceDbus.so[CAmRoutingSenderDbus::getListEarlyAudio return( / CAmRoutingSenderDbus::getSysBootMode return(] | AppEngineerMode, AppHomeScreen, AppMediaPlayer, AppSetup, AppStandbyClock, AppVH, BluetoothHMI, libStatusbar.so.1.0.0 |
| `SetAudioMute` | `(ay) → ay` | 0x116 (waits for reply) | allowlist | Mute. | 0x116 (ask) | **comfort** | AppHomeScreen[AppHomeModel::instance()->audioID(): ]<br>AppMPAutoTest[bool ATCmdParser::OnReceivedCmdReq(unsigned int, QByteArray)]<br>AppMediaPlayer[void MMUSController::mainMuteRequest(bool)]<br>AppProjection[void CEngineMain::onSetAAAudioMute(bool)]<br>BluetoothHMI[virtual bool IPCInterface::callIPCMethod(const char*, QGenericReturnArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument, QGenericArgument)]<br>libPluginRoutingInterfaceDbus.so[CAmRoutingSenderDbus::getListEarlyAudio return( / CAmRoutingSenderDbus::getSysBootMode return(]<br>libplayerengine_player.so[[%s:%d][%s] SetAudioMute / [%s:%d][%s] req-mute:%d] | AppEURadio, AppSetup, AppStandbyClock, AppVH, libStatusbar.so.1.0.0, libplayerengine_dbus.so |
| `SetAudioSetup` | `(ay)` | 0x114 (fire-and-forget) | allowlist | EQ/balance/fader/sound settings. | 0x114 | **comfort** | AppHomeScreen[void MMUSControl::mmusSetAudioSetup(int, QVariant)]<br>AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)]<br>AppSetup[void MMUSControl::mmusSetAudioSetup(int, QVariant)]<br>BluetoothHMI[void IPC::AudioIPCHKMCPremium::sendSound(int, QVariant)] | AppEngineerMode, AppMediaPlayer, AppStandbyClock, AppVH, ApplicationManager, libStatusbar.so.1.0.0 |
| `SetAudioSpeakerCtrl` | `(ay)` | 0x118 (fire-and-forget) | allowlist | Speaker control. | 0x118 | **comfort** | _no caller found_ | AppHomeScreen, AppMPAutoTest, AppMediaPlayer, AppSetup, AppStandbyClock, AppVH, BluetoothHMI, libStatusbar.so.1.0.0 |
| `SetAudioVolume` | `(ay)` | 0x113 (fire-and-forget) | allowlist | Volume. | 0x113 | **comfort** | AppHomeScreen[void MMUSControl::mmusSetAudioVolume(int, QVariant)]<br>AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)]<br>AppMediaPlayer[bool ExtDBusInterface::mmusSetVolume(unsigned char, unsigned char)]<br>AppProjection[void CEngineMain::controlAudioVolume(quint8, quint8)]<br>AppSetup[void MMUSControl::setDIDManufactureDateECUAndSerialNumber()]<br>BluetoothHMI[unsigned char CDid::GetVolume() / void IPC::AudioIPCHKMCPremium::setMicGain(uchar)]<br>TmsFgApp[void phoneDbusMicom::setAudioVolumeControl(char, char)]<br>libPluginRoutingInterfaceDbus.so[CAmRoutingSenderDbus::getListEarlyAudio return( / CAmRoutingSenderDbus::getSysBootMode return(]<br>libplayerengine_player.so[[%s:%d][%s] SetAudioVolume / [%s:%d][%s] req-audio-volume:%lf]<br>ofonod[[P/NTC] system function failed unknown error] | AppStandbyClock, AppVH, libStatusbar.so.1.0.0, libplayerengine_dbus.so |
| `SetBeepPlay` | `(ay)` | 0x115 (fire-and-forget) | allowlist | Plays a beep (UI click etc.). | 0x115 | **harmless-display** | AppCamera[virtual void AppCameraEngine::slotNotifyCustomSettingChanged(QByteArray) / void AppCameraEngine::PlayAudioBeep() / void AppRSPAModel::mmusSetBeepPlay()]<br>AppEURadio[[requestPlayAudioBeep] valid = %1]<br>AppHomeScreen[void AppHomeEngine::mmusSetBeepPlay(bool) / void AppHomeEngine::onClickQuietMode() / void AppPHEVModel::mmusSetBeepPlay()]<br>AppMediaPlayer[void ClusterWorker::sendClusterOpState(bool) / void ClusterWorker::sendClusterOpState(int, int, int, int) / void ClusterWorker::sendClusterTpMessage(int, QString)]<br>AppOSDManager[void AppOSDEngine::setBeepSound(bool)]<br>AppProjection[int CEngineMain::ControllPlaybackFromAssistant(int) / void CEngineMain::onBTAuthenticationResultFromCtrl(bool) / void CQmlView::initWM()]<br>AppSetup[MMUSControl::mmusSetBeepPlay(bool, bool)::<lambda()> / void MMUSControl::mmusSetAudioBeepPlay() / void MMUSControl::setDIDManufactureDateECUAndSerialNumber()]<br>AppStandbyClock[void MMUSControl::mmusSetBeepPlay(bool, int)]<br>AppVH[[%1::%2(%3)]  %4]<br>ApplicationManager[[AppManager]isRearMonitorEnable : %1]<br>BluetoothHMI[void IPC::AudioIPCHKMCPremium::setBeepPlay() / void IPC::AudioIPCHKMCPremium::setBeepPlayKeyPad()]<br>NotificationManager[void AppSystemPopupEngine::setBeepSound(bool)]<br>TmsGuiApp[static void AppEngine_Views::SOUND_BEEP_PLAY(QVariant, int)]<br>libStatusbar.so.1.0.0[void AppStatusbarEngine::setBeepSound(bool)] | AppEngineerMode, AppMPAutoTest, AppUpgrade, libAssistantWindow.so.1.0.0, libKeyboard.so |
| `SetCurrentModeVolume` | `(ay)` | 0x117 (fire-and-forget) | allowlist | Volume for the current mode (factory). | 0x117 | **comfort** | AppMPAutoTest[void MMUSControl::Response_AskVariantCoding(QDBusPendingCallWatcher*)] |  |

### `/Hdr` — `com.lge.car.micom.hdr` (5 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `SetHDRAECommand` | `(ay)` | 0x155 (fire-and-forget) | allowlist | HD Radio AE command. No caller found. | 0x155 | **comfort** | _no caller found_ |  |
| `SetHDROptionSet` | `(ay)` | 0x152 (fire-and-forget) | allowlist | HD Radio options. | 0x152 | **comfort** | _no caller found_ | AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppSetup |
| `SetHDRSignalReAquire` | `(ay)` | 0x154 (fire-and-forget) | allowlist | HD Radio re-acquire. | 0x154 | **comfort** | _no caller found_ | AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppSetup |
| `SetHDRTune` | `(ay)` | 0x150 (fire-and-forget) | allowlist | HD Radio tune (US). | tuner (0x150) | **comfort** | _no caller found_ | AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppSetup |
| `SetHDRiTuneTagging` | `(ay)` | 0x151 (fire-and-forget) | allowlist | HD Radio iTunes tagging. | 0x151 | **comfort** | _no caller found_ | AppEngineerMode, AppHomeScreen, AppMPAutoTest, AppSetup |

### `/Radio` — `com.lge.car.micom.radio` (11 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `SetRadioBandFreqChange` | `(ay)` | 0x128 (fire-and-forget) | allowlist | Band + frequency. | 0x128 | **comfort** | AppEURadio[void DABService::setVer()] | AppHomeScreen, AppSetup |
| `SetRadioBandPresetRecall` | `(ay)` | 0x129 (fire-and-forget) | allowlist | Band + preset. | 0x129 | **comfort** | _no caller found_ | AppEURadio |
| `SetRadioFreqChange` | `(ay)` | 0x120 (fire-and-forget) | allowlist | Tune AM/FM frequency (AppEURadio). | tuner (0x120) | **comfort** | AppEURadio[void DABService::setVer()] | AppHomeScreen, AppSetup |
| `SetRadioInfoCheckEnable` | `(ay)` | 0x12a (fire-and-forget) | allowlist | Radio info notifications on/off. | 0x12a | **comfort** | AppEURadio[void DABService::setVer()] |  |
| `SetRadioMute` | `(ay)` | 0x12b (fire-and-forget) | allowlist | Tuner mute. No caller found. | 0x12b | **comfort** | _no caller found_ |  |
| `SetRadioOffMode` | `(ay)` | 0x19e (fire-and-forget) | allowlist | Radio off mode. | 0x19e | **comfort** | AppEURadio[void DABService::setVer()] |  |
| `SetRadioPresetDelete` | `(ay)` | 0x124 (fire-and-forget) | allowlist | Delete a preset. | 0x124 | **comfort** | _no caller found_ | AppEURadio, AppHomeScreen, AppSetup |
| `SetRadioPresetRecall` | `(ay)` | 0x121 (fire-and-forget) | allowlist | Recall a preset. | 0x121 | **comfort** | _no caller found_ | AppEURadio, AppHomeScreen, AppSetup |
| `SetRadioPresetStore` | `(ay)` | 0x122 (fire-and-forget) | allowlist | Store a preset. | 0x122 | **comfort** | _no caller found_ | AppEURadio, AppHomeScreen, AppSetup |
| `SetRadioSeekStopLevel` | `(ay)` | 0x125 (fire-and-forget) | allowlist | Seek sensitivity. | 0x125 | **comfort** | _no caller found_ | AppEURadio |
| `SetRadioStationSearch` | `(ay)` | 0x123 (fire-and-forget) | allowlist | Seek/scan. | 0x123 | **comfort** | AppEURadio[void DABService::setVer()] | AppHomeScreen, AppSetup |

### `/Tmc` — `com.lge.car.micom.tmc` (10 write/command methods)

| Method | Sig | Wire id | Gate | What it does | Lands on | Risk | Vendor callers (call-site evidence) | Name present only (no call site resolved) |
|---|---|---|---|---|---|---|---|---|
| `SetDABFMFollowingFunction` | `(ay)` | 0x139 (fire-and-forget) | allowlist | DAB↔FM following. | 0x139 | **comfort** | _no caller found_ | AppEURadio, AppHomeScreen, AppSetup |
| `SetDABFMPICode` | `(ay)` | 0x138 (fire-and-forget) | allowlist | DAB→FM following, PI code. | 0x138 | **comfort** | _no caller found_ | AppEURadio, AppHomeScreen, AppSetup |
| `SetDABTAStatus` | `(ay)` | 0x13b (fire-and-forget) | allowlist | DAB traffic announcement status. | 0x13b | **comfort** | _no caller found_ | AppEURadio, AppHomeScreen, AppSetup |
| `SetRDSAFCounterClear` | `(ay)` | 0x134 (fire-and-forget) | allowlist | Clear AF counters. | 0x134 | **comfort** | _no caller found_ | AppEURadio, AppHomeScreen, AppSetup |
| `SetRDSInfoCancel` | `(ay)` | 0x132 (fire-and-forget) | allowlist | Cancel an RDS TA interruption. | 0x132 | **comfort** | AppEURadio[void DABService::setVer()] | AppHomeScreen, AppSetup |
| `SetRDSInfocheckEnable` | `(ay)` | 0x133 (fire-and-forget) | allowlist | RDS info on/off. | 0x133 | **comfort** | AppEURadio[void DABService::setVer()] | AppHomeScreen, AppSetup |
| `SetRDSOptionSets` | `(ay)` | 0x131 (fire-and-forget) | allowlist | RDS options (AF/TA/REG). | 0x131 | **comfort** | AppEURadio[void DABService::setVer()] | AppHomeScreen, AppSetup |
| `SetRadioDABFMMultiplePICodeRequest` | `(ay)` | 0x13a (fire-and-forget) | allowlist | Multiple PI codes. | 0x13a | **comfort** | AppEURadio[void DABService::setVer()] | AppHomeScreen, AppSetup |
| `SetTMCCountryCodeandDecodeStatus` | `(ay)` | 0x137 (fire-and-forget) | allowlist | TMC country/decoder. | 0x137 | **comfort** | _no caller found_ | AppHomeScreen, AppSetup |
| `SetTMCManualFreqChange` | `(ay)` | 0x136 (fire-and-forget) | allowlist | TMC (traffic) frequency. | 0x136 | **comfort** | _no caller found_ | AppHomeScreen, AppSetup |

## 5. Read/query methods (79) — no vehicle effect expected

All of these use a **delayed reply** ("ask": the D-Bus reply arrives only when MICOM answers) except the five CAN request calls marked *fire*, whose answer comes back as a signal (`NotifyMCANEachMsg`/`NotifyICANEachMsg`/`NotifyExtMMCanRxEvent`/`NotifyICANRxExtMsg`/`NotifyCANTPMicomSend`). Every one is behind the allowlist, so a wrongly-named caller gets `NoReply`.

| Object | Method | Wire | Gate |
|---|---|---|---|
| /Can | `AskAutotestWIPID` | ask 0x270 | allowlist |
| /Can | `AskCANICANMicomReq` | fire 0x28a | allowlist |
| /Can | `AskCANMMCANMicomReq` | fire 0x289 | allowlist |
| /Can | `AskCANTPMicomReq` | fire 0x28b | allowlist |
| /Can | `AskDTCClearRequest` | ask 0x281 | allowlist |
| /Can | `AskDTCReadRequest` | ask 0x280 | allowlist |
| /Can | `AskExtICanReq` | fire 0x882 | allowlist |
| /Can | `AskExtMMCanReq` | fire 0x482 | allowlist |
| /Can | `AskNaviAppData` | ask 0x28c | allowlist |
| /com/lge/car/micom | `AskAMPSupportInfo` | ask 0x217 | allowlist |
| /com/lge/car/micom | `AskAudioLastMemory` | ask 0x212 | allowlist |
| /com/lge/car/micom | `AskAudioMuteInfo` | ask 0x216 | allowlist |
| /com/lge/car/micom | `AskAudioSRCScaleInfo` | ask 0x232 | allowlist |
| /com/lge/car/micom | `AskSoundSetupInfo` | ask 0x210 | allowlist |
| /com/lge/car/micom | `AskVolumeInfo` | ask 0x211 | allowlist |
| /Eng | `AskEcallTirggerCount` | ask 0x663 | allowlist |
| /Eng | `AskMPModeInfo` | ask 0x661 | allowlist |
| /Hdr | `AskHDRCurStatus` | ask 0x251 | allowlist |
| /Hdr | `AskHDRSetValue` | ask 0x250 | allowlist |
| /Hdr | `AskHWRTCInfo` | ask 0x266 | allowlist |
| /Ihu | `AskBTMACAddr` | ask 0x29f | allowlist |
| /Ihu | `AskCameraBrightness` | ask 0x2a7 | allowlist |
| /Ihu | `AskCameraSetting` | ask 0x2ad | allowlist |
| /Ihu | `AskCPUBIOSCountInfo` | ask 0x2a0 | allowlist |
| /Ihu | `AskCPUECALLSTATUS` | ask 0x2a1 | allowlist |
| /Ihu | `AskCustomSetting` | ask 0x2a3 | allowlist |
| /Ihu | `AskDebuggingMode` | ask 0x20c | allowlist |
| /Ihu | `AskDMBCASID` | ask 0x2b3 | allowlist |
| /Ihu | `AskEEPROMRead` | ask 0x294 | allowlist |
| /Ihu | `AskEtcAdmSettingValue` | ask 0x2ae | allowlist |
| /Ihu | `AskEtcCarInformationRead` | ask 0x29a | allowlist |
| /Ihu | `AskETCEcallStatus` | ask 0x2ab | allowlist |
| /Ihu | `AskEtcLcd2SensorNotSupportPwmControl` | ask 0x29c | allowlist |
| /Ihu | `AskEtcLcd2SensorSupportPwmControl` | ask 0x29b | allowlist |
| /Ihu | `AskEtcLcdThemaInfo` | ask 0x29e | allowlist |
| /Ihu | `AskExternalSPDIFAMPVersion` | ask 0x206 | allowlist |
| /Ihu | `AskFactoryModeInfo` | ask 0x209 | allowlist |
| /Ihu | `AskHDRVersion` | ask 0x205 | allowlist |
| /Ihu | `AskHUDAbsentStatus` | ask 0x2b5 | allowlist |
| /Ihu | `AskInfoFaultCodeStatus` | ask 0x283 | allowlist |
| /Ihu | `AskLanguageInfoValue` | ask 0x293 | allowlist |
| /Ihu | `AskLCDSetInfoValue` | ask 0x290 | allowlist |
| /Ihu | `AskMicomCRC` | ask 0x20d | allowlist |
| /Ihu | `AskNaviOutermostRegion` | ask 0x2c3 | allowlist |
| /Ihu | `AskPartNumberInfo` | ask 0x207 | allowlist |
| /Ihu | `AskRearMonitorStatus` | ask 0x2a9 | allowlist |
| /Ihu | `AskRxswinInfo` | ask 0x20e | allowlist |
| /Ihu | `AskScheduledUpdateInfo` | ask 0x2a5 | allowlist |
| /Ihu | `AskSecureMode` | ask 0x2ac | allowlist |
| /Ihu | `AskSerialNumber2` | ask 0x2b2 | allowlist |
| /Ihu | `AskSerialNumber` | ask 0x2b2 | allowlist |
| /Ihu | `AskSettingInfoValue` | ask 0x29d | allowlist |
| /Ihu | `AskSocLevel` | ask 0x2a8 | allowlist |
| /Ihu | `AskSysAutomaticBrightness` | ask 0x20a | allowlist |
| /Ihu | `AskSysBootinfo` | ask 0x201 | allowlist |
| /Ihu | `AskSysUpmID` | ask 0x208 | allowlist |
| /Ihu | `AskSysVersion` | ask 0x203 | allowlist |
| /Ihu | `AskTraceDate` | ask 0x2b1 | allowlist |
| /Ihu | `AskTuningVersion` | ask 0x204 | allowlist |
| /Ihu | `AskUSMMessageTimeout` | ask 0x285 | allowlist |
| /Ihu | `AskUSMSetting` | ask 0x296 | allowlist |
| /Ihu | `AskValetMode` | ask 0x295 | allowlist |
| /Ihu | `AskVariantCoding` | ask 0x2b4 | allowlist |
| /Ihu | `AskVehicleTypeAndEnergySource` | ask 0x20b | allowlist |
| /Ihu | `AskVolumeTuneKeySwap` | ask 0x2af | allowlist |
| /Radio | `AskBroadcastingInfo` | ask 0x220 | allowlist |
| /Radio | `AskPreset` | ask 0x221 | allowlist |
| /Radio | `AskRadioEachPresetInfo` | ask 0x222 | allowlist |
| /Radio | `AskRadioOffMode` | ask 0x297 | allowlist |
| /Radio | `AskSeekStopLevel` | ask 0x224 | allowlist |
| /Tmc | `AskRDSOptionSetting` | ask 0x230 | allowlist |
| /Tmu | `AskTMUCANDATA` | ask 0x240 | allowlist |
| /Tmu | `AskTMUDIAGRMkeyStuck` | ask 0x245 | allowlist |
| /Tmu | `AskTMUMASGatherDataRequest` | ask 0x243 | allowlist |
| /Tmu | `AskTMUMCANStatus` | ask 0x246 | allowlist |
| /Tmu | `AskTMUPinStatus` | ask 0x247 | allowlist |
| /Tmu | `AskTMUVanHistory` | ask 0x248 | allowlist |
| /Tmu | `AskTMUVCRMGatherDataRequest` | ask 0x242 | allowlist |
| /Tmu | `AskTMUVRMGatherDataRequest` | ask 0x241 | allowlist |

**Read-ish methods with side effects or caveats:**
- `AskDTCClearRequest(ay)→ay` (0x281) **clears** head-unit DTC memory. It is a write despite the name. Callers: proxy only
  (no resolved call site). Risk: comfort/diagnostic.
- `AskCANMMCANMicomReq` / `AskCANICANMicomReq` / `AskCANTPMicomReq` / `AskExtMMCanReq` / `AskExtICanReq` (0x289/0x28a/0x28b/0x482/0x882)
  take an 11/13-byte `[ID, DLC, data]` record and ask MICOM for that message. The boot sim log shows
  `AskCANMMCANMicomReq(ay 11B = 018a0800…)`. **(U)** Unknown whether MICOM serves it from its RX cache or polls the bus.
  Callers include AppHomeScreen `PHEVHandle::PHEVHandleAskCANMMCANMicomReq`, `AppClimateModel::ClimateAskCANMMCANMicomReq`,
  `AppHomeEngine::askCanReqForWeather` and `AppHomeModel::HOMEHandleAskCANMMCANMicomReq`.
- `AskTMU*GatherDataRequest` (0x241–0x243) make MICOM/TMU **collect** ECU data for telematics (VRM/VCRM/MAS). They are reads
  on the HU side, but they may generate diagnostic traffic to other ECUs (I).
- `AskEEPROMRead(ay)` reads MICOM EEPROM. `AskSerialNumber2(ay)` is selector-based.
- `NotifyCanDTCFinishEvent(ay)` is listed as a **method** on `/Can`, but the impl only re-emits it as a signal (local, no TX).

---

## 6. Per-application summary — who writes what, and why

Evidence = resolved `lea` call sites (§4 legend). Function names are the vendor's own `Q_FUNC_INFO` strings.

| App (exe name = allowlist entry) | Writes (method → purpose) |
|---|---|
| **AppHomeScreen** (home, EV/PHEV model, climate tile, N-mode) | `SetCANMicomRecv`: `PHEVHandle::mmusSendV2G_V2L_Setting_PHEVCANMicomRecv{CAN2,3DHight}` (V2L/V2G limits), `AppClimateModel::mmusSetUSMCANMicomRecv2D` (climate settings, **2D = Inster family**), `AppHomeScreen_NModeHandle::mmusSetUSMCANMicomRecv` (N-mode), `USMHandleRequestExternalClockMStatus`, `AppHomeModel::sendDVRSOnSignal` (dash-cam) · `SetExtMMCanTxReq`: `PHEVHandle::mmusSetChargeAndClimatePHEVCANMicomRecvGeneral` (charge + climate **schedules**), `mmusSetUSMCANMicomRecv2D` · `SetCANFixedMicomRecv`: `AppHomeEngine::sendCanMessageThemeType` (cluster theme), `PHEVHandle::sendInitialValueToMicomForEVUseCan3Hight` · `SetGreenCarInitialRequest`, `SetDATCInitialRequest` (on IGN, `AppClimateModel::setIgnStatus`), `SetCARSETInitialRequest`, `SetExternalClockInitialRequest` (state resync) · `SetETCAppBootComplete` · audio `SetBeepPlay`/`SetAudioVolume`/`SetAudioSetup`/`SetAudioMute`. Other PHEV wrappers whose name implies a write but whose D-Bus method was not resolved: `mmusSetDMEV_ChargeCurrent_ChargeLocationPHEVCANMicomRecv*` (AC charge current / location), `mmusSetCurrentDateTimePHEVCANMicomRecv*` (clock to EV ECUs), `send_HU_ChargingStopSet`, `PHEVHandleSetPHEVInitialRequest`. |
| **AppSetup** (Settings / USM) | **Vehicle-settings writes**: `SetCANFixedMicomRecv` via `AppSetting_USMHandle::mmusSetCANFixedMicomRecv{Genernal,3DH}` and `SetCANMicomRecv` via `MMUSControl::mmusSetCANMicomRecv`/`usmSetMicomRecv`. These carry the **USM menu: ADAS options (blind-spot safety/view, lane safety, forward-side safety, safe exit, SCC driving style), cluster options, lights, doors**, and `mmusSetDMEV_ChargeCurrent_ChargeLocationPHEVCANMicomRecv` · `SetExtMMCanTxReq` (external clock) · `SetEtcMmCanEnable` (from `mmusSetBlindSpotView`) · `SetCANAMP_HU_P_01Request`, `SetUSMInitialRequest`, `SetExternalClockInitialRequest` · `SetCANIDMsgRequest`/`SetTPIDMsgRequest` (MICOM config) · system: `SetETCFactorySetting` (factory reset), `SetSysUpmReset`, `SetSysFactoryModeSetEng`, `SetHWPeripheralReset`, `SetHWPowerKeyControl`, `SetControlKeyLock`, `SetControlTimeFormat`, `SetETCLanguageInfoSet`, `SetETCUSMMode`, `SetCameraSetting`, `SetHWLCDPWMControl`, `SetHwLcd2Sensor*PwmControl`, `SetHWLcdThemaInfoControl`, `SetVolumeTuneKeySwapCtrl`, `SetDIDInfo` (manufacture date/serial), `SetDTCSendMsg`, `SetEngineerModeCameraBrightness`, `SetEnginnerModeEntryCheck`, audio. |
| **TmsRemoteApp** (Bluelink remote services) | **The actuation app.** `SetBCANMicomRecv`: `[RDO]` remote door **lock/unlock** (HIGH/LOW pulses), `[RHL]` panic, `[RLO]` hazard, `[RSC]` tele-cranking `0x178` · `SetCANMicomRecv`: `[Charging] EVRemoteChargeDoorOpen/Close` (0x4A2 per Fidel10), `EVRemoteTargetSOCSettingStart`, charge control, `[ECOSchedule]` HU_EV_P_01/02 reservation-charge frames, `[RWO]` **window open/close** (timed "low" release), `[RSC]` tele-heating/seat-vent/front-defrost, 3GEN tele-cranking `0x4CA`, `[OBC_WakeUP] HU_IG3_REQUEST 0x174/0x4F1`, `[StopLamp]` · `SetCCANMicomRecv`: `[RSC] TMU11_TempSet`, `TMU_01_200MS_Set_OFF` (remote climate) · `SetCANFixedMicomRecv`: `[SVM]` mirror fold/unfold, `HazardFromHUSVM`, `[RSC] EVRemoteServiceSendBatteryStatusInfo` · `SetTMUOBCWakeUp`, `SetTMURemoteCANWakeUp`, `SetTMUServiceControl` (sleep block during a service), `SetTmuShutDownReqeust`, `SetTmuBattSocShutDownRequest`, `SetSysUPMSet`. |
| **TmsFgApp** (TMS foreground, digital key, provisioning, phone) | `SetCANTPSENDMsg` via `dksCanTpHandler::sendSetCANTPSENDMsg` (**digital-key ISO-TP**) · `SetVehicleInfoMsg` (`dksServiceStatus`) · `SetTMURemoteCANWakeUp` (`dksServiceManager::tryCANwakeup`) · `SetCANMicomRecv` (`phoneDbusMicom::SetCANMicomRecv(uint,char)`, `provTwoModem::sendCanSignal`) · `SetCANFixedMicomRecv` (`bus_MMUSMgr::SetHuGwPe02`, HU_GW_PE_02 0x4F1) · `SetBCANMicomRecv`/`SetCCANMicomRecv` (proxy, from `viHandlerC::updatePowerState/updateTextLanguage`) · `SetTMUServiceControl`, `SetTMUProvisionInfo`, `SetTMUAppBootComplete`, `SetTMUVRMRequest`, `SetTmuPowerConditionRequest`, `SetSysUPMSet`, `SetHWMicControl`, `SetHWPeripheralReset` (modem reset), `SetAudioVolume`. |
| **TmsVcrmApp** | `SetTMUVCRMRequest` (UDS sid/subfunction gather), `SetTMUVRMRequest`, `SetTmuAvoidExtDiagByVcrm`, `SetTmuPowerConditionRequest`, `SetCANFixedMicomRecv` (`HU_GW_PE_02(0x4F1)`). |
| **TmsGuiApp** | `SetCANMicomRecv` (`TmsWeatherDbusMgr::sendClusterWeatherData`, weather to cluster), `SetCANFixedMicomRecv` (`HMI_Event_handler::sendCanMessageThemeType`), `SetHWPeripheralReset` (modem), `SetBeepPlay`. |
| **AppProjection** (AA/CarPlay) | `SetCANMicomRecv` (`CEngineMain::onSendHuILMsg[3rdGenHigh]` = **HU_CLU_PE_06** cluster op-state/user-input; `onSendAAVRSessionToDATC`) · `SetCANTPSENDMsg` (`onSendClearTpMsg`, `onSend3rdClearTpMsg`, cluster TP text) · `SetCANFixedMicomRecv` (`onMmusSetCANFixedMicomRecv`) · `SetLevelGearInitialRequest` · `SetDTCSendMsg` · audio. |
| **AppMediaPlayer** | `SetCANMicomRecv` (`ClusterWorker::sendClusterOpState`) and `SetCANTPSENDMsg` (`ClusterWorker::sendClusterTpMessage`): **now-playing text on the cluster** · `SetCANFixedMicomRecv` (`ExtDBusInterface::mmusSetCANFixedMicomRecv{Genernal,3DH}`) · `SetHWDiscIndicationLEDControl`, `SetHWLCDPWMControl`, audio. |
| **BluetoothHMI** | `SetCANMicomRecv` (`setCANMicomRecv(E_CLUSTER_OP_STATE,bool)`), `SetCANTPMicomRecv`/`SetCANTPSENDMsg` (caller name/number on the cluster/HUD, `TP_HU_Artist_HUD_Gen2MMCAN`), `SetCANFixedMicomRecv`, `SetHWMicControl`, `SetDIDInfo` (BT address), `SetDTCSendMsg`, audio. |
| **AppEURadio** | Tuner control (`/Radio`, `/Tmc`, `/Eng SetSubTunerCommand/SetDiagnosticInfoRequest`), `SetCANMicomRecv` (`RadioDbusMicomCan::sendCANData`: station info to the cluster), `SetCANTPMicomRecv` (`sendCANTPData`: RDS text to the cluster), `SetCANFixedMicomRecv`, `SetDTCSendMsg`, `SetHWPeripheralReset` (DAB module reset), `SetETCUSMMode`. |
| **AppCamera** (RVM/SVM/RSPA) | `SetCANMicomRecv`/`SetExtMMCanTxReq` (`CInitalData::sendCanSignalByMMUS(QByteArray&, bool ext)`: **HU_AVM_PE_00 view selection**, e.g. `00 33 08 FF…FF <opt>`), `SetCANFixedMicomRecv` (`sendFixedCanSignalByMMUS`; also `HU_GW_PE_01 OMUOSMirCtrl` mirror control), `SetAVMInitialRequest`, `SetHWCameraPowerControl`, `SetHWPeripheralReset` (camera reset), `SetCameraBrightness`, `SetCameraSetting`, `SetEngineerModeCameraBrightness`, `SetETCAppBootComplete`, `SetDTCSendMsg`, `SetBeepPlay`. |
| **AppStandbyClock** | `SetCANMicomRecv` (`MMUSControl::mmusTimeCluster`: **clock to the cluster**), `SetCANFixedMicomRecv` (`mmusLanguageCluster`, language to the cluster), `SetValetModeSet`, `SetETCCPUECALLSTATUS`, `SetETCLanguageInfoSet`, `SetSysUPMSet`, `SetBeepPlay`. |
| **UserProfileManager** | `SetCANMicomRecv`/`SetCANFixedMicomRecv` (`CanInterface::sendCanMessage[FixedMicomRecv](int,int,quint64)`: **profile recall → seat/mirror/USM memory frames** (I, from the name)), `SetSysUPMSet`, `SetHWLcdThemaInfoControl`. |
| **LocationManager** | `SetCANMicomRecv` (`onSendPosition`, `onSendGPS3DFixDate/Time`: GPS position and time to the vehicle), `SetDIDInfo` (GPS firmware), `SetDTCSendMsg` (GPS antenna DTC), `SetLevelGearInitialRequest`. |
| **AppEngineerMode** | `SetCANMicomRecv` (`CanDataBindEng::sendCanSignalByMMUS`), `SetCANTPMicomRecv` (`sendCANTPDbus`, `endAirConditionerScreen`), `SetDTCSendMsg` (`startDTCReq`), `SetETCFactorySetting`, `SetHWPeripheralReset`, `SetSysFactoryModeSetEng` (`setUserMode`), `SetMPModeInfoRequest`, `SetDIDInfo`, `SetUpdateTouchICControl`. |
| **AppMPAutoTest** (factory EOL tester) | All the identity/NVM writers: `SetSecureMode`, `SetSYSVariantOptionSet`, `SetSerialNumber`, `SetTraceDate`, `SetSysPartNumberInfo`, `SetDMBCASID`, `SetDIDInfo`, `SetETCFactorySetting`, `SetSysFactoryModeSetEng`, `SetMPAutoTestModeCtrl`, `SetETCCPUBIOSWDTCNTCLR`, `SetTMUOBCWakeUp`, `SetUpdateTouchICControl`, `SetHWDiscIndicationLEDControl`, audio. Driven by `ATCmdParser::OnReceivedCmdReq` (the EOL test protocol). |
| **ApplicationManager** | Power/boot: `SetETCCPUAliveMsg` (heartbeat thread), `SetETCSleepConfirm`, `SetETCAppBootComplete`, `SetETCGUIMode`, `SetHWLCDBackLightControl`, `SetHWPowerKeyControl`, `SetControlKeyLock`, `SetHWPeripheralReset`, `SetSysDebuggingMode`, `SetSettingValueStatusMsg`, `SetDTCRequest` (LVDS test), `SetEDTAUXMICSTARTMsg`, `SetDTCSendMsg`, `SetCANMicomRecv`/`SetCANFixedMicomRecv` (rear-monitor related), audio routing. |
| **AppUpgrade** | `SetMainImageUpgrade`, `SetControlMicomSleep 0x00/0x01`, `SetControlOtaUpgradeMsg`, `SetControlVehicleOtaUpgrade`, `SetRecoveryMode` (names present), `dbus-send … /Ihu …SetHWPeripheralReset array:byte:0x00` (literal shell command = reboot). |
| **AppDMClient** (OTA/DM) | `SetScheduledUpdateInfo` (`setMicomReserveTime`, wake-up for a scheduled update), `SetControlMicomSleep`, `SetCANTPSENDMsg` (`sendTPMsgToMicom`). |
| **AppScomoDM** | `SetCANFixedMicomRecv` (OTA status to the vehicle), `SetCANTPSENDMsg`. |
| **AppLauncher** | `SetDiagAdvanceSeedData` and `SetDIDInfo` from `AskCipherInterface::init()` (diagnostic security keys at boot). |
| **MOFManager** | `SetTMUDIAGVINInform` (VIN), `SetCANFixedMicomRecv`. |
| **micom_fw_updater** | `SetMsgSelfGO/EPV/Erase/Program/ProgEnd/Reset` (**MICOM reflash**). |
| `{amp,adp,vess,mkbd}_fw_updater[_FUMO,_SCOMO]`, `jf_fw_updater` | `SetCANTPSENDMsg` / `SetCANTPMicomRecv`: **UDS firmware download over CAN** to the amplifier, ADP, VESS (virtual engine sound), keyboard, JF. |
| `hdradio_fw_updater` | `SetSaturnGpioCtrl` (HD-radio chip boot GPIO while flashing). |
| ofonod, watchdogd, NotificationManager, AppOSDManager, libStatusbar, libAssistantWindow, libKeyboard, AudioManager routing plugin, playerengine | `SetDTCSendMsg`/`SetDIDInfo`/`SetHWPeripheralReset` (modem, reboot popup) and audio/beep only. |

**Nothing in this rootfs calls** `SetExtICanTxReq`, `NavigationTxMessageRequest` (AppNavi lives on the separate /navi
partition), `SetEtcNaviOutermostRegion`, `SetETCMainChannelVolumeKeyLock`, `SetHDRAECommand` or `SetRadioMute`.

---

## 7. Known payloads (reference only — none validated on the Inster)

| Source | Method | Frame `[ID_hi ID_lo DLC d0..d7]` | Meaning | Car |
|---|---|---|---|---|
| Fidel10 `battery_daemon.c` | SetCANMicomRecv | `00 C7 08 00 00 00 b3 b4 00 00 00`, 3+3 frames, 40 ms apart | BMU battery-precondition start/stop (WiCAN "i-precondition") | Ioniq 5 (3D) |
| Fidel10 | SetCANMicomRecv | `04 E8 08 (tenths<<4|unit) 00 00 00 dist_lo dist_hi flag 00`, every 100 ms | cluster distance/flag countdown | Ioniq 5 |
| Fidel10 | SetCANMicomRecv | `04 CC 08 02 00…` | cluster icon request | Ioniq 5 |
| Fidel10 (copied from TmsRemoteApp `EVRemoteChargeDoorOpen/Close`) | SetCANMicomRecv | arm `04 A2 08 FF×8`; +120 ms open `04 A2 08 FF FF FF DF FF FF FF FF` / close `…EF…` | **charge-door actuator** | Ioniq 5 |
| MurzzZ PLAN §8 | SetCANMicomRecv | `01 15 08 0D 00 00 0C 00 64 00 00` (right turn, 100 m) | cluster TBT maneuver | other Gen5W car |
| MurzzZ | SetCANMicomRecv | `01 23 08 00 00 00 00 FF FF 00 LL` | TBT approach bar % | " |
| MurzzZ | SetCANMicomRecv | `01 E7 08 13 12 2E 00 00 08 09 00` | destination distance/ETA | " |
| MurzzZ | SetCANTPMicomRecv | TP ID 0x49B, `F0`+UTF-16LE street / `F4 00`+UTF-16LE destination | cluster TBT text | " |
| VM boot sim log (vendor app at boot) | SetCANMicomRecv | `01 22 08 0A F3 FF …` | boot-time HU status frame 0x122 | 260128 VM |
| AppCamera (decompiled, `CCANProvider::changeAVMViewSettings`) | SetCANMicomRecv | `00 33 08 FF FF FF FF FF FF FF <view>` | HU_AVM rear-view option (ID field 0x033 (I)) | generic |
| TmsRemoteApp log strings | B-CAN / M-CAN | 0x178 (B-CAN tele-crank), 0x4CA (gen3 tele-crank), 0x174 / 0x4F1 (HU_IG3_REQUEST), 0x10E | remote start, OBC wake | generic |

The Inster is the **2D (gen-2 CAN DB) family** (`CAN-INVENTORY.md`: AppHomeScreen `onCAN_data_received2D`). The vendor's
2D-vs-3D split shows up as the `…2D` / `…General` / `…CAN2` vs `…3DH/3DHight/3Low` wrapper variants. **The 3D IDs above
(Fidel10) must not be assumed on the Inster.** None of 0x0C7/0x4E8/0x4CC/0x4A2 appear in our Inster RX captures.

---

## 8. Risk notes — the most interesting/dangerous methods

1. **`SetBCANMicomRecv` (B-CAN)**: door lock/unlock, hazard, panic, remote crank. This is direct body-ECU actuation with
   only a basename check in front of it.
2. **`SetCANMicomRecv` / `SetCANFixedMicomRecv` (M-CAN)**: any HU-owned message. The USM path includes **ADAS
   enable/disable settings** (blind-spot/lane/forward-side safety, SCC style). Charge door, windows and climate also go
   here via TmsRemoteApp.
3. **`SetCCANMicomRecv` (C-CAN)**: remote climate (TMU11). The chassis bus is reachable from the HU.
4. **`SetCANTPSENDMsg` / `SetTMUVCRMRequest`**: ISO-TP/UDS to other ECUs, including **firmware download** (amp, VESS,
   keyboard) and VCRM diagnostic sessions. Wrong use can leave an ECU in its bootloader.
5. **MICOM self-flash `SetMsgSelf*`, `SetMainImageUpgrade`, `SetControl{Ota,VehicleOta}Upgrade*`, `SetRecoveryMode`,
   `SetSecureMode` (unchecked), `SetSysDebuggingMode` (unchecked), `SetSYSVariantOptionSet`, `SetETCFactorySetting`,
   `SetDIDInfo`/`SetSerialNumber`/`SetTraceDate`/`SetSysPartNumberInfo`**: identity, variant and NVM changes. These are brick-risk.
6. **Power FSM `SetETCCPUAliveMsg`, `SetETCSleepConfirm`, `SetControlMicomSleep`, `SetTMUServiceControl` sleep-block,
   `SetHWPeripheralReset` (unchecked)**: they can reboot the unit or keep it (and the 12 V) awake.
7. **`SetTMURemoteCANWakeUp` / `SetTMUOBCWakeUp`**: wake the vehicle network or charger from the HU.
8. **`TestNotifyKey*` (unchecked)**: fake hard-key events into every HMI app. Harmless to the vehicle, but an easy way
   to drive the UI from a script.

---

## 9. Open questions

1. **(U)** Does MICOM firmware filter which IDs/buses `SetCANMicomRecv`/`SetBCANMicomRecv`/`SetCCANMicomRecv` will
   transmit (an HU-owned TX table), or does it send anything? MICOM firmware was not analysed (`micom_fw_updater` image
   would be the place). Vendor code only ever sends HU_*-owned messages.
2. **(U/I)** One-shot vs latched-periodic on the bus (§3). Needs one sniffed observation on a bus tap. It is probably not
   observable from the HU: it is unknown whether MICOM echoes its own TX into the socketcan RX mirror.
3. **(I)** 13-byte `SetExtMMCanTxReq`/`SetCANMicomRecv` layout (4-byte BE ID assumed). Decompiling one 13-byte builder
   (AppHomeScreen `PHEVHandle::mmusSetChargeAndClimatePHEVCANMicomRecvGeneral` @ file ~0xa247a5) would settle it.
4. **(U)** Whether the `Set*InitialRequest` family emits any bus frame, or only makes MICOM replay cached RX state.
   The memory note lists them as TX; static evidence is neutral.
5. **(U)** `SetCANIDMsgRequest`/`SetTPIDMsgRequest` exact semantics (MICOM filter/ID-table config?).
6. **(I)** The AppCamera frame `00 33 …`: is 0x033 a real CAN ID or a MICOM message index? Most callers use real IDs
   (0x122, 0x4F1, 0x4A2), so a real ID is likely.
7. Which bus "C-CAN" (0x800) maps to on the Inster's gateway topology (I-CAN vs chassis).
8. First call after a micommanager restart returns false once if `binary_list` was empty (`FUN_0010b1e0` early return).
   Is the list normally populated at construction (`FUN_0010ad70`)? (I) yes. Retry once if a first call is lost.

---

## 10. Reproduce

```
R=firmwares/ioniq5_firmwares_output/extracted/rootfs
# handler -> wire id map + allowlist flag (Ghidra headless, blacktop/ghidra):
#   /tmp/micomre/scripts/DumpAll.java  (decompile all)  -> /tmp/micomre/out/micom.c
#   /tmp/micomre/py/moc.py   (parse Qt5 metaobjects: index -> method name)
#   /tmp/micomre/py/map.py   (qt_static_metacall case -> handler -> FUN_0010ec60/f400 immediate)
# allowlist:  micom.c  FUN_0010a370 (list), FUN_0010b1e0 (check)
# caller xrefs: /tmp/micomre/py/xref2.py <binary> names.txt   (UTF-16 QStringLiteral + ASCII lea refs -> nearest Q_FUNC_INFO)
strings -a -t x $R/app/bin/micommanager_userspace | awk '$1>="4f3d1" && $1<="4f8a0"'     # binary_list
cat $R/etc/dbus-1/system.d/com.lge.car.micom.conf; grep -h App::micommanager $R/etc/smack/accesses.d/*
```
(The `/tmp/micomre` scratch is not persistent. The method→wire-id table in §4 is the durable output.)

---

## 11. CAN TX test module (approved TX) and 2D charge-settings RE (dry-run)

Added by the can-tx agent. **Approved TX scope (the maintainer): 0x4E8, 0x4CC and 0x0C7 only**, via `SetCANMicomRecv`,
parked only, every frame logged. Everything in §11.4 onwards is **static RE, dry-run only**: none of those frames is in the
sender's allowlist, and nothing was sent to a real MICOM or to the VM's bus.

### 11.1 Sender `bin/CANService` (source `dev/tooling/modules/can-tx/ndg_cantx.c`)
- A static x86-64 binary named **CANService** (micommanager's allowlist checks the basename of `/proc/<pid>/exe`, §2.2). It
  contains a minimal raw D-Bus client: unix socket `/var/run/dbus/system_bus_socket`, `AUTH EXTERNAL` as uid 0, `Hello`, then one
  `com.lge.car.micom /Can com.lge.car.micom.can.SetCANMicomRecv(ay)` per frame. It waits for each reply, so the PID stays alive
  while micommanager resolves `/proc/<pid>/exe`. It opens no CAN socket and makes no other D-Bus call (checked by the audit in `build_cantx.sh`).
- **Hard-coded allowlist** `{0x4E8, 0x4CC, 0x0C7}`. It has no option, environment variable or file that can change it. Payload checks:
  0x0C7 must be exactly one of START/IDLE/STOP below, and 0x4CC must be `02 00 00 00 00 00 00 00`. 0x4E8 must follow the WiCAN layout:
  unit 0..4, flag 0..4 or F, and bytes 1–3 and 7 must be zero.
- Payload `[ID_hi, ID_lo, 0x08, d0..d7]`. Data bytes are Fidel10's exactly, with unused bytes 0x00 as in Fidel10. They are not the vendor's 0xFF.

| Action (tap) | Frames (`ay`, 11 bytes) | Pacing |
|---|---|---|
| cluster `<v> <t> <unit> <flag>` (50, 53, 54) | `04 E8 08 (t<<4|unit) 00 00 00 v_lo v_hi flag 00` + `04 CC 08 02 00 00 00 00 00 00 00` | pair re-sent at 4 Hz (2–5 Hz) for the hold, then CLEAR |
| countdown (51) | same; v = 10 … 0, one step per second | 4 Hz, then CLEAR |
| **CLEAR** (52; end of every display) | `04 E8 08 00 00 00 00 00 00 0F 00` ×2 (value 0, unit m, **flag F = none**) | ≥ 200 ms apart |
| cond-start (55) | 3× `00 C7 08 00 00 00 40 03 00 00 00`, then 3× `00 C7 08 00 00 00 E0 07 00 00 00` (IDLE) | 40 ms |
| cond-stop (56) | 3× `00 C7 08 00 00 00 00 00 00 00 00`, then 3× IDLE | 40 ms |
| STOP ALL (57) | SIGTERM any hold (which clears), then CLEAR ×2 + cond-stop | — |

"Clear" means 0x4E8 with flag F (no flag) and value 0. That is the WiCAN "nothing to show" state. **0x4CC is never cleared**: the
approved payload is `02 …` and the neutral value is unknown. If the cluster latches the icon request, a stale icon is the known residue.
- **Rate**: ≥ 40 ms between any two frames, enforced across processes by `/tmp/.ndg_cantx.rate` under an exclusive `flock`
  (one sender at a time; a second one waits 3 s and then exits BUSY). 0x4E8 and 0x4CC are each limited to ≤ 5 Hz.
- **Parked interlock**, re-evaluated before *every* frame from ndg_canrx's receive-only files `/tmp/.ndg_can.json` and
  `/tmp/.ndg_canall.json`. All of the following must hold:
  both files ≤ 2 s old; can1 0x4F1 CLU11 `CF_Clu_Vanz` = 0; can1 0x386 WHL_SPD11 all four = 0; can1 0x394 TCS13
  `StandStill` = 1 **and** `PBRAKE_ACT` = 1; can1 0x490 EPB11 `EPB_STATUS` ((B2>>3)&7) = 2. Every can1 frame must be ≤ 2 s old.
  If can0 0x56E has been seen, its speed must be 0. 0x56E is on-change, so if it is absent the can1 checks decide.
  **Gear P is not used**: the 0x200/0x1AD gear codes are unconfirmed on 2D.
  The on-car parked capture (EPB on) passes: `Vanz 0; whl 0/0/0/0; standstill 1 pbrake 1; EPB 2; 0x56E spd 0`.
- **Conditioning START guards**: SoC ≥ 20 % (ndg_can.json `SOC`, 2D 0x55D) and temperature < 21 °C. **No 2D min-cell
  temperature source is known**, so ambient (`AMB`, 0x1DF B0−40, confirmed) is used as a proxy and logged as such.
- If the interlock fails during a hold, the sender stops and does **not** send CLEAR, because TX is allowed only while parked. The cluster
  can then keep the last value until a clear is sent while parked.
- Log: `<stick>/CANTX_<ts>.log`, one per plug session. Each line has the wall time, pid, action, ID, bytes, the interlock evidence and the
  result (`SENT … method_return` / `REFUSED …` / `SEND-ERROR …`). A 14-line status for the hub page goes to `/tmp/.ndg_cantx.json`.

### 11.2 Was a frame accepted?
The D-Bus reply cannot tell you, because micommanager answers a rejected `Set*` normally (§2.3). Read DLT app **MMUS**:
`got binary_list and insert - CANService` (INFO, first call per PID) means accepted. `Dose not listed in binary_list : CANService`
(ERROR) means rejected. To see whether MICOM actually put the frame on M-CAN, you need a bus tap or a visible effect on the cluster.
Our can0 mirror does not show MICOM's own TX in the existing captures (I). A host test against a mock micommanager (`test_dbus_mock.sh`)
showed that byte-exact frames arrive and that the same binary renamed `dbus-send` is rejected by an exe-basename check.

### 11.3 How the 2D (Inster) AppHomeScreen sends EV settings (V, Ghidra on `app/bin/AppHomeScreen`, Ghidra = file + 0x100000)
- Every `PHEVHandle::HU_*` setter reads the CAN generation (`FUN_00804560(FUN_008582b0())`, the same field that picks the RX
  decoder). For **2 or 3 (3DHigh)** it calls `mmusSetPHEVCANMicomRecv3DHigh` (`FUN_00b27490`). Otherwise (**0 = 2D (Inster), 1 = 3DLow**)
  it calls `FUN_00b36810`, which calls `mmusSetPHEVCANMicomRecvGeneral(type, signal, value)` (`FUN_00b29e30`).
  **"type" is the CAN ID.** The builders produce an 11-byte `[ID_hi ID_lo 08 d0..d7]` QByteArray. The default for every byte is
  **0xFF** (= "no request") for event messages and 0x00 for schedule/clock messages.
- **Send helper `FUN_00b24700`** (shared by all PHEV builders): QByteArray length **11 → `SetCANMicomRecv`** (QStringLiteral at
  file 0xc4f740); length **13 → `SetExtMMCanTxReq`** (file 0xc77b40); any other length is silently dropped.
  **Correction to §4/§6 and §9 Q3:** `mmusSetChargeAndClimatePHEVCANMicomRecvGeneral` (`FUN_00b248c0`) is **not** a 13-byte
  builder. It builds `05 7B 08 p2>>8 p2 p3>>8 p3 p4>>8 p4 00 00` (**0x57B**, 11 bytes) and goes out via SetCANMicomRecv.
  Its 3DH twin (`FUN_00b24eb0`) builds 0x4EF, also 11 bytes. The earlier "SetExtMMCanTxReq" attribution came from the proximity
  heuristic: the name is referenced by the shared helper. These PHEV functions build no 13-byte layout.
- **Event messages are pulsed.** For 2D types 0x0E8, 0x14, 0xDC and 0x4AB, the builder sends the command frame, `usleep(120000)`,
  then the **default** frame (all 0xFF; 0xDC: d5 = 0xCF). In the vendor's own pattern, "clear" therefore means 120 ms later, all signals 0xFF.
  Schedule/config messages (0x1AA, 0x54F, 0x57A, 0x57B) are not pulsed and are expected to latch.

#### 2D message **0x0E8** (HU → EV settings) — the Inster's charge-limit / charge-current / winter-mode command
Base `00 E8 08 FF FF FF FF FF FF FF FF`; one field set per call; default frame 120 ms later.

| Setter (Ghidra) | signal | field | encoding | example |
|---|---|---|---|---|
| `HU_EV_WinterMode(int)` (0xb378f0) | 0 | d2 bits 0–1 | `0xFC | v`, v = 0 off / 1 on | on → `00 E8 08 FF FF FD FF FF FF FF FF` |
| `HU_ChgInCurrModSet(int)` (0xb3ad00 → `FUN_00b3a350`) | 0* | d1 bits 2–4 | `0xE3 | v<<2`, v = list index + 1 (QML `E_SETTING_BATCHA_CURRENT_STATION`, 1 = max?, 2 = reduced?, 3 = minimum? (I)) | v=2 → `00 E8 08 FF EB FF FF FF FF FF FF` |
| `HU_TgSoc_ScChg_Set(int)` (0xb37fb0) **AC target SoC** | 1 | d4 | `pct × 2` (0.5 %/bit), −1 → FF | 80 % → `00 E8 08 FF FF FF FF A0 FF FF FF` |
| `HU_TgSoc_QcChg_Set(int)` (0xb38410) **DC target SoC** | 2 | d5 | `pct × 2` | 90 % → `00 E8 08 FF FF FF FF FF B4 FF FF` |
| `HU_TgSoc_GPSChg_Set(int)` | 3 | d6 | `pct × 2` | — |

(*`FUN_00b3a350` is a second 0x0E8 builder with its own signal numbering.) Callers: AppPHEVModel's "save settings to MICOM"
(`FUN_00b109f0`, switch on the setting id: 0x3EC → DC target from model +0x148, 0x3ED → AC target from +0x14C; winter mode
from the model byte +0x2C0). The UI steps are 50–100 % in 10 % steps (QML `Charging_limitEco3`). **RX confirmation**:
`CR_Bms_TgSoc_ScChg/QcChg` on can0 0x55E (CAN-DECODE.md; on-car 90 % / 100 %) and `CR_Bms_WinterMode` = **0x57D (B6>>1)&3**
(decoder table at file 0xc70ee0, entry 8; parked capture B6 = 0x02 → 1).
3DHigh equivalents: ID **0x4C5** signals 0–3. `HU_ChgInCurrSet` (amps) exists **only in 3DH**, as 0x0C7 signal 3. On 2D it is a no-op.

#### Other 2D HU→vehicle messages in the same builder (for completeness, not used)
| ID | signals (setter) | layout |
|---|---|---|
| 0x1AA | 7 `CF_TMU_ICCB_InCurModeState`, 8 `…EVSE…`, 9 `HU_EV_GpsSched_State`, 10 `HU_EV_GpsSched_ChgAir`, 11 `CF_TMU_GPSChg_InCurModeState` | d3 bits 0–1/2–3/4–5/6–7, d4 bits 0–1; whole-frame builder `mmusSetDMEV_ChargeCurrent_ChargeLocation…General` (0xb26190): d0 = 3|p2<<2|p3<<4|p4<<6, d1 = 0xC0|p5|p6<<2|p7<<4, d2 = p8, d3 = p9|p10<<2|p11<<4|p12<<6, d4 = p13|p14<<2 |
| 0x57B | departure sets 1/2 (days, hour, min, enable, **DepartSet1_PreCondSet** sig 0x14, TempSet, TempUnit, DefrostCtr) | 0x00-default schedule frame |
| 0x57A | econ (off-peak) charge window + `CR_HU_ChgCtrMode` | |
| 0x54F | TMU clock (Mon…Sun, h/m/s) + `CF_Tmu_Rdy` | |
| 0x14 / 0xDC / 0x4AB / 0x1C0 | `send_HU_ChargingStopSet` / `CF_AVN_RestModeNValueSet` (d5 = v<<4|0xCF) / `CF_AVN_EVReset` / `HU_Graphreset_Info` | pulsed |

#### Battery conditioning on the Inster (2D): answer
- **No 2D code path builds 0x0C7.** 0x0C7 appears only in the **3DHigh** builder. There it is an HU message whose default frame is
  `00 C7 08 00 FF 00 E0 07 00 00 00`; d3/d4 `E0 07` is exactly Fidel10's "IDLE". The same message carries `HU_ChgInCurrSet` (sig 3)
  and `HU_UtilModeSetReq` (sig 4). Fidel10's START `40 03` in d3/d4 is therefore a 3D (Ioniq 5) field.
  **On the Inster, 0x0C7 is an unknown ID on M-CAN.** The most likely result is no effect. The worst case is that a 2D ECU uses 0x0C7 for
  something else (a vendor can0 socket subscribes 0x0C7 but has had 0 matches).
- The 2D battery-heating controls that do exist are the **Winter-mode setting** (0x0E8 d2, latched in the BMS, feedback
  0x57D) and the **departure-time precondition** flag (0x57B sig 0x14). There is no one-shot "condition now" command in 2D AppHomeScreen.
  The UX30 "Battery Condition Mode" screen writes `E_SETTING_BATTERY_CONDITION_MODE` (1/2). Its sender was not resolved (U). 3DH has the RX
  `xEV_WinterModeSta`/`EV_BatteryConditioning`.
- **can0 already carries an RX frame with ID 0x0E8** (`00 00 03 00 FF FF 00 00`, static, 3× in 129 s, CAN-INVENTORY §1). It does
  not match the HU 0x0E8 layout (d4/d5 would hold target SoC × 2). It could be a different message with the same ID or MICOM status (U).
  Keep this in mind before any 0x0E8 TX is ever approved.

### 11.4 Is the Inster cluster even listening on 0x4E8 / 0x4CC?
Unknown, and doubtful. These are Fidel10/WiCAN **Ioniq 5 (3D)** IDs. Neither appears in our Inster can0/can1 captures, in the 2D
RX decoder, or in any 2D PHEV builder. Other cluster senders were not checked for these IDs (AppMediaPlayer/AppProjection cluster op-state, and AppNavi on /navi). The Inster's own nav/TBT path to the cluster is MurzzZ's 0x115/0x123/0x1E7 + ISO-TP 0x49B family (§7).
The first on-car run of tap 50 is the experiment. Watch the cluster and read MMUS in DLT. If micommanager accepts the frames and the cluster
shows nothing, MICOM either filtered the frame or no node consumes it.

> **Update (later):** 0x0C7 is REMOVED from the CANService allowlist (it is the Ioniq 5/3DHigh "charger on route" message; the Inster/2D equivalent is 0x227 + 0x558, see power-charts/PRECONDITIONING.md). Taps 55/56 retired to modules/attic; any mention of cond-start/55/56 above is historical. TX allowlist = 0x4E8 + 0x4CC only; 0x227/0x558 dry-run pending a receive-only recording.
