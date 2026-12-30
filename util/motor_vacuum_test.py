#!/usr/bin/env python3
"""Run and evaluate the motor vacuum test (doc/test-plan-motor-vacuum.md).

One NEMA 17 on its planned bracket and cold block, in the chamber at
10^-3 mbar, is driven by the printer firmware on the Boolean Board for four
hours on moves like a print, and checked for missed steps and case
temperature. Everything is read through the firmware's own telemetry, so no
other logger is needed:

  T record  hotend_c   the motor case (both thermocouples are on the case)
            bed_c      the cold block (the bed thermistor is on it)
            chamber_c  the chamber wall (the chamber thermistor)
            pressure_code  the gauge on VAUX2, raw (checklist C4 converts it)
  H record  where the X endstop triggered at each homing, against where the
            firmware expected it: steps lost or gained since the last homing

  python util/motor_vacuum_test.py run COM5 --log logs/motor-vac-1
  python util/motor_vacuum_test.py check logs/motor-vac-1 --case-limit 80 --margin 10
  python util/motor_vacuum_test.py plan --hours 0.1       # print what would be sent

`run` homes everything once, homes X a few times to measure the endstop's
repeatability, then repeats "layers" (moves for a share of each period, then
holding still, as a print does at a layer change) until --hours have passed,
homing X every --check-min minutes. It ends with moves over the whole travel
at the firmware's maximum feed and acceleration and a last homing, then
disables the driver. The log directory gets printer_host's CSV files (T, H,
P, F, E and the others), session.log, phases.csv (every line sent, with its
phase) and run.json (the settings). `check` then reads them and writes
summary.txt; `run` runs it at the end too.

Pass (doc/test-plan-motor-vacuum.md, section 6): every homing after the
baseline within --max-steps of the baseline's median, the case below
--case-limit less --margin (the measured maximum, or the fitted steady state
if the case was still warming), no F record and no error answer. The case
limit and margin come from the motor's datasheet: until they are given the
temperature verdict is "TBD". Needs pyserial for `run`.
"""
import argparse
import csv
import json
import math
import os
import random
import statistics
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from printer_host import Host  # noqa: E402

MAX_FEED = 6000      # mm/min: MAX_FEED_XY in sw/c/printer/config.h
PRINT_FEEDS = (1800, 2400, 3000, 3600, 4800, 6000)
MIN_X = 5.0          # mm: moves stay this far clear of the endstop
STEPS_MM = 80        # STEPS_MM_AB: 16 microsteps of a 200-step motor on a 40 mm pulley
FULL_STEP = 16       # microsteps in a full step


# ------------------------------------------------------------------ running ---

class Runner:
    """Sends the test's lines and keeps the log of phases. `sleep_idle`
    reads telemetry for a while, so the port's buffer never fills."""

    def __init__(self, host, logdir, clock=time.monotonic, out=sys.stdout):
        self.host = host
        self.clock = clock
        self.out = out
        f = open(os.path.join(logdir, 'phases.csv'), 'a', newline='', buffering=1)
        self.phase_file = f
        self.phases = csv.writer(f)
        if f.tell() == 0:
            self.phases.writerow(['host_time', 'phase', 'line', 'reply'])
        self.last_t = None
        record = host._record

        def keep_t(line):  # the latest T record, for the progress line
            if line.startswith('T,'):
                self.last_t = line.split(',')
            return record(line)
        host._record = keep_t

    def status(self):
        if not self.last_t or len(self.last_t) < 6:
            return 'no T record yet'
        return (f'case {self.last_t[2]} C, cold block {self.last_t[3]} C, '
                f'wall {self.last_t[4]} C, pressure code {self.last_t[6] if len(self.last_t) > 6 else "?"}')

    def close(self):
        self.phase_file.close()

    def send(self, phase, line):
        reply = self.host.send(line)
        self.phases.writerow([f'{time.time():.3f}', phase, line, reply])
        if reply is None:
            raise RuntimeError(f'no answer to "{line}": is the board running?')
        if not reply.startswith('ok'):
            raise RuntimeError(f'"{line}": {reply}')
        return reply

    def hold(self, phase, seconds):
        """Motor enabled and still for `seconds`, reading telemetry."""
        self.phases.writerow([f'{time.time():.3f}', phase, f'hold {seconds:.1f} s', ''])
        end = self.clock() + seconds
        while self.clock() < end:
            line = self.host.read_line()
            if line is None:
                raise RuntimeError('the chip went quiet while holding')
            if not self.host._record(line):
                print(f'chip: {line}', file=self.out)
            if self.host.faults:
                raise RuntimeError(f'fault: {",".join(self.host.faults[-1][1:])}')


