#!/usr/bin/env python3
"""Single-bit fault-injection campaign on the Verilator model (target sim_fi).

Runs sw/c/tests/fi_workload once without a fault, then once per injected
fault, and sorts each faulty run by what happened:

  masked      right result, nothing raised
  sdc         wrong result, nothing raised (silent data corruption)
  alert       an Ibex alert was raised (the system watchdog then resets the
              SoC on a major alert)
  watchdog    the system watchdog reset the SoC after a hang or a bad kick
  trap        the core took an exception
  garbled     the run ended, but its report line was corrupted (undetected)
  hang        still running at the time limit, with nothing detected

A run that raised an alert or a watchdog reset but never printed a valid
report afterwards is still counted as detected; the "recovered" column says
whether the restarted program then ran correctly. The RAM is not reloaded by
a reset, so a fault that corrupted memory before it was caught can keep the
program failing after the reset.

Usage (WSL):
  util/fault_campaign.py --sim ~/space-am-soc-fi0/sim_fi-verilator/Vtop_verilator \
      --label C0 --runs 200 --out fi_C0.csv
Targets: rf (register file), instr (ID-stage instruction register), pc (ID-stage
PC), ram (the workload's data arrays). The seed makes a campaign repeatable.
"""
import argparse
import csv
import multiprocessing as mp
import os
import random
import re
import subprocess
import sys
import tempfile
from collections import Counter

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ELF = os.path.join(REPO, 'sw/c/build/tests/fi_workload')
TARGETS = {'rf': 1, 'instr': 2, 'pc': 3, 'ram': 4}
OUTCOMES = ['masked', 'sdc', 'alert', 'watchdog', 'trap', 'garbled', 'hang']
RAM_BASE = 0x0


def run_once(sim, elf, target=0, cycle=0, index=0, bit=0, limit=60):
    with tempfile.TemporaryDirectory() as d:
        args = [sim, f'--meminit=ram,{elf}', f'+fi_target={target}', f'+fi_cycle={cycle}',
                f'+fi_index={index}', f'+fi_bit={bit}']
        timed_out = False
        try:
            p = subprocess.run(args, cwd=d, capture_output=True, text=True, timeout=limit,
                               errors='replace')
            out = p.stdout
        except subprocess.TimeoutExpired as e:
            timed_out = True
            out = (e.stdout or b'').decode(errors='replace') if isinstance(e.stdout, bytes) else (e.stdout or '')
        log = ''
        path = os.path.join(d, 'ibex_demo_system.log')
        if os.path.exists(path):
            log = open(path, errors='replace').read()
    m = re.search(r'FI: cycles (\d+)', out)
    return log, int(m.group(1)) if m else None, out, timed_out


def parse(log):
    """Returns (kind, value, alerts) from the workload's last FI line."""
    lines = [l for l in log.splitlines() if l.startswith('FI: ')]
    if not lines:
        return None, None, None
    m = re.match(r'FI: (RESULT|RESET|TRAP) ([0-9A-Fa-f]+) ALERTS ([0-9A-Fa-f]+) ([0-9A-Fa-f]+) '
                 r'([0-9A-Fa-f]+) ([0-9A-Fa-f]+)', lines[-1])
    if not m:
        return None, None, None
    return m.group(1), int(m.group(2), 16), [int(m.group(i), 16) for i in range(3, 7)]


def classify(log, golden, out='', timed_out=False):
    """Returns (outcome, recovered)."""
    kind, value, alerts = parse(log)
    alert_seen = 'FI: major alert' in out
    reset_seen = 'FI: system watchdog reset' in out
    if kind is None:
        if alert_seen:
            return 'alert', False
        if reset_seen:
            return 'watchdog', False
        return ('hang' if timed_out else 'garbled'), False
    return classify_report(kind, value, alerts, golden, alert_seen), True


def classify_report(kind, value, alerts, golden, alert_seen):
    raised = sum(alerts[:3]) > 0 or alert_seen
    if kind == 'RESET':
        return 'alert' if value == 3 or raised else 'watchdog'
    if kind == 'TRAP':
        return 'alert' if raised else 'trap'
    if raised:
        return 'alert'
    return 'masked' if value == golden else 'sdc'


def ram_words(elf):
    nm = subprocess.run(['riscv32-unknown-elf-nm', '-S', elf], capture_output=True, text=True,
                        check=True).stdout
    words = []
    for line in nm.splitlines():
        f = line.split()
        if len(f) == 4 and f[3] in ('a', 'b', 'c', 'data'):
            addr, size = int(f[0], 16), int(f[1], 16)
            words += range((addr - RAM_BASE) // 4, (addr - RAM_BASE + size) // 4)
    if not words:
        sys.exit('fi_workload symbols a, b, c, data not found')
    return words


def job(a):
    sim, elf, golden, limit, (tname, cycle, index, bit) = a
    log, _, out, timed_out = run_once(sim, elf, TARGETS[tname], cycle, index, bit, limit)
    outcome, recovered = classify(log, golden, out, timed_out)
    return tname, cycle, index, bit, outcome, int(recovered)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--sim', required=True)
    ap.add_argument('--elf', default=ELF)
    ap.add_argument('--label', required=True, help='configuration name, e.g. C0')
    ap.add_argument('--runs', type=int, default=200, help='faults per target')
    ap.add_argument('--targets', default='rf,instr,pc,ram')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--jobs', type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument('--out', required=True)
    args = ap.parse_args()

    log, cycles, _, _ = run_once(args.sim, args.elf)
    kind, golden, alerts = parse(log)
    if kind != 'RESULT' or sum(alerts) != 0 or not cycles:
        sys.exit(f'golden run failed: {log!r}')
    print(f'{args.label}: golden signature {golden:08x}, {cycles} cycles')

    rng = random.Random(args.seed)
    words = ram_words(args.elf)
    start, end = 2000, cycles - 2000
    plan = []
    for t in args.targets.split(','):
        for _ in range(args.runs):
            cycle = rng.randint(start, end)
            index = rng.choice(words) if t == 'ram' else rng.randint(1, 31)
            plan.append((t, cycle, index, rng.randint(0, 31)))

    limit = 60
    with mp.Pool(args.jobs) as pool:
        rows = pool.map(job, [(args.sim, args.elf, golden, limit, p) for p in plan], chunksize=4)

    with open(args.out, 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['config', 'target', 'cycle', 'index', 'bit', 'outcome', 'recovered'])
        for r in rows:
            w.writerow([args.label, *r])

    print(f'{"target":8}' + ''.join(f'{o:>10}' for o in OUTCOMES) + f'{"runs":>8}{"unrecov.":>10}')
    for t in args.targets.split(','):
        c = Counter(r[4] for r in rows if r[0] == t)
        n = sum(c.values())
        bad = sum(1 for r in rows if r[0] == t and r[4] in ('alert', 'watchdog') and not r[5])
        print(f'{t:8}' + ''.join(f'{c[o]:>10}' for o in OUTCOMES) + f'{n:>8}{bad:>10}')


if __name__ == '__main__':
    main()
