/* aa_nav_parse.h -- bounded parser for the Android Auto navigation-status channel + the RAM record CANService reads.
 *
 * Pure C, no allocation, no libc beyond string/stdio. Shared by:
 *   aa_nav_shim.c   (inside AppProjection: fed the raw message bodies the factory NavigationStatusEndpoint receives)
 *   test_aa_nav.c   (host: protobuf fixtures -> parser -> JSON, byte-compared)
 *
 * Messages (channel = the factory NavigationStatusEndpoint; ids from NavigationStatusEndpoint::routeMessage @0xe5510,
 * field numbers from libreceiver-lib's own k*FieldNumber constants, 260128):
 *   0x8003 NavigationStatus            1 status (0 UNAVAILABLE, 1 ACTIVE, 2 INACTIVE, 3 REROUTING = still guiding; "rerouting")
 *   0x8004 NavigationNextTurnEvent     1 road (string) 2 turn_side (1 LEFT 2 RIGHT 3 UNSPECIFIED) 3 event (NextTurnEnum)
 *                                      4 image (bytes, ignored) 5 turn_number 6 turn_angle
 *   0x8005 NavigationNextTurnDistanceEvent 1 distance_meters 2 time_to_turn_seconds 3 display_distance_e3 4 display_unit
 *                                      (3/4 = what Maps itself shows, e.g. 80 m while 1 says 82; recorded as disp_e3/disp_unit)
 *   (0x8004 5 turn_number / 6 turn_angle are recorded as exit / angle: the cluster's roundabout icon needs the exit angle)
 *   newer phones / AAP >= 1.6 (not parsed by the factory 1.5 receiver; MurzzZ PLAN Appendix C + the public AAP proto):
 *   0x8006 NavigationState             1 repeated step { 1 maneuver { 1 type 2 exit 3 angle } 2 road { 1 name }
 *                                        3 repeated lane { 1 repeated direction { 1 shape 2 highlighted } } 4 cue { 1 text } }
 *                                      2 repeated destination { 1 address 2 charging station }
 *                                      step 1 is the next maneuver; steps 2 and 3 (when the phone sends more than one) are kept
 *                                      as mv2/road2/lanes2/exit2/angle2 and mv3/... and summarised in "more" ("type:road|type:road")
 *   0x8007 NavigationCurrentPosition   1 step_distance { 1 distance { 1 meters 2 display 3 unit } 2 time_to_step_s (int64, -1 = unknown) }
 *                                      2 repeated destination_distance { 1 distance { 1 meters } 2 eta "HH:mm" (local) 3 time_to_arrival_s }
 *                                      3 current_road { 1 name }  (recorded as cur_road)
 * Discovery: every field the public proto does not have is listed once per connection in "unk" as its path, e.g.
 *   "6.1.5 7.4" (0x8006 step field 5, 0x8007 field 4); the shim logs a line when the list grows (values: its DUMP lines).
 *
 * Normalisation: every maneuver is stored as the RICH NavigationType number (androidx Maneuver TYPE_* numbering:
 *   5/6 slight L/R, 7/8 L/R, 9/10 sharp L/R, 11/12 U-turn L/R, 3/4 keep L/R, 25/26 fork L/R, 36 straight, ...).
 *   Old NextTurnEvent (event, side) pairs are converted to that numbering; a side-dependent event with no usable side
 *   becomes -1 (unknown). The CAN encoder (ndg_cantx.c aa_to_man) owns the only map to the cluster's arrow table.
 * Rules (MurzzZ s5/s7): unknown fields skipped; truncated / malformed input = the message is dropped and the state is
 *   untouched; zero / unknown / absent are kept apart (-1 = unknown); time -1 never discards a valid distance; a new
 *   maneuver invalidates the old distance; route end (status != ACTIVE) clears everything; nothing is ever invented.
 */
#ifndef AA_NAV_PARSE_H
#define AA_NAV_PARSE_H
#include <stdint.h>
#include <stddef.h>
#include <string.h>
#include <stdio.h>

#define NAV_STR 96

