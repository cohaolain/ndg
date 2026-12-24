/*
 * ev_aa_model_shim.c  --  Android Auto EV VehicleEnergyModel injector (RAM-only)
 * ---------------------------------------------------------------------------
 * Hyundai Inster EV, Gen5W S5W_L firmware 260128, x86-64, glibc-2.25.
 * Authorised research on the owner's own head unit.
 *
 * WHAT IT DOES
 *   Makes Google Maps on Android Auto do EV trip-range + charge-stop planning by
 *   feeding it a "VehicleEnergyModel" as SensorBatch field 23. Our GAL receiver
 *   (libreceiver-lib.so, AAP 1.5) predates that schema: SensorBatch stops at
 *   field 22 and SensorType_IsValid rejects type 23. RAM-only port of the
 *   egmp-aa-ev-feat receiver patch.
 *
 * HOW IT LOADS (v2)
 *   Primary: ndg_inject dlopen()s this .so into the ALREADY-RUNNING AppProjection
 *   (no restart). The on-car LD_PRELOAD route never worked: the app launcher
 *   ignores /tmp/session_appmgr.env. The constructor resolves libreceiver-lib,
 *   validates every landmark, then swaps 5 pointers. Each swap checks the
 *   current value first, keeps it, and can be undone ('disarm'):
 *
 *     slot (libreceiver-lib vaddr)          original                       hook
 *     GOT   0x416bd0 JUMP_SLOT              SensorType_IsValid   0x1146b0  hk_isvalid
 *     GOT   0x4181e0 JUMP_SLOT              SensorSource::handleSensorRequest 0xde9f0  hk_hsr
 *     vtbl  0x40a8e8 _ZTV12SensorSource[0]  ~SensorSource (D1)   0xe0ad0   hk_d1
 *     vtbl  0x40a8f0 _ZTV12SensorSource[1]  ~SensorSource (D0)   0xe0b60   hk_d0
 *     vtbl  0x40a920 _ZTV12SensorSource[7]  SensorSource::addDiscoveryInfo 0xdad10 hk_adi
 *
 *   Why these slots (validated against libreceiver-lib sha256 124796e1...):
 *     - handleSensorRequest has exactly ONE caller, SensorSource::routeMessage
 *       @0xe0117 `call ce680 <...@plt>` -> `jmp *0x4181e0`. Not virtual, not
 *       imported by any other DSO.
 *     - SensorType_IsValid is called only through its PLT (0x416bd0), from the
 *       three Merge*FromCodedStream parsers (SensorSourceService_Sensor @0x168ecd,
 *       SensorRequest @0x170ff2, SensorError @0x171624). Hooking the GOT means
 *       no text-page write at all (v1 patched `cmp $0x15` in .text).
 *     - addDiscoveryInfo is only reached via the vtable (no PLT reloc). It walks
 *       the supported-sensor std::set at this+0x28 and copies each int into
 *       SensorSourceService.sensors (no IsValid check). Hooking it lets us add 23
 *       to the set right BEFORE the discovery response is built, so the FIRST
 *       connection after load advertises it (v1 added it only after the first
 *       SensorRequest, which is after discovery -> needed a replug).
 *     - SensorSource is a single class (no subclasses). liblinux-head-unit builds
 *       it inline in CAndroidAutoMain::init (new 0x3b0, vptr = _ZTV+0x10 via its
 *       GOT 0x29ee58 -> our vtable). Hooking D0/D1 lets us forget the object
 *       before it is freed, so the sender never touches a dead SensorSource.
 *   GOT and vtable are in PT_GNU_RELRO (BIND_NOW) -> mapped r--. We mprotect
 *   the one page RW, do one aligned 8-byte store, then restore the page's
 *   original protection (read from /proc/self/maps).
 *
 *   LD_PRELOAD still works (same code path): with preload, libreceiver-lib is
 *   already mapped and relocated when our constructor runs; if not, the worker
 *   retries arming every second.
 *
 * WHAT THE HOOKS DO
 *   hk_isvalid : type 23 -> valid; everything else -> original.
 *   hk_adi     : (receiver thread, before discovery is built) insert 23 into the
 *                live supported-sensor set; optionally add FuelType ELECTRIC(10)
 *                and EV connector types if the head unit left them empty; then
 *                call the original. Remembers `this` as the live SensorSource.
 *   hk_hsr     : type 23 -> sendSensorResponse(this, SUCCESS) and return 0;
 *                everything else -> original.
 *   hk_d0/d1   : forget `this` if it is the live SensorSource, then original.
 *   worker     : every 5 s, while the sensor channel is open (this+0x08 != 0,
 *                the same gate sendSensorBatch uses), hand-marshal the energy
 *                model and push it via MessageRouter::queueOutgoing (copies the
 *                buffer; the caller frees -- same as sendSensorBatch).
 *
 * DATA: passive, nothing written to disk, no CAN or MICOM access of its own.
 *   SoC: the cluster display SoC that ndg_canrx publishes in /tmp/.ndg_can.json (fresh file, value <= 30 s old,
 *   floored like the cluster); else session D-Bus com.lge.hkmc.avn.appfunc.appphev /PhevInterface get_bat_state
 *   (dbus-send), plausible values only (junk doubles from 3D-High cars are rejected). The last valid SoC is used for
 *   120 s; without one no model is sent. current_energy_wh = SoC% * capacity.
 *   Car: cars.json (gen_cars.py -> cars_gen.h, built in) picked by EV_AA_CAR, else CARTYPE / PVV in /tmp/.ndg_car.conf
 *   (payload.sh), else the fallback (the Inster's estimates). Battery size: EV_AA_CAPACITY_WH, else the BMS value via
 *   CAN (CAPWH), else the variant's; the size picks the variant (its band), which gives mass, motor, road load, regen
 *   and the charging curve (none = no charge-time tables, Maps shows charge time as unknown).
 *
 * LIVE VALUES (UNTESTED, off by default): only with TRY_UNTESTED=1 in /tmp/.ndg_settings.conf (the hub's "Untested
 *   features" switch); AA_EV_LIVE=0 there (or EV_AA_LIVE=0 in the conf) keeps them off even then. Without it the model is
 *   byte for byte the one validated on the Inster. With it, after addioCable's EV routing (GPL-3.0-or-later; commits named
 *   at each part), from what ndg_canrx already decodes in /tmp/.ndg_can.json (2D = Inster and 3D-High alike):
 *     - only measured values go out as measurements: outside temperature (AMB -> 1.7) and battery temperature (BT_MIN ->
 *       1.8) when the car has reported them, else the field is left out (today a fixed 15 C is sent as 1.7); the climate
 *       state (1.5) is ON while the climate system draws power, else left unknown;
 *     - the auxiliary draw: climate (A/C + PTC, or the 3D-High climate total) + 12 V (LDC) power, smoothed, as field 6
 *       (now, and the way back to the car's aux-power-by-temperature table, sent as field 7); the battery heater on top,
 *       fading out over 30 min;
 *     - usable capacity from the battery's state of health (SOH; ndg_canrx has it for the IONIQ 5 only) for a variant
 *       with a nominal pack size, when the size is neither the owner's own number nor the BMS's;
 *     - the car's own DC curve is no longer scaled in power with the capacity (only its energy axis is);
 *     - a variant's cold-weather road load (cars.json road_cold), blended in by the measured outside temperature.
 *
 * CONTROL (RAM): FIFO /tmp/ev_aa_model.cmd   status | arm | disarm | reload | soc N
 *   CONFIG: /tmp/ev_aa_model.conf (KEY=VALUE; env vars too, for the preload case)
 *     EV_AA_CAPACITY_WH (alias AA_EV_CAP_WH)  EV_AA_CAR  EV_AA_CURVE  EV_AA_SOC  EV_AA_ROAD_A  EV_AA_OUTSIDE_TEMP
 *     EV_AA_LIVE (0 = no live values even with TRY_UNTESTED=1)
 *     EV_AA_DBUS_ADDR    EV_AA_DBUS_SEND  EV_AA_AUTOARM(1)  EV_AA_FUEL_FIX(1)
 *     EV_AA_CONNECTORS (default "2,5" = MENNEKES/Type2 + COMBO_2/CCS2, only
 *     used if the head unit advertises none; "0" disables)
 *   LOG: /tmp/ev_aa_model.log (fallback /run/ndg_ev/ev_aa_model.log)
 *
 * The .so is never dlclose()d: after 'disarm' it stays mapped but inert, so a
 * thread that was inside a hook at that moment still returns safely.
 */

#define _GNU_SOURCE
#include <ctype.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <float.h>
#include <link.h>
#include <poll.h>
#include <pthread.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))

/* ------------------------------------------------ libreceiver-lib landmarks */
#define RVA_ISVALID   0x1146b0UL   /* _Z18SensorType_IsValidi                        */
#define RVA_SENDRESP  0x0de910UL   /* _ZN12SensorSource18sendSensorResponseEi        */
#define RVA_HSR       0x0de9f0UL   /* _ZN12SensorSource19handleSensorRequestERK13SensorRequest */
#define RVA_ADI       0x0dad10UL   /* _ZN12SensorSource16addDiscoveryInfoEP24ServiceDiscoveryResponse */
#define RVA_ROUTE     0x0e00b0UL   /* _ZN12SensorSource12routeMessageEhtRK10shared_ptrI8IoBufferE */
#define RVA_QOUT      0x0d33d0UL   /* _ZN13MessageRouter13queueOutgoingEhPvm          */
#define RVA_D1        0x0e0ad0UL   /* ~SensorSource complete (local, vtable[0])       */
#define RVA_D0        0x0e0b60UL   /* ~SensorSource deleting (local, vtable[1])       */
#define RVA_VTBL      0x40a8d8UL   /* _ZTV12SensorSource                              */
#define RVA_VPTR      (RVA_VTBL + 0x10)
#define SLOT_ISVALID  0x416bd0UL   /* .got JUMP_SLOT                                  */
#define SLOT_HSR      0x4181e0UL   /* .got JUMP_SLOT                                  */
#define SLOT_D1       0x40a8e8UL   /* vtable[0]                                       */
#define SLOT_D0       0x40a8f0UL   /* vtable[1]                                       */
#define SLOT_ROUTE    0x40a910UL   /* vtable[5]  (identity check only)                */
#define SLOT_ADI      0x40a920UL   /* vtable[7]                                       */

static const unsigned char PRO_HSR[16] = {0x41,0x55,0x41,0x54,0x55,0x48,0x89,0xf5,0x53,0x48,0x89,0xfb,0x48,0x81,0xec,0x58};
static const unsigned char PRO_ADI[16] = {0x41,0x57,0x41,0x56,0x41,0x55,0x41,0x54,0x55,0x48,0x89,0xfd,0x53,0x48,0x89,0xf3};
static const unsigned char PRO_ISV[26] = {0x48,0x83,0xec,0x18,0x83,0xef,0x01,0x64,0x48,0x8b,0x04,0x25,0x28,0x00,0x00,0x00,
                                          0x48,0x89,0x44,0x24,0x08,0x31,0xc0,0x83,0xff,0x15}; /* ..cmp $0x15,%edi */
