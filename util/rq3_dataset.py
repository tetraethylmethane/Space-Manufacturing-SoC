#!/usr/bin/env python3
"""Labelled runs for RQ3: can the system tell a compute fault from a process fault?

Runs the printer firmware's fault-injection build (printer_fi, one layer, or
printer_fi4, four layers) on the sim_fi_printer model of one configuration,
in three kinds of run:

  clean     no fault
  compute   one upset in the SoC through dv/verilator/fault_inject.sv, on a
            target drawn from --compute-targets (as util/fault_campaign.py)
  process   one fault of the printer model (dv/verilator/printer_model.sv),
            drawn from --process-faults, switched on at a random cycle

Each run's full UART log (the T, E, L and F telemetry records and the FI
lines) is kept in <out>/runs/<id>.log, and <out>/manifest.csv lists every run
with its label, what was injected and the campaign's outcome. The
discrimination itself is util/rq3_analyze.py.

Usage (WSL), after util/build_printer_sim.sh <cfg> fi and util/build_sw.sh:
  util/rq3_dataset.py --config 2 --compute 120 --process 60 --clean 10 \\
      --out results/rq3/C2
The seed makes the set repeatable.
"""
import argparse
import csv
import multiprocessing as mp
import os
import random
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fault_campaign as fc  # noqa: E402

REPO = fc.REPO
PROCESS_FAULTS = ['hotend_heater_open', 'hotend_runaway', 'tc0_open', 'tc1_drift', 'bed_ntc_open',
                  'bed_ntc_short', 'x_endstop_wire', 'x_skip', 'under_extrusion']
PLUSARGS = ('+printer_speedup=5000 +printer_motion_speedup=10 +printer_t0_hot=200 '
            '+printer_t0_bed=60 +printer_t0_chamber=35')


def run(a):
    """One run: returns the manifest row and writes the log."""
    sim, elf, golden, limit, out, rid, label, detail = a
    target, cycle, index, bit, fault = 0, 0, 0, 0, ''
    extra = []
    if label == 'compute':
        tname, cycle, index, bit = detail
        target = fc.TARGETS[tname]
    elif label == 'process':
        fault, cycle = detail
        extra = [f'+printer_fault={fault}', f'+printer_fault_at={cycle}']
    saved = list(fc.IMAGE)
    fc.IMAGE.extend(extra)
    try:
        log, _, sim_out, timed_out = fc.run_once(sim, elf, target, cycle, index, bit, limit)
    finally:
        fc.IMAGE[:] = saved
    outcome, recovered = fc.classify(log, golden, sim_out, timed_out)
    with open(os.path.join(out, 'runs', f'{rid}.log'), 'w') as f:
        f.write(log)
    what = (f'{detail[0]} {index} {bit}' if label == 'compute' else fault)
    return [rid, label, what, cycle, outcome, int(recovered)]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--config', type=int, required=True, help='HardenConfig of the simulator, 0-4')
    ap.add_argument('--sim', help='simulator (default: the sim_fi_printer build of --config)')
    ap.add_argument('--elf', default=os.path.join(REPO, 'sw/c/build/printer/printer_fi'))
    ap.add_argument('--compute', type=int, default=100, help='compute-fault runs')
    ap.add_argument('--process', type=int, default=50, help='process-fault runs')
    ap.add_argument('--clean', type=int, default=10, help='runs with no fault')
    ap.add_argument('--compute-targets', default='rf,instr,pc,ram,core,periph')
    ap.add_argument('--process-faults', default=','.join(PROCESS_FAULTS))
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--jobs', type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument('--out', required=True)
    args = ap.parse_args()
    sim = args.sim or os.path.expanduser(
        f'~/space-am-soc-fip{args.config}/sim_fi_printer-verilator/Vtop_verilator')
    elf = os.path.abspath(args.elf)
    out = os.path.abspath(args.out)
    os.makedirs(os.path.join(out, 'runs'), exist_ok=True)

    fc.IMAGE.extend(PLUSARGS.split())
    d = tempfile.mkdtemp(prefix='rq3_img_')
    n = subprocess.run([sys.executable, os.path.join(REPO, 'util/make_flash_image.py'), elf,
                        os.path.join(d, 'img')], capture_output=True, text=True, check=True).stdout.strip()
    fc.IMAGE.extend([f'+flash_image={d}/img.hex', f'+flash_image_len={n}'])

    log, cycles, _, _ = fc.run_once(sim, elf)
    resets, kind, golden, alerts = fc.parse(log)
    if kind != 'RESULT' or resets or not cycles:
        sys.exit(f'golden run failed: {log[-2000:]!r}')
    print(f'C{args.config}: golden signature {golden:08x}, {cycles} cycles')

    rng = random.Random(args.seed)
    targets = args.compute_targets.split(',')
    words = fc.symbol_words(elf, '.*', fc.RAM_BASE) if 'ram' in targets else []
    faults = args.process_faults.split(',')
    start, end = 2000, cycles - 2000
    plan = []
    for _ in range(args.clean):
        plan.append(('clean', None))
    for _ in range(args.compute):
        t = rng.choice(targets)
        index = (rng.choice(words) if t == 'ram'
                 else rng.randint(0, fc.NREGS[t] - 1) if t in fc.NREGS else rng.randint(1, 31))
        plan.append(('compute', (t, rng.randint(start, end), index, rng.randint(0, 31))))
    for _ in range(args.process):
        plan.append(('process', (rng.choice(faults), rng.randint(start, end))))

    limit = 4 * cycles
    jobs = [(sim, elf, golden, limit, out, f'C{args.config}_{i:04d}', label, detail)
            for i, (label, detail) in enumerate(plan)]
    with mp.Pool(args.jobs) as pool:
        rows = pool.map(run, jobs, chunksize=1)

    with open(os.path.join(out, 'manifest.csv'), 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['id', 'label', 'injected', 'cycle', 'outcome', 'recovered'])
        w.writerows(rows)
    print(f'{len(rows)} runs in {out}')


if __name__ == '__main__':
    main()