typedef struct {
  int  active;            /* -1 unknown (no NavigationStatus yet), 0 inactive, 1 active */
  int  mv;                /* normalised rich NavigationType, -1 unknown */
  int  side;              /* 0 unknown, 1 left, 2 right (as reported / derived) */
  int  ev;                /* last raw old NextTurnEnum, -1 none */
  int  rich;              /* last raw rich type, -1 none */
  int  fmt;               /* 0 nothing yet, 1 old (0x8004/5), 2 rich (0x8006/7) */
  long dist_m;            /* metres to the next maneuver, -1 unknown */
  long disp_e3;           /* the phone's DISPLAYED step distance x1000 (0x8005 field 3: what Maps shows, e.g. 80 m / 1.3 km), -1 unknown */
  int  disp_unit;         /* 0x8005 field 4: 1 m, 2 km, 3 km with one decimal, 4 mi, 5 mi 1 dec, 6 ft, 7 yd; -1 unknown */
  int  angle;             /* 0x8004 field 6 turn_angle (degrees; roundabouts: exit angle, measured in the direction of travel), -1 unknown */
  int  exit_no;           /* 0x8004 field 5 turn_number (roundabout exit number), -1 unknown */
  long step_s;            /* seconds to the next maneuver, -1 unknown */
  long dest_m;            /* metres to the (final) destination, -1 unknown */
  long eta_s;             /* seconds to arrival, -1 unknown */
  char eta_hhmm[8];       /* local "HH:MM" from the phone, "" unknown */
  char road[NAV_STR];     /* street of the next step (UTF-8), "" none */
  char dest_name[NAV_STR];/* destination label (UTF-8), "" none */
  /* AAP 1.6 extras (0x8006/0x8007), recorded for discovery + the relay; nothing here is sent to the car by the shim */
  char cue[NAV_STR];      /* first step's cue text (0x8006 1->4->1), "" none */
  char lanes[80];         /* first step's lanes: lane|lane, each lane = shape[+shape], '*' = highlighted (0x8006 1->3), "" none,
                             "!" = the lanes did not fit (never a partial lane list) */
  int  nsteps;            /* steps in the last 0x8006 (1 = only the next maneuver) */
  char more[96];          /* steps 2 and 3 as "type:road|type:road" (road = the cue when the step has no road) */
  int  mvn[2];            /* step 2 / 3: rich NavigationType, -1 none */
  char roadn[2][48];      /* step 2 / 3: road (or cue) */
  char lanesn[2][80];     /* step 2 / 3: lanes, as lanes */
  int  exitn[2], anglen[2]; /* step 2 / 3: roundabout exit number / angle, -1 unknown */
  char cur_road[NAV_STR]; /* 0x8007 3->1: the road the car is on, "" none */
  char unk[120];          /* field paths not in the public proto seen this connection ("6.1.5 7.4"), " " separated */
  int  ndest;             /* destinations/waypoints in the last 0x8006 (2) / 0x8007 (2) list, 0 none */
  char dests[200];        /* all destination addresses in order, " | " separated (0x8006 2->1) */
  char wps[200];          /* per destination from 0x8007: metres/ETA/seconds; ';' separated, in order */
  long next_m;            /* metres to the FIRST destination item (next stop / charging stop when > 1), -1 unknown */
  /* per destination (route order): 0x8006 2 -> {1 address, 2 charging station {1 departure energy Wh, 2 rated power W,
     3 planned charge s (-1 none)}} (AA-CHARGER-SIGNALS.md) and 0x8007 2 -> {distance, ETA, seconds}; paired by INDEX */
  int  nd6, np7;          /* destinations in the last 0x8006 / distance entries in the last 0x8007 */
  char dname[8][NAV_STR]; long dchg_w[8], dchg_wh[8], dchg_s[8];   /* dchg_w -1 = no charging-station field */
  long pm[8], ps[8]; char pe[8][8];
  char dchg[160];         /* per destination "kW/Wh/s" or "-", '|' separated (record) */
  char dest_kind[12];     /* what dest_m / dest_name are: "final", "next stop" (0x8007 only covered the next one) or "" */
  int  next_chg;          /* index of the first destination with the charging-station field, -1 none */
  int  rerouting;         /* last 0x8003 status was 3 (REROUTING) */
  int  aap_major, aap_minor; /* AA protocol version the phone answered with (set by the shim), -1 unknown */
  unsigned long n[5];     /* messages accepted per type 0x8003..0x8007 */
  unsigned long bad;      /* messages dropped (malformed) */
  unsigned long seq;      /* bumped on every accepted message */
} nav_state_t;

static void nav_reset_route(nav_state_t *s){
  s->mv=-1; s->side=0; s->ev=-1; s->rich=-1; s->dist_m=-1; s->step_s=-1; s->dest_m=-1; s->eta_s=-1;
  s->disp_e3=-1; s->disp_unit=-1; s->angle=-1; s->exit_no=-1;
  s->eta_hhmm[0]=0; s->road[0]=0; s->dest_name[0]=0; s->cue[0]=0; s->lanes[0]=0;
  s->nsteps=0; s->more[0]=0; s->cur_road[0]=0;
  for (int k=0;k<2;k++){ s->mvn[k]=-1; s->roadn[k][0]=0; s->lanesn[k][0]=0; s->exitn[k]=-1; s->anglen[k]=-1; }
  s->ndest=0; s->dests[0]=0; s->wps[0]=0; s->next_m=-1;
  s->nd6=s->np7=0; s->dchg[0]=0; s->dest_kind[0]=0; s->next_chg=-1; }
static void nav_init(nav_state_t *s){ memset(s,0,sizeof *s); s->active=-1; nav_reset_route(s); s->aap_major=s->aap_minor=-1; }
/* (the shim re-applies the phone's AA version after every nav_init: it is per connection, not per route) */

/* append sep+t (no sep when o is empty); 1 = appended, 0 = it would not fit (o unchanged) */
static int nav_cat(char *o, size_t cap, const char *sep, const char *t){
  size_t l=strlen(o), ls=strlen(sep), lt=strlen(t); if (l+ls+lt+1 >= cap) return 0; if (l) memcpy(o+l,sep,ls+1); strcat(o,t); return 1; }

/* ------------------------------------------------------------------ bounded protobuf reader */
typedef struct { const uint8_t *p, *e; } pb_t;
static int pb_varint(pb_t *b, uint64_t *v){
  uint64_t r=0; for (int i=0;i<10;i++){ if (b->p>=b->e) return 0; uint8_t c=*b->p++; r|=(uint64_t)(c&0x7F)<<(7*i); if (!(c&0x80)){ *v=r; return 1; } }
  return 0; }
