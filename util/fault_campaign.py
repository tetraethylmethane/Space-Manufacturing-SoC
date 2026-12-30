#!/usr/bin/env python3
"""Fault-injection campaign on the Verilator model (target sim_fi).

Runs sw/c/tests/fi_workload once without a fault, then once per injected
fault, and sorts each faulty run by what happened:

  masked      right result, nothing raised
  benign      inspection workloads (fi_inspect): logits changed, verdict right
  corrected   right result; the fault was corrected on the way (ECC RAM) or
              outvoted (triplicated core, then brought back into step by a
              reset at the workload's resync point), and counted
  sdc         wrong result, nothing raised (silent data corruption); for the
              inspection workloads, a wrong verdict
  detected    an inspection hook (CRC, range or checksum) fired; the
              workload then reran or reset
  alert       an Ibex alert was raised (the system watchdog then resets the
              SoC on a major alert)
  watchdog    the system watchdog reset the SoC after a hang or a bad kick
  trap        the core took an exception (the workload then resets the SoC)
  garbled     the run ended, but its report line was corrupted (undetected)
  hang        still running at the cycle limit, with nothing detected

After a system watchdog reset the workload runs again from the start, so
for a detected fault the "recovered" column says whether the final result
was right. The program's image is put in the simulated flash (unless
--no-image), so the image loader can reload it after the reset; without it,
the RAM keeps whatever the fault left there.

Usage (WSL):
  util/fault_campaign.py --sim ~/space-am-soc-fi0/sim_fi-verilator/Vtop_verilator \
      --label C0 --runs 200 --out fi_C0.csv
The printer firmware (sw/c/printer, target printer_fi) runs the same way on
the sim_fi_printer model, with the model's plusargs in --plusargs;
util/run_printer_fi.sh does that.
Targets: rf (register file), instr (ID-stage instruction register), pc (ID-stage
PC), ram (the workload's data arrays, --ram-symbols), iram (instruction RAM
words holding the symbols matched by --iram-symbols, such as the inspection
weights), core (ten more flip-flops of the core: controller, load-store and
multiply/divide state, the last data address, the divider numerator, the
prefetch address and four CSRs), periph (the voted state of the motion, PWM
heater, watchdog and interlock blocks; dv/verilator/fault_inject.sv lists
them). --width W flips W adjacent bits of one word, a multiple-bit upset.
The seed makes a campaign repeatable.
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
TARGETS = {'rf': 1, 'instr': 2, 'pc': 3, 'ram': 4, 'iram': 5, 'core': 6, 'periph': 7}
NREGS = {'core': 10, 'periph': 11}  # registers in the lists of fault_inject.sv
OUTCOMES = ['masked', 'benign', 'corrected', 'sdc', 'detected', 'alert', 'watchdog', 'trap',
            'garbled', 'hang']
IMAGE = []  # simulator plusargs: the flash image and --plusargs, set in main()
RAM_BASE = 0x20000  # data RAM, where .data and .bss are; target 4 flips its words
GOLDEN_VERDICT = []  # the golden run's FI: VERDICT, for the inspection workloads
GOLDEN_WORK = []  # the golden run's FI: LAYERS and VERDICTS, for the printer firmware


def run_once(sim, elf, target=0, cycle=0, index=0, bit=0, max_cycles=0):
    """Runs the simulator once. max_cycles (simulated clock cycles, 0 for none)
    ends a run that never halts; the limit is in cycles, not seconds, so the
    outcome does not depend on how busy the machine is. A wall-clock limit of
    30 minutes only guards against a simulator that is stuck."""
    with tempfile.TemporaryDirectory() as d:
        args = [sim, f'--meminit=ram,{elf}', f'+fi_target={target}', f'+fi_cycle={cycle}',
                f'+fi_index={index}', f'+fi_bit={bit}'] + IMAGE
        if max_cycles:
            args.append(f'--term-after-cycles={max_cycles}')
        timed_out = False
        try:
            p = subprocess.run(args, cwd=d, capture_output=True, text=True, timeout=1800,
                               errors='replace')
            out = p.stdout
            m = re.search(r'Executed cycles:\s+(\d+)', out)
            timed_out = bool(max_cycles and m and int(m.group(1)) >= max_cycles)
        except subprocess.TimeoutExpired as e:
            timed_out = True
            out = (e.stdout or b'').decode(errors='replace') if isinstance(e.stdout, bytes) else (e.stdout or '')
            print(f'warning: simulator stuck for 30 minutes ({target} {cycle} {index} {bit})', file=sys.stderr)
        log = ''
        path = os.path.join(d, 'ibex_demo_system.log')
        if os.path.exists(path):
            log = open(path, errors='replace').read()
    m = re.search(r'FI: cycles (\d+)', out)
    return log, int(m.group(1)) if m else None, out, timed_out


def parse(log):
    """Returns (reset causes, kind, value, counters) from the workload's output."""
    resets = [int(m.group(1), 16) for m in re.finditer(r'FI: RESET ([0-9A-Fa-f]+)', log)]
    ends = list(re.finditer(r'FI: (RESULT|TRAP) ([0-9A-Fa-f]+) ALERTS((?: [0-9A-Fa-f]+)+)', log))
    if not ends:
        return resets, None, None, None
    m = ends[-1]
    return resets, m.group(1), int(m.group(2), 16), [int(x, 16) for x in m.group(3).split()]