def setup_lines(args):
    lines = ['M104 S0', 'M140 S0']
    if args.wall_c is not None:
        lines.append(f'M141 S{args.wall_c:g}')
    return lines + ['G28', 'G90']


def baseline_lines(args):
    mid = round(MIN_X + (args.travel - MIN_X) / 2, 1)
    out = []
    for _ in range(args.baseline + 1):  # the first is dropped: see check()
        out += [f'G1 X{mid:g} F3000', 'G28 X']
    return out


def layer_moves(rng, args):
    """An endless supply of print-like moves inside the travel."""
    x = MIN_X
    while True:
        to = round(rng.uniform(MIN_X, args.travel), 1)
        if abs(to - x) < 2:
            continue
        x = to
        yield f'G1 X{to:g} F{rng.choice(PRINT_FEEDS)}'


def torque_lines(args):
    out = []
    for i in range(args.max_moves):
        out.append(f'G1 X{args.travel:g} F{MAX_FEED}' if i % 2 == 0 else f'G1 X{MIN_X:g}')
    return out + ['G28 X']


def run(runner, args, clock=time.monotonic):
    rng = random.Random(args.seed)
    for line in setup_lines(args):
        runner.send('setup', line)
    for line in baseline_lines(args):
        runner.send('baseline', line)
    moves = layer_moves(rng, args)
    start = clock()
    next_check = start + args.check_min * 60
    end = start + args.hours * 3600
    layer = 0
    while clock() < end:
        t0 = clock()
        while clock() - t0 < args.layer_s * args.duty and clock() < end:
            runner.send('duty', next(moves))
        hold = min(args.layer_s * (1 - args.duty), max(0.0, end - clock()))
        if hold > 0:
            runner.hold('duty', hold)
        layer += 1
        if clock() >= next_check and clock() < end:
            runner.send('check', 'G28 X')
            next_check += args.check_min * 60
        print(f'{(clock() - start) / 60:6.1f} min, {layer} layers, {runner.status()}',
              file=runner.out)
    runner.send('check', 'G28 X')
    for line in torque_lines(args):
        runner.send('torque', line)
    runner.send('end', 'M84')


# ----------------------------------------------------------------- checking ---

def read_csv(path):
    if not os.path.exists(path):
        return []
    with open(path, encoding='utf-8', newline='') as f:
        return list(csv.DictReader(f))


def slope_per_h(ts, vs):
    """Least-squares slope of vs against ts (s), per hour."""
    n = len(ts)
    if n < 3:
        return float('nan')
    mt, mv = sum(ts) / n, sum(vs) / n
    den = sum((t - mt) ** 2 for t in ts)
    if den == 0:
        return float('nan')
    return sum((t - mt) * (v - mv) for t, v in zip(ts, vs)) / den * 3600


def fit_first_order(ts, vs):
    """T(t) = Tinf - A exp(-t / tau), tau searched on a log grid and Tinf, A
    by least squares for each. Returns (Tinf, tau_s), or None if the data do
    not show a warming curve."""
    if len(ts) < 10:
        return None
    t0 = ts[0]
    ts = [t - t0 for t in ts]
    span = ts[-1]
    if span <= 0:
        return None
    best = None
    tau = span / 50
    while tau < span * 20:
        xs = [math.exp(-t / tau) for t in ts]
        n = len(xs)
        mx, mv = sum(xs) / n, sum(vs) / n
        den = sum((x - mx) ** 2 for x in xs)
        if den > 0:
            b = sum((x - mx) * (v - mv) for x, v in zip(xs, vs)) / den
            a = mv - b * mx
            sse = sum((a + b * x - v) ** 2 for x, v in zip(xs, vs))
            if b < 0 and (best is None or sse < best[0]):
                best = (sse, a, tau)
        tau *= 1.05
    if best is None:
        return None
    return best[1], best[2]


