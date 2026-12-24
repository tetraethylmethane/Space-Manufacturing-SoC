#!/usr/bin/env python3
# Operation counts, int8 parameter sizes and peak activation memory of the
# layer-inspection networks in doc/model-architecture.md, and run-time
# estimates for a range of cycles per MAC. Run: python3 util/net_budget.py

def net(name, h, w, c, layers, classes, input_in_fb=True):
    macs = params = 0
    peak = 0
    rows = []
    cur = h * w * c  # bytes of the current activation
    for kind, k, s, cout in layers:
        oh, ow = (h + s - 1) // s, (w + s - 1) // s
        if kind == 'conv':
            m = oh * ow * cout * k * k * c
            p = k * k * c * cout + cout
            out = oh * ow * cout
            live = (0 if (input_in_fb and not rows) else cur) + out
        elif kind == 'dwpw':
            dw_out = oh * ow * c
            m = oh * ow * c * k * k + oh * ow * c * cout
            p = k * k * c + c + c * cout + cout
            out = oh * ow * cout
            live = max(cur + dw_out, dw_out + out)
        macs += m; params += p; peak = max(peak, live)
        rows.append((kind, f'{h}x{w}x{c}', f'{oh}x{ow}x{cout}', m, p, live))
        h, w, c, cur = oh, ow, cout, out
    fc_m = c * classes
    macs += fc_m; params += c * classes + classes
    print(f'== {name}')
    for r in rows:
        print(f'  {r[0]:5} {r[1]:>11} -> {r[2]:>10}  MACs {r[3]:>8,}  params {r[4]:>6,}  live {r[5]/1024:5.1f} KB')
    print(f'  GAP + FC {c}->{classes}: MACs {fc_m}')
    print(f'  total MACs {macs:,}  params {params:,} (int8 {params/1024:.1f} KB + int32 biases)  peak act {peak/1024:.1f} KB')
    return macs, params, peak

# A: local texture classes, one 64x64 patch at full resolution, read from the frame buffer.
pa = net('Patch net (stringing, over-, under-extrusion, good)', 64, 64, 1,
         [('conv', 3, 2, 8), ('dwpw', 3, 1, 16), ('dwpw', 3, 2, 32), ('dwpw', 3, 2, 64), ('dwpw', 3, 2, 64)], 4)
# B: global classes on the frame box-averaged 4x to 80x60 (computed while reading the frame buffer).
pb = net('Global net (warping, layer shift, good)', 60, 80, 1,
         [('conv', 3, 2, 8), ('dwpw', 3, 2, 16), ('dwpw', 3, 2, 32), ('dwpw', 3, 2, 64)], 3, input_in_fb=False)

# 20 patches: a full 320x240 window at stride 64; 35: the same at stride 48.
for patches in (9, 16, 20, 35):
    total = patches * pa[0] + pb[0]
    for cpm in (5, 8):
        for mhz in (35, 40, 50):
            t = total * cpm / (mhz * 1e6)
            print(f'{patches:2} patches: {total/1e6:5.2f} M MACs, {cpm} cycles/MAC @ {mhz} MHz -> {t:4.2f} s')
