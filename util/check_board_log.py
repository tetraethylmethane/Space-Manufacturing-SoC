#!/usr/bin/env python3
"""Checks a board log recorded by util/board_run.ps1 (or saved from PuTTY).

  python util/check_board_log.py periph results/board/build_dram_board_c2_40_*.log --dir build_dram_board_c2_40
  python util/check_board_log.py sem    results/board/build_dram_board_sem_*.log

periph: the peripheral test (sw/c/tests/periph_test) as doc/running-tests.md
section 1 describes it. The expected lines depend on the configuration, taken
from --dir (build_dram_board_c<N>_<MHz>): C0 skips both ECC tests, C1-C4
pass them. The firmware checks the XADC ranges itself; this script also
reports the readings so they can be recorded.

sem: the configuration-memory campaign (sw/c/tests/sem_campaign). Writes the
injections to a CSV next to the log and prints the counts, the correction
latency and an interval for the correction rate.

Exit status 0 if every check passed, 1 if any failed. Checks that need eyes
on the board (LEDs, the knob) are listed at the end; they are not in the log.
"""
import argparse
import csv
import math
import os
import re
import sys


def wilson(k, n, z=1.96):
    if n == 0:
        return 0.0, 1.0
    p = k / n
    d = 1 + z * z / n
    c = (p + z * z / (2 * n)) / d
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / d
    return max(0.0, c - h), min(1.0, c + h)


def read(path):
    with open(path, encoding='utf-8', errors='replace', newline='') as f:
        text = f.read()
    # PuTTY logs start with a header line; carriage returns are dropped.
    return [l.rstrip('\r') for l in text.replace('\r\n', '\n').split('\n')]


def config_of(d):
    m = re.search(r'_c(\d)_(\d+)', d or '')
    return (int(m.group(1)), int(m.group(2))) if m else (None, None)


def check_periph(lines, d):
    cfg, mhz = config_of(d)
    res = []

    def ok(name, cond, note=''):
        res.append((name, bool(cond), note))

    def has(pat):
        return any(re.search(pat, l) for l in lines)

    first = next((i for i, l in enumerate(lines) if 'periph_test: start' in l), None)
    ok('test started', first is not None, 'no "periph_test: start": wrong port, speed or no reset')
    fails = [l for l in lines if l.startswith('FAIL ')]
    ok('no FAIL line', not fails, '; '.join(fails[:5]))
    blocks = ['timer', 'spi', 'i2c', 'xadc', 'motion', 'tguard', 'watchdog', 'qspi', 'errcnt', 'dram',
              'sem', 'syswdt']
    for b in blocks:
        ok(f'PASS {b}', has(rf'^PASS {b}\b'))
    ok('camera passed or skipped', has(r'^PASS camera') or has(r'^SKIP camera'))
    for b in ('ecc', 'ecc_dram'):
        if cfg == 0:
            ok(f'SKIP {b} (C0)', has(rf'^SKIP {b}\b'))
        elif cfg is not None:
            ok(f'PASS {b} (C{cfg})', has(rf'^PASS {b}\b'))
        else:
            ok(f'{b} passed or skipped', has(rf'^(PASS|SKIP) {b}\b'), 'configuration unknown: give --dir')
    causes = [int(m.group(1)) for l in lines for m in [re.search(r'restarted by the system watchdog, cause (\d+)', l)] if m]
    ok('restarts with causes 1, 2 and 4', all(c in causes for c in (1, 2, 4)), f'causes seen: {causes}')
    ok('ALL PASS', has(r'periph_test: ALL PASS'))
    ticks = [int(m.group(1)) for l in lines for m in [re.match(r'tick (\d+)$', l)] if m]
    ok('ticks after the test', len(ticks) >= 3, f'{len(ticks)} ticks')

    info = {}
    for l in lines:
        m = re.search(r'xadc: (-?\d+) C, VCCINT (\d+) mV, VCCAUX (\d+) mV, VCCBRAM (\d+) mV, VP/VN \(pot\) (\d+) mV', l)
        if m:
            info['xadc'] = dict(zip(('die_C', 'vccint_mV', 'vccaux_mV', 'vccbram_mV', 'pot_mV'), map(int, m.groups())))
        m = re.search(r'tguard: status 0x([0-9a-fA-F]+)', l)
        if m:
            st = int(m.group(1), 16)
            info['tguard_status'] = st
        m = re.search(r'qspi: first word (.*)', l)
        if m:
            info['qspi'] = m.group(1).strip()
        if 'CR1 QUAD not set' in l:
            info['qspi_quad'] = 'QUAD clear, quad read skipped (not a failure)'
    if 'tguard_status' in info:
        st = info['tguard_status']
        ok('tguard: bed and chamber tripped (nothing on VAUX0/VAUX8)', st >> 8 & 1 and st >> 9 & 1, f'status 0x{st:x}')
    return res, info, cfg, mhz