def check(logdir, case_limit=None, margin=None, max_steps=FULL_STEP // 2,
          max_spread=FULL_STEP // 4, stable_rate=1.0, stable_min=60,
          pressure_range=None, out=sys.stdout):
    """Reads a run's logs, writes summary.txt and returns 0 (pass), 1 (fail)
    or 2 (incomplete: no verdict on temperature without the datasheet
    limit, or the run did not finish)."""
    lines = []

    def say(s=''):
        lines.append(s)
        print(s, file=out)

    fails, open_items = [], []
    settings = {}
    if os.path.exists(os.path.join(logdir, 'run.json')):
        with open(os.path.join(logdir, 'run.json'), encoding='utf-8') as f:
            settings = json.load(f)
    baseline_n = settings.get('baseline', 5)
    phases = read_csv(os.path.join(logdir, 'phases.csv'))
    finished = any(p['phase'] == 'end' and (p['reply'] or '').startswith('ok') for p in phases)
    duty = [float(p['host_time']) for p in phases if p['phase'] == 'duty']
    t_start = min(duty) if duty else None
    t_end = max(float(p['host_time']) for p in phases) if phases else None

    say(f'motor vacuum test: {logdir}')
    if settings:
        say('settings: ' + ', '.join(f'{k} {v}' for k, v in settings.items()))
    if t_start is not None and t_end is not None:
        say(f'duty cycle ran {(t_end - t_start) / 3600:.2f} h')
    if not finished:
        open_items.append('the run did not reach its end (M84)')

    # Steps: the H records of X, in order. The first is the full G28 (not
    # referenced), then baseline + 1 of which the first is dropped (the Y
    # and Z homings before it move motor A by a step or two on the rig).
    hx = [r for r in read_csv(os.path.join(logdir, 'H.csv')) if r['axis'] == 'X']
    ref = [r for r in hx if r['referenced'] == '1']
    say()
    say(f'homings of X: {len(hx)}, referenced {len(ref)}')
    base = [int(r['trigger_steps']) for r in ref[1:1 + baseline_n]]
    later = ref[1 + baseline_n:]
    if len(base) < baseline_n:
        open_items.append(f'only {len(base)} baseline homings')
    if base:
        med = statistics.median(base)
        spread = max(base) - min(base)
        say(f'baseline (repeatability): {base}, median {med:g}, spread {spread} microsteps '
            f'({spread * 1000 / STEPS_MM:.0f} um)')
        if spread > max_spread:
            fails.append(f'endstop not repeatable enough to see one full step: spread {spread} > '
                         f'{max_spread} microsteps')
        for i, r in enumerate(later):
            d = int(r['trigger_steps']) - med
            tag = 'torque' if i == len(later) - 1 and finished else f'check {i + 1}'
            ok = abs(d) <= max_steps
            say(f'  {tag:8s} at {r["ms"]} ms: {d:+g} microsteps ({d * 1000 / STEPS_MM:+.0f} um)'
                f'{"" if ok else "  <-- steps lost or gained"}')
            if not ok:
                fails.append(f'{tag}: {d:+g} microsteps from the baseline (limit {max_steps})')
        if not later:
            open_items.append('no homing after the baseline')

    # Temperatures, over the duty cycle and the torque check.
    t = read_csv(os.path.join(logdir, 'T.csv'))
    rows = [r for r in t if t_start is None or float(r['host_time']) >= t_start]
    say()
    if rows:
        ts = [float(r['host_time']) for r in rows]
        case = [float(r['hotend_c']) for r in rows]
        sink = [float(r['bed_c']) for r in rows]
        wall = [float(r['chamber_c']) for r in rows]
        codes = [int(float(r['pressure_code'])) for r in rows]
        tail = [i for i, x in enumerate(ts) if x >= ts[-1] - stable_min * 60]
        rate = slope_per_h([ts[i] for i in tail], [case[i] for i in tail])
        stable = not math.isnan(rate) and abs(rate) <= stable_rate
        say(f'case: max {max(case):.1f} C, last {stable_min} min mean '
            f'{statistics.mean(case[i] for i in tail):.1f} C, rate {rate:+.2f} C/h '
            f'({"steady" if stable else "still changing"}, limit {stable_rate:g} C/h)')
        say(f'cold block: {min(sink):.1f} to {max(sink):.1f} C; case above it at the end '
            f'{statistics.mean(case[i] - sink[i] for i in tail):.1f} C')
        say(f'chamber wall: mean {statistics.mean(wall):.1f} C, {min(wall):.1f} to {max(wall):.1f} C')
        say(f'pressure code: {min(codes)} to {max(codes)} (convert with the gauge curve, checklist C4)')
        fit = fit_first_order(ts, case)
        worst = max(case)
        if fit:
            say(f'first-order fit: steady state {fit[0]:.1f} C, time constant {fit[1] / 60:.0f} min')
            if not stable:
                worst = max(worst, fit[0])
                say(f'  not steady: the fitted steady state is used, {worst:.1f} C')
        elif not stable:
            open_items.append('case still changing and no warming curve to fit')
        if case_limit is None or margin is None:
            open_items.append(f'case limit and margin from the datasheet (TBD); worst case {worst:.1f} C')
        elif worst > case_limit - margin:
            fails.append(f'case {worst:.1f} C above {case_limit:g} - {margin:g} C')
        else:
            say(f'case {worst:.1f} C within {case_limit:g} - {margin:g} = {case_limit - margin:g} C')
        if pressure_range:
            lo, hi = pressure_range
            if min(codes) < lo or max(codes) > hi:
                fails.append(f'pressure code outside {lo}-{hi} during the run')
    else:
        open_items.append('no T records')

    faults = read_csv(os.path.join(logdir, 'F.csv'))
    errors = [p for p in phases if p['reply'] and not p['reply'].startswith('ok')]
    say()
    say(f'F records: {len(faults)}; error answers: {len(errors)}')
    for f_ in faults:
        fails.append(f'fault {f_.get("name", "")} {f_.get("detail", "")}')
    for e in errors:
        fails.append(f'"{e["line"]}": {e["reply"]}')

    say()
    for f_ in fails:
        say(f'FAIL {f_}')
    for o in open_items:
        say(f'OPEN {o}')
    code = 1 if fails else 2 if open_items else 0
    say(f'motor vacuum test: {["PASS", "FAILED", "INCOMPLETE"][code]}')
    with open(os.path.join(logdir, 'summary.txt'), 'w', encoding='utf-8', newline='') as f:
        f.write('\n'.join(lines) + '\n')
    return code


