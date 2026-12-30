#!/usr/bin/env python3
"""RQ3: tell compute faults from process faults, from the firmware's own telemetry.

Reads the runs util/rq3_dataset.py wrote (manifest.csv and runs/*.log, one
or more directories) and, for each run, extracts two kinds of evidence:

  compute evidence  the error counters of the last E record (alerts, bus
                    errors, ECC corrections and uncorrectable errors, core and
                    peripheral vote mismatches), system watchdog resets and
                    their causes, traps
  process evidence  the firmware's F records (heater, sensor, motion and
                    layer faults), the classical layer check of the L records
                    (coverage, stray material, the share of the path that
                    rose), and residuals of the T records against the set
                    points (the hot end and bed once they have settled, and
                    how fast they move)

Only runs in which something happened are scored: a compute fault the
system masked leaves nothing to discriminate. On those runs it compares four
discriminators, each answering compute or process:

  counters only      compute if any compute evidence, else process
  process only       process if any process evidence, else compute
  FDIR order         the fixed order of the FDIR design: processor evidence
                     first, then process evidence; with neither, compute
                     (a silent fault is assumed to be in the computer)
  learned            logistic regression on all the features, scored by
                     k-fold cross-validation, so no run is scored by a model
                     that saw it

H3 predicts that the combined discriminators beat both single-evidence ones.
It prints a confusion matrix and the accuracy of each, and with --csv writes
the features of every run.

Usage:
  util/rq3_analyze.py results/rq3/C0 results/rq3/C2 [--csv features.csv]
"""
import argparse
import csv
import math
import os
import random
import re
import sys

# E record: ms, 16 counters, resets, cause (doc/chip-printer-spec.md, section 6).
E_ALERTS = (0, 1, 2)
E_BUS = 3
E_ECC = (7, 8, 13, 14)
E_VOTE = (9, 15)
E_RELOAD = 10

SAFETY = {'tc_open', 'tc_disagree', 'tc_spi', 'ntc_range', 'heat_stalled', 'temp_drop', 'over_temp',
          'interlock', 'heater_wdog', 'homing', 'endstop'}
PRINT = {'layer_defect', 'verdicts'}

# Set points of the campaign jobs (jobs/fi_job.gcode and fi_job4.gcode).
SET_HOT, SET_BED = 200.0, 60.0

FEATURES = ['alerts', 'bus_errors', 'ecc', 'votes', 'resets', 'traps', 'reset_fault', 'reset_wdog',
            'f_safety', 'f_print', 'l_bad', 'l_cover_min', 'l_stray_max', 'l_raised_min',
            'hot_resid', 'bed_resid', 'hot_slope', 'bed_slope']
COMPUTE_FEATURES = FEATURES[:8]
PROCESS_FEATURES = FEATURES[8:]


def num(s):
    try:
        return float(s)
    except ValueError:
        return None


def features(log):
    """The evidence in one run's log, as a dict of FEATURES."""
    f = dict.fromkeys(FEATURES, 0.0)
    f['l_cover_min'] = 100.0
    f['l_raised_min'] = 100.0
    e_last = None
    temps = []
    for line in log.splitlines():
        p = line.strip().split(',')
        tag = p[0]
        if tag == 'E' and len(p) >= 20:
            v = [num(x) for x in p[2:]]
            if None not in v:
                e_last = v
        elif tag == 'T' and len(p) >= 4:
            ms, hot, bed = num(p[1]), num(p[2]), num(p[3])
            if None not in (ms, hot, bed):
                temps.append((ms, hot, bed))
        elif tag == 'F' and len(p) >= 4:
            name = p[3].strip().lower()
            if name in SAFETY:
                f['f_safety'] += 1
            elif name in PRINT:
                f['f_print'] += 1
        elif tag == 'L' and len(p) >= 10:
            check = p[5].strip()
            cover, stray, raised = num(p[7]), num(p[8]), num(p[9])
            if check not in ('good', 'no_image'):
                f['l_bad'] += 1
            if cover is not None:
                f['l_cover_min'] = min(f['l_cover_min'], cover)
            if stray is not None:
                f['l_stray_max'] = max(f['l_stray_max'], stray)
            if raised is not None:
                f['l_raised_min'] = min(f['l_raised_min'], raised)
    if e_last is not None:
        c = e_last[:16]
        f['alerts'] = sum(c[i] for i in E_ALERTS)
        f['bus_errors'] = c[E_BUS]
        f['ecc'] = sum(c[i] for i in E_ECC)
        f['votes'] = sum(c[i] for i in E_VOTE)
        f['resets'] = e_last[16]
    causes = [int(m.group(1), 16) for m in re.finditer(r'FI: RESET ([0-9A-Fa-f]+)', log)]
    f['traps'] = len(re.findall(r'FI: TRAP', log))
    f['reset_fault'] = sum(1 for c in causes if c == 3)       # major alert
    f['reset_wdog'] = sum(1 for c in causes if c in (1, 2))   # timeout, bad kick
    f['resets'] = max(f['resets'], len(causes))
    # Temperature residuals once settled (within 2 C of the set point once),
    # and the largest change between two records, in C per record.
    for k, (col, sp) in enumerate((('hot', SET_HOT), ('bed', SET_BED))):
        settled = False
        prev = None
        for _, hot, bed in temps:
            t = hot if k == 0 else bed
            if abs(t - sp) <= 2.0:
                settled = True
            if settled:
                f[f'{col}_resid'] = max(f[f'{col}_resid'], abs(t - sp))
            if prev is not None:
                f[f'{col}_slope'] = max(f[f'{col}_slope'], abs(t - prev))
            prev = t
    return f


