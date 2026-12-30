#!/usr/bin/env python3
"""Tests of util/rq3_analyze.py on synthetic logs (no simulator needed)."""
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import rq3_analyze as rq  # noqa: E402


def e_record(ms, counts=None, resets=0, cause=0):
    c = [0] * 16
    for k, v in (counts or {}).items():
        c[k] = v
    return 'E,%d,%s,%d,%d' % (ms, ','.join(str(x) for x in c), resets, cause)


def t_records(hot, bed, n=10, start=0):
    return [f'T,{start + 1000 * i},{h:.1f},{b:.1f},35.0,41,0' for i, (h, b) in
            enumerate(zip(hot if isinstance(hot, list) else [hot] * n,
                          bed if isinstance(bed, list) else [bed] * n))]


def l_record(layer, check='good', cover=101, stray=0, raised=100):
    return f'L,{5000 + layer},{layer},-,-,{check},none,{cover},{stray},{raised}'


CLEAN = '\n'.join(t_records(200.0, 60.0) + [l_record(0), e_record(9000)]) + '\n'
COMPUTE = '\n'.join(t_records(200.0, 60.0) + ['FI: RESET 3', l_record(0),
                                              e_record(9000, {1: 1}, resets=1, cause=3)]) + '\n'
VOTED = '\n'.join(t_records(200.0, 60.0) + [l_record(0), e_record(9000, {15: 1})]) + '\n'
HEATER = '\n'.join(t_records([200.0, 199.5, 195.0, 180.0, 160.0], 60.0) +
                   ['F,4000,6,temp_drop,0', e_record(5000)]) + '\n'
SHIFT = '\n'.join(t_records(200.0, 60.0) + [l_record(0, 'shift', 60, 40, 16), 'F,6000,13,layer_defect,5',
                                            e_record(9000)]) + '\n'


class Features(unittest.TestCase):
    def test_clean_has_no_evidence(self):
        f = rq.features(CLEAN)
        self.assertFalse(rq.compute_evidence(f))
        self.assertFalse(rq.process_evidence(f))

    def test_alert_and_reset_are_compute_evidence(self):
        f = rq.features(COMPUTE)
        self.assertEqual(f['alerts'], 1)
        self.assertEqual(f['reset_fault'], 1)
        self.assertTrue(rq.compute_evidence(f))
        self.assertEqual(rq.rule_fdir(f), 'compute')

    def test_peripheral_vote_counts(self):
        f = rq.features(VOTED)
        self.assertEqual(f['votes'], 1)
        self.assertEqual(rq.rule_counters(f), 'compute')

    def test_temperature_drop_is_process_evidence(self):
        f = rq.features(HEATER)
        self.assertGreater(f['hot_resid'], 10)
        self.assertEqual(f['f_safety'], 1)
        self.assertEqual(rq.rule_fdir(f), 'process')

    def test_layer_shift(self):
        f = rq.features(SHIFT)
        self.assertEqual(f['l_bad'], 1)
        self.assertEqual(f['l_raised_min'], 16)
        self.assertEqual(f['f_print'], 1)
        self.assertEqual(rq.rule_process(f), 'process')


class Learned(unittest.TestCase):
    def test_separates_two_clusters(self):
        logs = [COMPUTE, VOTED] * 6 + [HEATER, SHIFT] * 6
        truth = ['compute'] * 12 + ['process'] * 12
        X = [rq.vec(rq.features(x)) for x in logs]
        pred = rq.cross_validate(X, truth, k=4)
        self.assertEqual(sum(p == t for p, t in zip(pred, truth)), len(truth))


class EndToEnd(unittest.TestCase):
    def test_reads_a_dataset_directory(self):
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, 'runs'))
            rows = [('a', 'clean', '', CLEAN, 'masked'), ('b', 'compute', 'rf 3 1', COMPUTE, 'alert'),
                    ('c', 'process', 'hotend_heater_open', HEATER, 'detected'),
                    ('d', 'compute', 'rf 4 2', CLEAN, 'masked')]
            with open(os.path.join(d, 'manifest.csv'), 'w') as f:
                f.write('id,label,injected,cycle,outcome,recovered\n')
                for rid, label, inj, log, out in rows:
                    f.write(f'{rid},{label},{inj},1000,{out},1\n')
                    with open(os.path.join(d, 'runs', f'{rid}.log'), 'w') as lf:
                        lf.write(log)
            runs = rq.load([d])
            self.assertEqual(len(runs), 4)
            scored = [r for r in runs if r['label'] != 'clean' and rq.anomalous(r, r['features'])]
            self.assertEqual(sorted(r['id'] for r in scored), ['b', 'c'])


if __name__ == '__main__':
    unittest.main()