static const unsigned char PRO_DTOR[16]= {0x53,0x48,0x89,0xfb,0x48,0x81,0xc7,0x88,0x03,0x00,0x00,0x48,0x83,0xec,0x10,0x64};
static const unsigned char PRO_SRESP[16]={0x41,0x54,0x41,0x89,0xf4,0x55,0x53,0x48,0x89,0xfb,0x48,0x83,0xec,0x50,0x64,0x48};
static const unsigned char PRO_QOUT[16] ={0x48,0x83,0xec,0x18,0x64,0x48,0x8b,0x04,0x25,0x28,0x00,0x00,0x00,0x48,0x89,0x44};

/* ------------------------------------------------------ SensorSource layout */
#define SS_OPEN_OFF     0x08   /* uint8 channel-open (ProtocolEndpointBase; onChannelClosed clears) */
#define SS_CHANNEL_OFF  0x09   /* uint8 channel id                                  */
#define SS_ROUTER_OFF   0x10   /* MessageRouter*                                    */
#define SS_SENSORS_HDR  0x28   /* std::set<int> header (root +8, leftmost +0x10, count +0x20) */
#define SS_FUEL_HDR     0x60   /* std::set<FuelType> header                         */
#define SS_CONN_VEC     0x88   /* std::vector<int> EV connector types (begin,end,cap) */
#define RBN_LEFT   0x10
#define RBN_RIGHT  0x18
#define RBN_VALUE  0x20
#define RB_NODE_SZ 0x28
#define HDR_ROOT   0x08
#define HDR_COUNT  0x20

#define SENSOR_VEHICLE_ENERGY_MODEL 23
#define FUEL_TYPE_ELECTRIC 10

/* ------------------------------------------------------------------ logging */
static FILE *g_log;
static char g_logpath[128];
static pthread_mutex_t g_log_mx = PTHREAD_MUTEX_INITIALIZER;
static void lg(const char *fmt, ...)
{
    if (!g_log) return;
    struct timespec ts; clock_gettime(CLOCK_REALTIME, &ts);
    struct tm tm; localtime_r(&ts.tv_sec, &tm);
    pthread_mutex_lock(&g_log_mx);
    if (ftell(g_log) > 512 * 1024) {               /* keep the RAM log bounded */
        if (ftruncate(fileno(g_log), 0) == 0) rewind(g_log);
        fprintf(g_log, "[log truncated at 512 KiB]\n");
    }
    fprintf(g_log, "[ev-aa %02d:%02d:%02d.%03ld] ", tm.tm_hour, tm.tm_min, tm.tm_sec, ts.tv_nsec / 1000000);
    va_list ap; va_start(ap, fmt); vfprintf(g_log, fmt, ap); va_end(ap);
    fputc('\n', g_log); fflush(g_log);
    pthread_mutex_unlock(&g_log_mx);
}

/* ---------------------------------------------------------------- tunables */
static int    g_cap_set = 0;          /* 1 = EV_AA_CAPACITY_WH given explicitly (wins over the car's BMS value) */
static int    g_curve_mode = -1;      /* EV_AA_CURVE: -1 auto (the variant's cars.json curve if it has one), 0 never, 1 always
                                         (a variant without a curve then gets the Inster Long Range curve, scaled) */
static int    g_capacity_wh = 0;      /* EV_AA_CAPACITY_WH; 0 = the car's BMS value via CAN, else the variant's cars.json size.
                                         Energy per 100 DISPLAYED SoC % (level = displayed SoC x this): on the Inster the pack
                                         V x A per displayed % = ~500 Wh and the BMS's own CR_Bms_EvEnergyCapa (can0 0x56D) =
                                         48999 Wh -> 49000 (cars.json). */
static int    g_soc_override = -1;
static double g_road_a = 0.0; static int g_road_a_set = 0;     /* EV_AA_ROAD_A wins over the variant's road_a */
static float  g_air_density = 1.225f, g_outside_temp = 15.0f;
static int    g_temp_set = 0;         /* 1 = EV_AA_OUTSIDE_TEMP given: sent as the outside temperature also with the live values on */
static int    g_live_opt = 1;         /* EV_AA_LIVE: 0 = no live values even with TRY_UNTESTED=1 (see LIVE VALUES) */
/* files the shim reads. Fixed on the car; a host test (EV_AA_SELFTEST) may point them elsewhere. */
#ifdef EV_AA_SELFTEST
#define RD_PATH(env, def) (getenv(env) ? getenv(env) : (def))
#else
#define RD_PATH(env, def) (def)
#endif
#define P_CONF     RD_PATH("EV_AA_T_CONF",     "/tmp/ev_aa_model.conf")
#define P_SETTINGS RD_PATH("EV_AA_T_SETTINGS", "/tmp/.ndg_settings.conf")
#define P_CANJSON  RD_PATH("EV_AA_T_CANJSON",  "/tmp/.ndg_can.json")
#define P_CARCONF  RD_PATH("EV_AA_T_CARCONF",  "/tmp/.ndg_car.conf")
static int    g_autoarm = 1, g_fuel_fix = 1;
static int    g_conn[8], g_nconn = 2;
static char   g_dbus_addr[256], g_dbus_send[128] = "dbus-send";
static char   g_car[32];              /* EV_AA_CAR: a cars.json variant id or car ("inster", "ev6"), or "fallback" */

static void set_kv(const char *k, const char *v)
{
    /* AA_EV_CAP_WH (the hub setting's name) is accepted as an alias: Oldcustard's settings use it under that name */
    if      (!strcmp(k, "EV_AA_CAPACITY_WH") || !strcmp(k, "AA_EV_CAP_WH")) { int x = atoi(v); if (x > 1000) { g_capacity_wh = x; g_cap_set = 1; } }
    else if (!strcmp(k, "EV_AA_CURVE"))        { g_curve_mode = !strcmp(v, "1") ? 1 : (!strcmp(v, "0") ? 0 : -1); }
    else if (!strcmp(k, "EV_AA_SOC"))          { int x = atoi(v); g_soc_override = (*v && x >= 0 && x <= 100) ? x : -1; }
    else if (!strcmp(k, "EV_AA_ROAD_A"))       { double x = strtod(v, NULL); if (*v && x == x && x >= 0 && x < 2000) { g_road_a = x; g_road_a_set = 1; } }
    else if (!strcmp(k, "EV_AA_CAR"))          snprintf(g_car, sizeof g_car, "%s", v);
    else if (!strcmp(k, "EV_AA_OUTSIDE_TEMP")) { if (*v) { g_outside_temp = (float)atof(v); g_temp_set = 1; } }
    else if (!strcmp(k, "EV_AA_LIVE"))         g_live_opt = strcmp(v, "0") != 0;
    else if (!strcmp(k, "EV_AA_AUTOARM"))      g_autoarm = atoi(v);
    else if (!strcmp(k, "EV_AA_FUEL_FIX"))     g_fuel_fix = atoi(v);
    else if (!strcmp(k, "EV_AA_DBUS_ADDR"))    snprintf(g_dbus_addr, sizeof g_dbus_addr, "%s", v);
    else if (!strcmp(k, "EV_AA_DBUS_SEND"))    { if (*v) snprintf(g_dbus_send, sizeof g_dbus_send, "%s", v); }
    else if (!strcmp(k, "EV_AA_CONNECTORS")) {
        g_nconn = 0; const char *p = v;
        while (*p && g_nconn < 8) {
            int x = atoi(p);
            if ((x >= 1 && x <= 9) || x == 101) g_conn[g_nconn++] = x;
            while (*p && *p != ',') p++;
            if (*p == ',') p++;
        }
    }
}
static void load_config(void)
{
    static const char *keys[] = { "EV_AA_CAPACITY_WH","EV_AA_CURVE","EV_AA_SOC","EV_AA_ROAD_A","EV_AA_OUTSIDE_TEMP",
        "EV_AA_AUTOARM","EV_AA_FUEL_FIX","EV_AA_DBUS_ADDR","EV_AA_DBUS_SEND","EV_AA_CONNECTORS","EV_AA_CAR","EV_AA_LIVE" };
    g_conn[0] = 2; g_conn[1] = 5; g_nconn = 2;     /* MENNEKES (Type 2) + COMBO_2 (CCS2) */
    g_capacity_wh = 0; g_cap_set = 0;              /* reload: a removed EV_AA_CAPACITY_WH line means auto again */
    g_outside_temp = 15.0f; g_temp_set = 0; g_live_opt = 1;
    for (unsigned i = 0; i < sizeof keys / sizeof keys[0]; i++) { const char *e = getenv(keys[i]); if (e) set_kv(keys[i], e); }
    if (!g_dbus_addr[0]) { const char *e = getenv("DBUS_SESSION_BUS_ADDRESS"); if (e) snprintf(g_dbus_addr, sizeof g_dbus_addr, "%s", e); }
    FILE *f = fopen(P_CONF, "r");
    if (f) {
        char line[512];
        while (fgets(line, sizeof line, f)) {
            line[strcspn(line, "\r\n")] = 0;
            char *eq = strchr(line, '='); if (!eq || line[0] == '#') continue;
            *eq = 0; char *v = eq + 1;
            size_t n = strlen(v); if (n >= 2 && (v[0] == '\'' || v[0] == '"') && v[n-1] == v[0]) { v[n-1] = 0; v++; }
            set_kv(line, v);
        }
        fclose(f);
    }
    char cl[64] = "none"; size_t o = 0;
    for (int i = 0; i < g_nconn && o + 6 < sizeof cl; i++) o += snprintf(cl + o, sizeof cl - o, "%s%d", i ? "," : "", g_conn[i]);
    lg("config: capacity=%d Wh (0 = BMS / car data) car=%s soc_override=%d road_a=%.1f N (%s) temp=%.1f C (%s) live=%s autoarm=%d fuel_fix=%d connectors_if_empty={%s} dbus_send=%s dbus_addr=%s",
       g_capacity_wh, g_car[0] ? g_car : "(match)", g_soc_override, g_road_a, g_road_a_set ? "set" : "car data", g_outside_temp,
       g_temp_set ? "set" : "default", g_live_opt ? "if TRY_UNTESTED=1" : "off (EV_AA_LIVE=0)", g_autoarm, g_fuel_fix, cl, g_dbus_send, g_dbus_addr[0] ? g_dbus_addr : "(inherited/none)");
}

/* ================================================================ protobuf */
typedef struct { unsigned char *b; size_t len, cap; } buf_t;
static void buf_init(buf_t *o){ o->cap=256; o->len=0; o->b=(unsigned char*)malloc(o->cap); }
static void buf_need(buf_t *o, size_t n){ if (o->len+n <= o->cap) return; while (o->len+n > o->cap) o->cap *= 2; o->b=(unsigned char*)realloc(o->b,o->cap); }
static void buf_u8(buf_t *o, unsigned char v){ buf_need(o,1); o->b[o->len++]=v; }
static void buf_varint(buf_t *o, uint64_t v){ buf_need(o,10); do { unsigned char x=v&0x7f; v>>=7; if (v) x|=0x80; o->b[o->len++]=x; } while (v); }
static void buf_tag(buf_t *o, int field, int wire){ buf_varint(o, ((uint64_t)field<<3)|wire); }
static void buf_i32f(buf_t *o, int field, float f){
    uint32_t bits; memcpy(&bits,&f,4); buf_tag(o,field,5); buf_need(o,4);
    o->b[o->len++]=bits&0xff; o->b[o->len++]=(bits>>8)&0xff; o->b[o->len++]=(bits>>16)&0xff; o->b[o->len++]=(bits>>24)&0xff;
}
static void buf_vfield(buf_t *o, int field, uint64_t v){ buf_tag(o,field,0); buf_varint(o,v); }
static void buf_msg(buf_t *o, int field, const buf_t *sub){
    buf_tag(o,field,2); buf_varint(o,sub->len); buf_need(o,sub->len); memcpy(o->b+o->len,sub->b,sub->len); o->len+=sub->len;
}
static void buf_free(buf_t *o){ free(o->b); o->b=NULL; }
static void emit_quantity_i(buf_t *p, int field, int value){ buf_t q; buf_init(&q); buf_vfield(&q,1,(uint64_t)(uint32_t)value); buf_msg(p,field,&q); buf_free(&q); }
static void emit_fquantity(buf_t *p, int field, float value){ buf_t q; buf_init(&q); buf_i32f(&q,1,value); buf_msg(p,field,&q); buf_free(&q); }

