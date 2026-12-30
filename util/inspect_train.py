#!/usr/bin/env python3
"""Training pipeline for the layer-inspection networks (doc/model-architecture.md).

Trains the patch network (good, stringing, over-extrusion, under-extrusion)
and the global network (good, warping, layer shift) in PyTorch, then converts
them to the integer model that util/inspect_ref.py and the C kernels in
sw/c/inspect/ run:

  1. float training with batch normalization;
  2. batch normalization folded into the convolutions;
  3. quantization-aware fine-tuning: weights per output channel and
     activations per tensor are rounded in the forward pass to the same int8
     scales that the export uses (straight-through gradients);
  4. export to integers: int8 weights, int32 biases, requantization
     multipliers and shifts, activation range bounds profiled on the
     training data, and the verdict thresholds tuned on the validation set;
  5. evaluation with the integer reference, through the same verdict logic
     as the firmware (inspect_ref.inspect), per class against the 90 % target.

The model is saved as .npz; `util/inspect_ref.py gen --model M.npz` writes
the firmware headers from it and `util/inspect_ref.py check --model M.npz`
compares the C kernels with the reference on it.

Dataset: a directory with labels.csv and the images it names.

  image,label,patches
  layer_0001.png,good,
  layer_0002.png,stringing,00000011000000000000

  image    path relative to the directory; any size, colour or greyscale. It
           is converted to greyscale, scaled to cover 320x240 and cropped at
           the centre, as the capture window would frame it.
  label    good, stringing, over_extrusion, under_extrusion, warping or
           layer_shift.
  patches  optional, for the three patch classes: 20 characters, one per
           64x64 patch in row-major order (5 columns, 4 rows), 1 where the
           patch shows the defect. Without it every patch of the image takes
           the image's label. Patches of warping and layer-shift images are
           not used to train the patch network.

Usage:
  python util/inspect_train.py train --data DIR --out model.npz [--epochs 40]
  python util/inspect_train.py eval  --data DIR --model model.npz
  python util/inspect_train.py synth --out DIR [--per-class 60]

`synth` writes synthetic layer images, only to test the pipeline end to end;
they are not a substitute for images from the printer.

Requires numpy, pillow and torch (CPU is enough).
"""
import argparse
import csv
import json
import os
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import inspect_ref as ref  # noqa: E402

CLASSES = ['good', 'stringing', 'over_extrusion', 'under_extrusion', 'warping', 'layer_shift']
# Image label -> (patch class or None, global class).
TARGETS = {0: (0, 0), 1: (1, 0), 2: (2, 0), 3: (3, 0), 4: (None, 1), 5: (None, 2)}
S_IN = 1.0 / 64          # float value of one input step
S_ACT = 6.0 / 127        # ReLU6 output: 0..127 is 0..6
TARGET_ACC = 0.90


# --------------------------------------------------------------------- data

def load_frame(path):
    from PIL import Image
    im = Image.open(path).convert('L')
    w, h = im.size
    k = max(ref.WIN_W / w, ref.WIN_H / h)
    nw, nh = max(ref.WIN_W, round(w * k)), max(ref.WIN_H, round(h * k))
    im = im.resize((nw, nh), Image.BILINEAR)
    x0, y0 = (nw - ref.WIN_W) // 2, (nh - ref.WIN_H) // 2
    return np.asarray(im.crop((x0, y0, x0 + ref.WIN_W, y0 + ref.WIN_H)), dtype=np.uint8)


def read_dataset(d):
    items = []
    with open(os.path.join(d, 'labels.csv'), encoding='utf-8', newline='') as f:
        for row in csv.DictReader(f):
            lab = row['label'].strip().lower().replace('-', '_').replace(' ', '_')
            if lab not in CLASSES:
                raise ValueError(f'{row["image"]}: unknown label {row["label"]!r}')
            pm = (row.get('patches') or '').strip()
            if pm and (len(pm) != ref.NPATCH or set(pm) - {'0', '1'}):
                raise ValueError(f'{row["image"]}: patches must be {ref.NPATCH} characters of 0/1')
            items.append({'image': row['image'], 'label': CLASSES.index(lab),
                          'patches': [c == '1' for c in pm] if pm else None})
    if not items:
        raise ValueError('labels.csv lists no images')
    for it in items:
        it['frame'] = load_frame(os.path.join(d, it['image']))
    return items