/* next field: returns 1 and sets field/wire; for wire 2 sets sub (bounded); for wire 0 sets v; 0 = end; -1 = malformed */
static int pb_next(pb_t *b, int *field, int *wire, uint64_t *v, pb_t *sub){
  if (b->p>=b->e) return 0;
  uint64_t key; if (!pb_varint(b,&key)) return -1;
  *field=(int)(key>>3); *wire=(int)(key&7); if (*field<=0 || key>>3 > 0x1FFFFFFF) return -1;
  switch (*wire){
    case 0: return pb_varint(b,v) ? 1 : -1;
    case 1: if (b->e-b->p<8) return -1; b->p+=8; return 1;
    case 5: if (b->e-b->p<4) return -1; b->p+=4; return 1;
    case 2: { uint64_t n; if (!pb_varint(b,&n) || n>(uint64_t)(b->e-b->p)) return -1; sub->p=b->p; sub->e=b->p+n; b->p+=n; return 1; }
    default: return -1; }   /* groups (3/4) and 6/7 are not valid in these messages */
}
/* copy a protobuf string as clean UTF-8: control chars dropped, invalid sequences dropped, never cut mid-character */
static void pb_str(const pb_t *s, char *out, size_t cap){
  size_t o=0; const uint8_t *p=s->p;
  while (p<s->e){
    uint8_t c=*p; int n = c<0x80?1 : (c>>5)==6?2 : (c>>4)==14?3 : (c>>3)==30?4 : 0;
    if (!n || s->e-p<n){ p++; continue; }
    int ok=1; for (int k=1;k<n;k++) if ((p[k]&0xC0)!=0x80) ok=0;
    if (!ok){ p++; continue; }
    if (n==1 && (c<0x20 || c==0x7F)){ p++; continue; }
    if (o+n>=cap) break;
    memcpy(out+o,p,n); o+=n; p+=n; }
  out[o]=0;
  while (o && out[o-1]==' ') out[--o]=0; }   /* trailing blanks */

/* ------------------------------------------------------------------ enum normalisation */
/* old NextTurnEnum (+ side) -> rich NavigationType; -1 = no usable mapping (side unknown for a side-dependent event) */
static int nav_old_to_rich(int ev, int side){
  int L = side==1, R = side==2;
  switch (ev){
    case 1: return 1;                                  /* DEPART */
    case 2: return 2;                                  /* NAME_CHANGE */
    case 3: return L?5 : R?6 : -1;                     /* SLIGHT_TURN */
    case 4: return L?7 : R?8 : -1;                     /* TURN */
    case 5: return L?9 : R?10 : -1;                    /* SHARP_TURN */
    case 6: return L?11 : R?12 : -1;                   /* U_TURN */
    case 7: return L?15 : R?16 : -1;                   /* ON_RAMP */
    case 8: return L?23 : R?24 : -1;                   /* OFF_RAMP */
    case 9: return L?25 : R?26 : -1;                   /* FORK */
    case 10: return L?27 : R?28 : 29;                  /* MERGE */
    case 11: return 30; case 12: return 31;            /* ROUNDABOUT_ENTER / _EXIT */
    case 13: return L?32 : R?34 : -1;                  /* ROUNDABOUT_ENTER_AND_EXIT: side LEFT = left-hand traffic = CLOCKWISE (32),
                                                          RIGHT = counter-clockwise (34). On-car (city): side 1 */
    case 14: return 36;                                /* STRAIGHT */
    case 16: return 37; case 17: return 38;            /* FERRY_BOAT / FERRY_TRAIN */
    case 19: return L?41 : R?42 : 39;                  /* DESTINATION */
    default: return -1; } }
/* the highest rich type the record carries. On-car 2026-12-21: this was still 42 in the state parser, so the 43..50 added
   to the tables below never reached the follower (a roundabout exit, 44, stayed "none" = "no turn" on the cluster) */
#define NAV_TYPE_MAX 50
static int nav_rich_side(int t){
  /* 43..50 (newer phones, androidx Maneuver): roundabout enter / exit CW, CCW, then ferry boat / train left, right */
  static const signed char S[51]={0,0,0,1,2,1,2,1,2,1,2,1,2,1,2,1,2,1,2,1,2,1,2,1,2,1,2,1,2,0,0,0,1,1,2,2,0,0,0,0,0,1,2,
                                  1,1,2,2,1,2,1,2};  /* roundabouts: traffic side (CW = left-hand) */
  return (t>=0 && t<51) ? S[t] : 0; }
static const char *nav_type_name(int t){
  static const char *N[NAV_TYPE_MAX+1]={"unknown","depart","name change","keep left","keep right","slight left","slight right","left","right",
    "sharp left","sharp right","U-turn left","U-turn right","on-ramp slight left","on-ramp slight right","on-ramp left","on-ramp right",
    "on-ramp sharp left","on-ramp sharp right","on-ramp U-turn left","on-ramp U-turn right","off-ramp slight left","off-ramp slight right",
    "off-ramp left","off-ramp right","fork left","fork right","merge left","merge right","merge","roundabout enter","roundabout exit",
    "roundabout cw","roundabout cw angle","roundabout ccw","roundabout ccw angle","straight","ferry boat","ferry train","destination",
    "destination straight","destination left","destination right",
    /* 43..50: androidx Maneuver TYPE_ROUNDABOUT_ENTER_CW .. TYPE_FERRY_TRAIN_RIGHT. On-car 2026-12-20: a CW roundabout (33)
       was followed by 44 (exit), which the old 43-entry table showed as "none" and the cluster as "no turn" */
    "roundabout enter cw","roundabout exit cw","roundabout enter ccw","roundabout exit ccw",
    "ferry boat left","ferry boat right","ferry train left","ferry train right"};
  return (t>=0 && t<=NAV_TYPE_MAX) ? N[t] : (t>=0 ? "new type" : "none"); }