/* ---------------------------------------------------------------------------------------------------------------
 * VehicleEnergyModel = Google "Vehicle energy model v1.2" (maps.automotive.vehicle_energy_model; field numbers from the
 * public proto copy kangrio/CarService-AOSP proto/energy_model.proto + Open-HMG projection-ev-routing docs/ENERGY-MODEL.md):
 *   1 VehicleInfo { 2 mass_kilograms IWU, 3 battery_level_wh IWU, 4 battery_capacity_wh IWU, 5 hvac_status enum (0 unknown,
 *                   1 off, 2 on), 6 reference_air_density f, 7 external_temp_celsius f, 8 battery_temp_celsius f,
 *                   9 peak_motor_power_watts u32, 10 maximum_charging_rate_watts u32 }
 *   2 RoadLoadForce { 1 constant FWU, 2 linear FWU, 3 quadratic FWU }                    (IWU/FWU = {1 mean, 2 stddev})
 *   4 MaxRegenPower { 1 repeated { 1 energy_level_wh, 2 regeneration_rate_watts } }
 *   6 repeated DrainAtTime { 1 relative_time_sec, 3 drain_watts IWU }                     (auxiliary_drain_at_time)
 *   7 repeated DrainAtTemperature { 1 temp_celsius f, 4 total_drain_watts IWU }           (auxiliary_drain_at_temp)
 *     6 and 7 are repeated at the top level: each point is its own field, no wrapper message (addioCable b92bdce).
 *   8 ChargingCurves { 1 repeated ChargingCurveAtPower { 1 input_power_watts, 2 repeated { 1 energy_to_full_wh, 2 time_to_full_secs } } }
 * fix ("Unknown charge time" in Maps on-car): the old frame (ported from the E-GMP mod) sent the Ioniq 5 DC curve as
 * field 4 - that is MAX REGEN POWER, not charging - had NO field 8 (the charge-time tables), and sent a reserve-Wh number
 * as field 1.2, which is MASS (kg). Table order = Open-HMG's car-verified one: headroom descending (100 % .. 0.5 %),
 * no (0,0) point.
 * Per-car numbers (mass, motor, road load, regen, charging curve) come from cars.json (gen_cars.py -> cars_gen.h):
 * <phys> = the car's variant for this battery size (or its default, or the fallback = the Inster's estimates),
 * <cv> = the variant whose charging curve is sent (NULL = none: no field 8 and no 1.10, Maps shows charge time unknown).
 * --------------------------------------------------------------------------------------------------------------- */
#include "cars_gen.h"
/* DC charger output the car accepts at <soc> (W), the curve scaled in power from its pack (curve_ref_wh) to <capacity_wh>.
   The callers pass the capacity sent to Maps, or with the live values on and the car's own curve curve_ref_wh itself
   (factor 1: the capacity then only stretches the energy axis; after addioCable f3f175a, where the DC peak no longer
   follows the learned capacity). */
static float car_accept_w(const struct car_variant *cv, float soc, int capacity_wh){
    int i = (int)soc; float a, b, f;
    if (i < 0) { a = cv->curve_kw[0]; b = cv->curve_kw[1]; f = soc; }
    else if (i <= 100) { a = cv->curve_kw[i]; b = cv->curve_kw[i < 100 ? i + 1 : 100]; f = soc - (float)i; }
    else { a = b = cv->curve_kw[100]; f = soc - 100.0f; }
    return (a + f * (b - a)) * 1000.0f * (float)capacity_wh / (float)cv->curve_ref_wh; }
/* battery-side power from a charger of <input_w> at <soc>: DC = min(input, car curve) x dc_eff; AC = min(input, OBC) x
   ac_eff, limited by the DC curve near full */
static float charge_w(const struct car_variant *cv, int input_w, float soc, int capacity_wh){
    float car = car_accept_w(cv, soc, capacity_wh);
    if (input_w > 22000) { float p = (float)input_w < car ? (float)input_w : car; return p * cv->dc_eff; }
    float p = (input_w < cv->obc_w ? input_w : cv->obc_w) * cv->ac_eff;
    if (p > car * cv->dc_eff) p = car * cv->dc_eff;
    return p; }
static const int CHG_INPUT_W[] = { 350000, 150000, 100000, 50000, 25000, 11000, 7400, 3700, 2300 };
static void emit_iwu(buf_t *p, int field, int mean){ emit_quantity_i(p, field, mean); }
/* What the live values add to or change in the frame (see LIVE VALUES). on = 0: the frame as it always was. */
struct live {
    int on;
    int has_out; float out_c;         /* measured (or EV_AA_OUTSIDE_TEMP) outside temperature -> 1.7; else 1.7 is left out */
    int has_bat; float bat_c;         /* measured battery temperature -> 1.8 */
    int hvac_on;                      /* 1 = the climate system draws power -> 1.5 ON; 0 = unknown, 1.5 left out */
    int ndrain, drain[3][2];          /* field 6: {seconds from now, W} */
    int curve_wh;                     /* power scale of the DC curve, see car_accept_w; 0 = the capacity */
    double road_a, road_c;            /* road load A and C to send (the variant's cold-weather blend) */
};
static void build_frame(unsigned char **out, size_t *outlen, const struct car_variant *phys, const struct car_variant *cv,
                        int current_wh, int capacity_wh, float outside_temp, double road_a, const struct live *lv)
{
    int live = lv && lv->on;
    int curve_wh = live && lv->curve_wh > 0 ? lv->curve_wh : capacity_wh;
    if (current_wh < 1) current_wh = 1;              /* Maps drops the model if 1.3 is 0 */
    buf_t vi; buf_init(&vi);
    emit_iwu(&vi, 2, phys->mass_kg);
    emit_iwu(&vi, 3, current_wh);
    emit_iwu(&vi, 4, capacity_wh);
    /* only what the car has reported goes out as a measurement; an unknown value stays unknown = the field is left out
       (after addioCable 77ee7c6). Without the live values: the fixed EV_AA_OUTSIDE_TEMP (15 C), as always. */
    if (live && lv->hvac_on) buf_vfield(&vi, 5, 2 /* ON_HVAC_STATUS */);
    buf_i32f(&vi, 6, g_air_density);
    if (!live) buf_i32f(&vi, 7, outside_temp);
    else {
        if (lv->has_out) buf_i32f(&vi, 7, lv->out_c);
        if (lv->has_bat) buf_i32f(&vi, 8, lv->bat_c);
    }
    buf_vfield(&vi, 9, (uint64_t)(long)phys->motor_w);
    if (cv) buf_vfield(&vi, 10, (uint64_t)((long)cv->dc_peak_w * curve_wh / cv->curve_ref_wh));
    buf_t road; buf_init(&road);
    emit_fquantity(&road, 1, (float)(live ? lv->road_a : road_a));
    emit_fquantity(&road, 2, (float)phys->road_b);
    emit_fquantity(&road, 3, (float)(live ? lv->road_c : phys->road_c));
    /* 4: regen limit vs stored energy (Inster: -43 kW seen on the car; 60 kW assumed, tapering to 10 kW at full) */
    buf_t regen; buf_init(&regen);
    for (int i = 0; i < phys->nregen && i < 8; i++) { buf_t r; buf_init(&r);
        buf_vfield(&r, 1, (uint64_t)((long)phys->regen[i][0] * capacity_wh / 100)); buf_vfield(&r, 2, (uint64_t)(long)phys->regen[i][1]);
        buf_msg(&regen, 1, &r); buf_free(&r); }
    buf_t vem; buf_init(&vem);
    buf_msg(&vem, 1, &vi); buf_msg(&vem, 2, &road); buf_msg(&vem, 4, &regen);
    if (live) {
        /* 6: the measured auxiliary power now and the way back to the table below, {seconds from now, W}; nothing without
           a measurement (addioCable 7e0c7db). 7: auxiliary power by outside temperature, the car's cars.json table. */
        for (int i = 0; i < lv->ndrain && i < 3; i++) { buf_t d; buf_init(&d);
            buf_vfield(&d, 1, (uint64_t)(long)lv->drain[i][0]); emit_iwu(&d, 3, lv->drain[i][1]);
            buf_msg(&vem, 6, &d); buf_free(&d); }
        for (int i = 0; i < phys->naux && i < 8; i++) { buf_t d; buf_init(&d);
            buf_i32f(&d, 1, (float)phys->aux[i][0]); emit_iwu(&d, 4, phys->aux[i][1]);
            buf_msg(&vem, 7, &d); buf_free(&d); }
    }
    if (cv) {
        /* 8.1 charge-time tables: for each charger power, (Wh still to full, seconds to full) at headroom 100..10 % (5 %),
           9..1 % (1 %), 0.5 %. Time = integral over SoC of (capacity/100 Wh per %) / battery power. */
        buf_t curves; buf_init(&curves);
        static float H[29]; int nh = 0;
        for (int h = 100; h >= 10; h -= 5) H[nh++] = (float)h;
        for (int h = 9; h >= 1; h--) H[nh++] = (float)h;
        H[nh++] = 0.5f;
        for (size_t c = 0; c < sizeof CHG_INPUT_W / sizeof CHG_INPUT_W[0]; c++) {
            int in_w = CHG_INPUT_W[c];
            buf_t row; buf_init(&row); buf_vfield(&row, 1, (uint64_t)in_w);
            for (int k = 0; k < nh; k++) {
                float h = H[k], secs = 0.0f, wh_per_pct = capacity_wh / 100.0f;   /* capacity = energy per 100 displayed % */
                for (float soc = 100.0f - h; soc < 100.0f; soc += 0.1f) { float p = charge_w(cv, in_w, soc + 0.05f, curve_wh); if (p < 100.0f) p = 100.0f; secs += wh_per_pct * 0.1f / p * 3600.0f; }
                buf_t pt; buf_init(&pt);
                buf_vfield(&pt, 1, (uint64_t)(long)(h * wh_per_pct + 0.5f)); buf_vfield(&pt, 2, (uint64_t)(long)(secs + 0.5f));
                buf_msg(&row, 2, &pt); buf_free(&pt);
            }
            buf_msg(&curves, 1, &row); buf_free(&row);
        }
        /* field 8 = ChargingCurves; its field 1 entries are already the repeated ChargingCurveAtPower in <curves> */
        buf_msg(&vem, 8, &curves); buf_free(&curves);
    }
    buf_free(&vi); buf_free(&road); buf_free(&regen);
    buf_t frame; buf_init(&frame);
    buf_u8(&frame, 0x80); buf_u8(&frame, 0x03);
    buf_msg(&frame, SENSOR_VEHICLE_ENERGY_MODEL, &vem);
    buf_free(&vem);
    *out = frame.b; *outlen = frame.len;
}