def split(items, frac, seed):
    """Validation split by image, stratified by label."""
    rng = np.random.default_rng(seed)
    tr, va = [], []
    for c in range(len(CLASSES)):
        idx = [i for i, it in enumerate(items) if it['label'] == c]
        rng.shuffle(idx)
        nv = int(round(len(idx) * frac)) if len(idx) > 1 else 0
        va += [items[i] for i in idx[:nv]]
        tr += [items[i] for i in idx[nv:]]
    return tr, va


def choose_gain(items):
    """Input gain (x/16 per grey level) so that 99.9 % of pixels fit int8."""
    dev = np.concatenate([np.abs(it['frame'].astype(np.int64) - ref.window_mean(it['frame'])).ravel()
                          for it in items[:200]])
    p = max(float(np.percentile(dev, 99.9)), 1.0)
    return int(np.clip(np.floor(16 * 127 / p), 1, 64))


def samples(items, gain):
    """Integer network inputs exactly as the firmware computes them."""
    P, PY, G, GY = [], [], [], []
    for it in items:
        f = it['frame']
        mean = ref.window_mean(f)
        pc, gc = TARGETS[it['label']]
        G.append(ref.global_input(f, mean, gain)[:, :, 0])
        GY.append(gc)
        if pc is None:
            continue
        for i in range(ref.NPATCH):
            P.append(ref.patch_input(f, i, mean, gain)[:, :, 0])
            PY.append(pc if it['patches'] is None or it['patches'][i] else 0)
    return (np.array(P, dtype=np.int8), np.array(PY, dtype=np.int64),
            np.array(G, dtype=np.int8), np.array(GY, dtype=np.int64))


def augment(x, rng):
    """Flips and a contrast change, on the integer inputs (the window mean is
    already subtracted, so flipping is exact)."""
    x = x.astype(np.int64)
    n = len(x)
    fh, fv = rng.random(n) < 0.5, rng.random(n) < 0.5
    x[fh] = x[fh, :, ::-1]
    x[fv] = x[fv, ::-1, :]
    k = rng.uniform(0.8, 1.25, n)[:, None, None]
    x = np.rint(x * k) + rng.integers(-2, 3, x.shape)
    return np.clip(x, -128, 127).astype(np.int8)


# -------------------------------------------------------------------- model

def build(spec, classes):
    import torch
    import torch.nn as nn
    import torch.nn.functional as F

    def fq(x, s, lo, hi):
        """Fake quantization with a straight-through gradient."""
        return x + (torch.clamp(torch.round(x / s), lo, hi) * s - x).detach()

    class Net(nn.Module):
        def __init__(self):
            super().__init__()
            self.spec, self.convs, self.bns = spec, nn.ModuleList(), nn.ModuleList()
            cin = 1
            for kind, cout, stride in spec:
                if kind == 'conv':
                    c = nn.Conv2d(cin, cout, 3, stride, bias=True)
                elif kind == 'dw':
                    c = nn.Conv2d(cin, cin, 3, stride, groups=cin, bias=True)
                else:
                    c = nn.Conv2d(cin, cout, 1, bias=True)
                self.convs.append(c)
                self.bns.append(nn.BatchNorm2d(cout))
                cin = cout
            self.fc = nn.Linear(cin, classes)
            self.folded = False
            self.qat = False

        def fold(self):
            """Folds each batch normalization into its convolution."""
            with torch.no_grad():
                for c, bn in zip(self.convs, self.bns):
                    k = bn.weight / torch.sqrt(bn.running_var + bn.eps)
                    c.weight.mul_(k.view(-1, 1, 1, 1))
                    c.bias.copy_((c.bias - bn.running_mean) * k + bn.bias)
            self.folded = True

        def forward(self, x):
            s_in = S_IN
            for (kind, _, stride), c, bn in zip(self.spec, self.convs, self.bns):
                if kind != 'pw':
                    h, w = x.shape[2], x.shape[3]
                    _, pt, pb = ref.same_pad(h, stride)
                    _, pl, pr = ref.same_pad(w, stride)
                    x = F.pad(x, (pl, pr, pt, pb))
                wt, b = c.weight, c.bias
                if self.qat:
                    sw = weight_scale(wt.detach(), s_in)
                    wt = fq(wt, sw.view(-1, 1, 1, 1), -127, 127)
                    b = fq(b, s_in * sw, -2.0 ** 31, 2.0 ** 31 - 1)
                x = F.conv2d(x, wt, b, stride=c.stride, groups=c.groups)
                if not self.folded:
                    x = bn(x)
                x = torch.clamp(x, 0.0, 6.0)
                if self.qat:
                    x = fq(x, S_ACT, 0, 127)
                s_in = S_ACT
            x = x.mean(dim=(2, 3))
            wt, b = self.fc.weight, self.fc.bias
            if self.qat:
                x = fq(x, S_ACT, 0, 127)
                sf = fc_scale(wt.detach())
                wt = fq(wt, sf, -127, 127)
                b = fq(b, S_ACT * sf, -2.0 ** 31, 2.0 ** 31 - 1)
            return F.linear(x, wt, b)

    return Net()


