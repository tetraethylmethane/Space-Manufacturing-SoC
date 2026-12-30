#!/usr/bin/env python3
"""Integer reference for the layer-inspection networks (doc/model-architecture.md).

Computes both networks in the same integers as the C kernels in
sw/c/inspect/inspect.c, so the two must agree bit for bit. It also writes the
C headers the firmware is built from:

  sw/c/inspect/inspect_model.h   weights, biases, requantization, bounds
  sw/c/inspect/inspect_golden.h  expected outputs for the test frame

Without --model the weights are random (seeded) and the requantization is
calibrated on synthetic frames so that activations span their range. The
arithmetic, memory use and run time are the same as for trained weights.
A trained model comes from util/inspect_train.py as an .npz file.

Usage:
  python3 util/inspect_ref.py gen   [--seed N | --model M.npz] [--outdir DIR]
  python3 util/inspect_ref.py check [--seeds N] [--model M.npz] [--cc gcc]
"""
import argparse
import os
import subprocess
import sys
import tempfile
import zlib

import numpy as np

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUTDIR = os.path.join(REPO, 'sw/c/inspect')

WIN_W, WIN_H = 320, 240          # capture window
PATCH = 64
PATCH_X = [0, 64, 128, 192, 256]  # 5 columns
PATCH_Y = [0, 64, 128, 176]       # 4 rows, the last at the bottom edge
NPATCH = len(PATCH_X) * len(PATCH_Y)
GLOBAL_W, GLOBAL_H = 80, 60       # window averaged over 4x4 blocks

# (type, cout, stride); cin follows from the previous layer.
PATCH_NET = [('conv', 8, 2),
             ('dw', 8, 1), ('pw', 16, 1),
             ('dw', 16, 2), ('pw', 32, 1),
             ('dw', 32, 2), ('pw', 64, 1),
             ('dw', 64, 2), ('pw', 64, 1)]
GLOBAL_NET = [('conv', 8, 2),
              ('dw', 8, 2), ('pw', 16, 1),
              ('dw', 16, 2), ('pw', 32, 1),
              ('dw', 32, 2), ('pw', 64, 1)]
PATCH_CLASSES = 4   # good, stringing, over-extrusion, under-extrusion
GLOBAL_CLASSES = 3  # good, warping, layer shift

# Final verdict classes (chip-printer-spec.md, L record).
GOOD, STRINGING, OVER, UNDER, WARPING, SHIFT = range(6)

# Hook flags, as in inspect.h.
F_CRC, F_RANGE, F_CSUM = 1, 2, 4


# ---------------------------------------------------------------- arithmetic

def rha_shift(v, n):
    """v / 2**n rounded half away from zero (v: int or int64 array)."""
    if n == 0:
        return v
    v = np.asarray(v, dtype=np.int64)
    a = (np.abs(v) + (1 << (n - 1))) >> n
    return np.where(v < 0, -a, a)


def requant(acc, m, sh, amax):
    """acc * m / 2**(31 + sh), rounded half away from zero, clamped to
    [0, amax] (ReLU6 at the layer's output scale). m, sh per output channel."""
    p = acc.astype(np.int64) * m.astype(np.int64)
    n = (31 + sh.astype(np.int64))
    a = (np.abs(p) + (np.int64(1) << (n - 1))) >> n
    r = np.where(p < 0, -a, a)
    return np.clip(r, 0, amax).astype(np.int64)


def same_pad(h, s):
    oh = (h + s - 1) // s
    total = max((oh - 1) * s + 3 - h, 0)
    return oh, total // 2, total - total // 2


def pad2(x, h, w, s):
    oh, pt, pb = same_pad(h, s)
    ow, pl, pr = same_pad(w, s)
    return np.pad(x, ((pt, pb), (pl, pr), (0, 0))), oh, ow


def acc_conv(x, w, b, s):
    """Full 3x3 convolution. x [H,W,Cin], w [Cout,3,3,Cin]. Returns int64 acc."""
    h, wd, _ = x.shape
    xp, oh, ow = pad2(x, h, wd, s)
    acc = np.zeros((oh, ow, w.shape[0]), dtype=np.int64) + b
    for ky in range(3):
        for kx in range(3):
            xs = xp[ky:ky + (oh - 1) * s + 1:s, kx:kx + (ow - 1) * s + 1:s, :]
            acc += xs @ w[:, ky, kx, :].T
    return acc