def compute_evidence(f):
    return any(f[k] > 0 for k in COMPUTE_FEATURES)


def process_evidence(f):
    return (f['f_safety'] > 0 or f['f_print'] > 0 or f['l_bad'] > 0 or f['hot_resid'] > 10.0
            or f['bed_resid'] > 5.0)


def anomalous(row, f):
    """Something happened that a discriminator could see or should explain."""
    return (compute_evidence(f) or process_evidence(f)
            or row['outcome'] not in ('masked', 'corrected', 'benign'))


def rule_counters(f):
    return 'compute' if compute_evidence(f) else 'process'


def rule_process(f):
    return 'process' if process_evidence(f) else 'compute'


def rule_fdir(f):
    if compute_evidence(f):
        return 'compute'
    if process_evidence(f):
        return 'process'
    return 'compute'


def vec(f):
    x = []
    for k in FEATURES:
        v = f[k]
        if k in ('l_cover_min', 'l_raised_min'):
            v = 100.0 - v                         # a deficit, so 0 is normal
        x.append(math.log1p(max(v, 0.0)))         # counts and residuals span decades
    return x


def fit_logistic(X, y, l2=0.1, iters=3000, lr=0.3):
    """Plain gradient descent on the L2-regularized logistic loss (no
    dependencies). Returns weights and the standardization."""
    n, d = len(X), len(X[0])
    mu = [sum(r[j] for r in X) / n for j in range(d)]
    sd = [math.sqrt(sum((r[j] - mu[j]) ** 2 for r in X) / n) or 1.0 for j in range(d)]
    Z = [[(r[j] - mu[j]) / sd[j] for j in range(d)] for r in X]
    w = [0.0] * (d + 1)
    for _ in range(iters):
        g = [0.0] * (d + 1)
        for z, t in zip(Z, y):
            s = w[d] + sum(wj * zj for wj, zj in zip(w, z))
            p = 1.0 / (1.0 + math.exp(-max(min(s, 30), -30)))
            e = p - t
            for j in range(d):
                g[j] += e * z[j]
            g[d] += e
        for j in range(d):
            w[j] -= lr * (g[j] / n + l2 * w[j])
        w[d] -= lr * g[d] / n
    return w, mu, sd


def predict_logistic(model, x):
    w, mu, sd = model
    d = len(x)
    s = w[d] + sum(w[j] * (x[j] - mu[j]) / sd[j] for j in range(d))
    return 'compute' if s > 0 else 'process'


def cross_validate(X, y_lab, k=5, seed=1):
    idx = list(range(len(X)))
    random.Random(seed).shuffle(idx)
    pred = [None] * len(X)
    for fold in range(k):
        test = idx[fold::k]
        train = [i for i in idx if i not in set(test)]
        ytr = [1 if y_lab[i] == 'compute' else 0 for i in train]
        if len(set(ytr)) < 2:
            for i in test:
                pred[i] = 'compute' if ytr and ytr[0] == 1 else 'process'
            continue
        model = fit_logistic([X[i] for i in train], ytr)
        for i in test:
            pred[i] = predict_logistic(model, X[i])
    return pred