def check_sem(lines, log):
    res = []

    def ok(name, cond, note=''):
        res.append((name, bool(cond), note))

    obs = next((l for l in lines if 'sem_campaign: observing' in l), None)
    ok('SEM controller observing', obs is not None, 'no "observing" line: see FAIL sem')
    mf = next((l for l in lines if l.startswith('sem_campaign: MF')), None)
    ok('status report has MF', mf is not None)
    rows = []
    for l in lines:
        m = re.match(r'SEM (\d+) (\S+) (\S+) (\S+)\s*(corrected (\d+)|uncorrectable|none)?(\s+app)?', l)
        if m:
            kind = 'corrected' if m.group(6) else (m.group(5) or 'cut off')
            rows.append(dict(n=int(m.group(1)), lfa=m.group(2), word=m.group(3), bit=m.group(4),
                             result=kind, clocks=m.group(6) or '', app_wrong=int(bool(m.group(7)))))
    summ = next((l for l in lines if l.startswith('sem_campaign: injected')), None)
    ok('summary line', summ is not None, 'run stopped early: an injection hit the processor or the controller; note the last SEM line')
    nums = {}
    if summ:
        for k, v in re.findall(r'(injected|corrected|uncorrectable|not seen|application wrong) (\d+)', summ):
            nums[k] = int(v)
        ok('summary matches the lines', nums.get('injected') == len(rows),
           f'summary {nums.get("injected")}, lines {len(rows)}')
    out = os.path.splitext(log)[0] + '.csv'
    with open(out, 'w', encoding='utf-8', newline='') as f:
        w = csv.DictWriter(f, fieldnames=['n', 'lfa', 'word', 'bit', 'result', 'clocks', 'app_wrong'],
                           lineterminator='\n')
        w.writeheader()
        w.writerows(rows)
    n = len(rows)
    k = sum(r['result'] == 'corrected' for r in rows)
    lat = sorted(int(r['clocks']) for r in rows if r['clocks'])
    info = {'csv': out, 'injected': n, 'corrected': k,
            'uncorrectable': sum(r['result'] == 'uncorrectable' for r in rows),
            'not_seen': sum(r['result'] == 'none' for r in rows),
            'application_wrong': sum(r['app_wrong'] for r in rows)}
    if n:
        lo, hi = wilson(k, n)
        info['corrected_rate'] = f'{k / n:.1%} (95 % Wilson {lo:.1%}-{hi:.1%})'
    if lat:
        info['latency_clocks'] = f'median {lat[len(lat) // 2]}, max {lat[-1]} (accurate to about 1,000)'
    ec = next((l for l in lines if 'error counters' in l), None)
    if ec:
        info['error_counters'] = ec.split('error counters:', 1)[1].strip()
    return res, info


EYES = ['LED 4 toggles once a second, with the tick lines',
        'both RGB LEDs fade, in opposite directions (PWM)',
        'turning the knob moves the VP/VN reading between 0 and about 1,000 mV (reset and run again to read it)']


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('mode', choices=['periph', 'sem'])
    ap.add_argument('log')
    ap.add_argument('--dir', help='board build folder, e.g. build_dram_board_c2_40 (sets the configuration)')
    a = ap.parse_args()
    lines = read(a.log)
    if a.mode == 'periph':
        res, info, cfg, mhz = check_periph(lines, a.dir or os.path.basename(a.log))
        print(f'{a.log}: peripheral test, ' + (f'C{cfg} at {mhz} MHz' if cfg is not None else 'configuration unknown'))
    else:
        res, info = check_sem(lines, a.log)
        print(f'{a.log}: SEM campaign')
    for name, good, note in res:
        print(f'  {"ok  " if good else "FAIL"} {name}' + (f'   ({note})' if note and not good else ''))
    for k, v in info.items():
        print(f'  {k}: {v}')
    if a.mode == 'periph':
        print('  check by eye (not in the log):')
        for e in EYES:
            print(f'    [ ] {e}')
    bad = sum(not g for _, g, _ in res)
    print('RESULT: ' + ('PASS' if not bad else f'{bad} check(s) failed'))
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