def weight_scale(w, s_in):
    """Per-output-channel int8 scale. Kept above a floor so that the
    requantization shift of a dead channel stays small."""
    import torch
    s = w.abs().flatten(1).amax(dim=1) / 127.0
    return torch.clamp(s, min=S_ACT / s_in * 2.0 ** -20)


def fc_scale(w):
    return max(float(w.abs().max()) / 127.0, 1e-8)


def fit(net, X, Y, epochs, lr, rng, log, tag):
    import torch
    import torch.nn.functional as F
    counts = np.bincount(Y, minlength=int(Y.max()) + 1).astype(np.float64)
    cw = torch.tensor(np.where(counts > 0, counts.sum() / np.maximum(counts, 1) / len(counts), 0.0),
                      dtype=torch.float32)
    opt = torch.optim.Adam(net.parameters(), lr=lr)
    sched = torch.optim.lr_scheduler.CosineAnnealingLR(opt, max(epochs, 1))
    yt = torch.tensor(Y)
    for ep in range(epochs):
        net.train()
        xa = torch.tensor(augment(X, rng).astype(np.float32) * S_IN)[:, None]
        perm = torch.tensor(rng.permutation(len(X)))
        tot = 0.0
        for i in range(0, len(X), 128):
            j = perm[i:i + 128]
            loss = F.cross_entropy(net(xa[j]), yt[j], weight=cw)
            opt.zero_grad()
            loss.backward()
            opt.step()
            tot += float(loss.detach()) * len(j)
        sched.step()
        log(f'  {tag} epoch {ep + 1}/{epochs}: loss {tot / len(X):.4f}')


def calibrate_bn(net, X):
    """Recomputes batch statistics without augmentation before folding."""
    import torch
    net.train()
    for bn in net.bns:
        bn.reset_running_stats()
        bn.momentum = None
    with torch.no_grad():
        for i in range(0, len(X), 256):
            net(torch.tensor(X[i:i + 256].astype(np.float32) * S_IN)[:, None])


def predict_float(net, X):
    import torch
    net.eval()
    out = []
    with torch.no_grad():
        for i in range(0, len(X), 256):
            out.append(net(torch.tensor(X[i:i + 256].astype(np.float32) * S_IN)[:, None]).numpy())
    return np.concatenate(out) if out else np.zeros((0, net.fc.out_features))


# ------------------------------------------------------------------- export