/* ============================================== SoC: CAN first, session D-Bus as the fallback (passive) */
static int g_last_soc = -1;   /* SoC of the last model sent */
/* ndg_canrx (receive-only) publishes the cluster display SoC in /tmp/.ndg_can.json as "SOC":x,"SOC_OK":1,"SOC_AGE":ms.
 * The file must be fresh (written in the last 30 s: ndg_canrx is running) and the value at most 30 s old. */
static char *read_can_json(char *buf)          /* buf: 16 KiB; NULL = missing or stale */
{
    const char *path = P_CANJSON;
    struct stat st; if (stat(path, &st) != 0) return NULL;
    time_t now = time(NULL); if (now - st.st_mtime > 30 || st.st_mtime - now > 30) return NULL;
    FILE *f = fopen(path, "r"); if (!f) return NULL;
    size_t n = fread(buf, 1, 16383, f); fclose(f); buf[n] = 0; return buf;
}
static int json_num(const char *buf, const char *key, double *out)   /* "KEY":<finite number> */
{
    char k[40]; snprintf(k, sizeof k, "\"%s\":", key);
    const char *q = strstr(buf, k); if (!q) return 0;
    q += strlen(k); char *e; double v = strtod(q, &e);
    if (e == q || !(v == v) || v > DBL_MAX || v < -DBL_MAX) return 0;
    *out = v; return 1;
}
static int read_soc_can(void)
{
    static char buf[16384]; double v, age;
    if (!read_can_json(buf) || !strstr(buf, "\"SOC_OK\":1") || !json_num(buf, "SOC", &v) || v < 0 || v > 100) return -1;
    /* 3D-High cars send the SoC frame (0x2FC) only when it changes: a value minutes old is still the current one while
       ndg_canrx runs (the file's own freshness is checked in read_can_json). On an EV6 the 30 s limit left Maps without
       a SoC for the whole session (konwin, #8). Other families keep the limit. */
    int onchange = strstr(buf, "\"SOC_SRC\":\"3DH") != NULL;
    if (json_num(buf, "SOC_AGE", &age) && (age < 0 || (!onchange && age > 30000))) return -1;
    return (int)v;      /* Oldcustard cdae7fe: floor - the CAN value has 0.5 % resolution and the car's cluster truncates (79.5 % -> 79 %) */
}
/* the pack size from the car's own BMS (2D 0x56D CR_Bms_EvEnergyCapa, Wh) when ndg_canrx has it. Used unless
 * EV_AA_CAPACITY_WH was set explicitly. Plausible range only (10..150 kWh). */
static int read_cap_can(void)
{
    static char buf[16384]; double v;
    if (!read_can_json(buf) || !strstr(buf, "\"CAPWH_OK\":1") || !json_num(buf, "CAPWH", &v) || v < 10000 || v > 150000) return -1;
    return (int)(v + 0.5);
}
/* SoC from session D-Bus com.lge.hkmc.avn.appfunc.appphev /PhevInterface get_bat_state (dbus-send --print-reply).
 * Only a plausible value counts: an integer 0..100, or a normal double 0.5..100. Junk is rejected: on 3D-High cars the
 * reply can be a non-double bit pattern printed as a double - Oldcustard e4269f0 ("double 5.16389e-314", IONIQ 6) and
 * ultragain's issue (~4.24e-314, Kia EV6) - which the old parser read as 5 % / 4 %. <rej> gets the rejected text.
 * Returns the SoC, or -1. */
static double fabs_(double x) { return x < 0 ? -x : x; }
static int read_soc_dbus(char *rej, size_t rejsz)
{
    static const char *types[] = { "double", "uint32", "int32", "uint16", "int16", "byte" };
    char cmd[640];
    if (g_dbus_addr[0] && !strchr(g_dbus_addr, '\''))
        snprintf(cmd, sizeof cmd, "DBUS_SESSION_BUS_ADDRESS='%s' %s --session --print-reply --reply-timeout=2000 "
                 "--dest=com.lge.hkmc.avn.appfunc.appphev /PhevInterface com.lge.hkmc.avn.appfunc.appphev.phevinterface.get_bat_state 2>/dev/null",
                 g_dbus_addr, g_dbus_send);
    else
        snprintf(cmd, sizeof cmd, "%s --session --print-reply --reply-timeout=2000 "
                 "--dest=com.lge.hkmc.avn.appfunc.appphev /PhevInterface com.lge.hkmc.avn.appfunc.appphev.phevinterface.get_bat_state 2>/dev/null",
                 g_dbus_send);
    rej[0] = 0;
    FILE *p = popen(cmd, "r");
    if (!p) return -1;
    char line[512]; int soc = -1, rejected = 0;
    while (fgets(line, sizeof line, p)) {
        char *q = NULL; int isdbl = 0;
        for (unsigned t = 0; t < sizeof types / sizeof types[0] && !q; t++) {
            char *kw = strstr(line, types[t]);              /* a whole type word ("uint32" also holds "int32") */
            if (kw && (kw == line || !isalnum((unsigned char)kw[-1]))) { q = kw + strlen(types[t]); isdbl = t == 0; }
        }
        if (!q) continue;
        const char *ln = line;
        while (*q == ' ' || *q == '\t') q++;
        if (!*q || *q == '\n') continue;
        char *e; errno = 0; double v = strtod(q, &e); int ok = 0;
        if (e != q) {
            while (*e == ' ' || *e == '\t' || *e == '\r' || *e == '\n') e++;
            if (!*e && errno != ERANGE && v == v && v <= DBL_MAX && v >= -DBL_MAX) {
                if (isdbl) ok = (v == 0 || fabs_(v) >= DBL_MIN) && v >= 0.5 && v <= 100;
                else       ok = v >= 0 && v <= 100 && v == (double)(long)v;
            }
        }
        if (ok) { int s = (int)(v + 0.5); if (s >= 0 && soc < 0) soc = s; }
        else if (!rejected) {
            snprintf(rej, rejsz, "%.79s", ln); rej[strcspn(rej, "\r\n")] = 0; rejected = 1; }
    }
    pclose(p);
    if (soc >= 0) rej[0] = 0;
    return soc;
}

/* ============================================== live values from ndg_canrx (UNTESTED; see LIVE VALUES in the header) */
/* The one switch: TRY_UNTESTED=1 in the hub's settings ("Untested features"). AA_EV_LIVE=0 there, or EV_AA_LIVE=0 in the
 * conf, keeps the live values off even then. Read at every model (a small tmpfs file), so it needs no reload. */
static int live_enabled(const char **why)
{
    int unt = 0, opt = 1; char ln[160];
    FILE *f = fopen(P_SETTINGS, "r");
    if (f) {
        while (fgets(ln, sizeof ln, f)) {
            if (!strncmp(ln, "TRY_UNTESTED=", 13)) unt = ln[13] == '1' && !isdigit((unsigned char)ln[14]);
            else if (!strncmp(ln, "AA_EV_LIVE=", 11)) opt = ln[11] != '0';
        }
        fclose(f);
    }
    if (!unt)        { *why = "Untested features are off"; return 0; }
    if (!opt)        { *why = "AA_EV_LIVE=0"; return 0; }
    if (!g_live_opt) { *why = "EV_AA_LIVE=0"; return 0; }
    *why = "TRY_UNTESTED=1"; return 1;
}
/* What ndg_canrx has decoded (can-rx/FIELDS.md). A value counts once its <KEY>_OK is 1 and it is plausible. */
struct canlive {
    int has_out; double out_c;        /* AMB: outside temperature (2D 0x1DF / 0x531; 3D-High 0x226, IONIQ 5 0x31C) */
    int has_bat; double bat_c;        /* BT_MIN: coldest battery module / cell */
    int soh;                          /* SOH %, -1 = unknown (IONIQ 5 only) */
    int has_clim; double clim_w;      /* climate: the 3D-High climate total (DATCW, 0x092), else A/C + PTC (CLIMW) */
    int has_ldc; double ldc_w;        /* 12 V system (LDCW) */
    int heater_w;                     /* battery heater (BT_HEATER), 0 = off or never seen */
};
static int json_val(const char *buf, const char *key, double lo, double hi, double max_age_ms, double *out)
{
    char k[40]; double v, age;
    snprintf(k, sizeof k, "\"%s_OK\":1", key);
    if (!strstr(buf, k) || !json_num(buf, key, &v) || v < lo || v > hi) return 0;
    if (max_age_ms > 0) { snprintf(k, sizeof k, "%s_AGE", key); if (!json_num(buf, k, &age) || age < 0 || age > max_age_ms) return 0; }
    *out = v; return 1;
}
static void read_live(struct canlive *c)
{
    static char buf[16384]; double v;
    memset(c, 0, sizeof *c); c->soh = -1;
    if (!read_can_json(buf)) return;
    /* 3D-High: the climate (0x092) and 12 V (0x257) power frames come several times a second (longest gap with the car
       awake: 7 s, addioCable 7e0c7db), so a value older than 30 s is gone. The 2D frames may only come on a change (a
       steady 0 W never repeats): there the value counts while ndg_canrx itself is running (the file's own freshness). */
    double max_age = strstr(buf, "\"FAM\":\"3DH\"") ? 30000.0 : 0.0;
    if (json_val(buf, "AMB", -40, 60, 0, &v))    { c->has_out = 1; c->out_c = v; }
    if (json_val(buf, "BT_MIN", -40, 65, 0, &v)) { c->has_bat = 1; c->bat_c = v; }
    if (json_val(buf, "SOH", 50, 100, 0, &v))    c->soh = (int)v;
    if (json_val(buf, "DATCW", 0, 10000, max_age, &v) || json_val(buf, "CLIMW", 0, 10000, max_age, &v)) { c->has_clim = 1; c->clim_w = v; }
    if (json_val(buf, "LDCW", 0, 2550, max_age, &v)) { c->has_ldc = 1; c->ldc_w = v; }
    if (json_val(buf, "BT_HEATER", 0, 10000, 0, &v)) c->heater_w = (int)v;
}
/* The auxiliary power sent to Maps, after addioCable 7e0c7db: climate + 12 V, smoothed over about a minute and only
 * moved in steps of 400 W (rounded to 100 W). The raw values change several times a second and Maps plans a new route
 * once the power moves by about 500 W; a 10 s peak must not get through. Climate or 12 V alone would be too low a
 * total: then there is no measurement and Maps keeps to the temperature table. The battery heater is kept apart (it
 * fades out in the forecast). Sampled about once a second while a phone is connected. */