def work(log):
    """(layers inspected, verdict bits) from the printer firmware's last
    FI: LAYERS line, or (None, None) for workloads that do not print one."""
    m = list(re.finditer(r'FI: LAYERS ([0-9A-Fa-f]+) VERDICTS ([0-9A-Fa-f]+)', log))
    if not m:
        return None, None
    return int(m[-1].group(1), 16), int(m[-1].group(2), 16)


def classify(log, golden, out='', timed_out=False):
    """Returns (outcome, recovered). Counters: minor, major, bus alerts, bus
    errors, ECC corrected, ECC uncorrectable, TMR mismatches, reloads, and
    (from the workloads built with the data RAM) its ECC corrected and
    uncorrectable, and (printer firmware) peripheral vote mismatches."""
    resets, kind, value, counts = parse(log)
    alert_seen = 'FI: major alert' in out
    raised = alert_seen or (counts is not None and sum(counts[:3]) > 0)
    dram = counts[8:10] if counts is not None and len(counts) >= 10 else [0, 0]
    raised = raised or dram[1] > 0
    trapped = 'FI: TRAP' in log
    hooked = 'FI: DETECT' in log
    # Reset causes: 1 timeout, 2 bad kick, 3 fault (major alert), 4 software
    # (the workload after an exception or at a resync point), 5 resync deadline.
    resync = 'FI: RESYNC' in log or 5 in resets
    if 3 in resets or raised:
        det = 'alert'
    elif trapped or kind == 'TRAP':
        det = 'trap'
    elif hooked and set(resets) <= {4}:
        det = 'detected'  # a hook fired; the workload reran or reset itself
    elif resets and not (resync and set(resets) <= {4, 5}):
        det = 'watchdog'
    else:
        det = None  # nothing, or only a resync after an outvote
    if kind is None:
        return (det or ('hang' if timed_out else 'garbled')), False
    ok = kind == 'RESULT' and value == golden
    if det:
        return det, ok
    if not ok:
        v = re.findall(r'FI: VERDICT ([0-9A-Fa-f]+)', log)
        if GOLDEN_VERDICT and v and int(v[-1], 16) == GOLDEN_VERDICT[0]:
            return 'benign', True
        return 'sdc', False
    periph = counts[10] if len(counts) >= 11 else 0
    if counts[4] > 0 or counts[6] > 0 or dram[0] > 0 or periph > 0 or resync:
        return 'corrected', True
    return 'masked', True