def to_int(net, spec, classes, X):
    """Integer network in inspect_ref's format. Range bounds are profiled on X."""
    import torch
    layers, s_in = [], S_IN
    with torch.no_grad():
        cin = 1
        for (kind, cout, stride), c in zip(spec, net.convs):
            w = c.weight.detach()
            sw = weight_scale(w, s_in)
            wi = torch.clamp(torch.round(w / sw.view(-1, 1, 1, 1)), -127, 127).to(torch.int64).numpy()
            bi = torch.round(c.bias.detach() / (s_in * sw)).to(torch.int64).numpy()
            if kind == 'conv':
                wi = wi.transpose(0, 2, 3, 1).copy()          # [cout][3][3][cin]
            elif kind == 'dw':
                wi = wi[:, 0].transpose(1, 2, 0).copy()        # [3][3][c]
            else:
                wi = wi[:, :, 0, 0].copy()                     # [cout][cin]
            ms, shs = [], []
            for real in (s_in * sw / S_ACT).numpy():
                assert 0 < real < 1, f'requantization factor {real} out of range'
                m, sh = ref.quantize_multiplier(float(real))
                assert 0 <= sh < 32
                ms.append(m)
                shs.append(sh)
            L = {'type': kind, 'cin': cin, 'cout': cout, 'stride': stride, 'w': wi, 'b': bi,
                 'm': np.array(ms, dtype=np.int64), 'sh': np.array(shs, dtype=np.int64),
                 'amax': 127, 'lo': 0, 'hi': 0}
            if kind == 'pw':
                L['colsum'] = wi.sum(axis=0)
            layers.append(L)
            s_in, cin = S_ACT, cout
        fw = net.fc.weight.detach()
        sf = fc_scale(fw)
        fc_w = torch.clamp(torch.round(fw / sf), -127, 127).to(torch.int64).numpy()
        fc_b = torch.round(net.fc.bias.detach() / (S_ACT * sf)).to(torch.int64).numpy()
    intnet = {'layers': layers, 'fc_w': fc_w, 'fc_b': fc_b, 'classes': classes}
    profile_bounds(intnet, X)
    return intnet, S_ACT * sf


def profile_bounds(net, X):
    """Activation range-check bounds: the accumulators seen on the training
    inputs, widened by half their span on each side (as in inspect_ref)."""
    lo = [None] * len(net['layers'])
    hi = [None] * len(net['layers'])
    for x in X:
        x = x.astype(np.int64)[:, :, None]
        for k, L in enumerate(net['layers']):
            acc = ref.layer_acc(L, x)
            a, b = int(acc.min()), int(acc.max())
            lo[k] = a if lo[k] is None else min(lo[k], a)
            hi[k] = b if hi[k] is None else max(hi[k], b)
            x = ref.requant(acc, L['m'], L['sh'], L['amax'])
    for k, L in enumerate(net['layers']):
        span = hi[k] - lo[k] + 1
        L['lo'], L['hi'] = lo[k] - span // 2, hi[k] + span // 2


def int_logits(net, X):
    return np.array([ref.run_net(net, x.astype(np.int64)[:, :, None])[0] for x in X])


def verdict(thr_p, thr_g, plog, glog):
    """inspect_ref.inspect's verdict rule, from precomputed logits."""
    votes = [0] * ref.PATCH_CLASSES
    for lg in plog:
        top, mg = ref.top2(lg)
        if top != 0 and mg >= thr_p[top]:
            votes[top] += 1
    gtop, gmg = ref.top2(glog)
    if gtop == 2 and gmg >= thr_g[2]:
        return ref.SHIFT
    if gtop == 1 and gmg >= thr_g[1]:
        return ref.WARPING
    for c, v in ((3, ref.UNDER), (2, ref.OVER), (1, ref.STRINGING)):
        if votes[c] >= 2:
            return v
    return ref.GOOD


