#!/usr/bin/env python3
"""ADAS / chassis state timeline from an NDG can_all.log(.gz) recording (receive-only data, host analysis).
Decodes can1 (C-CAN mirror, 10 Hz) with opendbc hyundai_2015_ccan.dbc layouts (INFERRED for the Inster: the layouts fit
the bytes; the Inster is not in opendbc). Prints each change of the chosen state signals + summary statistics.
usage: adas_timeline.py <can_all.log[.gz]> [dbc] [--epoch N]"""
import sys, gzip, re, collections
sys.path.insert(0, __import__('os').path.join(__import__('os').path.dirname(__file__), '..', 'modules', 'can-rx'))
from gen_candb import parse_dbc
path = sys.argv[1]; dbc = sys.argv[2] if len(sys.argv) > 2 and not sys.argv[2].startswith('--') else '/tmp/opendbc/opendbc/dbc/hyundai_2015_ccan.dbc'
M = parse_dbc(dbc)
WATCH = {   # id: [signals to track as state changes]
 0x420: ['MainMode_ACC', 'SCCInfoDisplay', 'VSetDis', 'TauGapSet', 'ObjValid', 'ACC_ObjStatus', 'DriverAlertDisplay'],
 0x421: ['ACCMode', 'StopReq', 'CF_VSM_Warn'],
 0x340: ['CF_Lkas_LdwsSysState', 'CF_Lkas_SysWarning', 'CF_Lkas_LdwsLHWarning', 'CF_Lkas_LdwsRHWarning', 'CF_Lkas_ActToi', 'CF_Lkas_HbaLamp', 'CF_Lkas_FcwBasReq'],
 0x38D: ['FCA_CmdAct', 'CF_VSM_Warn', 'FCA_Status'],
 0x381: ['CF_Mdps_ToiActive', 'CF_Mdps_ToiUnavail'],
 0x4F1: ['CF_Clu_CruiseSwState', 'CF_Clu_CruiseSwMain', 'CF_Clu_SPEED_UNIT'],
}
NUM = {0x4F1: ['CF_Clu_Vanz'], 0x420: ['ACC_ObjDist', 'ACC_ObjRelSpd'], 0x421: ['aReqValue'], 0x251: ['CR_Mdps_StrColTq'],
       0x2B0: ['SAS_Angle'], 0x340: ['CR_Lkas_StrToqReq']}
def sig(s, u):
    v = (u >> s['start']) & ((1 << s['size']) - 1)
    if s['signed'] and v >> (s['size'] - 1): v -= 1 << s['size']
    return v * s['factor'] + s['offset']
def getsig(i, name):
    for s in M.get(i, {}).get('sigs', []):
        if s['name'] == name: return s
op = gzip.open if path.endswith('.gz') else open
last = {}; changes = []; nums = collections.defaultdict(list); t_end = 0; epoch = None
state_time = collections.Counter(); prev_t = None; prev_state = {}
for line in op(path, 'rt', errors='replace'):
    if line[0] == '#':
        m = re.search(r'epoch=(\d+)', line); epoch = epoch or (int(m.group(1)) if m else None); continue
    p = line.split()
    if len(p) < 5 or p[1] != 'can1': continue
    i = int(p[2], 16)
    if i not in WATCH and i not in NUM: continue
    t = int(p[0]) / 1000.0; t_end = t
    u = int.from_bytes(bytes(int(x, 16) for x in p[4:]), 'little')
    for n in WATCH.get(i, []):
        s = getsig(i, n)
        if not s: continue
        v = sig(s, u); k = (i, n)
        if last.get(k) != v:
            if k in last: changes.append((t, i, n, last[k], v))
            last[k] = v
    for n in NUM.get(i, []):
        s = getsig(i, n)
        if s: nums[n].append((t, sig(s, u)))
import time
def clock(t): return time.strftime('%H:%M:%S', time.localtime(epoch + t)) if epoch else '%7.1fs' % t
print('recording %.0f s (%s .. %s)' % (t_end, clock(0), clock(t_end)))
# collapse rapid toggles: print at most 60 changes per signal
per = collections.Counter()
for t, i, n, a, b in changes:
    per[n] += 1
    if per[n] <= 40: print('%s  0x%03X %-22s %g -> %g' % (clock(t), i, n, a, b))
print('\nchange counts:', dict(per))
# summaries
def dur(n, pred):
    xs = [x for x in changes if x[2] == n]; tot = 0; on = None; cur = last.get(next((k for k in last if k[1] == n), None))
    return None
spd = nums['CF_Clu_Vanz']
if spd: print('speed: max %.1f km/h, moving %.0f s' % (max(v for _, v in spd), 0.1 * sum(1 for _, v in spd if v > 1)))
for n in ('SAS_Angle', 'CR_Mdps_StrColTq', 'CR_Lkas_StrToqReq', 'aReqValue', 'ACC_ObjDist'):
    v = [x for _, x in nums[n]]
    if v: print('%-18s min %8.2f max %8.2f' % (n, min(v), max(v)))