#define AUX_SMOOTH_S 60.0
#define AUX_STEP_W   400.0
static double g_aux_mean = -1.0, g_aux_at;
static int g_aux_w = -1, g_heater_w, g_hvac_on;      /* g_aux_w: -1 = no measurement */
#ifdef EV_AA_SELFTEST
static double t_clock = -1.0;                         /* host tests set the clock */
#endif
static double mono_s(void)
{
#ifdef EV_AA_SELFTEST
    if (t_clock >= 0) return t_clock;
#endif
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return (double)ts.tv_sec + ts.tv_nsec / 1e9;
}
static void aux_reset(void) { g_aux_mean = -1.0; g_aux_w = -1; g_heater_w = 0; g_hvac_on = 0; }
static void aux_sample(const struct canlive *c)
{
    double now = mono_s();
    g_heater_w = c->heater_w;
    /* climate state: ON once the system draws 150 W or more (addioCable 7e0c7db), unknown again below 50 W - a small
       draw (blower only) does not say whether it is on, and "off" is never inferred from the power */
    if (!c->has_clim || c->clim_w < 50) g_hvac_on = 0; else if (c->clim_w >= 150) g_hvac_on = 1;
    if (!c->has_clim || !c->has_ldc) { g_aux_mean = -1.0; g_aux_w = -1; return; }
    double w = c->clim_w + c->ldc_w;
    if (g_aux_mean < 0) g_aux_mean = w;
    else {
        double dt = now - g_aux_at;
        if (dt < 1.0) return;
        g_aux_mean += (w - g_aux_mean) * dt / (dt + AUX_SMOOTH_S);    /* first-order low-pass, no libm */
    }
    g_aux_at = now;
    if (g_aux_w < 0 || fabs_(g_aux_mean - g_aux_w) >= AUX_STEP_W) g_aux_w = (int)(g_aux_mean / 100.0 + 0.5) * 100;
}
/* the variant's auxiliary power (W) at an outside temperature, from its cars.json table; <dflt> without a table */
static int aux_table_w(const struct car_variant *v, double t, int dflt)
{
    int n = v->naux; if (n < 1) return dflt;
    if (t <= v->aux[0][0]) return v->aux[0][1];
    for (int i = 0; i + 1 < n; i++)
        if (t <= v->aux[i + 1][0])
            return (int)(v->aux[i][1] + (v->aux[i + 1][1] - v->aux[i][1]) * (t - v->aux[i][0]) / (v->aux[i + 1][0] - v->aux[i][0]) + 0.5);
    return v->aux[n - 1][1];
}

/* ===================================================== resolution + validation */
typedef int  (*isvalid_t)(int);
typedef long (*hsr_t)(void *self, const void *req);
typedef void (*adi_t)(void *self, void *resp);
typedef void (*dtor_t)(void *self);
typedef void (*sendresp_t)(void *self, int status);
typedef void (*qout_t)(void *router, unsigned char ch, void *data, size_t len);
typedef void (*rb_insert_t)(int insert_left, void *z, void *p, void *header);
typedef void *(*opnew_t)(size_t);

static uintptr_t  B;                 /* libreceiver-lib load base */
static int        g_valid;
static sendresp_t p_sendresp;
static qout_t     p_qout;
static rb_insert_t p_rb_insert;
static opnew_t    p_opnew;

static int find_base_cb(struct dl_phdr_info *i, size_t s, void *d)
{
    (void)s; (void)d;
    const char *n = i->dlpi_name; if (!n) return 0;
    const char *sl = strrchr(n, '/'); const char *b = sl ? sl + 1 : n;
    if (!strcmp(b, "libreceiver-lib.so")) { B = i->dlpi_addr; return 1; }
    return 0;
}

static int resolve_and_validate(void)
{
    B = 0; dl_iterate_phdr(find_base_cb, NULL);
    if (!B) return -1;                                   /* not loaded (yet) */
    void *h = dlopen("libreceiver-lib.so", RTLD_LAZY | RTLD_NOLOAD);
    if (!h) { lg("LANDMARK FAIL: libreceiver-lib mapped at %#lx but dlopen(NOLOAD) failed: %s", (unsigned long)B, dlerror()); return -2; }
    struct { const char *n; uintptr_t rva; } sy[] = {
        { "_Z18SensorType_IsValidi", RVA_ISVALID },
        { "_ZN12SensorSource18sendSensorResponseEi", RVA_SENDRESP },
        { "_ZN12SensorSource19handleSensorRequestERK13SensorRequest", RVA_HSR },
        { "_ZN12SensorSource16addDiscoveryInfoEP24ServiceDiscoveryResponse", RVA_ADI },
        { "_ZN12SensorSource12routeMessageEhtRK10shared_ptrI8IoBufferE", RVA_ROUTE },
        { "_ZN13MessageRouter13queueOutgoingEhPvm", RVA_QOUT },
        { "_ZTV12SensorSource", RVA_VTBL },
    };
    int ok = 1;
    for (unsigned i = 0; i < sizeof sy / sizeof sy[0]; i++) {
        void *a = dlsym(h, sy[i].n);
        if ((uintptr_t)a != B + sy[i].rva) { lg("LANDMARK FAIL %s dlsym=%p expected=%#lx", sy[i].n, a, (unsigned long)(B + sy[i].rva)); ok = 0; }
    }
    dlclose(h);                                           /* drops only our NOLOAD ref */
    struct { const char *n; uintptr_t rva; const unsigned char *b; size_t len; } pro[] = {
        { "handleSensorRequest prologue", RVA_HSR, PRO_HSR, sizeof PRO_HSR },
        { "addDiscoveryInfo prologue",    RVA_ADI, PRO_ADI, sizeof PRO_ADI },
        { "SensorType_IsValid body (cmp $0x15)", RVA_ISVALID, PRO_ISV, sizeof PRO_ISV },
        { "~SensorSource D1 prologue",    RVA_D1, PRO_DTOR, sizeof PRO_DTOR },
        { "~SensorSource D0 prologue",    RVA_D0, PRO_DTOR, sizeof PRO_DTOR },
        { "sendSensorResponse prologue",  RVA_SENDRESP, PRO_SRESP, sizeof PRO_SRESP },
        { "MessageRouter::queueOutgoing prologue", RVA_QOUT, PRO_QOUT, sizeof PRO_QOUT },
    };
    for (unsigned i = 0; i < sizeof pro / sizeof pro[0]; i++)
        if (memcmp((void *)(B + pro[i].rva), pro[i].b, pro[i].len)) { lg("LANDMARK FAIL %s @%#lx bytes differ", pro[i].n, (unsigned long)(B + pro[i].rva)); ok = 0; }
    if (*(uintptr_t *)(B + SLOT_ROUTE) != B + RVA_ROUTE) { lg("LANDMARK FAIL vtable[5] routeMessage = %#lx", (unsigned long)*(uintptr_t *)(B + SLOT_ROUTE)); ok = 0; }
    p_rb_insert = (rb_insert_t)dlsym(RTLD_DEFAULT, "_ZSt29_Rb_tree_insert_and_rebalancebPSt18_Rb_tree_node_baseS0_RS_");
    p_opnew     = (opnew_t)dlsym(RTLD_DEFAULT, "_Znwm");
    if (!p_rb_insert || !p_opnew) { lg("LANDMARK FAIL libstdc++ rb_insert=%p operator new=%p", (void *)p_rb_insert, (void *)p_opnew); ok = 0; }
    if (!ok) return -3;
    p_sendresp = (sendresp_t)(B + RVA_SENDRESP);
    p_qout     = (qout_t)(B + RVA_QOUT);
    lg("landmarks VALIDATED: libreceiver-lib base=%#lx (IsValid=%#lx HSR=%#lx ADI=%#lx D1=%#lx D0=%#lx sendResp=%#lx queueOutgoing=%#lx vtable=%#lx)",
       (unsigned long)B, (unsigned long)(B + RVA_ISVALID), (unsigned long)(B + RVA_HSR), (unsigned long)(B + RVA_ADI),
       (unsigned long)(B + RVA_D1), (unsigned long)(B + RVA_D0), (unsigned long)(B + RVA_SENDRESP), (unsigned long)(B + RVA_QOUT),
       (unsigned long)(B + RVA_VTBL));
    return 0;
}

/* ======================================================= live-object tracking */
static pthread_mutex_t g_mx = PTHREAD_MUTEX_INITIALIZER;   /* guards g_ss + set edits from our side */
static void *volatile g_ss;          /* live SensorSource* (set by hk_adi/hk_hsr, cleared by hk_d0/d1) */
static volatile int g_armed;
static volatile int g_req23;         /* phone sent SensorRequest(23) on g_ss */
static volatile unsigned long g_sent;
static volatile int g_session_logged_open;

static int is_sensorsource(void *p) { return p && *(uintptr_t *)p == B + RVA_VPTR; }

static void note_ss(void *self)
{
    if (!is_sensorsource(self)) return;
    pthread_mutex_lock(&g_mx);
    if (g_ss != self) { g_ss = self; g_req23 = 0; g_sent = 0; g_session_logged_open = 0; lg("live SensorSource = %p", self); }
    pthread_mutex_unlock(&g_mx);
}

/* std::set<int> helpers on a raw libstdc++ _Rb_tree header (header at hdr) */
static void rb_collect(void *n, int *out, int *k, int max)
{
    if (!n || *k >= max) return;
    rb_collect(*(void **)((char *)n + RBN_LEFT), out, k, max);
    if (*k < max) out[(*k)++] = *(int *)((char *)n + RBN_VALUE);
    rb_collect(*(void **)((char *)n + RBN_RIGHT), out, k, max);
}
static void set_fmt(unsigned char *hdr, char *s, size_t cap)
{
    int v[64], k = 0; rb_collect(*(void **)(hdr + HDR_ROOT), v, &k, 64);
    size_t o = 0; s[0] = 0;
    for (int i = 0; i < k && o + 8 < cap; i++) o += snprintf(s + o, cap - o, "%s%d", i ? "," : "", v[i]);
    if (!k) snprintf(s, cap, "(empty)");
}
/* returns 1 inserted, 0 already present, -1 error */
static int set_insert(unsigned char *hdr, int key)
{
    void *x = *(void **)(hdr + HDR_ROOT), *parent = hdr; int left = 1;
    while (x) {
        parent = x; int xv = *(int *)((char *)x + RBN_VALUE);
        if (key < xv)      { left = 1; x = *(void **)((char *)x + RBN_LEFT); }
        else if (key > xv) { left = 0; x = *(void **)((char *)x + RBN_RIGHT); }
        else return 0;
    }
    void *z = p_opnew(RB_NODE_SZ);                 /* freed by the set's own _M_erase via operator delete */
    if (!z) return -1;
    memset(z, 0, RB_NODE_SZ);
    *(int *)((char *)z + RBN_VALUE) = key;
    p_rb_insert(left, z, parent, hdr);
    *(size_t *)(hdr + HDR_COUNT) += 1;
    return 1;
}

/* =================================================================== hooks */
static isvalid_t o_isvalid; static hsr_t o_hsr; static adi_t o_adi; static dtor_t o_d1, o_d0;

static int hk_isvalid(int t)
{
    if (t == SENSOR_VEHICLE_ENERGY_MODEL) return 1;
    return o_isvalid(t);
}

static long hk_hsr(void *self, const void *req)
{
    note_ss(self);
    int type = *(const int *)((const unsigned char *)req + 0x28);
    if (type == SENSOR_VEHICLE_ENERGY_MODEL && g_armed) {
        g_req23 = 1;
        p_sendresp(self, 0 /* STATUS_SUCCESS */);
        lg("PHONE REQUESTED sensor 23 (VehicleEnergyModel) -> replied SUCCESS");
        return 0;
    }
    return o_hsr(self, req);
}