def tune_thresholds(model, items, unit_p, unit_g):
    """Coordinate search for the per-class margin thresholds that maximize the
    mean per-class verdict accuracy on the validation images."""
    cache = []
    for it in items:
        f = it['frame']
        mean = ref.window_mean(f)
        pl = [ref.run_net(model['patch'], ref.patch_input(f, i, mean, model['gain']))[0]
              for i in range(ref.NPATCH)]
        gl = ref.run_net(model['global'], ref.global_input(f, mean, model['gain']))[0]
        cache.append((pl, gl, it['label']))

    def score(tp, tg):
        ok = np.zeros(len(CLASSES))
        n = np.zeros(len(CLASSES))
        for pl, gl, y in cache:
            n[y] += 1
            ok[y] += verdict(tp, tg, pl, gl) == y
        return float(np.mean(ok[n > 0] / n[n > 0]))

    grid = [0.0, 0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 4.0]
    tp, tg = [0] + [int(round(1.0 / unit_p))] * 3, [0] + [int(round(1.0 / unit_g))] * 2
    best = score(tp, tg)
    for _ in range(2):
        for which, arr, unit, n in (('p', tp, unit_p, 3), ('g', tg, unit_g, 2)):
            for c in range(1, n + 1):
                for t in grid:
                    trial = list(arr)
                    trial[c] = int(round(t / unit))
                    s = score(trial, tg) if which == 'p' else score(tp, trial)
                    if s > best:
                        best = s
                        arr[c] = trial[c]
    return tp, tg, best


def evaluate(model, items, log):
    """Full verdicts through inspect_ref.inspect, as the firmware decides."""
    conf = np.zeros((len(CLASSES), len(CLASSES)), dtype=np.int64)
    for it in items:
        conf[it['label'], ref.inspect(model, it['frame'])['verdict']] += 1
    log('  confusion (rows: label, columns: verdict): ' + ', '.join(CLASSES))
    acc = {}
    for c, name in enumerate(CLASSES):
        n = int(conf[c].sum())
        log(f'  {name:16s} ' + ' '.join(f'{v:4d}' for v in conf[c]) +
            (f'   {conf[c, c] / n:6.1%} of {n}' if n else '   no images'))
        if n:
            acc[name] = conf[c, c] / n
    overall = float(np.trace(conf) / max(conf.sum(), 1))
    worst = min(acc.values()) if acc else 0.0
    log(f'  overall {overall:.1%}; lowest class {worst:.1%}; target {TARGET_ACC:.0%} per class: '
        f'{"met" if worst >= TARGET_ACC else "not met"}')
    return {'confusion': conf.tolist(), 'per_class': acc, 'overall': overall,
            'target_met': bool(worst >= TARGET_ACC)}


def model_bytes(model):
    n = 0
    for tag in ('patch', 'global'):
        net = model[tag]
        for L in net['layers']:
            n += L['w'].size + 4 * (L['b'].size + L['m'].size) + L['sh'].size
            n += 4 * L['colsum'].size if 'colsum' in L else 0
        n += net['fc_w'].size + 4 * net['fc_b'].size
    return n


# ---------------------------------------------------------------- commands