def score(name, truth, pred, out=sys.stdout):
    cm = {(t, p): 0 for t in ('compute', 'process') for p in ('compute', 'process')}
    for t, p in zip(truth, pred):
        cm[(t, p)] += 1
    n = len(truth)
    acc = sum(cm[(c, c)] for c in ('compute', 'process')) / n if n else 0.0
    rec_c = cm[('compute', 'compute')] / max(1, cm[('compute', 'compute')] + cm[('compute', 'process')])
    rec_p = cm[('process', 'process')] / max(1, cm[('process', 'process')] + cm[('process', 'compute')])
    lo, hi = wilson(sum(cm[(c, c)] for c in ('compute', 'process')), n)
    print(f'{name:16} accuracy {acc:6.1%} (95 % CI {lo:.1%}-{hi:.1%})   '
          f'compute found {rec_c:6.1%}   process found {rec_p:6.1%}   '
          f'[cc {cm[("compute", "compute")]} cp {cm[("compute", "process")]} '
          f'pc {cm[("process", "compute")]} pp {cm[("process", "process")]}]', file=out)
    return acc


def wilson(k, n, z=1.96):
    if n == 0:
        return 0.0, 0.0
    p = k / n
    den = 1 + z * z / n
    c = (p + z * z / (2 * n)) / den
    h = z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)) / den
    return max(0.0, c - h), min(1.0, c + h)


def load(dirs):
    runs = []
    for d in dirs:
        with open(os.path.join(d, 'manifest.csv'), newline='') as fh:
            for row in csv.DictReader(fh):
                path = os.path.join(d, 'runs', f'{row["id"]}.log')
                with open(path, errors='replace') as lf:
                    row['features'] = features(lf.read())
                runs.append(row)
    return runs


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('dirs', nargs='+', help='directories written by util/rq3_dataset.py')
    ap.add_argument('--csv', help='write the features of every run here')
    ap.add_argument('--folds', type=int, default=5)
    args = ap.parse_args()

    runs = load(args.dirs)
    if args.csv:
        with open(args.csv, 'w', newline='') as fh:
            w = csv.writer(fh)
            w.writerow(['id', 'label', 'injected', 'outcome', 'anomalous'] + FEATURES)
            for r in runs:
                w.writerow([r['id'], r['label'], r['injected'], r['outcome'],
                            int(anomalous(r, r['features']))] + [r['features'][k] for k in FEATURES])

    clean = [r for r in runs if r['label'] == 'clean']
    false_alarm = [r for r in clean if compute_evidence(r['features']) or process_evidence(r['features'])]
    scored = [r for r in runs if r['label'] != 'clean' and anomalous(r, r['features'])]
    quiet = [r for r in runs if r['label'] != 'clean' and not anomalous(r, r['features'])]
    print(f'{len(runs)} runs: {len(clean)} clean ({len(false_alarm)} with evidence), '
          f'{len(scored)} faults with something to see, {len(quiet)} masked or unseen')
    by = {}
    for r in scored:
        by[r['label']] = by.get(r['label'], 0) + 1
    print('scored: ' + ', '.join(f'{k} {v}' for k, v in sorted(by.items())))
    if len(by) < 2:
        print('need both compute and process faults with evidence to compare discriminators')
        return

    truth = [r['label'] for r in scored]
    fs = [r['features'] for r in scored]
    score('counters only', truth, [rule_counters(f) for f in fs])
    score('process only', truth, [rule_process(f) for f in fs])
    score('FDIR order', truth, [rule_fdir(f) for f in fs])
    score('learned', truth, cross_validate([vec(f) for f in fs], truth, k=args.folds))

    # Compute faults that look like process faults: the cases RQ3 is about.
    mimic = [r for r in scored if r['label'] == 'compute' and not compute_evidence(r['features'])
             and process_evidence(r['features'])]
    if mimic:
        print(f'{len(mimic)} compute faults showed only process evidence:')
        for r in mimic[:10]:
            print(f'  {r["id"]}: {r["injected"]} -> {r["outcome"]}')


if __name__ == '__main__':
    main()