/* ------------------------------------------------------------------ messages */
/* discovery: remember a field the public proto does not have, as "<path>.<field>", once per connection */
static void nav_unk(nav_state_t *s, const char *path, int field){
  char t[24], hay[122]; snprintf(t,sizeof t," %s.%d ",path,field); snprintf(hay,sizeof hay," %s ",s->unk);
  if (strstr(hay,t)) return;
  t[strlen(t)-1]=0; nav_cat(s->unk,sizeof s->unk," ",t+1); }
static void nav_set_maneuver(nav_state_t *s, int mv, const char *road){
  if (mv!=s->mv || strcmp(road,s->road)){ s->dist_m=-1; s->step_s=-1; s->disp_e3=-1; s->disp_unit=-1; }   /* new step: old distance is not this step's */
  s->mv=mv; s->side=mv>=0?nav_rich_side(mv):0; snprintf(s->road,sizeof s->road,"%s",road); }
static int64_t sx64(uint64_t v){ return (int64_t)v; }

static int nav_msg_status(nav_state_t *s, pb_t b){
  int f,w; uint64_t v=0; pb_t sub; int r; long st=-1;
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0){ if (f==1 && w==0) st=(long)v; else nav_unk(s,"3",f); }
  if (r<0 || st<0 || st>3) return -1;
  s->rerouting = st==3;                    /* REROUTING: still guiding */
  int was=s->active; s->active = st==1 || st==3;
  if (!s->active) nav_reset_route(s);
  else if (was!=1) nav_reset_route(s);   /* a new route starts clean */
  return 0; }
static int nav_msg_turn(nav_state_t *s, pb_t b){
  int f,w; uint64_t v=0; pb_t sub; int r; char road[NAV_STR]=""; long side=0, ev=-1; int64_t num=-1, ang=-1;
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0){
    if (f==1 && w==2) pb_str(&sub,road,sizeof road);
    else if (f==2 && w==0) side=(long)v;
    else if (f==3 && w==0) ev=(long)v;
    else if (f==5 && w==0) num=sx64(v);
    else if (f==6 && w==0) ang=sx64(v); }
  if (r<0 || ev<0 || ev>19) return -1;
  if (side<0 || side>3) side=0;
  s->ev=(int)ev; s->fmt=1;
  nav_set_maneuver(s, nav_old_to_rich((int)ev,(int)side), road);
  s->angle = (ang>=0 && ang<=360) ? (int)ang : -1;      /* 0 is sent for ordinary turns ("not given"); kept, the encoder decides */
  s->exit_no = (num>=0 && num<=50) ? (int)num : -1;
  if (nav_rich_side(s->mv)==0 && (side==1||side==2)) s->side=(int)side;
  return 0; }
static int nav_msg_dist(nav_state_t *s, pb_t b){
  int f,w; uint64_t v=0; pb_t sub; int r; int64_t m=-1, t=-1, de=-1, du=-1; int hm=0;
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0){
    if (f==1 && w==0){ m=sx64(v); hm=1; }
    else if (f==2 && w==0) t=sx64(v);
    else if (f==3 && w==0) de=sx64(v);
    else if (f==4 && w==0) du=sx64(v); }
  if (r<0 || !hm) return -1;
  s->dist_m = (m>=0 && m<=10000000) ? (long)m : -1;
  /* the phone's own display rounding (Maps shows "80 m" while distance_meters says 82); only with a known unit */
  s->disp_unit = (du>=1 && du<=7) ? (int)du : -1;
  s->disp_e3 = (s->disp_unit>0 && de>=0 && de<=2000000000LL) ? (long)de : -1;
  if (s->disp_e3<0) s->disp_unit=-1;
  s->step_s = (t>=0 && t<=864000) ? (long)t : -1;    /* -1 (MAPS.ME) = unknown, the distance stays valid */
  s->fmt = s->fmt?s->fmt:1;
  return 0; }
/* NavigationDistance { 1 meters 2 display_value (string, e.g. "1.3") 3 display_units (1 m 2 km 3 km.1 4 mi 5 mi.1 6 ft 7 yd) } */
static long nav_distance2(pb_t b, long *de3, int *du){
  int f,w; uint64_t v=0; pb_t sub; int r; int64_t m=-1, u=-1; char d[24]="";
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0){
    if (f==1 && w==0) m=sx64(v); else if (f==2 && w==2) pb_str(&sub,d,sizeof d); else if (f==3 && w==0) u=sx64(v); }
  if (r<0) return -2;
  if (de3 && du){ *de3=-1; *du=-1;
    /* leading decimal number of the display string ("800", "1.3", "1,3 km") -> x1000, only with a known unit */
    long ip=0, fr=0, fd=0; int nd=0, i=0; while (d[i]==' ') i++;
    for (; d[i]>='0' && d[i]<='9' && nd<7; i++,nd++) ip=ip*10+(d[i]-'0');
    if (nd && (d[i]=='.'||d[i]==',')){ i++; for (; d[i]>='0' && d[i]<='9' && fd<3; i++,fd++) fr=fr*10+(d[i]-'0'); }
    while (fd<3){ fr*=10; fd++; }
    if (nd && u>=1 && u<=7){ *de3=ip*1000+fr; *du=(int)u; } }
  return (m>=0 && m<=10000000) ? (long)m : -1; }