def acc_dw(x, w, b, s):
    """Depthwise 3x3. w [3,3,C] (tap-major, so the C kernel loads 4 channels'
    weights in one word)."""
    h, wd, _ = x.shape
    xp, oh, ow = pad2(x, h, wd, s)
    acc = np.zeros((oh, ow, w.shape[2]), dtype=np.int64) + b
    for ky in range(3):
        for kx in range(3):
            xs = xp[ky:ky + (oh - 1) * s + 1:s, kx:kx + (ow - 1) * s + 1:s, :]
            acc += xs * w[ky, kx, :]
    return acc


def acc_pw(x, w, b):
    """Pointwise. w [Cout,Cin]."""
    return x @ w.T + b


def layer_acc(L, x):
    if L['type'] == 'conv':
        return acc_conv(x, L['w'], L['b'], L['stride'])
    if L['type'] == 'dw':
        return acc_dw(x, L['w'], L['b'], L['stride'])
    return acc_pw(x, L['w'], L['b'])


def run_net(net, x, flags=0):
    """Runs one network on int8 input x [H,W,1]. Returns (logits, range errors,
    checksum errors). The hooks only count; they never change the output."""
    range_err = csum_err = 0
    for L in net['layers']:
        acc = layer_acc(L, x)
        if flags & F_RANGE:
            range_err += int(np.count_nonzero((acc < L['lo']) | (acc > L['hi'])))
        if flags & F_CSUM and L['type'] == 'pw':
            exp = x @ L['colsum'] + int(L['b'].sum())
            csum_err += int(np.count_nonzero(acc.sum(axis=2) != exp))
        x = requant(acc, L['m'], L['sh'], L['amax'])
    hw = x.shape[0] * x.shape[1]
    gap = (x.sum(axis=(0, 1)) + hw // 2) // hw
    logits = net['fc_b'] + net['fc_w'] @ gap
    return logits.astype(np.int64), range_err, csum_err


# ------------------------------------------------------------------- inputs

def window_mean(win):
    n = win.size
    return (int(win.astype(np.int64).sum()) + n // 2) // n


def normalize(v, gain):
    return np.clip(rha_shift(np.asarray(v, dtype=np.int64) * gain, 4), -128, 127)


def patch_input(win, i, mean, gain):
    y, x = PATCH_Y[i // len(PATCH_X)], PATCH_X[i % len(PATCH_X)]
    p = win[y:y + PATCH, x:x + PATCH].astype(np.int64)
    return normalize(p - mean, gain)[:, :, None]


def global_input(win, mean, gain):
    s = win.astype(np.int64).reshape(GLOBAL_H, 4, GLOBAL_W, 4).sum(axis=(1, 3))
    return normalize(((s + 8) >> 4) - mean, gain)[:, :, None]


def test_frame(seed=0x12345678):
    """Synthetic layer image, generated the same way in C (inspect_bench):
    line texture, noise and diagonal strands."""
    s = seed & 0xFFFFFFFF
    f = np.zeros((WIN_H, WIN_W), dtype=np.uint8)
    for y in range(WIN_H):
        for x in range(WIN_W):
            s ^= (s << 13) & 0xFFFFFFFF
            s ^= s >> 17
            s ^= (s << 5) & 0xFFFFFFFF
            v = 96 + (((x >> 2) + (y >> 3)) & 1) * 24 + (s & 31) - 16
            if (x + 2 * y) % 97 == 0:
                v = 200
            if 60 <= x < 120 and 100 <= y < 180:
                v += 40
            f[y, x] = min(max(v, 0), 255)
    return f


def random_frame(rng):
    base = rng.integers(40, 200)
    f = base + rng.normal(0, 25, (WIN_H, WIN_W))
    for _ in range(rng.integers(0, 6)):
        y0, x0 = rng.integers(0, WIN_H - 20), rng.integers(0, WIN_W - 20)
        f[y0:y0 + rng.integers(4, 60), x0:x0 + rng.integers(4, 60)] += rng.integers(-80, 80)
    return np.clip(f, 0, 255).astype(np.uint8)


# ------------------------------------------------------------------- params

def quantize_multiplier(real):
    """real in (0, 1) as m * 2**-(31 + sh), m in [2**30, 2**31)."""
    sh = 0
    while real < 0.5:
        real *= 2
        sh += 1
    m = int(round(real * (1 << 31)))
    if m == 1 << 31:
        m //= 2
        sh -= 1
    return m, sh


def make_net(spec, classes, inputs, rng):
    """Random int8 weights; biases and requantization set from the
    accumulators on calibration inputs so that outputs use 0..127."""
    layers, xs, cin = [], inputs, 1
    for kind, cout, stride in spec:
        if kind == 'conv':
            w = rng.integers(-127, 128, (cout, 3, 3, cin))
        elif kind == 'dw':
            w = rng.integers(-127, 128, (cout, 3, 3)).transpose(1, 2, 0).copy()
        else:
            w = rng.integers(-127, 128, (cout, cin))
        L = {'type': kind, 'cin': cin, 'cout': cout, 'stride': stride, 'w': w,
             'b': np.zeros(cout, dtype=np.int64), 'amax': 127}
        accs = np.concatenate([layer_acc(L, x).reshape(-1, cout) for x in xs])
        sd = accs.std(axis=0) + 1
        L['b'] = (rng.normal(0.5, 0.5, cout) * sd).astype(np.int64)
        accs = accs + L['b']
        hi = np.percentile(accs, 99, axis=0)
        ms, shs = [], []
        for c in range(cout):
            m, sh = quantize_multiplier(min(100.0 / max(hi[c], 1.0), 0.999))
            ms.append(m)
            shs.append(sh)
        L['m'] = np.array(ms, dtype=np.int64)
        L['sh'] = np.array(shs, dtype=np.int64)
        span = int(accs.max() - accs.min()) + 1
        L['lo'] = int(accs.min()) - span // 2
        L['hi'] = int(accs.max()) + span // 2
        if kind == 'pw':
            L['colsum'] = w.sum(axis=0)
        layers.append(L)
        xs = [requant(layer_acc(L, x), L['m'], L['sh'], L['amax']) for x in xs]
        cin = cout
    fc_w = rng.integers(-127, 128, (classes, cin))
    gaps = [(x.sum(axis=(0, 1)) + x.shape[0] * x.shape[1] // 2) // (x.shape[0] * x.shape[1]) for x in xs]
    fc_b = -np.mean([fc_w @ g for g in gaps], axis=0).astype(np.int64)
    return {'layers': layers, 'fc_w': fc_w, 'fc_b': fc_b, 'classes': classes}


def make_model(seed):
    rng = np.random.default_rng(seed)
    gain = 16
    frames = [test_frame()] + [random_frame(rng) for _ in range(3)]
    pin, gin = [], []
    for f in frames:
        mean = window_mean(f)
        pin += [patch_input(f, i, mean, gain) for i in range(0, NPATCH, 3)]
        gin.append(global_input(f, mean, gain))
    model = {'gain': gain,
             'patch': make_net(PATCH_NET, PATCH_CLASSES, pin, rng),
             'global': make_net(GLOBAL_NET, GLOBAL_CLASSES, gin, rng),
             'thr_patch': [0, 40, 40, 40], 'thr_global': [0, 60, 60]}
    return model


# ------------------------------------------------------------ model files

NET_KEYS = ('w', 'b', 'm', 'sh', 'colsum')


def save_model(model, path, note=''):
    """Writes an integer model as .npz (plain arrays, no pickles)."""
    a = {'gain': model['gain'], 'thr_patch': model['thr_patch'],
         'thr_global': model['thr_global'], 'note': np.array(note)}
    for tag in ('patch', 'global'):
        net = model[tag]
        a[f'{tag}/fc_w'] = net['fc_w']
        a[f'{tag}/fc_b'] = net['fc_b']
        for k, L in enumerate(net['layers']):
            a[f'{tag}/{k}/meta'] = np.array([L['cin'], L['cout'], L['stride'], L['amax'],
                                             L['lo'], L['hi']], dtype=np.int64)
            for key in NET_KEYS:
                if key in L:
                    a[f'{tag}/{k}/{key}'] = L[key]
    np.savez(path, **{k: np.asarray(v) for k, v in a.items()})


def load_model(path):
    z = np.load(path, allow_pickle=False)
    model = {'gain': int(z['gain']), 'thr_patch': [int(v) for v in z['thr_patch']],
             'thr_global': [int(v) for v in z['thr_global']], 'note': str(z['note'])}
    for tag, spec, classes in (('patch', PATCH_NET, PATCH_CLASSES),
                               ('global', GLOBAL_NET, GLOBAL_CLASSES)):
        layers = []
        for k, (kind, _, _) in enumerate(spec):
            cin, cout, stride, amax, lo, hi = (int(v) for v in z[f'{tag}/{k}/meta'])
            L = {'type': kind, 'cin': cin, 'cout': cout, 'stride': stride, 'amax': amax,
                 'lo': lo, 'hi': hi}
            for key in NET_KEYS:
                if f'{tag}/{k}/{key}' in z:
                    L[key] = z[f'{tag}/{k}/{key}'].astype(np.int64)
            layers.append(L)
        model[tag] = {'layers': layers, 'fc_w': z[f'{tag}/fc_w'].astype(np.int64),
                      'fc_b': z[f'{tag}/fc_b'].astype(np.int64), 'classes': classes}
    return model


# ------------------------------------------------------------------ verdict

def top2(logits):
    order = sorted(range(len(logits)), key=lambda k: (-int(logits[k]), k))
    return order[0], int(logits[order[0]] - logits[order[1]])


def inspect(model, win, mask=(1 << NPATCH) - 1, flags=0):
    mean = window_mean(win)
    res = {'patch': [None] * NPATCH, 'range_err': 0, 'csum_err': 0}
    votes, vmargin = [0] * PATCH_CLASSES, [0] * PATCH_CLASSES
    for i in range(NPATCH):
        if not mask >> i & 1:
            continue
        lg, re_, ce = run_net(model['patch'], patch_input(win, i, mean, model['gain']), flags)
        res['patch'][i] = lg
        res['range_err'] += re_
        res['csum_err'] += ce
        top, mg = top2(lg)
        if top != 0 and mg >= model['thr_patch'][top]:
            votes[top] += 1
            vmargin[top] = max(vmargin[top], mg)
    lg, re_, ce = run_net(model['global'], global_input(win, mean, model['gain']), flags)
    res['global'] = lg
    res['range_err'] += re_
    res['csum_err'] += ce
    gtop, gmg = top2(lg)
    if gtop == 2 and gmg >= model['thr_global'][2]:
        v, m = SHIFT, gmg
    elif gtop == 1 and gmg >= model['thr_global'][1]:
        v, m = WARPING, gmg
    elif votes[3] >= 2:
        v, m = UNDER, vmargin[3]
    elif votes[2] >= 2:
        v, m = OVER, vmargin[2]
    elif votes[1] >= 2:
        v, m = STRINGING, vmargin[1]
    else:
        v, m = GOOD, 0
    res.update(mean=mean, votes=votes, verdict=v, margin=m)
    return res


# -------------------------------------------------------------- C headers

def crc32(data):
    """CRC-32 as the C code computes it: reflected, initial value all ones,
    no final inversion (zlib's CRC with its final inversion undone)."""
    return zlib.crc32(data) ^ 0xFFFFFFFF


def layer_bytes(L):
    """The bytes the weight CRC covers, in memory order (little-endian)."""
    return (L['w'].astype('<i1').tobytes() + L['b'].astype('<i4').tobytes() +
            L['m'].astype('<i4').tobytes() + L['sh'].astype('<u1').tobytes())


def c_array(ctype, name, vals, per_line=16):
    vals = [int(v) for v in np.asarray(vals).ravel()]
    lines = [', '.join(str(v) for v in vals[i:i + per_line]) for i in range(0, len(vals), per_line)]
    # Aligned so that the kernels can load 4 weights in one word.
    return (f'static const {ctype} {name}[{len(vals)}] __attribute__((aligned(4))) = {{\n  ' +
            ',\n  '.join(lines) + '\n};\n')


def emit_net(tag, net):
    out, descs = [], []
    for k, L in enumerate(net['layers']):
        p = f'{tag}{k}'
        out.append(c_array('int8_t', f'{p}_w', L['w']))
        out.append(c_array('int32_t', f'{p}_b', L['b'], 8))
        out.append(c_array('int32_t', f'{p}_m', L['m'], 6))
        out.append(c_array('uint8_t', f'{p}_sh', L['sh']))
        cs = 'NULL'
        if L['type'] == 'pw':
            out.append(c_array('int32_t', f'{p}_cs', L['colsum'], 8))
            cs = f'{p}_cs'
        kind = {'conv': 'INSPECT_CONV', 'dw': 'INSPECT_DW', 'pw': 'INSPECT_PW'}[L['type']]
        descs.append(f'  {{{kind}, {L["cin"]}, {L["cout"]}, {L["stride"]}, {L["amax"]}, '
                     f'{p}_w, {p}_b, {p}_m, {p}_sh, {cs}, {L["lo"]}, {L["hi"]}, '
                     f'0x{crc32(layer_bytes(L)):08X}u}},')
    out.append(c_array('int8_t', f'{tag}_fc_w', net['fc_w']))
    out.append(c_array('int32_t', f'{tag}_fc_b', net['fc_b'], 8))
    out.append(f'static const inspect_layer_t {tag}_layers[{len(descs)}] = {{\n' + '\n'.join(descs) + '\n};\n')
    return ''.join(out)


def write_headers(model, outdir, seed, source=None):
    os.makedirs(outdir, exist_ok=True)
    pn, gn = model['patch'], model['global']
    params = sum(L['w'].size + L['b'].size for L in pn['layers'] + gn['layers'])
    params += pn['fc_w'].size + pn['fc_b'].size + gn['fc_w'].size + gn['fc_b'].size
    gen = f'--model {source}' if source else f'--seed {seed}'
    kind = 'Trained weights' if source else 'Random weights until the networks are trained'
    h = [f'// Generated by util/inspect_ref.py gen {gen}. Do not edit.\n',
         f'// {kind}; {params} parameters.\n',
         '#ifndef INSPECT_MODEL_H_\n#define INSPECT_MODEL_H_\n\n#include "inspect.h"\n\n',
         f'#define INSPECT_GAIN {model["gain"]}\n\n',
         emit_net('pn', pn), '\n', emit_net('gn', gn), '\n',
         f'static const int32_t inspect_thr_patch[{PATCH_CLASSES}] = {{{", ".join(map(str, model["thr_patch"]))}}};\n',
         f'static const int32_t inspect_thr_global[{GLOBAL_CLASSES}] = {{{", ".join(map(str, model["thr_global"]))}}};\n',
         f'\n#define PN_LAYERS {len(pn["layers"])}\n#define GN_LAYERS {len(gn["layers"])}\n',
         '\n#endif  // INSPECT_MODEL_H_\n']
    with open(os.path.join(outdir, 'inspect_model.h'), 'w', newline='\n') as f:
        f.write(''.join(h))

    res = inspect(model, test_frame())
    resf = inspect(model, test_frame(), flags=F_CRC | F_RANGE | F_CSUM)
    assert resf['range_err'] == 0 and resf['csum_err'] == 0
    g = [f'// Generated by util/inspect_ref.py gen {gen}. Do not edit.\n',
         '// Expected outputs of the integer reference for the synthetic test frame.\n',
         '#ifndef INSPECT_GOLDEN_H_\n#define INSPECT_GOLDEN_H_\n\n',
         f'#define GOLDEN_MEAN {res["mean"]}\n',
         f'#define GOLDEN_VERDICT {res["verdict"]}\n#define GOLDEN_MARGIN {res["margin"]}\n',
         c_array('int32_t', 'golden_patch', np.array(res['patch']), 4),
         c_array('int32_t', 'golden_global', res['global']),
         '\n#endif  // INSPECT_GOLDEN_H_\n']
    with open(os.path.join(outdir, 'inspect_golden.h'), 'w', newline='\n') as f:
        f.write(''.join(g))
    return res


# ----------------------------------------------------------------- checking

HOST_MAIN = r'''
#include <stdio.h>
#include <stdlib.h>
#include "inspect.h"
static uint8_t win[INSPECT_WIN_H * INSPECT_WIN_W];
int main(int argc, char **argv) {
  FILE *f = fopen(argv[1], "rb");
  if (!f || fread(win, 1, sizeof win, f) != sizeof win) return 2;
  fclose(f);
  uint32_t mask = strtoul(argv[2], 0, 0), flags = strtoul(argv[3], 0, 0);
  inspect_result_t r;
  inspect_run(win, INSPECT_WIN_W, mask, flags, &r);
  printf("mean %d verdict %d margin %d crc %d range %d csum %d\n", (int)r.mean, r.verdict,
         (int)r.margin, r.crc_err, r.range_err, r.csum_err);
  for (int i = 0; i < INSPECT_PATCHES; i++)
    if (mask >> i & 1)
      printf("p%d %d %d %d %d\n", i, (int)r.patch[i][0], (int)r.patch[i][1], (int)r.patch[i][2],
             (int)r.patch[i][3]);
  printf("g %d %d %d\n", (int)r.global[0], (int)r.global[1], (int)r.global[2]);
  return 0;
}
'''


def expected_text(res, mask, crc_err=0):
    lines = [f'mean {res["mean"]} verdict {res["verdict"]} margin {res["margin"]} '
             f'crc {crc_err} range {res["range_err"]} csum {res["csum_err"]}']
    for i in range(NPATCH):
        if mask >> i & 1:
            lines.append(f'p{i} ' + ' '.join(str(int(v)) for v in res['patch'][i]))
    lines.append('g ' + ' '.join(str(int(v)) for v in res['global']))
    return '\n'.join(lines)


def check(seeds, cc, model_path=None):
    import shutil
    fails = 0
    with tempfile.TemporaryDirectory() as d:
        # inspect.c includes inspect_model.h from its own directory, so it is
        # compiled from a copy next to each generated header.
        for name in ('inspect.c', 'inspect.h'):
            shutil.copy(os.path.join(REPO, 'sw/c/inspect', name), d)
        src = os.path.join(d, 'inspect.c')
        with open(os.path.join(d, 'main.c'), 'w') as f:
            f.write(HOST_MAIN)
        for seed in range(seeds):
            if model_path:
                model = load_model(model_path)
                write_headers(model, d, 0, os.path.basename(model_path))
            else:
                model = make_model(1000 + seed)
                write_headers(model, d, 1000 + seed)
            exe = os.path.join(d, f'host{seed}')
            subprocess.run([cc, '-O2', '-Wall', '-I', d, '-o', exe, os.path.join(d, 'main.c'), src],
                           check=True)
            rng = np.random.default_rng(seed)
            cases = [(test_frame(), (1 << NPATCH) - 1, 0)]
            cases += [(random_frame(rng), int(rng.integers(0, 1 << NPATCH)), int(rng.integers(0, 8)))
                      for _ in range(4)]
            for n, (win, mask, flags) in enumerate(cases):
                fn = os.path.join(d, 'win.bin')
                win.tofile(fn)
                got = subprocess.run([exe, fn, str(mask), str(flags)], capture_output=True,
                                     text=True, check=True).stdout.strip().replace('\r', '')
                want = expected_text(inspect(model, win, mask, flags), mask)
                ok = got == want
                fails += not ok
                print(f'{"model" if model_path else "seed"} {1000 + seed} case {n} mask {mask:05x} flags {flags}: {"PASS" if ok else "FAIL"}')
                if not ok:
                    print('  got: ', got.replace('\n', ' | '))
                    print('  want:', want.replace('\n', ' | '))
    print('ALL PASS' if not fails else f'{fails} FAILED')
    return fails


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sub = ap.add_subparsers(dest='cmd', required=True)
    g = sub.add_parser('gen')
    g.add_argument('--seed', type=int, default=1)
    g.add_argument('--model', help='trained model (.npz) from util/inspect_train.py')
    g.add_argument('--outdir', default=OUTDIR)
    c = sub.add_parser('check')
    c.add_argument('--seeds', type=int, default=4)
    c.add_argument('--model', help='check a trained model instead of random ones')
    c.add_argument('--cc', default='gcc')
    a = ap.parse_args()
    if a.cmd == 'gen':
        if a.model:
            res = write_headers(load_model(a.model), a.outdir, 0, os.path.basename(a.model))
        else:
            res = write_headers(make_model(a.seed), a.outdir, a.seed)
        print(f'wrote {a.outdir}: mean {res["mean"]}, verdict {res["verdict"]}, votes {res["votes"]}')
    else:
        sys.exit(1 if check(a.seeds, a.cc, a.model) else 0)


if __name__ == '__main__':
    main()
