#!/usr/bin/env python3
"""Software-level fault injection on the inspection networks (RQ2).

Flips one bit per run in the bit-exact integer reference (util/inspect_ref.py)
and runs a full window, 20 patches and the global network, on the test frame:

  weight       a bit of a weight, bias, multiplier or shift of one layer, for
               the whole run (a memory upset in the instruction RAM, between
               two scrubs)
  activation   a bit of one int8 activation that a layer has just written
               (an upset in the data RAM)
  accumulator  a bit of one int32 accumulator before requantization (a
               register or datapath upset)

Each run is scored against the fault-free run:

  masked     every logit the same
  benign     logits changed, the verdict the same
  sdc        the verdict changed and no hook fired
  detected   a hook fired (weight CRC, range check or checksum); the
             firmware would rerun or reload

with the hooks off and on (the same faults). Separately, "flip" records
whether the fault changed the top class of the network it hit (a patch, or
the global network), with the hooks off: the network-level error rate,
before the verdict's vote over patches. This is the RTL campaign's
question asked where it is cheap: it gives the network's own masking and the
hooks' coverage, for memory faults the C1-C4 ECC would correct. A small RTL
campaign (sw/c/tests/fi_inspect) checks it on the core.

With --model the faults go into a trained model (.npz from
util/inspect_train.py) instead of the random one, and --frame runs it on a
layer image instead of the synthetic test frame.

Usage: python util/inspect_fi.py [--runs N] [--seed S] [--jobs J] [--out CSV]
                                 [--model M.npz] [--frame IMAGE]
"""
import argparse
import csv
import multiprocessing as mp
import os
import random
import sys
from collections import Counter

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inspect_ref as R  # noqa: E402

KINDS = ['weight', 'activation', 'accumulator']
OUTCOMES = ['masked', 'benign', 'sdc', 'detected']
FLAGS = R.F_CRC | R.F_RANGE | R.F_CSUM

M = {}  # per worker: model, frame, golden, layer bytes


def flip(v, bit, width):
    """Flips one bit of a two's-complement integer of the given width."""
    u = (int(v) & ((1 << width) - 1)) ^ (1 << bit)
    return u - (1 << width) if u >> (width - 1) else u


def init(seed, model_path=None, frame_path=None):
    model = R.load_model(model_path) if model_path else R.make_model(seed)
    if frame_path:
        from inspect_train import load_frame
        win = load_frame(frame_path)
    else:
        win = R.test_frame()
    M['model'], M['win'] = model, win
    M['golden'] = R.inspect(model, win)
    M['crc'] = {n: [R.crc32(R.layer_bytes(L)) for L in model[n]['layers']] for n in ('patch', 'global')}