static long nav_distance(pb_t b){ return nav_distance2(b,NULL,NULL); }
static void nav_eta(nav_state_t *s, const char *eta){
  /* accept only a plain local "H:MM" / "HH:MM" (a 12 h "6:46 PM" form is kept only if it parses to 0..hh:mm..59) */
  int hh=-1, mm=-1; char ap[4]=""; s->eta_hhmm[0]=0;
  if (sscanf(eta,"%d:%d %3s",&hh,&mm,ap)>=2 && hh>=0 && mm>=0 && mm<=59){
    if ((ap[0]=='P'||ap[0]=='p') && hh>=1 && hh<=11) hh+=12; else if ((ap[0]=='A'||ap[0]=='a') && hh==12) hh=0;
    if (hh<=23) snprintf(s->eta_hhmm,sizeof s->eta_hhmm,"%02d:%02d",hh,mm); } }
/* destination shown on the cluster page: 0x8007 entry i pairs with 0x8006 destination i (route order). The FINAL
   destination when 0x8007 covers every destination; otherwise the NEXT stop (Maps sends only the next one on a route with a
   stop), with that stop's own name: never the next stop's distance under the final destination's name. */
static void nav_resolve_dest(nav_state_t *s){
  s->dchg[0]=0; s->next_chg=-1;
  for (int i=0;i<s->nd6;i++){ char t[40];
    if (s->dchg_w[i]>=0){ snprintf(t,sizeof t,"%ld/%ld/%ld",s->dchg_w[i]/1000,s->dchg_wh[i],s->dchg_s[i]); if (s->next_chg<0) s->next_chg=i; }
    else snprintf(t,sizeof t,"-");
    nav_cat(s->dchg,sizeof s->dchg,"|",t); }
  if (s->np7<=0) return;
  int i;
  if (s->nd6<=1 || s->np7>=s->nd6){ i = s->nd6>1 ? s->nd6-1 : s->np7-1; snprintf(s->dest_kind,sizeof s->dest_kind,"final"); }
  else { i=0; snprintf(s->dest_kind,sizeof s->dest_kind,"next stop"); }
  if (i>=s->np7) i=s->np7-1;
  s->dest_m=s->pm[i]; s->eta_s=s->ps[i]; nav_eta(s,s->pe[i]);
  if (s->nd6>0) snprintf(s->dest_name,sizeof s->dest_name,"%s",s->dname[i<s->nd6?i:s->nd6-1]); }