def cmd_train(a):
    import torch
    torch.manual_seed(a.seed)
    torch.set_num_threads(max(1, os.cpu_count() or 1))
    rng = np.random.default_rng(a.seed)
    t0 = time.time()
    lines = []

    def log(s):
        print(s, flush=True)
        lines.append(s)

    items = read_dataset(a.data)
    tr, va = split(items, a.val, a.seed)
    log(f'{len(items)} images: {len(tr)} training, {len(va)} validation; per class ' +
        ', '.join(f'{c} {sum(it["label"] == k for it in items)}' for k, c in enumerate(CLASSES)))
    gain = a.gain or choose_gain(tr)
    PX, PY, GX, GY = samples(tr, gain)
    vPX, vPY, vGX, vGY = samples(va, gain)
    log(f'input gain {gain}; {len(PX)} training patches, {len(GX)} training frames')

    nets = {}
    for tag, spec, ncls, X, Y, vX, vY in (('patch', ref.PATCH_NET, ref.PATCH_CLASSES, PX, PY, vPX, vPY),
                                          ('global', ref.GLOBAL_NET, ref.GLOBAL_CLASSES, GX, GY, vGX, vGY)):
        if len(X) == 0 or len(set(Y.tolist())) < 2:
            raise SystemExit(f'{tag} network: needs at least two classes in the training set')
        net = build(spec, ncls)
        log(f'{tag} network: float training')
        fit(net, X, Y, a.epochs, a.lr, rng, log, tag)
        calibrate_bn(net, X)
        net.fold()
        net.qat = True
        log(f'{tag} network: quantization-aware fine-tuning')
        fit(net, X, Y, a.qat_epochs, a.lr / 10, rng, log, tag)
        intnet, unit = to_int(net, spec, ncls, X[rng.permutation(len(X))[:a.profile]])
        if len(vX):
            fa = float(np.mean(predict_float(net, vX).argmax(1) == vY))
            il = int_logits(intnet, vX)
            ia = float(np.mean(il.argmax(1) == vY))
            # Agreement of the fake-quantized float model with the integer
            # model shows that the two arithmetics match.
            ag = float(np.mean(il.argmax(1) == predict_float(net, vX).argmax(1)))
            log(f'{tag} network, validation: float (quantized) {fa:.1%}, integer {ia:.1%}, '
                f'agreement {ag:.1%}')
        nets[tag] = (intnet, unit)

    model = {'gain': gain, 'patch': nets['patch'][0], 'global': nets['global'][0],
             'thr_patch': [0, 40, 40, 40], 'thr_global': [0, 60, 60]}
    tune_on = va if va else tr
    tp, tg, s = tune_thresholds(model, tune_on, nets['patch'][1], nets['global'][1])
    model['thr_patch'], model['thr_global'] = tp, tg
    log(f'thresholds: patch {tp}, global {tg} (mean class accuracy {s:.1%} on '
        f'{"validation" if va else "training"} images)')
    log('validation verdicts (integer reference):' if va else 'training verdicts (integer reference):')
    metrics = evaluate(model, tune_on, log)
    nbytes = model_bytes(model)
    log(f'model size {nbytes} bytes (weights, biases, multipliers, shifts, checksums)')

    note = f'inspect_train.py, {len(tr)} training images from {os.path.basename(os.path.normpath(a.data))}'
    ref.save_model(model, a.out, note)
    metrics.update(gain=gain, thr_patch=tp, thr_global=tg, bytes=nbytes, train_images=len(tr),
                   val_images=len(va), seconds=round(time.time() - t0, 1))
    base = os.path.splitext(a.out)[0]
    with open(base + '.json', 'w', encoding='utf-8', newline='\n') as f:
        json.dump(metrics, f, indent=1)
    with open(base + '.log', 'w', encoding='utf-8', newline='\n') as f:
        f.write('\n'.join(lines) + '\n')
    if a.headers:
        ref.write_headers(model, a.headers, 0, os.path.basename(a.out))
        log(f'headers written to {a.headers}')
    log(f'saved {a.out} in {time.time() - t0:.0f} s')


def cmd_eval(a):
    model = ref.load_model(a.model)
    items = read_dataset(a.data)
    print(f'{a.model}: {model.get("note", "")}; {len(items)} images')
    evaluate(model, items, print)


# ---------------------------------------------------------- synthetic data