def run_net_fault(net, x, flags, fault=None):
    """inspect_ref.run_net with an optional transient fault:
    ('activation', layer, index, bit) or ('accumulator', layer, index, bit).
    Returns (logits, range and checksum errors)."""
    errs = 0
    for k, L in enumerate(net['layers']):
        acc = R.layer_acc(L, x)
        if fault and fault[0] == 'accumulator' and fault[1] == k:
            flat = acc.reshape(-1)
            i = fault[2] % flat.size
            flat[i] = flip(flat[i], fault[3], 32)
        if flags & R.F_RANGE:
            errs += int(np.count_nonzero((acc < L['lo']) | (acc > L['hi'])))
        if flags & R.F_CSUM and L['type'] == 'pw':
            exp = x @ L['colsum'] + int(L['b'].sum())
            errs += int(np.count_nonzero(acc.sum(axis=2) != exp))
        x = R.requant(acc, L['m'], L['sh'], L['amax'])
        if fault and fault[0] == 'activation' and fault[1] == k:
            flat = x.reshape(-1)
            i = fault[2] % flat.size
            flat[i] = flip(flat[i], fault[3] % 8, 8)
    hw = x.shape[0] * x.shape[1]
    gap = (x.sum(axis=(0, 1)) + hw // 2) // hw
    return (net['fc_b'] + net['fc_w'] @ gap).astype(np.int64), errs


def verdict(model, patch_logits, global_logits):
    votes = [0] * R.PATCH_CLASSES
    for lg in patch_logits:
        top, mg = R.top2(lg)
        if top != 0 and mg >= model['thr_patch'][top]:
            votes[top] += 1
    gtop, gmg = R.top2(global_logits)
    if gtop == 2 and gmg >= model['thr_global'][2]:
        return R.SHIFT
    if gtop == 1 and gmg >= model['thr_global'][1]:
        return R.WARPING
    for c, v in ((3, R.UNDER), (2, R.OVER), (1, R.STRINGING)):
        if votes[c] >= 2:
            return v
    return R.GOOD


def corrupt(model, net_name, layer, field, index, bit):
    """A copy of the model with one bit of one stored parameter flipped."""
    m = {**model, net_name: {**model[net_name], 'layers': list(model[net_name]['layers'])}}
    L = dict(m[net_name]['layers'][layer])
    arr = L[field].copy()
    flat = arr.reshape(-1)
    i = index % flat.size
    if field == 'sh':  # uint8
        flat[i] = (int(flat[i]) ^ (1 << (bit % 8))) & 0xFF
    else:
        width = 8 if field == 'w' else 32
        flat[i] = flip(flat[i], bit % width, width)
    L[field] = arr
    if field == 'w' and L['type'] == 'pw':
        L['colsum'] = model[net_name]['layers'][layer]['colsum']  # stored, not recomputed
    m[net_name]['layers'][layer] = L
    return m


def one(plan):
    """Runs one fault with the hooks off and on; returns both outcomes."""
    kind, net_name, layer, field, index, bit, patch = plan
    model, win, golden = M['model'], M['win'], M['golden']
    mean = golden['mean']
    m = corrupt(model, net_name, layer, field, index, bit) if kind == 'weight' else model
    fault = None if kind == 'weight' else (kind, layer, index, bit)
    # A weight fault in the patch net reaches every patch; a transient fault
    # only the patch it hits. The other outputs are the fault-free ones.
    if net_name == 'patch':
        patches = range(R.NPATCH) if kind == 'weight' else [patch]
    else:
        patches = []
    out = []
    flipped = 0
    for flags in (0, FLAGS):
        hooks = 0
        if flags & R.F_CRC and kind == 'weight':
            # Checked once per network per run, against the stored CRCs.
            hooks += sum(R.crc32(R.layer_bytes(L)) != c
                         for L, c in zip(m[net_name]['layers'], M['crc'][net_name]))
        pl = list(golden['patch'])
        for i in patches:
            pl[i], h = run_net_fault(m['patch'], R.patch_input(win, i, mean, model['gain']), flags, fault)
            hooks += h
        gl = golden['global']
        if net_name == 'global':
            gl, h = run_net_fault(m['global'], R.global_input(win, mean, model['gain']), flags, fault)
            hooks += h
        same = all(np.array_equal(a, b) for a, b in zip(pl, golden['patch'])) and \
            np.array_equal(gl, golden['global'])
        if not flags:
            flipped = int(any(R.top2(pl[i])[0] != R.top2(golden['patch'][i])[0] for i in patches) or
                          (net_name == 'global' and R.top2(gl)[0] != R.top2(golden['global'])[0]))
        if flags and hooks:
            out.append('detected')
        elif same:
            out.append('masked')
        elif verdict(model, pl, gl) == golden['verdict']:
            out.append('benign')
        else:
            out.append('sdc')
    return out + [flipped]


def make_plan(model, runs, seed):
    rng = random.Random(seed)
    plan = []
    nets = [('patch', model['patch']), ('global', model['global'])]
    # Faults are spread over memory as it is laid out: weights by bytes,
    # activations and accumulators by element count, each net by its share.
    for kind in KINDS:
        for _ in range(runs):
            if kind == 'weight':
                sizes = [(n, k, f, L[f].size * (1 if f in ('w', 'sh') else 4))
                         for n, net in nets for k, L in enumerate(net['layers']) for f in ('w', 'b', 'm', 'sh')]
                total = sum(s for *_, s in sizes)
                r = rng.randrange(total)
                for n, k, f, s in sizes:
                    if r < s:
                        break
                    r -= s
                width = 8 if f in ('w', 'sh') else 32
                plan.append((kind, n, k, f, rng.randrange(1 << 30), rng.randrange(width), 0))
            else:
                n = 'patch' if rng.random() < 20 / 21 else 'global'
                k = rng.randrange(len(model[n]['layers']))
                plan.append((kind, n, k, None, rng.randrange(1 << 30), rng.randrange(32),
                             rng.randrange(R.NPATCH)))
    return plan


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--runs', type=int, default=300, help='faults per kind')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--model-seed', type=int, default=1, help='as inspect_ref.py gen --seed')
    ap.add_argument('--model', help='trained model (.npz) instead of the random one')
    ap.add_argument('--frame', help='layer image to inspect instead of the synthetic test frame')
    ap.add_argument('--jobs', type=int, default=max(1, (os.cpu_count() or 2) - 1))
    ap.add_argument('--out', default=os.path.join(R.REPO, 'results/fault_injection/fi_inspect_sw.csv'))
    a = ap.parse_args()
    init(a.model_seed, a.model, a.frame)
    print(f'golden verdict {M["golden"]["verdict"]}, margin {M["golden"]["margin"]}')
    plan = make_plan(M['model'], a.runs, a.seed)
    with mp.Pool(a.jobs, initializer=init, initargs=(a.model_seed, a.model, a.frame)) as pool:
        res = pool.map(one, plan, chunksize=8)
    with open(a.out, 'w', newline='') as f:
        w = csv.writer(f)
        w.writerow(['kind', 'net', 'layer', 'field', 'index', 'bit', 'patch', 'hooks_off', 'hooks_on',
                    'flip'])
        for p, r in zip(plan, res):
            w.writerow([*p, *r])
    print(f'{"kind":12}{"hooks":>6}' + ''.join(f'{o:>10}' for o in OUTCOMES) + f'{"flip":>8}')
    for kind in KINDS:
        for h, label in ((0, 'off'), (1, 'on')):
            c = Counter(r[h] for p, r in zip(plan, res) if p[0] == kind)
            fl = sum(r[2] for p, r in zip(plan, res) if p[0] == kind) if h == 0 else ''
            print(f'{kind:12}{label:>6}' + ''.join(f'{c[o]:>10}' for o in OUTCOMES) + f'{fl:>8}')


if __name__ == '__main__':
    main()