# ---------------------------------------------------------------- front end ---

def add_run_args(ap):
    ap.add_argument('--hours', type=float, default=4.0, help='duty cycle length (default 4)')
    ap.add_argument('--travel', type=float, default=100.0,
                    help='X travel of the rig in mm, at most 120 (default 100)')
    ap.add_argument('--layer-s', type=float, default=60.0, help='seconds per layer (default 60)')
    ap.add_argument('--duty', type=float, default=0.8,
                    help='share of each layer spent moving (default 0.8)')
    ap.add_argument('--check-min', type=float, default=60.0,
                    help='minutes between homings of X during the duty cycle (default 60)')
    ap.add_argument('--baseline', type=int, default=5, help='homings for repeatability (default 5)')
    ap.add_argument('--max-moves', type=int, default=50,
                    help='moves at maximum feed and acceleration at the end (default 50)')
    ap.add_argument('--wall-c', type=float, default=None,
                    help='send M141 with this chamber set point (leave out if the chamber '
                         'is heated by its own controller)')
    ap.add_argument('--seed', type=int, default=1)


def add_check_args(ap):
    ap.add_argument('--case-limit', type=float, default=None,
                    help="the motor's rated case temperature, C (datasheet)")
    ap.add_argument('--margin', type=float, default=None, help='margin below it, C (test plan)')
    ap.add_argument('--max-steps', type=int, default=FULL_STEP // 2,
                    help='microsteps allowed from the baseline (default 8, half a full step)')
    ap.add_argument('--max-spread', type=int, default=FULL_STEP // 4,
                    help='largest baseline spread, microsteps (default 4)')
    ap.add_argument('--stable-rate', type=float, default=1.0,
                    help='case rate counted as steady, C/h (default 1)')
    ap.add_argument('--pressure-range', type=int, nargs=2, metavar=('LO', 'HI'), default=None,
                    help='raw gauge codes the run must stay within')


