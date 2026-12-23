#!/usr/bin/env python3
"""Compare hardening builds made by util/hardening_builds.ps1.

  hardening_report.py <build dir> [<build dir> ...]

Each build dir holds util.rpt, util_hier.rpt, timing.rpt and power.rpt from
util/hardening_build.tcl. Prints a Markdown table: whole-chip totals, timing
at the 50 MHz constraint and power, then LUTs and FFs per block.
"""
import os
import re
import sys

BLOCKS = ['u_top', 'g_tmr.u_top_b', 'g_tmr.u_top_c', 'u_ibex_core', 'u_ibex_lockstep', 'register_file_i', 'u_ram', 'u_dram', 'u_bus',
          'u_tguard', 'u_syswdt', 'u_errcnt', 'u_wdog', 'u_qspi', 'u_cam', 'u_motion',
          'u_pwm', 'u_spi', 'u_i2c', 'u_uart', 'u_xadc', 'u_gpio', 'u_timer', 'gen_dm_top.u_dm_top']


def total(rpt, name):
    m = re.search(r'^\|\s*' + re.escape(name) + r'\s*\|\s*(\d+)', rpt, re.M)
    return int(m.group(1)) if m else None


def hier(rpt):
    rows = {}
    for line in rpt.splitlines():
        f = [x.strip() for x in line.strip().strip('|').split('|')]
        if len(f) >= 10 and f[2].isdigit():
            inst = f[0]
            if inst not in rows:  # keep the first (shallowest) match
                rows[inst] = (int(f[2]), int(f[6]), int(f[7]), int(f[9]))
    return rows


def read(d):
    u = open(os.path.join(d, 'util.rpt')).read()
    h = hier(open(os.path.join(d, 'util_hier.rpt')).read())
    t = open(os.path.join(d, 'timing.rpt')).read()
    p = open(os.path.join(d, 'power.rpt')).read()
    wns = re.search(r'WNS\(ns\).*?\n[-\s]+\n\s*(-?[\d.]+)', t, re.S)
    pw = re.search(r'Total On-Chip Power \(W\)\s*\|\s*([\d.]+)', p)
    wns = float(wns.group(1)) if wns else None
    per = re.search(r'period=([0-9.]+)ns', t)
    period = float(per.group(1)) if per else 20.0
    return {
        'luts': total(u, 'Slice LUTs'), 'ffs': total(u, 'Slice Registers'),
        'bram': total(u, 'Block RAM Tile'), 'dsp': total(u, 'DSPs'),
        'wns': wns, 'fmax': 1000 / (period - wns) if wns is not None else None, 'period': period,
        'power': float(pw.group(1)) if pw else None, 'hier': h,
    }


def main():
    dirs = sys.argv[1:]
    if not dirs:
        sys.exit(__doc__)
    builds = [read(d) for d in dirs]
    names = [os.path.basename(os.path.dirname(os.path.abspath(d))) for d in dirs]
    print('| | ' + ' | '.join(names) + ' |')
    print('|---|' + '---|' * len(names))
    for key, label, fmt in [('luts', 'LUTs', '{:,}'), ('ffs', 'FFs', '{:,}'), ('bram', 'BRAM tiles', '{}'),
                            ('dsp', 'DSPs', '{}'), ('period', 'Clock period (ns)', '{:.1f}'), ('wns', 'WNS (ns)', '{:.3f}'),
                            ('fmax', 'Fmax estimate (MHz)', '{:.1f}'), ('power', 'On-chip power (W)', '{:.3f}')]:
        print(f'| {label} | ' + ' | '.join(fmt.format(b[key]) if b[key] is not None else '—' for b in builds) + ' |')
    print()
    print('| Block | ' + ' | '.join(f'{n} LUTs | {n} FFs' for n in names) + ' |')
    print('|---|' + '---|---|' * len(names))
    for blk in BLOCKS:
        cells = []
        found = False
        for b in builds:
            key = next((k for k in b['hier'] if k == blk or k.endswith('.' + blk) or k.split('.')[-1] == blk), None)
            if key:
                found = True
                luts, ffs, _, _ = b['hier'][key]
                cells += [f'{luts:,}', f'{ffs:,}']
            else:
                cells += ['—', '—']
        if found:
            print(f'| {blk} | ' + ' | '.join(cells) + ' |')


if __name__ == '__main__':
    main()
