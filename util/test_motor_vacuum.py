#!/usr/bin/env python3
"""Tests util/motor_vacuum_test.py against a stand-in for the firmware on the
one-motor rig, with a simulated clock.

  python3 util/test_motor_vacuum.py
"""
import io
import math
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import motor_vacuum_test as mvt  # noqa: E402
from printer_host import Host  # noqa: E402


class Clock:
    def __init__(self):
        self.t = 1.0e6

    def __call__(self):
        return self.t


class RigChip:
    """Answers like the printer firmware on the rig: moves take their time,
    a T record comes every second, and each homing of X reports the next
    value of `x_steps` in its H record. The case warms on a first-order
    curve towards `case_inf`."""

    def __init__(self, clock, x_steps, case_inf=45.0, tau=1800.0, fault_at=None):
        self.clock = clock
        self.t0 = clock.t
        self.x_steps = list(x_steps)
        self.case_inf, self.tau = case_inf, tau
        self.fault_at = fault_at
        self.out = [b'start\n']
        self.next_t = clock.t + 1
        self.x = 0.0
        self.feed = 3000.0
        self.homed = set()
        self.sent = 0

    def _ms(self):
        return int((self.clock.t - self.t0) * 1000)

    def _tick(self, dt):
        end = self.clock.t + dt
        while self.next_t <= end:
            el = self.next_t - self.t0
            case = 20 + (self.case_inf - 20) * (1 - math.exp(-el / self.tau))
            self.out.append(f'T,{int(el * 1000)},{case:.1f},18.5,60.1,41,812\n'.encode())
            self.next_t += 1
        self.clock.t = end

    def _h(self, axis, steps):
        ref = 1 if axis in self.homed else 0
        self.homed.add(axis)
        self.out.append(f'H,{self._ms()},{axis},{steps},{round(steps * 1000 / 80)},{ref}\n'.encode())

    def write(self, data):
        line = data.decode().strip()
        self.sent += 1
        if self.fault_at is not None and self.sent == self.fault_at:
            self.out.append(f'F,{self._ms()},5,endstop,0\n'.encode())
            self.out.append(b'error: halted\n')
            return
        if line.startswith('G1'):
            words = dict((w[0], float(w[1:])) for w in line.split()[1:])
            self.feed = words.get('F', self.feed)
            to = words.get('X', self.x)
            self._tick(abs(to - self.x) / (self.feed / 60))
            self.x = to
        elif line == 'G28':
            self._tick(5)
            self._h('Z', 0)
            self._h('X', 0)
            self._h('Y', 0)
            self.x = 0.0
        elif line == 'G28 X':
            self._tick(3)
            self._h('X', self.x_steps.pop(0) if self.x_steps else 0)
            self.x = 0.0
        self.out.append(b'ok\n')

    def readline(self):
        if self.out:
            return self.out.pop(0)
        self._tick(0.2)
        return b''


def args_for(**kw):
    ap = mvt.argparse.ArgumentParser()
    mvt.add_run_args(ap)
    mvt.add_check_args(ap)
    a = ap.parse_args([])
    for k, v in kw.items():
        setattr(a, k, v)
    return a


def run_rig(tmp, chip, clock, **kw):
    args = args_for(**kw)
    with mock.patch('time.time', clock):
        host = Host(chip, tmp, silence=10.0, out=io.StringIO(), clock=clock)
        runner = mvt.Runner(host, tmp, clock=clock, out=io.StringIO())
        with open(os.path.join(tmp, 'run.json'), 'w') as f:
            mvt.json.dump({'baseline': args.baseline}, f)
        assert host.wait_start(5)
        err = None
        try:
            mvt.run(runner, args, clock=clock)
        except RuntimeError as e:
            err = str(e)
        runner.close()
        host.close()
    return err


SHORT = dict(hours=0.5, layer_s=60, check_min=10, baseline=5, max_moves=6)