def symbol_words(elf, pattern, base):
    """Word indices, from base, of the ELF symbols whose names match pattern."""
    nm = subprocess.run(['riscv32-unknown-elf-nm', '-S', elf], capture_output=True, text=True,
                        check=True).stdout
    words = []
    for line in nm.splitlines():
        f = line.split()
        if len(f) == 4 and re.fullmatch(pattern, f[3]):
            addr, size = int(f[0], 16), int(f[1], 16)
            if not base <= addr < base + 0x20000:
                continue  # in the other RAM (a function, for --ram-symbols '.*')
            words += range((addr - base) // 4, (addr - base + size) // 4)
    if not words:
        sys.exit(f'no symbols matching {pattern} in {elf}')
    return words  # in nm's order, so that a seed gives the same faults as before


def job(a):
    sim, elf, golden, limit, (tname, cycle, index, bit) = a
    log, _, out, timed_out = run_once(sim, elf, TARGETS[tname], cycle, index, bit, limit)
    outcome, recovered = classify(log, golden, out, timed_out)
    # For the printer firmware: layers inspected by the end of the run (0 if
    # it never finished one), and whether every layer verdict matches the
    # golden run's (empty for the kernels).
    layers, verdicts = work(log)
    if GOLDEN_WORK:
        g_layers, g_verdicts = GOLDEN_WORK
        layers_s = layers if layers is not None else 0
        ok_s = int(layers == g_layers and verdicts == g_verdicts)
    else:
        layers_s, ok_s = '', ''
    return tname, cycle, index, bit, outcome, int(recovered), layers_s, ok_s


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--sim', required=True)
    ap.add_argument('--elf', default=ELF)
    ap.add_argument('--label', required=True, help='configuration name, e.g. C0')
    ap.add_argument('--runs', type=int, default=200, help='faults per target')
    ap.add_argument('--targets', default='rf,instr,pc,ram')
    ap.add_argument('--ram-symbols', default='a|b|c|data',
                    help='regex of the data RAM symbols the ram target hits')
    ap.add_argument('--iram-symbols', default='',
                    help='regex of the instruction RAM symbols the iram target hits')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--width', type=int, default=1,
                    help='adjacent bits flipped per fault (1: single-bit upset; 2 or more: '
                         'a multiple-bit upset in one word)')
    ap.add_argument('--jobs', type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument('--out', required=True)
    ap.add_argument('--plusargs', default='',
                    help='more simulator arguments, space-separated (for the printer model: '
                         '+printer_speedup=5000 and the like)')
    ap.add_argument('--no-image', action='store_true', help='no program image in flash')
    ap.add_argument('--recheck', action='store_true',
                    help='rerun only the rows of --out that ended detected but unrecovered, or hung, '
                         'and rewrite them (for runs cut short by an earlier, time-based limit)')
    ap.add_argument('--redo-targets', default='',
                    help='rerun every row of --out on these targets (comma-separated) with the '
                         'same faults, and rewrite them')
    args = ap.parse_args()
    args.elf = os.path.abspath(args.elf)  # each run is in its own directory

    IMAGE.extend(args.plusargs.split())
    if args.width > 1:
        IMAGE.append(f'+fi_width={args.width}')
    if not args.no_image:
        d = tempfile.mkdtemp(prefix='fi_img_')
        n = subprocess.run([sys.executable, os.path.join(REPO, 'util/make_flash_image.py'), args.elf,
                            os.path.join(d, 'img')], capture_output=True, text=True, check=True).stdout.strip()
        IMAGE.extend([f'+flash_image={d}/img.hex', f'+flash_image_len={n}'])

    log, cycles, _, _ = run_once(args.sim, args.elf)
    resets, kind, golden, alerts = parse(log)
    if kind != 'RESULT' or resets or sum(alerts) != 0 or not cycles:
        sys.exit(f'golden run failed: {log!r}')
    print(f'{args.label}: golden signature {golden:08x}, {cycles} cycles')
    v = re.findall(r'FI: VERDICT ([0-9A-Fa-f]+)', log)
    if v:
        GOLDEN_VERDICT.append(int(v[-1], 16))
    g_layers, g_verdicts = work(log)
    if g_layers is not None:
        GOLDEN_WORK.extend([g_layers, g_verdicts])
        print(f'{args.label}: golden run inspected {g_layers} layers, verdicts {g_verdicts:x}')

    rng = random.Random(args.seed)
    targets = args.targets.split(',')
    words = symbol_words(args.elf, args.ram_symbols, RAM_BASE) if 'ram' in targets else []
    iwords = symbol_words(args.elf, args.iram_symbols, 0) if 'iram' in targets else []
    start, end = 2000, cycles - 2000
    plan = []
    for t in args.targets.split(','):
        for _ in range(args.runs):
            cycle = rng.randint(start, end)
            index = (rng.choice(words) if t == 'ram' else rng.choice(iwords) if t == 'iram'
                     else rng.randint(0, NREGS[t] - 1) if t in NREGS else rng.randint(1, 31))
            plan.append((t, cycle, index, rng.randint(0, 31)))

    # Room for a fault late in the run, a watchdog timeout, the reload and a
    # full rerun (twice over for the triplicated core's resync).
    limit = 4 * cycles
    if args.recheck or args.redo_targets:
        with open(args.out, newline='') as f:
            old = list(csv.reader(f))[1:]
        again = set(args.redo_targets.split(',')) if args.redo_targets else set()
        redo = [i for i, r in enumerate(old)
                if r[1] in again or (args.recheck and (
                    r[5] == 'hang' or (r[5] in ('alert', 'watchdog', 'trap') and r[6] == '0')))]
        print(f'{args.label}: rechecking {len(redo)} rows')
        with mp.Pool(args.jobs) as pool:
            new = pool.map(job, [(args.sim, args.elf, golden, limit, (old[i][1], int(old[i][2]),
                                  int(old[i][3]), int(old[i][4]))) for i in redo])
        for i, r in zip(redo, new):
            print(f'  {old[i][1:7]} -> {r[4]} {r[5]}')
        rows = [(r[1], int(r[2]), int(r[3]), int(r[4]), r[5], int(r[6]),
                 *(r[7:9] if len(r) >= 9 else ('', ''))) for r in old]
        for i, r in zip(redo, new):
            rows[i] = r
        plan = [r[:4] for r in rows]
    else:
        with mp.Pool(args.jobs) as pool:
            rows = pool.map(job, [(args.sim, args.elf, golden, limit, p) for p in plan], chunksize=4)

    with open(args.out, 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['config', 'target', 'cycle', 'index', 'bit', 'outcome', 'recovered',
                    'layers', 'verdicts_ok'])
        for r in rows:
            w.writerow([args.label, *r])

    print(f'{"target":8}' + ''.join(f'{o:>10}' for o in OUTCOMES) + f'{"runs":>8}{"unrecov.":>10}')
    for t in args.targets.split(','):
        c = Counter(r[4] for r in rows if r[0] == t)
        n = sum(c.values())
        bad = sum(1 for r in rows if r[0] == t and r[4] in ('alert', 'watchdog', 'trap') and not r[5])
        line = f'{t:8}' + ''.join(f'{c[o]:>10}' for o in OUTCOMES) + f'{n:>8}{bad:>10}'
        if GOLDEN_WORK:
            wrong = sum(1 for r in rows if r[0] == t and r[7] == 0 and r[4] not in ('alert', 'watchdog', 'trap', 'detected'))
            line += f'   wrong decisions, undetected: {wrong}'
        print(line)


if __name__ == '__main__':
    main()