typedef struct { int type, exit_no, angle, have_road; char road[NAV_STR], cue[NAV_STR], lanes[80]; } nav_step_t;
static int nav_msg_state(nav_state_t *s, pb_t b){
  int f,w; uint64_t v=0; pb_t sub; int r, steps=0, nd=0; char dest[NAV_STR]="", dests[200]="", more[96]="";
  nav_step_t st[3], junk;                  /* steps 1..3; any further step is parsed (validated, discovery) into junk */
  st[0].type=st[0].exit_no=st[0].angle=-1; st[0].have_road=0; st[0].road[0]=st[0].cue[0]=st[0].lanes[0]=0;
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0){
    if (f==1 && w==2){                                   /* step: the first one is the next maneuver */
      nav_step_t *p = steps==0 ? &st[0] : steps<3 ? &st[steps] : &junk;
      p->type=p->exit_no=p->angle=-1; p->have_road=0; p->road[0]=p->cue[0]=p->lanes[0]=0;
      int cut=0;                                         /* a lane list that does not fit becomes "!", never partial */
      pb_t stp=sub; int f2,w2; uint64_t v2=0; pb_t s2; int r2;
      while ((r2=pb_next(&stp,&f2,&w2,&v2,&s2))>0){
        if (f2==1 && w2==2){ pb_t m=s2; int f3,w3; uint64_t v3=0; pb_t s3; int r3;
          while ((r3=pb_next(&m,&f3,&w3,&v3,&s3))>0){
            if (f3==1 && w3==0) p->type=(int)(v3<=100?v3:101);
            else if (f3==2 && w3==0) p->exit_no = v3<=50 ? (int)v3 : -1;        /* roundabout_exit_number */
            else if (f3==3 && w3==0) p->angle = v3<=360 ? (int)v3 : -1;         /* roundabout_exit_angle */
            else nav_unk(s,"6.1.1",f3); }
          if (r3<0) return -1; }
        else if (f2==3 && w2==2){ pb_t ln=s2; int f3,w3; uint64_t v3=0; pb_t s3; int r3; char one[24]="";   /* lane */
          while ((r3=pb_next(&ln,&f3,&w3,&v3,&s3))>0){
            if (f3==1 && w3==2){ pb_t ld=s3; int f4,w4; uint64_t v4=0; pb_t s4; int r4; long shp=-1; int hl=0;
              while ((r4=pb_next(&ld,&f4,&w4,&v4,&s4))>0){
                if (f4==1 && w4==0) shp=(long)(v4<=99?v4:99); else if (f4==2 && w4==0) hl=v4!=0; else nav_unk(s,"6.1.3.1",f4); }
              if (r4<0) return -1;
              char t[8]; snprintf(t,sizeof t,"%ld%s",shp,hl?"*":""); if (!nav_cat(one,sizeof one,"+",t)) cut=1; }
            else nav_unk(s,"6.1.3",f3); }
          if (r3<0) return -1;
          if (!nav_cat(p->lanes,sizeof p->lanes,"|",one[0]?one:"?")) cut=1; }
        else if (f2==2 && w2==2){ pb_t rd=s2; int f3,w3; uint64_t v3=0; pb_t s3; int r3;
          while ((r3=pb_next(&rd,&f3,&w3,&v3,&s3))>0){ if (f3==1 && w3==2){ pb_str(&s3,p->road,sizeof p->road); p->have_road=1; } else nav_unk(s,"6.1.2",f3); }
          if (r3<0) return -1; }
        else if (f2==4 && w2==2){ pb_t c=s2; int f3,w3; uint64_t v3=0; pb_t s3; int r3;
          while ((r3=pb_next(&c,&f3,&w3,&v3,&s3))>0){ if (f3==1 && w3==2){ if (!p->cue[0]) pb_str(&s3,p->cue,sizeof p->cue); } else nav_unk(s,"6.1.4",f3); }
          if (r3<0) return -1; }
        else nav_unk(s,"6.1",f2); }
      if (cut) snprintf(p->lanes,sizeof p->lanes,"!");
      if (r2<0) return -1;
      if (steps==1 || steps==2){                         /* steps 2 and 3: "type:road" into more */
        if (p->type>NAV_TYPE_MAX) p->type=-1;
        char nm[40], it[56]; snprintf(nm,sizeof nm,"%s",p->have_road?p->road:p->cue); snprintf(it,sizeof it,"%d:%s",p->type,nm);
        nav_cat(more,sizeof more,"|",it); }
      steps++; }
    else if (f==2 && w==2){                              /* destination list: the LAST item is the final destination */
      pb_t d=sub; int f2,w2; uint64_t v2=0; pb_t s2; int r2; char a[NAV_STR]=""; long cw=-1, cwh=-1, cs=-1;
      while ((r2=pb_next(&d,&f2,&w2,&v2,&s2))>0){
        if (f2==1 && w2==2) pb_str(&s2,a,sizeof a);
        else if (f2==2 && w2==2){ pb_t c=s2; int f3,w3; uint64_t v3=0; pb_t s3; int r3; cw=0;   /* charging station */
          while ((r3=pb_next(&c,&f3,&w3,&v3,&s3))>0){ int64_t x=sx64(v3);
            if (w3==0 && f3==1) cwh = (x>=0 && x<=1000000) ? (long)x : -1;
            else if (w3==0 && f3==2) cw = (x>=0 && x<=2000000) ? (long)x : -1;
            else if (w3==0 && f3==3) cs = (x>=0 && x<=864000) ? (long)x : -1;
            else nav_unk(s,"6.2.2",f3); }
          if (r3<0) return -1; }
        else nav_unk(s,"6.2",f2); }
      if (r2<0) return -1;
      if (nd<8){ snprintf(s->dname[nd],NAV_STR,"%s",a); s->dchg_w[nd]=cw; s->dchg_wh[nd]=cwh; s->dchg_s[nd]=cs; }
      nd++; nav_cat(dests,sizeof dests," | ",a[0]?a:"?");
      snprintf(dest,sizeof dest,"%s",a); }
    else nav_unk(s,"6",f); }
  if (r<0) return -1;
  s->fmt=2;
  if (s->active==-1) s->active=1;          /* rich state with no status message yet = guidance running */
  s->rich=st[0].type;
  nav_set_maneuver(s, steps ? (st[0].type>=0 && st[0].type<=NAV_TYPE_MAX ? st[0].type : -1) : -1, st[0].have_road ? st[0].road : st[0].cue);
  s->angle=st[0].angle; s->exit_no=st[0].exit_no;   /* maneuver 2/3 = roundabout exit number / angle (AAP 1.6) */
  snprintf(s->dest_name,sizeof s->dest_name,"%s",dest);
  snprintf(s->cue,sizeof s->cue,"%s",st[0].cue); snprintf(s->lanes,sizeof s->lanes,"%s",st[0].lanes);
  s->nsteps=steps; snprintf(s->more,sizeof s->more,"%s",more);
  for (int k=0;k<2;k++){
    if (k+1<steps){ const nav_step_t *p=&st[k+1]; s->mvn[k]=p->type; snprintf(s->roadn[k],sizeof s->roadn[k],"%s",p->have_road?p->road:p->cue);
      snprintf(s->lanesn[k],sizeof s->lanesn[k],"%s",p->lanes); s->exitn[k]=p->exit_no; s->anglen[k]=p->angle; }
    else { s->mvn[k]=-1; s->roadn[k][0]=0; s->lanesn[k][0]=0; s->exitn[k]=-1; s->anglen[k]=-1; } }
  snprintf(s->dests,sizeof s->dests,"%s",dests); s->ndest=nd; s->nd6 = nd<8?nd:8;   /* the phone sends the whole state each time */
  nav_resolve_dest(s);
  return 0; }