class MotorVacuumTest(unittest.TestCase):
    def test_clean_run_passes(self):
        clock = Clock()
        # 1 (dropped) + 5 baseline, then two checks, the last check and the torque check.
        chip = RigChip(clock, [1, 0, 1, 1, 0, 2, 1, -1, 0, 2, 1], case_inf=45.0, tau=600)
        with tempfile.TemporaryDirectory() as tmp:
            self.assertIsNone(run_rig(tmp, chip, clock, **SHORT))
            out = io.StringIO()
            code = mvt.check(tmp, case_limit=80, margin=10, out=out)
            text = out.getvalue()
            self.assertEqual(code, 0, text)
            self.assertIn('spread 2 microsteps', text)
            self.assertIn('torque', text)
            self.assertTrue(os.path.exists(os.path.join(tmp, 'summary.txt')))

    def test_lost_steps_fail(self):
        clock = Clock()
        chip = RigChip(clock, [1, 0, 1, 1, 0, 1, 1, 17, 0, 1, 0], tau=600)
        with tempfile.TemporaryDirectory() as tmp:
            self.assertIsNone(run_rig(tmp, chip, clock, **SHORT))
            out = io.StringIO()
            self.assertEqual(mvt.check(tmp, case_limit=80, margin=10, out=out), 1)
            self.assertIn('+16 microsteps', out.getvalue())

    def test_unrepeatable_endstop_fails(self):
        clock = Clock()
        chip = RigChip(clock, [0, 0, 6, -3, 2, 0], tau=600)
        with tempfile.TemporaryDirectory() as tmp:
            run_rig(tmp, chip, clock, **SHORT)
            out = io.StringIO()
            self.assertEqual(mvt.check(tmp, case_limit=80, margin=10, out=out), 1)
            self.assertIn('not repeatable', out.getvalue())

    def test_hot_case_fails_and_no_limit_is_open(self):
        clock = Clock()
        chip = RigChip(clock, [], case_inf=95.0, tau=600)
        with tempfile.TemporaryDirectory() as tmp:
            run_rig(tmp, chip, clock, **SHORT)
            out = io.StringIO()
            self.assertEqual(mvt.check(tmp, case_limit=80, margin=10, out=io.StringIO()), 1)
            self.assertEqual(mvt.check(tmp, out=out), 2)
            self.assertIn('TBD', out.getvalue())

    def test_still_warming_uses_fitted_steady_state(self):
        clock = Clock()
        # Time constant far longer than the run: the case reads about 40 C
        # at the end but would settle near 85 C.
        chip = RigChip(clock, [], case_inf=85.0, tau=3600 * 1.5)
        with tempfile.TemporaryDirectory() as tmp:
            run_rig(tmp, chip, clock, **SHORT)
            out = io.StringIO()
            self.assertEqual(mvt.check(tmp, case_limit=80, margin=10, out=out), 1)
            text = out.getvalue()
            self.assertIn('still changing', text)
            fit = [ln for ln in text.splitlines() if ln.startswith('first-order fit')][0]
            self.assertAlmostEqual(float(fit.split()[4]), 85.0, delta=3.0)

    def test_fault_stops_the_run(self):
        clock = Clock()
        chip = RigChip(clock, [], tau=600, fault_at=30)
        with tempfile.TemporaryDirectory() as tmp:
            err = run_rig(tmp, chip, clock, **SHORT)
            self.assertIn('halted', err)
            out = io.StringIO()
            self.assertEqual(mvt.check(tmp, case_limit=80, margin=10, out=out), 1)
            self.assertIn('fault', out.getvalue())

    def test_plan_lists_every_phase(self):
        out = io.StringIO()
        with mock.patch('sys.stdout', out):
            mvt.main(['plan', '--hours', '0.1', '--check-min', '2', '--max-moves', '4'])
        text = out.getvalue()
        for phase in ('setup', 'baseline', 'duty', 'check', 'torque', 'end'):
            self.assertIn(phase, text)
        self.assertEqual(text.count('baseline G28 X'), 6)


if __name__ == '__main__':
    unittest.main()