static void hk_adi(void *self, void *resp)
{
    if (g_armed && is_sensorsource(self)) {
        note_ss(self);
        unsigned char *ss = (unsigned char *)self;
        char before[256], fuel[128], after[256];
        set_fmt(ss + SS_SENSORS_HDR, before, sizeof before);
        int r = set_insert(ss + SS_SENSORS_HDR, SENSOR_VEHICLE_ENERGY_MODEL);
        set_fmt(ss + SS_SENSORS_HDR, after, sizeof after);
        if (g_fuel_fix) {
            int fr = set_insert(ss + SS_FUEL_HDR, FUEL_TYPE_ELECTRIC);
            if (fr == 1) lg("discovery: FuelType ELECTRIC(10) was missing -> added");
        }
        set_fmt(ss + SS_FUEL_HDR, fuel, sizeof fuel);
        int **vec = (int **)(ss + SS_CONN_VEC);       /* begin,end,cap */
        if (vec[0] == vec[1] && g_nconn > 0) {
            int *a = (int *)p_opnew(sizeof(int) * g_nconn);   /* vector dtor frees begin via operator delete */
            if (a) { memcpy(a, g_conn, sizeof(int) * g_nconn); vec[0] = a; vec[1] = a + g_nconn; vec[2] = a + g_nconn;
                     lg("discovery: no EV connector types advertised -> added %d type(s)", g_nconn); }
        }
        char conn[64]; size_t o = 0; conn[0] = 0;
        for (int *p = vec[0]; p && p < vec[1] && o + 6 < sizeof conn; p++) o += snprintf(conn + o, sizeof conn - o, "%s%d", p == vec[0] ? "" : ",", *p);
        lg("discovery: SensorSource %p sensors {%s} -> {%s} (%s); fuel {%s}; connectors {%s}",
           self, before, after, r == 1 ? "23 inserted" : r == 0 ? "23 already present" : "INSERT FAILED", fuel, conn[0] ? conn : "(empty)");
        o_adi(self, resp);
        lg("SENSOR 23 ADVERTISED in ServiceDiscoveryResponse (phone will see VehicleEnergyModel support)");
        return;
    }
    o_adi(self, resp);
}

static void forget_if_live(void *self)
{
    if (g_ss != self) return;
    pthread_mutex_lock(&g_mx);
    if (g_ss == self) { g_ss = NULL; lg("SensorSource %p destroyed (session ended); sent %lu model(s); sender idle", self, g_sent); }
    pthread_mutex_unlock(&g_mx);
}
static void hk_d1(void *self) { forget_if_live(self); o_d1(self); }
static void hk_d0(void *self) { forget_if_live(self); o_d0(self); }

/* ============================================================ slot patching */
typedef struct { const char *name; uintptr_t slot, orig_rva; void *hook; void **save; int on; } hookdef;
static hookdef H[] = {   /* arm order: IsValid, HSR, D1, D0, ADI (ADI last: advertise only once requests are handled) */
    { "GOT SensorType_IsValid",        SLOT_ISVALID, RVA_ISVALID, (void *)hk_isvalid, (void **)&o_isvalid, 0 },
    { "GOT handleSensorRequest",       SLOT_HSR,     RVA_HSR,     (void *)hk_hsr,     (void **)&o_hsr,     0 },
    { "vtbl[0] ~SensorSource(D1)",     SLOT_D1,      RVA_D1,      (void *)hk_d1,      (void **)&o_d1,      0 },
    { "vtbl[1] ~SensorSource(D0)",     SLOT_D0,      RVA_D0,      (void *)hk_d0,      (void **)&o_d0,      0 },
    { "vtbl[7] addDiscoveryInfo",      SLOT_ADI,     RVA_ADI,     (void *)hk_adi,     (void **)&o_adi,     0 },
};
#define NH ((int)(sizeof H / sizeof H[0]))

static int page_prot(uintptr_t a)
{
    FILE *f = fopen("/proc/self/maps", "r"); if (!f) return -1;
    char line[512]; int prot = -1;
    while (fgets(line, sizeof line, f)) {
        unsigned long lo, hi; char pm[8];
        if (sscanf(line, "%lx-%lx %7s", &lo, &hi, pm) != 3) continue;
        if (a >= lo && a < hi) { prot = (pm[0]=='r'?PROT_READ:0) | (pm[1]=='w'?PROT_WRITE:0) | (pm[2]=='x'?PROT_EXEC:0); break; }
    }
    fclose(f); return prot;
}
static int write_slot(uintptr_t slot, uintptr_t val)
{
    long pg = sysconf(_SC_PAGESIZE);
    uintptr_t page = slot & ~(uintptr_t)(pg - 1);
    int prot = page_prot(slot);
    if (prot < 0) { lg("  slot %#lx: not in /proc/self/maps", (unsigned long)slot); return -1; }
    if (!(prot & PROT_WRITE) && mprotect((void *)page, pg, prot | PROT_WRITE) != 0) { lg("  slot %#lx: mprotect RW failed: %s", (unsigned long)slot, strerror(errno)); return -1; }
    __atomic_store_n((uintptr_t *)slot, val, __ATOMIC_SEQ_CST);
    if (!(prot & PROT_WRITE)) mprotect((void *)page, pg, prot);
    return 0;
}

static void disarm(const char *why);
static int arm(void)
{
    if (!g_valid) { lg("arm: REFUSED (landmarks not validated)"); return -1; }
    int already = 1; for (int i = 0; i < NH; i++) if (!H[i].on) already = 0;
    if (already) { lg("arm: already armed"); return 0; }
    /* validate every slot BEFORE touching any */
    for (int i = 0; i < NH; i++) {
        if (H[i].on) continue;
        uintptr_t cur = *(uintptr_t *)(B + H[i].slot), want = B + H[i].orig_rva;
        if (cur != want) { lg("arm: REFUSED %s slot %#lx holds %#lx, expected original %#lx (someone else hooked it?)",
                              H[i].name, (unsigned long)(B + H[i].slot), (unsigned long)cur, (unsigned long)want); return -1; }
    }
    g_armed = 1;
    for (int i = 0; i < NH; i++) {
        if (H[i].on) continue;
        uintptr_t s = B + H[i].slot, orig = *(uintptr_t *)s;
        *H[i].save = (void *)orig;
        if (write_slot(s, (uintptr_t)H[i].hook) != 0 || *(uintptr_t *)s != (uintptr_t)H[i].hook) {
            lg("arm: FAILED writing %s - rolling back", H[i].name); disarm("arm failure"); return -1;
        }
        H[i].on = 1;
        lg("HOOK INSTALLED %-28s slot %#lx: %#lx -> %#lx (original kept)", H[i].name, (unsigned long)s, (unsigned long)orig, (unsigned long)(uintptr_t)H[i].hook);
    }
    lg("ARMED: sensor 23 will be advertised on the NEXT Android Auto service discovery (phone connect)");
    return 0;
}

static void disarm(const char *why)
{
    g_armed = 0;
    for (int i = NH - 1; i >= 0; i--) {
        if (!H[i].on) continue;
        uintptr_t s = B + H[i].slot, cur = *(uintptr_t *)s;
        if (cur != (uintptr_t)H[i].hook) { lg("disarm: %s slot %#lx holds %#lx (not our hook) - left alone", H[i].name, (unsigned long)s, (unsigned long)cur); H[i].on = 0; continue; }
        if (write_slot(s, (uintptr_t)*H[i].save) == 0) { H[i].on = 0; lg("HOOK REMOVED %-28s slot %#lx restored to %#lx", H[i].name, (unsigned long)s, (unsigned long)(uintptr_t)*H[i].save); }
        else lg("disarm: FAILED restoring %s", H[i].name);
    }
    if (g_ss) lg("disarm (%s): live SensorSource %p keeps 23 in its set until the session ends (harmless: requests for 23 now get the stock error reply)", why, g_ss);
    else      lg("disarm (%s): done, no live session", why);
}

/* ============================================================ worker thread */
static void status(void)
{
    void *ss = g_ss; int open = ss ? *(volatile unsigned char *)((char *)ss + SS_OPEN_OFF) : -1;
    lg("STATUS pid=%d armed=%d hooks=%d%d%d%d%d base=%#lx ss=%p channel_open=%d ch=%d phone_requested_23=%d models_sent=%lu last_soc=%d",
       (int)getpid(), g_armed, H[0].on, H[1].on, H[2].on, H[3].on, H[4].on, (unsigned long)B, ss, open,
       ss ? *(unsigned char *)((char *)ss + SS_CHANNEL_OFF) : -1, g_req23, g_sent, g_last_soc);
}

/* ---- which car (cars.json): EV_AA_CAR, else CARTYPE / PVV from /tmp/.ndg_car.conf (payload.sh), else the fallback.
 * Returns the car's first variant (or a fixed variant: *fixed = 1), and the reason in <why>. */
static const struct car_variant *pick_car(char *why, size_t wsz, int *fixed)
{
    *fixed = 0; why[0] = 0;
    if (g_car[0]) {
        if (!strcmp(g_car, "fallback")) { *fixed = 1; snprintf(why, wsz, "EV_AA_CAR=%s", g_car); return &CAR_FALLBACK; }
        for (int i = 0; i < NCARS; i++) if (!strcmp(CARS[i].id, g_car)) { *fixed = 1; snprintf(why, wsz, "EV_AA_CAR=%s", g_car); return &CARS[i]; }
        for (int i = 0; i < NCARS; i++) if (!strcmp(CARS[i].car, g_car)) { snprintf(why, wsz, "EV_AA_CAR=%s", g_car); return &CARS[i]; }
        snprintf(why, wsz, "EV_AA_CAR=%s is not in cars.json -> ", g_car);
    }
    char ct[16] = "", pvv[16] = "", l[128];
    FILE *f = fopen(P_CARCONF, "r");
    if (f) {
        while (fgets(l, sizeof l, f)) {
            l[strcspn(l, "\r\n")] = 0;
            if (!strncmp(l, "CARTYPE=", 8)) snprintf(ct, sizeof ct, "%.15s", l + 8);
            else if (!strncmp(l, "PVV=", 4)) { snprintf(pvv, sizeof pvv, "%.15s", l + 4); for (char *p = pvv; *p; p++) *p = (char)tolower((unsigned char)*p); }
        }
        fclose(f);
    }
    size_t o = strlen(why);
    if (ct[0]) for (int i = 0; i < NCARS; i++) for (int k = 0; k < 4; k++)
        if (CARS[i].cartype[k] && !strcmp(CARS[i].cartype[k], ct)) { snprintf(why + o, wsz - o, "CARTYPE=%s", ct); return &CARS[i]; }
    if (pvv[0]) for (int i = 0; i < NCARS; i++) for (int k = 0; k < 4; k++)
        if (CARS[i].pvv[k] && !strcmp(CARS[i].pvv[k], pvv)) { snprintf(why + o, wsz - o, "PVV=%s", pvv); return &CARS[i]; }
    snprintf(why + o, wsz - o, "no cars.json entry for CARTYPE=%s PVV=%s", ct[0] ? ct : "?", pvv[0] ? pvv : "?");
    return &CAR_FALLBACK;
}
/* the variant of <car> for a battery of <wh> (its band), or with wh <= 0 the car's default; NULL = none fits */
static const struct car_variant *pick_variant(const struct car_variant *car, int wh)
{
    if (car == &CAR_FALLBACK) return car;
    for (const struct car_variant *v = car; v < CARS + NCARS && !strcmp(v->car, car->car); v++)
        if (wh <= 0 ? v->is_default : (v->band_lo <= wh && wh <= v->band_hi)) return v;
    return NULL;
}

/* ---- SoC state: the last valid SoC, where it came from and when. A SoC that has no current source any more is used
 * for 120 s, then no model is sent until a valid one arrives (Maps keeps its own last value meanwhile). */