static int nav_msg_pos(nav_state_t *s, pb_t b){
  int f,w; uint64_t v=0; pb_t sub; int r; long sm=-1, ss=-1, dm=-1, ds=-1, de3=-1, first=-1; int du=-1, nd=0; char eta[16]=""; int have_dest=0;
  char wps[200]="", cr[NAV_STR]="";
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0){
    if (f==1 && w==2){ pb_t st=sub; int f2,w2; uint64_t v2=0; pb_t s2; int r2;
      while ((r2=pb_next(&st,&f2,&w2,&v2,&s2))>0){
        if (f2==1 && w2==2){ long m=nav_distance2(s2,&de3,&du); if (m==-2) return -1; sm=m; }
        else if (f2==2 && w2==0){ int64_t t=sx64(v2); ss=(t>=0&&t<=864000)?(long)t:-1; }
        else nav_unk(s,"7.1",f2); }
      if (r2<0) return -1; }
    else if (f==2 && w==2){ pb_t d=sub; int f2,w2; uint64_t v2=0; pb_t s2; int r2; long m=-1, t=-1; char e[16]="";
      while ((r2=pb_next(&d,&f2,&w2,&v2,&s2))>0){
        if (f2==1 && w2==2){ long x=nav_distance(s2); if (x==-2) return -1; m=x; }
        else if (f2==2 && w2==2) pb_str(&s2,e,sizeof e);
        else if (f2==3 && w2==0){ int64_t x=sx64(v2); t=(x>=0&&x<=864000)?(long)x:-1; }
        else nav_unk(s,"7.2",f2); }
      if (r2<0) return -1;
      char wp[48]; snprintf(wp,sizeof wp,"%ld/%s/%ld",m,e[0]?e:"-",t); nav_cat(wps,sizeof wps,";",wp);
      if (nd<8){ s->pm[nd]=m; s->ps[nd]=t; snprintf(s->pe[nd],sizeof s->pe[nd],"%s",e); }
      if (!nd++) first=m;
      dm=m; ds=t; snprintf(eta,sizeof eta,"%s",e); have_dest=1; }   /* last item wins = final destination */
    else if (f==3 && w==2){ pb_t c=sub; int f2,w2; uint64_t v2=0; pb_t s2; int r2;     /* current road */
      while ((r2=pb_next(&c,&f2,&w2,&v2,&s2))>0){ if (f2==1 && w2==2) pb_str(&s2,cr,sizeof cr); else nav_unk(s,"7.3",f2); }
      if (r2<0) return -1; }
    else nav_unk(s,"7",f); }
  if (r<0) return -1;
  snprintf(s->cur_road,sizeof s->cur_road,"%s",cr);
  s->fmt=2;
  if (s->active==-1) s->active=1;
  s->dist_m=sm; s->step_s=ss; s->disp_e3=de3; s->disp_unit=du;
  if (have_dest){ s->next_m=first; s->np7 = nd<8?nd:8; snprintf(s->wps,sizeof s->wps,"%s",wps); (void)dm; (void)ds; (void)eta;
    if (!s->nd6) s->ndest=nd;
    nav_resolve_dest(s); }
  return 0; }

/* ------------------------------------------------------------------ discovery dump (every field, incl. unknown ones)
   Compact one-line protobuf tree: "1{1{1:13 2:1 3:90} 2{1:'Main St'} 3{1{1:1 2:1}}} 2{1:'Home'}". Length-delimited
   fields print as 'text' when they are clean printable UTF-8, else as a nested {...} when they parse completely, else as
   hex (first 24 bytes). Bounded: depth <= 6, output <= cap (cut with "..."), no allocation. Never used to decide anything. */
static int pb_printable(pb_t s){
  if (s.p>=s.e) return 0;
  for (const uint8_t *p=s.p; p<s.e; ){ uint8_t c=*p; int n = c<0x80?1 : (c>>5)==6?2 : (c>>4)==14?3 : (c>>3)==30?4 : 0;
    if (!n || s.e-p<n) return 0;
    if (n==1 && (c<0x20 || c==0x7F)) return 0;
    for (int k=1;k<n;k++){ if ((p[k]&0xC0)!=0x80) return 0; }
    p+=n; }
  return 1; }
static int pb_valid(pb_t b, int depth){
  int f,w; uint64_t v; pb_t sub; int r;
  if (depth>6 || b.p>=b.e) return 0;
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0) {}
  return r==0; }
static void pb_dump_r(pb_t b, char *o, size_t cap, size_t *k, int depth){
  int f,w; uint64_t v=0; pb_t sub; int r, first=1;
#define PBA(...) do{ if (*k+1<cap){ int _n=snprintf(o+*k,cap-*k,__VA_ARGS__); *k = _n<0 ? *k : (*k+(size_t)_n<cap ? *k+(size_t)_n : cap-1); } }while(0)
  while ((r=pb_next(&b,&f,&w,&v,&sub))>0){
    if (!first){ PBA(" "); }
    first=0;
    if (w==0) PBA("%d:%lld",f,(long long)(int64_t)v);
    else if (w==1) PBA("%d:f64",f); else if (w==5) PBA("%d:f32",f);
    else if (pb_printable(sub)){ char t[48]; size_t n=(size_t)(sub.e-sub.p); pb_str(&sub,t,sizeof t); PBA("%d:'%s%s'",f,t,n>=sizeof t-1?"..":""); }
    else if (sub.p<sub.e && depth<6 && pb_valid(sub,depth+1)){ PBA("%d{",f); pb_dump_r(sub,o,cap,k,depth+1); PBA("}"); }
    else { PBA("%d:x",f); for (const uint8_t *p=sub.p; p<sub.e && p<sub.p+24; p++) PBA("%02x",*p); if (sub.e-sub.p>24) PBA(".."); } }
  if (r<0) PBA(" <malformed>");
#undef PBA
}
static size_t pb_dump(const uint8_t *body, size_t len, char *o, size_t cap){
  size_t k=0; if (!cap) return 0; o[0]=0; pb_t b={body,body+len}; pb_dump_r(b,o,cap,&k,0);
  if (k>=cap-1 && cap>4) memcpy(o+cap-4,"...",4);
  return k; }

