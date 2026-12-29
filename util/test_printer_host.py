#!/usr/bin/env python3
"""Tests util/printer_host.py against a stand-in for the firmware.

  python3 util/test_printer_host.py
"""
import io
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from printer_host import Host, job_lines  # noqa: E402


class FakeChip:
    """Answers like the firmware: telemetry first, then ok or error. `script`
    maps a line to the lines sent back; anything else gets `ok`. A paused
    chip answers `error: paused` until M24."""

    def __init__(self, script=None, pause_after=None, quiet_after=None):
        self.script = script or {}
        self.pause_after = pause_after
        self.quiet_after = quiet_after
        self.paused = False
        self.sent = []
        self.out = [b'start\n']

    def write(self, data):
        line = data.decode().strip()
        self.sent.append(line)
        if self.quiet_after is not None and len(self.sent) > self.quiet_after:
            return
        if line == 'M24':
            self.paused = False
            self.out.append(b'ok\n')
            return
        if line == 'M112':
            self.out.append(b'ok\n')
            return
        if self.paused:
            self.out.append(b'error: paused\n')
            return
        self.out += [b'T,1000,200.0,60.0,35.0,40,2048\n']
        self.out += [s.encode() + b'\n' for s in self.script.get(line, ['ok'])]
        if line == self.pause_after:
            self.paused = True

    def readline(self):
        return self.out.pop(0) if self.out else b''


class Clock:
    def __init__(self):
        self.t = 0.0

    def __call__(self):
        self.t += 0.5
        return self.t


class HostTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.out = io.StringIO()

    def host(self, chip, silence=3.0):
        h = Host(chip, self.dir, silence=silence, out=self.out, clock=Clock())
        self.addCleanup(h.close)
        return h

    def test_job_lines(self):
        text = 'G28 ; home\n\n; a comment\n;LAYER:0\nG1 X1 E1 ;bead\n;END\n'
        self.assertEqual(list(job_lines(text)), ['G28', ';LAYER:0', 'G1 X1 E1', ';END'])

    def test_whole_job_and_logs(self):
        layer = ['L,5000,0,-,-,good,continue,101,0,100', 'ok']
        chip = FakeChip({';LAYER:1': layer, 'M105': ['ok T:200.0/200 B:60.0/60 C:35.0/35']})
        h = self.host(chip)
        self.assertTrue(h.wait_start(5))
        self.assertEqual(h.run(['G28', ';LAYER:1', 'M105']), 0)
        for f in h.files.values():
            f.flush()
        self.assertEqual(chip.sent, ['G28', ';LAYER:1', 'M105'])
        self.assertEqual(len(h.layers), 1)
        with open(os.path.join(self.dir, 'T.csv')) as f:
            self.assertEqual(len(f.read().splitlines()), 4)  # header and three records
        with open(os.path.join(self.dir, 'L.csv')) as f:
            self.assertIn('good,continue,101,0,100', f.read())
        self.assertIn('ok T:200.0/200', self.out.getvalue())

    def test_pause_resume_resends_the_line(self):
        chip = FakeChip(pause_after=';LAYER:2')
        h = self.host(chip)
        self.assertEqual(h.run([';LAYER:2', 'G1 X5'], on_pause='resume'), 0)
        self.assertEqual(chip.sent, [';LAYER:2', 'G1 X5', 'M24', 'G1 X5'])

    def test_pause_stop(self):
        chip = FakeChip(pause_after=';LAYER:2')
        h = self.host(chip)
        self.assertEqual(h.run([';LAYER:2', 'G1 X5', 'G1 X6'], ask=lambda _: 's'), 1)
        self.assertEqual(chip.sent, [';LAYER:2', 'G1 X5', 'M112'])

    def test_error_stops_and_sends_m112(self):
        chip = FakeChip({'G1 X999': ['error: outside build volume']})
        h = self.host(chip)
        self.assertEqual(h.run(['G28', 'G1 X999', 'G1 X1']), 1)
        self.assertEqual(chip.sent, ['G28', 'G1 X999', 'M112'])

    def test_keep_going(self):
        chip = FakeChip({'G1 X999': ['error: outside build volume']})
        h = self.host(chip)
        self.assertEqual(h.run(['G1 X999', 'G1 X1'], keep_going=True), 0)

    def test_halted_is_not_kept_going(self):
        chip = FakeChip({'M109 S200': ['F,900,5,heat_stalled,0', 'error: halted']})
        h = self.host(chip)
        self.assertEqual(h.run(['M109 S200', 'G1 X1'], keep_going=True), 1)
        self.assertEqual(chip.sent, ['M109 S200'])
        self.assertEqual(h.faults[0][2], 'heat_stalled')

    def test_silence(self):
        chip = FakeChip(quiet_after=1)
        h = self.host(chip)
        self.assertEqual(h.run(['G28', 'G1 X1']), 2)


if __name__ == '__main__':
    unittest.main()