static int g_soc = -1;                 /* last valid SoC % */
static const char *g_soc_src = "none"; /* "CAN" / "D-Bus" / "EV_AA_SOC"; "none" = never had one */
static time_t g_soc_t;


static volatile int g_live_now;      /* the live values were on at the last model (the worker then samples the aux power each second) */
struct model_info { int cur, cap; const struct car_variant *phys, *cv; char live[160]; };
/* The model for <soc> %: car, battery size, variant and charging curve from cars.json and, with the live values on, what
 * the car reports. The caller frees *frame. */
static void compose(int soc, unsigned char **frame, size_t *flen, struct model_info *mi)
{
    /* ---- car, battery size, variant (cars.json) */
    static const struct car_variant *car_logged, *var_logged = (const struct car_variant *)1, *curve_logged = (const struct car_variant *)1;
    static char why_logged[200]; static int cap_logged = -2; static const char *capsrc_logged;
    char why[200]; int fixed;
    const struct car_variant *car = pick_car(why, sizeof why, &fixed);
    if (car != car_logged) { lg("car data: %s (%s)", car == &CAR_FALLBACK ? CAR_FALLBACK.name : car->car_name, why); car_logged = car; }

    /* ---- live values (untested, off by default): what ndg_canrx has decoded */
    static int live_logged = -1; static const char *lwhy_logged;
    const char *lwhy; int live = live_enabled(&lwhy);
    if (live != live_logged || lwhy != lwhy_logged) {
        if (live) lg("live values ON (%s; UNTESTED): measured temperatures, auxiliary power, battery health and the cold-weather road load go to Maps when the car reports them", lwhy);
        else lg("live values off (%s): the model as validated", lwhy);
        live_logged = live; lwhy_logged = lwhy;
    }
    struct canlive cl; memset(&cl, 0, sizeof cl); cl.soh = -1;
    if (live) { read_live(&cl); aux_sample(&cl); } else aux_reset();
    g_live_now = live;

    int cap; const char *capsrc;
    if (g_cap_set) { cap = g_capacity_wh; capsrc = "EV_AA_CAPACITY_WH"; }
    else { int c = read_cap_can(); cap = c > 0 ? c : 0; capsrc = "car BMS via CAN"; }
    const struct car_variant *var, *phys;
    char vwhy[200];
    if (fixed) { var = phys = car; snprintf(vwhy, sizeof vwhy, car == &CAR_FALLBACK ? "no car data" : "EV_AA_CAR=%s", car->id); }
    else {
        var = pick_variant(car, cap); phys = var;
        if (car == &CAR_FALLBACK) snprintf(vwhy, sizeof vwhy, "no car data");
        else if (var) {
            if (cap > 0) snprintf(vwhy, sizeof vwhy, "%d Wh from %s is in its %d..%d Wh band", cap, capsrc, var->band_lo, var->band_hi);
            else snprintf(vwhy, sizeof vwhy, "no battery size known: the default variant");
        } else {
            if (cap > 0) snprintf(vwhy, sizeof vwhy, "%d Wh from %s is in no variant's band: no charging curve", cap, capsrc);
            else snprintf(vwhy, sizeof vwhy, "no battery size known and no default variant: no charging curve");
            phys = pick_variant(car, 0); if (!phys) phys = car;       /* physics from the car's default variant */
        }
    }
    if (var != var_logged || strcmp(vwhy, why_logged)) {
        if (var) lg("variant: %s [%s%s] (%s)", var->name, var->source, var->verified ? ", verified" : ", unverified", vwhy);
        else lg("variant: none (%s); physics from %s", vwhy, phys->name);
        var_logged = var; snprintf(why_logged, sizeof why_logged, "%s", vwhy);
    }
    /* the size is the variant's own: none was given, or the setting names the pack by its nominal size (72600 for the
       72.6 kWh pack), which is the label on the pack and not the energy per 100 displayed % */
    int own = 0;
    if (g_cap_set && var && var->nominal_wh > 0 && cap == var->nominal_wh) {
        own = 1;
        if (var->capacity_wh != cap) { cap = var->capacity_wh; capsrc = "cars.json: usable energy of the pack size set"; }
    }
    if (cap < 1) { cap = phys->capacity_wh; capsrc = phys == &CAR_FALLBACK ? "fallback estimate" : "cars.json"; own = var != NULL; }
    /* battery state of health, after addioCable dedca57 / 5064769: a variant with a nominal pack size counts nominal x
       SoH (in steps of 100 Wh) once the car has reported it. Not on a size the owner typed in or the BMS reported: those
       already are what this pack holds. The DC curve keeps its peak (curve_wh below). */
    if (live && own && var && var->nominal_wh > 0 && cl.soh >= 50) {
        cap = (int)(((long)var->nominal_wh * cl.soh + 5000) / 10000 * 100);
        capsrc = "nominal pack x battery health via CAN";
    }
    if (cap != cap_logged || capsrc != capsrc_logged) {
        lg("capacity %d Wh (%s)", cap, capsrc);
        if (live && cl.soh >= 50) lg("battery health %d %% via CAN%s", cl.soh, !strcmp(capsrc, "nominal pack x battery health via CAN") ? "" : ": not applied to this size");
        cap_logged = cap; capsrc_logged = capsrc;
    }

    /* ---- charging curve: the variant's own; EV_AA_CURVE=1 also gives a variant without one the Inster's (scaled) */
    const struct car_variant *cv = NULL; const char *cwhy;
    if (g_curve_mode == 0) cwhy = "EV_AA_CURVE=0";
    else if (var && var->has_curve) { cv = var; cwhy = g_curve_mode == 1 ? "EV_AA_CURVE=1" : "auto: this variant's cars.json curve"; }
    else if (g_curve_mode == 1) { cv = &CARS[0]; cwhy = var == &CARS[0] ? "EV_AA_CURVE=1" : "EV_AA_CURVE=1: another car's curve, scaled"; }
    else cwhy = var ? "no curve for this variant in cars.json" : "no variant matches the battery size";
    if (cv != curve_logged) {
        if (cv) lg("charging curve SENT: %s (%s)", cv->name, cwhy);
        else lg("charging curve NOT sent (%s): Maps shows charge time as unknown", cwhy);
        curve_logged = cv;
    }

    /* ---- what the live values put into the frame */
    double road_a = g_road_a_set ? g_road_a : phys->road_a;
    struct live lv; memset(&lv, 0, sizeof lv);
    mi->live[0] = 0;
    if (live) {
        lv.on = 1;
        if (g_temp_set)      { lv.has_out = 1; lv.out_c = g_outside_temp; }
        else if (cl.has_out) { lv.has_out = 1; lv.out_c = (float)cl.out_c; }
        if (cl.has_bat)      { lv.has_bat = 1; lv.bat_c = (float)cl.bat_c; }
        lv.hvac_on = g_hvac_on;
        lv.curve_wh = cv && cv == var ? cv->curve_ref_wh : 0;      /* the car's own curve keeps its power */
        /* cold-weather road load of the variant (cars.json road_cold), after addioCable 8ad89f1: all of it at and below
           full_c, none at and above none_c, linear between; only with a known outside temperature. EV_AA_ROAD_A stays. */
        lv.road_a = road_a; lv.road_c = phys->road_c;
        if (phys->has_cold && lv.has_out && phys->cold_none_c > phys->cold_full_c) {
            double k = (phys->cold_none_c - lv.out_c) / (phys->cold_none_c - phys->cold_full_c);
            k = k < 0 ? 0 : k > 1 ? 1 : k;
            if (!g_road_a_set) lv.road_a += (phys->cold_a - lv.road_a) * k;
            lv.road_c += (phys->cold_c - lv.road_c) * k;
        }
        /* auxiliary power for the drive ahead, after addioCable 7e0c7db: holding the current value would be wrong (right
           after the start the climate draws kilowatts, but only for minutes), so it returns to the temperature table
           within 15 min; the battery heater on top fades out over 30 min. No outside temperature = no point on the table
           to return to: the measured value is held. */
        if (g_aux_w >= 0) {
            int later = lv.has_out ? aux_table_w(phys, lv.out_c, g_aux_w) : g_aux_w, h = g_heater_w;
            lv.drain[0][0] = 0;   lv.drain[0][1] = g_aux_w + h;
            lv.drain[1][0] = 900; lv.drain[1][1] = later + h / 2; lv.ndrain = 2;
            if (h > 0) { lv.drain[2][0] = 1800; lv.drain[2][1] = later; lv.ndrain = 3; }
        }
        size_t o = (size_t)snprintf(mi->live, sizeof mi->live, " live:");
        if (lv.has_out) o += (size_t)snprintf(mi->live + o, sizeof mi->live - o, " outside=%.1fC%s", lv.out_c, g_temp_set ? "(set)" : "");
        else            o += (size_t)snprintf(mi->live + o, sizeof mi->live - o, " outside=unknown");
        if (lv.has_bat && o < sizeof mi->live) o += (size_t)snprintf(mi->live + o, sizeof mi->live - o, " battery=%.0fC", lv.bat_c);
        if (o < sizeof mi->live) { if (g_aux_w >= 0) o += (size_t)snprintf(mi->live + o, sizeof mi->live - o, " aux=%dW heater=%dW%s", g_aux_w, g_heater_w, g_hvac_on ? " climate=on" : "");
                                   else o += (size_t)snprintf(mi->live + o, sizeof mi->live - o, " aux=unknown"); }
        if (cl.soh >= 50 && o < sizeof mi->live) snprintf(mi->live + o, sizeof mi->live - o, " soh=%d%%", cl.soh);
    }

    int cur = (int)((long)soc * cap / 100);
    if (cur < 1) cur = 1;
    build_frame(frame, flen, phys, cv, cur, cap, g_outside_temp, road_a, &lv);
    mi->cur = cur; mi->cap = cap; mi->phys = phys; mi->cv = cv;
}