def synth_frame(label, rng):
    """A synthetic layer image and the mask of its defect, for testing the
    pipeline only."""
    H, W = ref.WIN_H, ref.WIN_W
    yy, xx = np.mgrid[0:H, 0:W]
    pitch = rng.uniform(3.5, 5.0)
    ang = rng.choice([1, -1])
    phase = ((xx + ang * yy) / pitch) % 1.0
    duty = 0.55
    defect = np.zeros((H, W), bool)
    x0, y0 = rng.integers(10, 60), rng.integers(10, 50)
    x1, y1 = rng.integers(W - 60, W - 10), rng.integers(H - 50, H - 10)
    part = (xx >= x0) & (xx < x1) & (yy >= y0) & (yy < y1)
    gap_x = rng.integers(x0 + 60, x1 - 60)
    part &= ~((xx >= gap_x) & (xx < gap_x + 24))              # two islands
    rx, ry = rng.integers(x0, max(x0 + 1, x1 - 120)), rng.integers(y0, max(y0 + 1, y1 - 100))
    region = (xx >= rx) & (xx < rx + 120) & (yy >= ry) & (yy < ry + 100) & part
    d = np.full((H, W), duty)
    if label == 2:
        d[region] = 0.85
    elif label == 3:
        d[region] = 0.25
    line = phase < d
    img = np.where(part, np.where(line, 150.0, 105.0), 45.0)
    if label in (2, 3):
        defect = region
    if label == 3:
        img[region & (rng.random((H, W)) < 0.15)] = 60.0      # missing segments
    if label == 1:
        for _ in range(rng.integers(5, 12)):
            yl = rng.integers(y0, y1)
            t = np.linspace(0, 1, 60)
            xs = (gap_x - 4 + t * 32).astype(int)
            ys = np.clip((yl + rng.uniform(-8, 8) * t).astype(int), 0, H - 1)
            img[ys, np.clip(xs, 0, W - 1)] = 170.0
            defect[np.clip(ys, 0, H - 1), np.clip(xs, 0, W - 1)] = True
        defect = np.zeros((H, W), bool) | (np.abs(xx - gap_x - 12) < 18) & (yy >= y0) & (yy < y1)
    if label == 4:
        cx, cy = (x0, y0) if rng.random() < 0.5 else (x1, y1)
        r = np.hypot(xx - cx, yy - cy)
        lift = np.clip(1 - r / rng.uniform(60, 110), 0, 1) * part
        img += 70 * lift
    if label == 5:
        split_y = rng.integers(y0 + 30, y1 - 30)
        sh = int(rng.choice([-1, 1]) * rng.integers(12, 30))
        top = yy < split_y
        img[top] = np.roll(img, sh, axis=1)[top]
    img += rng.normal(0, 6, (H, W))
    img = img * rng.uniform(0.85, 1.15) + rng.uniform(-15, 15)
    return np.clip(img, 0, 255).astype(np.uint8), defect


def cmd_synth(a):
    from PIL import Image
    rng = np.random.default_rng(a.seed)
    os.makedirs(a.out, exist_ok=True)
    rows = []
    for label, name in enumerate(CLASSES):
        for k in range(a.per_class):
            img, defect = synth_frame(label, rng)
            fn = f'{name}_{k:04d}.png'
            Image.fromarray(img).save(os.path.join(a.out, fn))
            pm = ''
            if label in (1, 2, 3):
                bits = []
                for i in range(ref.NPATCH):
                    py, px = ref.PATCH_Y[i // 5], ref.PATCH_X[i % 5]
                    frac = defect[py:py + ref.PATCH, px:px + ref.PATCH].mean()
                    bits.append('1' if frac > 0.1 else '0')
                pm = ''.join(bits)
            rows.append((fn, name, pm))
    with open(os.path.join(a.out, 'labels.csv'), 'w', encoding='utf-8', newline='') as f:
        w = csv.writer(f, lineterminator='\n')
        w.writerow(['image', 'label', 'patches'])
        w.writerows(rows)
    print(f'wrote {len(rows)} synthetic images to {a.out}')


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    sub = ap.add_subparsers(dest='cmd', required=True)
    t = sub.add_parser('train')
    t.add_argument('--data', required=True)
    t.add_argument('--out', required=True, help='model file (.npz); .json and .log are written next to it')
    t.add_argument('--epochs', type=int, default=40)
    t.add_argument('--qat-epochs', type=int, default=10)
    t.add_argument('--lr', type=float, default=3e-3)
    t.add_argument('--val', type=float, default=0.2, help='fraction of images kept for validation')
    t.add_argument('--gain', type=int, default=0, help='input gain; 0 chooses it from the data')
    t.add_argument('--profile', type=int, default=400, help='patches used to profile the range bounds')
    t.add_argument('--headers', help='also write inspect_model.h and inspect_golden.h here')
    t.add_argument('--seed', type=int, default=0)
    e = sub.add_parser('eval')
    e.add_argument('--data', required=True)
    e.add_argument('--model', required=True)
    s = sub.add_parser('synth')
    s.add_argument('--out', required=True)
    s.add_argument('--per-class', type=int, default=60)
    s.add_argument('--seed', type=int, default=0)
    a = ap.parse_args()
    {'train': cmd_train, 'eval': cmd_eval, 'synth': cmd_synth}[a.cmd](a)


if __name__ == '__main__':
    main()