def check_kwargs(args):
    return dict(case_limit=args.case_limit, margin=args.margin, max_steps=args.max_steps,
                max_spread=args.max_spread, stable_rate=args.stable_rate,
                pressure_range=args.pressure_range)


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sub = ap.add_subparsers(dest='cmd', required=True)
    r = sub.add_parser('run', help='run the test on the board')
    r.add_argument('port', help='serial port, e.g. COM5')
    r.add_argument('--log', default=None, help='log directory (default logs/motor-vac-<time>)')
    r.add_argument('--baud', type=int, default=115200)
    r.add_argument('--no-wait', action='store_true', help="don't wait for the firmware's start line")
    add_run_args(r)
    add_check_args(r)
    c = sub.add_parser('check', help='evaluate a run from its logs')
    c.add_argument('logdir')
    add_check_args(c)
    p = sub.add_parser('plan', help='print the lines a run would send, with holds')
    add_run_args(p)
    args = ap.parse_args(argv)

    if args.cmd == 'check':
        return check(args.logdir, **check_kwargs(args))

    if args.travel > 120 or args.travel <= MIN_X + 10:
        ap.error('--travel must be between 15 and 120 mm')
    if args.cmd == 'plan':
        return plan(args)

    import serial  # pyserial
    logdir = args.log or os.path.join('logs', f'motor-vac-{time.strftime("%Y%m%d-%H%M%S")}')
    os.makedirs(logdir, exist_ok=True)
    with open(os.path.join(logdir, 'run.json'), 'w', encoding='utf-8') as f:
        json.dump({k: getattr(args, k) for k in ('hours', 'travel', 'layer_s', 'duty', 'check_min',
                                                   'baseline', 'max_moves', 'wall_c', 'seed')},
                  f, indent=1)
    port = serial.Serial(args.port, args.baud, timeout=0.2)
    host = Host(port, logdir, silence=10.0)
    runner = Runner(host, logdir)
    print(f'logging to {logdir}')
    try:
        if not args.no_wait:
            print('waiting for the firmware (press reset on the board)')
            if not host.wait_start(60):
                print('no start line in 60 s')
                return 2
        run(runner, args)
    except KeyboardInterrupt:
        host.stop()
    except RuntimeError as e:
        print(f'stopped: {e}')
        if 'halted' not in str(e):
            host.stop()
    finally:
        runner.close()
        host.close()
        port.close()
    return check(logdir, **check_kwargs(args))


def plan(args):
    """Prints the sequence with a simulated clock: each move is taken to last
    its distance at its feed, ignoring acceleration."""
    class Clock:
        t = 0.0

    clk = Clock()
    x = [MIN_X]

    class Printer:
        def send(self, phase, line):
            if line.startswith('G1'):
                parts = dict((w[0], float(w[1:])) for w in line.split()[1:])
                if 'F' in parts:
                    Printer.feed = parts['F']
                to = parts.get('X', x[0])
                clk.t += abs(to - x[0]) / (Printer.feed / 60)
                x[0] = to
            elif line.startswith('G28'):
                clk.t += 5
                x[0] = 0.0
            print(f'{clk.t / 60:8.2f} min  {phase:8s} {line}')

        def hold(self, phase, seconds):
            clk.t += seconds
            print(f'{clk.t / 60:8.2f} min  {phase:8s} hold {seconds:.1f} s')

        def status(self):
            return 'planned'

    Printer.feed = 3000.0
    Printer.out = sys.stdout
    run(Printer(), args, clock=lambda: clk.t)
    return 0


if __name__ == '__main__':
    sys.exit(main())