/* entry point: type = AAP message id, body = protobuf after the 2-byte id. 0 accepted, -1 dropped, 1 not a nav message */
static int nav_feed(nav_state_t *s, unsigned type, const uint8_t *body, size_t len){
  if (type<0x8003 || type>0x8007) return 1;
  if (len>65536) { s->bad++; return -1; }
  pb_t b={body,body+len}; int r;
  switch (type){
    case 0x8003: r=nav_msg_status(s,b); break;
    case 0x8004: r=nav_msg_turn(s,b);  if (!r && s->active==-1) s->active=1; break;
    case 0x8005: r=nav_msg_dist(s,b);  if (!r && s->active==-1) s->active=1; break;
    case 0x8006: r=nav_msg_state(s,b); break;
    default:     r=nav_msg_pos(s,b); break; }
  if (r){ s->bad++; return -1; }
  s->n[type-0x8003]++; s->seq++; return 0; }

/* ------------------------------------------------------------------ the RAM record (/tmp/.ndg_aa_nav.json) */
static size_t json_esc(char *o, size_t cap, const char *s){
  size_t k=0; for (; *s && k+7<cap; s++){
    unsigned char c=(unsigned char)*s;
    if (c=='"'||c=='\\'){ o[k++]='\\'; o[k++]=(char)c; }
    else if (c<0x20) k+=(size_t)snprintf(o+k,cap-k,"\\u%04x",c);
    else o[k++]=(char)c; }
  o[k]=0; return k; }
/* One line of JSON. "seq" first and "end" last carry the same number: a reader that sees them differ (torn read of the
   in-place rewrite) ignores the record. M = CLOCK_MONOTONIC ms (system-wide, used for freshness), T = wall ms. */
static int nav_json(const nav_state_t *s, char *o, size_t cap, unsigned long rec, long mono_ms, long wall_ms, long msg_age_ms, int link, unsigned long gen){
  char road[2*NAV_STR+8], dn[2*NAV_STR+8], eta[24], cue[2*NAV_STR+8], ln[170], ds[410], wp[410];
  char mo[2*96+8], r2[2*48+8], r3[2*48+8], l2[170], l3[170], cr[2*NAV_STR+8], uk[2*120+10];
  json_esc(r2,sizeof r2,s->roadn[0]); json_esc(r3,sizeof r3,s->roadn[1]); json_esc(l2,sizeof l2,s->lanesn[0]); json_esc(l3,sizeof l3,s->lanesn[1]);
  json_esc(cr,sizeof cr,s->cur_road); json_esc(uk,sizeof uk,s->unk);
  json_esc(road,sizeof road,s->road); json_esc(dn,sizeof dn,s->dest_name); json_esc(eta,sizeof eta,s->eta_hhmm);
  json_esc(cue,sizeof cue,s->cue); json_esc(ln,sizeof ln,s->lanes); json_esc(ds,sizeof ds,s->dests); json_esc(wp,sizeof wp,s->wps);
  json_esc(mo,sizeof mo,s->more);
  return snprintf(o,cap,
    "{\"seq\":%lu,\"T\":%ld,\"M\":%ld,\"src\":\"aa\",\"gen\":%lu,\"link\":%d,\"active\":%d,\"mv\":%d,\"maneuver\":\"%s\",\"turn_side\":\"%s\","
    "\"distance_m\":%ld,\"step_s\":%ld,\"road\":\"%s\",\"dest_m\":%ld,\"eta_s\":%ld,\"eta_hhmm\":\"%s\",\"dest_name\":\"%s\","
    "\"fmt\":%d,\"ev\":%d,\"rich\":%d,\"angle\":%d,\"exit\":%d,\"disp_e3\":%ld,\"disp_unit\":%d,"
    "\"cue\":\"%s\",\"lanes\":\"%s\",\"nsteps\":%d,\"more\":\"%s\",\"mv2\":%d,\"road2\":\"%s\",\"lanes2\":\"%s\",\"exit2\":%d,\"angle2\":%d,"
    "\"mv3\":%d,\"road3\":\"%s\",\"lanes3\":\"%s\",\"exit3\":%d,\"angle3\":%d,\"cur_road\":\"%s\",\"unk\":\"%s\",\"ndest\":%d,\"next_m\":%ld,\"dests\":\"%s\",\"wps\":\"%s\",\"dchg\":\"%s\",\"next_charger\":%d,\"dest_kind\":\"%s\",\"rerouting\":%d,\"aap\":\"%d.%d\","
    "\"msg_age_ms\":%ld,\"n\":[%lu,%lu,%lu,%lu,%lu],\"bad\":%lu,\"end\":%lu}\n",
    rec, wall_ms, mono_ms, gen, link, s->active==1, s->mv, nav_type_name(s->mv), s->side==1?"L":s->side==2?"R":"",
    s->dist_m, s->step_s, road, s->dest_m, s->eta_s, eta, dn,
    s->fmt, s->ev, s->rich, s->angle, s->exit_no, s->disp_e3, s->disp_unit, cue, ln, s->nsteps, mo, s->mvn[0], r2, l2, s->exitn[0], s->anglen[0],
    s->mvn[1], r3, l3, s->exitn[1], s->anglen[1], cr, uk, s->ndest, s->next_m, ds, wp, s->dchg, s->next_chg, s->dest_kind, s->rerouting, s->aap_major, s->aap_minor, msg_age_ms, s->n[0],s->n[1],s->n[2],s->n[3],s->n[4], s->bad, rec); }
#endif