static void send_tick(void)
{
    if (!g_armed || !p_qout) return;
    void *router; unsigned char ch; void *ss;
    pthread_mutex_lock(&g_mx);
    ss = g_ss;
    if (!ss || !is_sensorsource(ss) || !*(volatile unsigned char *)((char *)ss + SS_OPEN_OFF)) { pthread_mutex_unlock(&g_mx); return; }
    router = *(void **)((char *)ss + SS_ROUTER_OFF);
    ch = *(unsigned char *)((char *)ss + SS_CHANNEL_OFF);
    pthread_mutex_unlock(&g_mx);
    if (!router) return;
    if (!g_session_logged_open) { g_session_logged_open = 1; lg("sensor channel %u OPEN on %p -> sending energy model every 5 s", (unsigned)ch, ss); }

    /* ---- SoC */
    time_t now = time(NULL);
    static int stale_logged, zero_logged, wait_logged; static time_t dbus_at; static char rej_last[80];
    if (g_soc >= 0 && now - g_soc_t > 120) {
        if (!stale_logged) { stale_logged = 1; lg("SoC %d%% from %s is %lds old with no current source: no longer sent (no model until a fresh one)", g_soc, g_soc_src, (long)(now - g_soc_t)); }
        g_soc = -1; wait_logged = 0;
    }
    int soc; const char *src;
    if (g_soc_override >= 0) { soc = g_soc_override; src = "EV_AA_SOC"; }
    else {
        soc = read_soc_can(); src = "CAN";
        if (soc == 0 && !zero_logged) { zero_logged = 1; lg("CAN display SoC reads 0 %% (utility/ACC mode before the BMS value is up?): treated as unknown"); }
        if (soc < 1) {
            soc = -1;
            /* each D-Bus read forks dbus-send out of AppProjection: every 30 s, every 10 s while no SoC is known */
            if (!dbus_at || now - dbus_at >= (g_soc < 0 ? 10 : 30)) {
                dbus_at = now; char rej[80]; int d = read_soc_dbus(rej, sizeof rej);
                if (d >= 1) { soc = d; src = "D-Bus"; }
                else {
                    if (rej[0] && strcmp(rej, rej_last)) { snprintf(rej_last, sizeof rej_last, "%s", rej); lg("D-Bus get_bat_state value REJECTED (not a plausible SoC): '%s'", rej); }
                    lg("WARN: no SoC from CAN (ndg_canrx) nor a valid one from D-Bus (%s%s); %s", g_dbus_send, d == 0 ? ": it says 0 %, treated as unknown" : "",
                       g_soc >= 0 ? "keeping the last valid SoC for now" : "not sending a model until one arrives");
                }
            }
        }
    }
    if (soc >= 0) {                                   /* a current value */
        if (g_soc < 0 && strcmp(g_soc_src, "none")) lg("SoC valid again: %d%% from %s", soc, src);
        g_soc = soc; g_soc_src = src; g_soc_t = now; stale_logged = 0; zero_logged = 0; wait_logged = 0;
    } else if (g_soc >= 0) {                          /* none now: the last valid one, for up to 120 s */
        soc = g_soc; src = !strcmp(g_soc_src, "CAN") ? "CAN (last valid)" : !strcmp(g_soc_src, "D-Bus") ? "D-Bus (last valid)" : g_soc_src;
    } else {
        if (!wait_logged) { wait_logged = 1; lg("waiting for a valid SoC (CAN display SoC or D-Bus) before the next model"); }
        return;
    }

    unsigned char *frame; size_t flen; struct model_info mi;
    compose(soc, &frame, &flen, &mi);
    int cur = mi.cur, cap = mi.cap; const struct car_variant *phys = mi.phys, *cv = mi.cv;
    /* re-check right before the call: the session may have ended while we read SoC */
    pthread_mutex_lock(&g_mx);
    int still = (g_ss == ss) && g_armed && *(volatile unsigned char *)((char *)ss + SS_OPEN_OFF);
    pthread_mutex_unlock(&g_mx);
    if (still) {
        p_qout(router, ch, frame, flen);            /* copies; we free (sendSensorBatch idiom) */
        g_sent++;
        static char live_logged[160];
        if (g_sent == 1 || soc != g_last_soc || g_sent % 12 == 0 || strcmp(mi.live, live_logged)) {
            lg("ENERGY MODEL SENT #%lu: %d Wh of %d Wh (soc=%d%% from %s) car=%s curve=%s ch=%u len=%zu phone_requested_23=%d%s",
               g_sent, cur, cap, soc, src, phys->id, cv ? cv->id : "none", (unsigned)ch, flen, g_req23, mi.live);
            snprintf(live_logged, sizeof live_logged, "%s", mi.live);
        }
        g_last_soc = soc;
    }
    free(frame);
}

static void handle_cmd(char *c)
{
    while (*c && isspace((unsigned char)*c)) c++;
    c[strcspn(c, "\r\n")] = 0;
    if (!*c) return;
    lg("cmd: %s", c);
    if (!strcmp(c, "status")) status();
    else if (!strcmp(c, "arm")) { if (!g_valid) g_valid = resolve_and_validate() == 0; arm(); status(); }
    else if (!strcmp(c, "disarm")) { disarm("cmd"); status(); }
    else if (!strcmp(c, "reload")) load_config();
    else if (!strncmp(c, "soc ", 4)) { set_kv("EV_AA_SOC", c + 4); lg("soc override now %d (-1 = live CAN / D-Bus)", g_soc_override); }
    else lg("cmd: unknown (status|arm|disarm|reload|soc N|soc -1)");
}

static void *worker(void *arg)
{
    (void)arg;
    const char *fifo = "/tmp/ev_aa_model.cmd";
    struct stat st;
    if (stat(fifo, &st) != 0) { if (mkfifo(fifo, 0666) == 0) chmod(fifo, 0666); }
    int fd = open(fifo, O_RDWR | O_NONBLOCK | O_CLOEXEC);   /* O_RDWR: never sees EOF, never blocks */
    lg("worker: ready; commands -> %s (%s)", fifo, fd >= 0 ? "open" : strerror(errno));
    char acc[512]; size_t al = 0;
    time_t last_send = 0, last_try = 0; int gave_up = 0;
    for (;;) {
        if (!g_valid && !gave_up && time(NULL) != last_try) {   /* preload case: lib may appear later */
            last_try = time(NULL);
            int r = resolve_and_validate();
            if (r == 0) { g_valid = 1; if (g_autoarm) arm(); status(); }
            else if (r < -1) { lg("worker: landmarks invalid -> staying inert"); gave_up = 1; }
        }
        struct pollfd p = { fd, POLLIN, 0 };
        if (fd >= 0 && poll(&p, 1, 1000) > 0 && (p.revents & POLLIN)) {
            ssize_t n = read(fd, acc + al, sizeof acc - 1 - al);
            if (n > 0) {
                al += n; acc[al] = 0; char *nl;
                while ((nl = strchr(acc, '\n'))) { *nl = 0; handle_cmd(acc); memmove(acc, nl + 1, al - (nl + 1 - acc) + 1); al -= nl + 1 - acc; }
                if (al >= sizeof acc - 1) al = 0;
            }
        } else if (fd < 0) sleep(1);
        /* every 5 s; sooner when the CAN SoC moved by 2 % or more since the last model (at most once a second) */
        int due = time(NULL) - last_send >= 5;
        if (!due && g_armed && g_ss && time(NULL) != last_send && g_soc_override < 0) {
            int s = read_soc_can(); if (s >= 1 && (g_last_soc < 1 || s - g_last_soc >= 2 || g_last_soc - s >= 2)) due = 1; }
        if (!due && g_live_now && g_armed && g_ss) { struct canlive c; read_live(&c); aux_sample(&c); }   /* ~1 Hz, for the smoothing */
        if (due) { last_send = time(NULL); send_tick(); }
    }
    return NULL;
}

/* ============================================================= constructor */
#ifndef EV_AA_SELFTEST       /* the host test tool below must not hook, log to /tmp or start the worker */
__attribute__((constructor))
#else
__attribute__((unused))
#endif
static void ev_init(void)
{
    /* preload case: keep the shim out of the dbus-send/sh children we popen() */
    const char *pre = getenv("LD_PRELOAD");
    if (pre && strstr(pre, "ev_aa_model")) {
        char keep[512] = ""; char tmp[512]; snprintf(tmp, sizeof tmp, "%s", pre);
        for (char *sv, *t = strtok_r(tmp, ": ", &sv); t; t = strtok_r(NULL, ": ", &sv))
            if (!strstr(t, "ev_aa_model") && strlen(keep) + strlen(t) + 2 < sizeof keep) { if (keep[0]) strcat(keep, ":"); strcat(keep, t); }
        if (keep[0]) setenv("LD_PRELOAD", keep, 1); else unsetenv("LD_PRELOAD");
    }
    const char *lp = getenv("EV_AA_LOG");
    snprintf(g_logpath, sizeof g_logpath, "%s", lp ? lp : "/tmp/ev_aa_model.log");
    g_log = fopen(g_logpath, "ae");
    if (!g_log) { mkdir("/run/ndg_ev", 0777); snprintf(g_logpath, sizeof g_logpath, "/run/ndg_ev/ev_aa_model.log"); g_log = fopen(g_logpath, "ae"); }
    char exe[256] = ""; ssize_t n = readlink("/proc/self/exe", exe, sizeof exe - 1); if (n > 0) exe[n] = 0;
    lg("=== ev_aa_model shim v2 LOADED into pid %d (%s) ===", (int)getpid(), exe);
    load_config();
    int r = resolve_and_validate();
    if (r == 0) { g_valid = 1; if (g_autoarm) arm(); else lg("autoarm=0: send 'arm' to arm"); }
    else if (r == -1) lg("libreceiver-lib.so not mapped yet; worker will retry each second");
    else lg("landmarks NOT validated -> NOTHING hooked (inert)");
    pthread_t t; pthread_attr_t a; pthread_attr_init(&a); pthread_attr_setdetachstate(&a, PTHREAD_CREATE_DETACHED);
    if (pthread_create(&t, &a, worker, NULL) != 0) lg("ERROR: could not start worker thread");
    pthread_attr_destroy(&a);
    status();
}

/* For host tests: lets a harness read state without parsing the log. */
EXPORT int ev_aa_model_state(void) { return (g_valid ? 1 : 0) | (g_armed ? 2 : 0) | (g_req23 ? 4 : 0) | (g_ss ? 8 : 0); }

#ifdef EV_AA_SELFTEST
/* Host test tool (test_ev_model.sh). Nothing is hooked and no thread runs.
 *   selftest [0]            the fixed Inster frame on stdout ([0] = without the charging curve), as before
 *   selftest run            commands on stdin, one per line; the files read are the EV_AA_T_* paths (RD_PATH above):
 *     reload                read the conf again
 *     clock <s>             set the clock the aux-power smoothing sees
 *     json <path>           the ndg_canrx state file to read from now on (sets EV_AA_T_CANJSON)
 *     sample                one aux-power sample (what the worker does each second with the live values on)
 *     model <soc> <file>    write the frame for <soc> % to <file>, print "cap=<Wh> cur=<Wh> car=<id> curve=<id><live summary>" */
int main(int argc, char **argv)
{
    unsigned char *f; size_t n;
    if (argc > 1 && !strcmp(argv[1], "run")) {
        char line[512]; g_log = getenv("EV_AA_T_LOG") ? fopen(getenv("EV_AA_T_LOG"), "w") : NULL;
        load_config();
        while (fgets(line, sizeof line, stdin)) {
            line[strcspn(line, "\r\n")] = 0;
            if (!strcmp(line, "reload")) load_config();
            else if (!strncmp(line, "clock ", 6)) t_clock = strtod(line + 6, NULL);
            else if (!strncmp(line, "json ", 5)) setenv("EV_AA_T_CANJSON", line + 5, 1);
            else if (!strcmp(line, "sample")) { struct canlive c; read_live(&c); aux_sample(&c); }
            else if (!strncmp(line, "model ", 6)) {
                int soc = atoi(line + 6); char *path = strchr(line + 6, ' '); struct model_info mi;
                if (!path) { fprintf(stderr, "model <soc> <file>\n"); return 2; }
                compose(soc, &f, &n, &mi);
                FILE *o = fopen(path + 1, "wb"); if (!o) { perror(path + 1); return 2; }
                fwrite(f, 1, n, o); fclose(o); free(f);
                printf("cap=%d cur=%d car=%s curve=%s%s\n", mi.cap, mi.cur, mi.phys->id, mi.cv ? mi.cv->id : "none", mi.live);
            } else if (line[0] && line[0] != '#') { fprintf(stderr, "unknown command: %s\n", line); return 2; }
        }
        return 0;
    }
    /* [0] = without the charging curve (another car) */
    build_frame(&f, &n, &CARS[0], (argc > 1 && argv[1][0] == '0') ? NULL : &CARS[0], 32830, 49000, 15.0f, 196.0, NULL);
    fwrite(f, 1, n, stdout);
    return 0;
}
#endif
