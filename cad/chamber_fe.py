"""Finite-element checks of the printer for trade study 05 and the chamber wall.

Builds a CalculiX model of the printer as it would launch, runs it, and
prints the results:

  LC0  the chamber under one atmosphere (vacuum inside), wall stress and
       deflection at the viewport (trade study 06's 0.25 mm limit);
  LC1  fixed-base modes and effective masses (no mode below 40 Hz);
  LC2  quasi-static 10 g axial, 18.8 g in X and in Y (rideshare, 20-60 kg);
  LC3  random vibration: for each direction, the 3-sigma Miles load at the
       mode with the largest effective mass in that direction, from the
       larger of the rideshare (MPE + 3 dB) and GEVS component
       (qualification, mass-reduced) spectra, Q = 10 and Q = 20;

with margins of safety MS = allowable / (FS x stress) - 1, FS 2.0 on yield
and 2.6 on ultimate (GEVS, qualification by analysis only).

The model is an idealisation of the CAD skeleton (cad/printer_skeleton.py),
with the same dimensions:

- chamber walls and ribs: 8-node shells on the mid-surfaces, 5 mm;
- frame: 2020 extrusion as beams with a pipe section of the same area and
  bending inertia (Misumi HFS5-2020: 183 mm^2, 7,420 mm^4);
- the frame stands on four G10 standoffs on the chamber floor;
- everything else is a point mass where it is mounted, with launch locks
  assumed (the bed and gantry carried by the frame);
- the chamber is fixed at four mounting feet under the floor corners.

The viewport bore and the feedthrough holes are not modelled.

Usage: python cad/chamber_fe.py [workdir]
The CalculiX solver is found from the CCX environment variable, or `ccx` on
the PATH. Design variants are set from the environment: FE_LID_T (lid
thickness, mm, default 5), FE_RIB_H (rib depth, default 15), FE_STANDOFF_D
(G10 standoff diameter, default 20), FE_FEET (corner: square patches at the
floor corners, the default; standoff: the feet directly under the standoffs),
FE_FOOT_W (side of a corner foot, measured from the wall's mid-surface,
default 20 mm),
FE_FRAME_MAT (AL6063 or AL6061,
for the frame's allowables; default AL6063); FE_CASES picks the cases to run
(default lc0,lc1,lc2,lc3).
"""
import math, os, re, shutil, subprocess, sys

# ---------------------------------------------------------------- geometry (mm)
# From the CAD skeleton: frame 240 x 240 x 260, chamber 310 x 310 x 386 outside,
# 5 mm walls, 58 mm from frame to wall above and below, 30 mm at the sides.
FRAME_X, FRAME_H, EXT = 240.0, 260.0, 20.0
WALL = 5.0
CH_IN_XY, CH_CLR_Z = 300.0, 58.0
RIB_H, RIB_T = float(os.environ.get('FE_RIB_H', 15)), 5.0
LID_T = float(os.environ.get('FE_LID_T', WALL))
SO_D = float(os.environ.get('FE_STANDOFF_D', 20))
FRAME_MAT = os.environ.get('FE_FRAME_MAT', 'AL6063')   # or AL6061: the 2020 alloy is not chosen
CASES = os.environ.get('FE_CASES', 'lc0,lc1,lc2,lc3').split(',')
HX = (CH_IN_XY + WALL) / 2                    # wall mid-surface, +-152.5
Z_FLOOR = -CH_CLR_Z - WALL / 2                # -60.5
Z_LID = FRAME_H + CH_CLR_Z + LID_T / 2        # 320.5 for a 5 mm lid
Z_RIB = FRAME_H / 2                           # side ribs at mid height
Y_LIDRIB = (CH_IN_XY + 2 * WALL) / 4          # lid ribs at +-77.5
POST = FRAME_X / 2 - EXT / 2                  # post centre lines, +-110
FOOT = float(os.environ.get('FE_FOOT_W', 20))  # mounting foot patch, from each floor corner
FEET_AT = os.environ.get('FE_FEET', 'corner')  # or 'standoff': the feet directly under the standoffs
FOOT_HALF = 10.7                              # half-width of a foot under a standoff (one grid step)
SIZE = 10.0                                   # target element size

# ---------------------------------------------------------------- materials (N, mm, t, MPa)
# Allowables: 6061-T6 minimum 240/290 MPa (typical 276/310); 6063-T5 minimum
# 97/140 MPa, taken for the 2020 frame since its alloy is not chosen;
# G10 E 17 GPa, strength 240 MPa (low end of distributor ranges), no yield.
MATS = {
    'AL6061': dict(E=68900.0, nu=0.33, rho=2.70e-9, fy=240.0, fu=290.0),
    'AL6063': dict(E=68900.0, nu=0.33, rho=2.70e-9, fy=97.0, fu=140.0),
    'G10':    dict(E=17000.0, nu=0.12, rho=1.85e-9, fy=None, fu=240.0),
}
FS_Y, FS_U = 2.0, 2.6
G = 9810.0                                    # mm/s^2

# Mass carried by the chamber walls but not part of them (kg): heaters,
# insulation and wiring 1.0, cooling loop tubing 0.5 (trade study 06).
SMEAR_KG = 1.5

def grid(breaks, size=SIZE):
    """Coordinates through every break, at about `size`, with midside points (2n+1)."""
    pts = [breaks[0]]
    for a, b in zip(breaks, breaks[1:]):
        n = max(1, round((b - a) / size))
        for i in range(1, 2 * n + 1):
            pts.append(a + (b - a) * i / (2 * n))
    return pts

XY = grid([-HX, -POST, -Y_LIDRIB, 0.0, Y_LIDRIB, POST, HX])   # nodes under the standoffs
ZS = grid([Z_FLOOR, 0.0, Z_RIB, Z_LID])

class Model:
    def __init__(self):
        self.nodes, self.key = [], {}
        self.els = {}          # elset -> list of (type, nodes)
        self.nsets = {}
        self.masses = []       # (node, kg)

    def node(self, x, y, z):
        k = (round(x, 4), round(y, 4), round(z, 4))
        if k not in self.key:
            self.nodes.append(k)
            self.key[k] = len(self.nodes)
        return self.key[k]

    def add(self, elset, etype, conn):
        self.els.setdefault(elset, []).append((etype, conn))

    def shell(self, elset, us, vs, f, outward=None):
        """S8R patch over parameter grids us, vs (odd lengths); f(u, v) -> xyz.
        With `outward`, the element normals are made to point that way."""
        p0, pu, pv = f(us[0], vs[0]), f(us[2], vs[0]), f(us[0], vs[2])
        a = [pu[k] - p0[k] for k in range(3)]
        b = [pv[k] - p0[k] for k in range(3)]
        n = (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
        flip = outward is not None and sum(n[k] * outward[k] for k in range(3)) < 0
        for i in range(0, len(us) - 2, 2):
            for j in range(0, len(vs) - 2, 2):
                c = lambda a, b: self.node(*f(us[a], vs[b]))
                conn = [c(i, j), c(i + 2, j), c(i + 2, j + 2), c(i, j + 2),
                        c(i + 1, j), c(i + 2, j + 1), c(i + 1, j + 2), c(i, j + 1)]
                if flip:   # reverse the loop: corners 1 4 3 2, midsides 8 7 6 5
                    conn = [conn[0], conn[3], conn[2], conn[1], conn[7], conn[6], conn[5], conn[4]]
                self.add(elset, 'S8R', conn)

    def beam(self, elset, a, b, n):
        """B32R beam from a to b in n elements."""
        pts = [tuple(a[k] + (b[k] - a[k]) * i / (2 * n) for k in range(3)) for i in range(2 * n + 1)]
        ids = [self.node(*p) for p in pts]
        for i in range(0, 2 * n, 2):
            self.add(elset, 'B32R', [ids[i], ids[i + 1], ids[i + 2]])
        return ids

def build():
    m = Model()
    # Chamber walls, normals outward
    m.shell('WALL', XY, ZS, lambda u, z: (HX, u, z), (1, 0, 0))
    m.shell('WALL', XY, ZS, lambda u, z: (-HX, u, z), (-1, 0, 0))
    m.shell('WALL', XY, ZS, lambda u, z: (u, HX, z), (0, 1, 0))
    m.shell('WALL', XY, ZS, lambda u, z: (u, -HX, z), (0, -1, 0))
    m.shell('LID', XY, XY, lambda x, y: (x, y, Z_LID), (0, 0, 1))
    m.shell('FLOOR', XY, XY, lambda x, y: (x, y, Z_FLOOR), (0, 0, -1))
    # Ribs: around the side walls at mid height, and two across the lid
    depth = [0.0, (WALL / 2 + RIB_H) / 2, WALL / 2 + RIB_H]
    for s in (1, -1):
        m.shell('RIB', XY, depth, lambda u, d, s=s: (s * (HX + d), u, Z_RIB))
        m.shell('RIB', XY, depth, lambda u, d, s=s: (u, s * (HX + d), Z_RIB))
        m.shell('RIB', XY, depth, lambda x, d, s=s: (x, s * Y_LIDRIB, Z_LID + d))
    # Frame: posts, base and top bars (centre lines), on G10 standoffs
    zb, zt = EXT / 2, FRAME_H - EXT / 2
    for sx in (1, -1):
        for sy in (1, -1):
            m.beam('POST', (sx * POST, sy * POST, 0.0), (sx * POST, sy * POST, FRAME_H), 13)
            m.beam('STANDOFF', (sx * POST, sy * POST, Z_FLOOR), (sx * POST, sy * POST, 0.0), 3)
    for z in (zb, zt):
        for s in (1, -1):
            m.beam('BARX', (-POST, s * POST, z), (POST, s * POST, z), 11)
            m.beam('BARY', (s * POST, -POST, z), (s * POST, POST, z), 11)
    # Point masses (kg), launch locks assumed
    near = lambda x, y, z: min(m.key, key=lambda k: (k[0] - x) ** 2 + (k[1] - y) ** 2 + (k[2] - z) ** 2)
    def mass(kg, x, y, z, grp):
        m.masses.append((m.key[near(x, y, z)], kg, grp))
    for sx in (1, -1):
        mass(0.3 + 0.04, sx * POST, POST, zt, 'F')          # motors A, B with cold blocks
        for sy in (1, -1):
            mass(1.3 / 4, sx * POST, sy * POST, zt, 'F')    # gantry, rails, carriage, hot end
            mass(0.7 / 4, sx * POST, sy * POST, 55.0, 'F')  # bed and Z screw, locked to the posts
    mass(0.34, 0.0, POST, zb, 'F')                          # Z motor with cold block
    mass(0.42 + 0.05, 0.0, 0.0, Z_LID, 'C')                 # viewport and layer camera
    mass(0.5, -HX, HX / 2.5, FRAME_H / 4, 'C')              # electrical feedthrough
    mass(0.5, -HX, -HX / 2.5, FRAME_H / 4, 'C')             # fluid loop feedthrough
    mass(0.3, HX, 0.0, FRAME_H / 2 - 30, 'C')               # extruder motor, outside
    for y in (-60, 0, 60):
        mass(2.0 / 3, y, -HX, FRAME_H / 2 - 40, 'C')        # electronics box, on the -Y wall
    # Sets
    if FEET_AT == 'standoff':
        m.nsets['FEET'] = [i for (x, y, z), i in m.key.items() if abs(z - Z_FLOOR) < 1e-6
                           and abs(abs(x) - POST) <= FOOT_HALF and abs(abs(y) - POST) <= FOOT_HALF]
    else:
        m.nsets['FEET'] = [i for (x, y, z), i in m.key.items()
                           if abs(z - Z_FLOOR) < 1e-6 and abs(x) >= HX - FOOT - 1e-6 and abs(y) >= HX - FOOT - 1e-6]
    m.nsets['VP'] = [m.key[near(0, 0, Z_LID)]]
    m.nsets['SOB'] = [m.key[(round(sx * POST, 4), round(sy * POST, 4), round(Z_FLOOR, 4))]
                      for sx in (1, -1) for sy in (1, -1)]      # standoff feet on the floor
    return m

CHAMBER_SETS = ('WALL', 'LID', 'FLOOR', 'RIB')
FRAME_SETS = ('POST', 'BARX', 'BARY', 'STANDOFF')

def write_inp(m, path, step, sets=CHAMBER_SETS + FRAME_SETS, groups='FC', boundary='FEET', extra=()):
    """The model, or the part of it in `sets` with the point masses of `groups`,
    plus `extra` point masses (node, kg); fixed at the node set `boundary`."""
    walls = [x for x in CHAMBER_SETS if x in sets]
    out = ['*HEADING', 'Printer chamber and frame, ' + step]
    out.append('*NODE, NSET=NALL')
    out += ['%d, %.6f, %.6f, %.6f' % (i + 1, *xyz) for i, xyz in enumerate(m.nodes)]
    eid = 0
    for name, els in m.els.items():
        if name not in sets:
            continue
        for etype in sorted({t for t, _ in els}):
            out.append('*ELEMENT, TYPE=%s, ELSET=%s' % (etype, name))
            for t, conn in els:
                if t == etype:
                    eid += 1
                    out.append('%d, %s' % (eid, ', '.join(map(str, conn))))
    # point masses
    out.append('*ELEMENT, TYPE=MASS, ELSET=PM')
    pm = []
    for n, kg in [(n, kg) for n, kg, g in m.masses if g in groups] + list(extra):
        eid += 1
        pm.append((eid, kg))
        out.append('%d, %d' % (eid, n))
    for eidm, kg in pm:
        out.append('*ELSET, ELSET=PM%d' % eidm)
        out.append(str(eidm))
        out.append('*MASS, ELSET=PM%d' % eidm)
        out.append('%.6e' % (kg * 1e-3))
    for k, ids in m.nsets.items():
        out.append('*NSET, NSET=%s' % k)
        out += [', '.join(map(str, ids[i:i + 12])) for i in range(0, len(ids), 12)]
    # materials: walls carry the smeared mass
    wall_vol = wall_volume(m)
    for name, p in MATS.items():
        out += ['*MATERIAL, NAME=%s' % name, '*ELASTIC', '%g, %g' % (p['E'], p['nu']),
                '*DENSITY', '%g' % p['rho']]
    rho_w = MATS['AL6061']['rho'] + SMEAR_KG * 1e-3 / wall_vol
    out += ['*MATERIAL, NAME=AL6061W', '*ELASTIC', '%g, %g' % (MATS['AL6061']['E'], MATS['AL6061']['nu']),
            '*DENSITY', '%g' % rho_w]
    for s in walls:
        out += ['*SHELL SECTION, ELSET=%s, MATERIAL=AL6061W' % s, '%g' % (LID_T if s == 'LID' else WALL)]
    # 2020: pipe with the same A and I. ro^2 + ri^2 = 4I/A, ro^2 - ri^2 = A/pi
    A, I = 183.0, 7420.0
    ro = math.sqrt((4 * I / A + A / math.pi) / 2)
    ri = math.sqrt((4 * I / A - A / math.pi) / 2)
    for s, d in (('POST', '1., 0., 0.'), ('BARX', '0., 0., 1.'), ('BARY', '0., 0., 1.')):
        if s in sets:
            out += ['*BEAM SECTION, ELSET=%s, MATERIAL=AL6063, SECTION=PIPE' % s, '%g, %g' % (ro, ro - ri), d]
    # G10 standoffs: 20 mm diameter rod (assumption until chosen)
    if 'STANDOFF' in sets:
        out += ['*BEAM SECTION, ELSET=STANDOFF, MATERIAL=G10, SECTION=CIRC', '%g' % (SO_D / 2), '1., 0., 0.']
    out += ['*ELSET, ELSET=ESTR', ', '.join(sets)]
    for name, part in (('ECH', CHAMBER_SETS), ('EFR', FRAME_SETS)):
        if all(x in sets for x in part):
            out += ['*ELSET, ELSET=%s' % name, ', '.join(part)]
    out += ['*BOUNDARY', '%s, 1, 6' % boundary]
    return out, eid

def wall_volume(m):
    # area of all shell elements x thickness, from corner nodes (quads, planar)
    v = 0.0
    xyz = m.nodes
    for name in CHAMBER_SETS:
        for _, c in m.els.get(name, []):
            p = [xyz[i - 1] for i in c[:4]]
            a = [p[1][k] - p[0][k] for k in range(3)]
            b = [p[3][k] - p[0][k] for k in range(3)]
            cr = (a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0])
            v += math.sqrt(sum(x * x for x in cr)) * (LID_T if name == 'LID' else WALL)
    return v

def run_ccx(job, wd):
    ccx = os.environ.get('CCX') or shutil.which('ccx') or shutil.which('ccx.exe')
    if not ccx:
        sys.exit('CalculiX (ccx) not found: set CCX or put ccx on the PATH')
    r = subprocess.run([ccx, '-i', job], cwd=wd, capture_output=True, text=True)
    if r.returncode != 0 or 'ERROR' in r.stdout:
        print(r.stdout[-3000:]); sys.exit('ccx failed on ' + job)
    return open(os.path.join(wd, job + '.dat')).read()

def parse_stress(dat):
    """Max von Mises per element number, from *EL PRINT S blocks."""
    vm = {}
    for line in dat.splitlines():
        f = line.split()
        if len(f) in (8, 9):        # shells add the name of their expanded part
            try:
                e = int(f[0]); s = list(map(float, f[2:8]))
            except ValueError:
                continue
            sx, sy, sz, txy, txz, tyz = s
            v = math.sqrt(0.5 * ((sx - sy) ** 2 + (sy - sz) ** 2 + (sz - sx) ** 2) + 3 * (txy ** 2 + txz ** 2 + tyz ** 2))
            vm[e] = max(vm.get(e, 0.0), v)
    return vm

def elsets_by_id(m):
    ids, eid = {}, 0
    for name, els in m.els.items():
        for etype in sorted({t for t, _ in els}):
            for t, _ in els:
                if t == etype:
                    eid += 1
                    ids[eid] = name
    return ids

GROUP = {'WALL': 'chamber', 'LID': 'chamber', 'FLOOR': 'chamber', 'RIB': 'chamber',
         'POST': 'frame', 'BARX': 'frame', 'BARY': 'frame', 'STANDOFF': 'standoffs'}
GMAT = {'chamber': 'AL6061', 'frame': FRAME_MAT, 'standoffs': 'G10'}

def margins(vm, ids):
    res = {}
    for e, v in vm.items():
        g = GROUP.get(ids.get(e))
        if g and v > res.get(g, 0.0):
            res[g] = v
    rows = []
    for g, s in sorted(res.items()):
        p = MATS[GMAT[g]]
        my = p['fy'] / (FS_Y * s) - 1 if p['fy'] else None
        mu = p['fu'] / (FS_U * s) - 1
        rows.append((g, s, my, mu))
    return rows

def show(title, rows):
    print(title)
    for g, s, my, mu in rows:
        print('  %-10s max von Mises %7.1f MPa   MS yield %s   MS ultimate %+.2f' %
              (g, s, ('%+.2f' % my) if my is not None else '  n/a', mu))

# ------------------------------------------------------------- spectra (g^2/Hz)
def loglog(f, pts):
    for (f1, a1), (f2, a2) in zip(pts, pts[1:]):
        if f1 <= f <= f2:
            return a1 * (f / f1) ** (math.log(a2 / a1) / math.log(f2 / f1))
    return pts[0][1] if f < pts[0][0] else pts[-1][1]

def asd_rideshare(f):   # Table 4-6 MPE, +3 dB for protoflight
    return 10 ** 0.3 * loglog(f, [(20, 0.01), (50, 0.015), (700, 0.015), (800, 0.03), (925, 0.03), (2000, 0.00644)])

def asd_gevs(f, w):     # Table 2.4-3 qualification, reduced above 22.7 kg (slopes kept, up to 59 kg)
    k = min(1.0, 22.7 / w)
    return loglog(f, [(20, 0.026 * k), (50, 0.16 * k), (800, 0.16 * k), (2000, 0.026 * k)])

def miles(f, asd, q):
    return math.sqrt(math.pi / 2 * f * q * asd)

def inertia(m, g, vec, gc=None):
    """Step lines for a uniform acceleration along vec: g (in g) on the frame and
    its masses, gc (default g) on the chamber and its masses. Body force on the
    structure, nodal forces on the point masses."""
    gc = g if gc is None else gc
    out = ['*DLOAD', 'EFR, GRAV, %g, %g, %g, %g' % (g * G, *vec), 'ECH, GRAV, %g, %g, %g, %g' % (gc * G, *vec), '*CLOAD']
    per = {}
    for n, kg, grp in m.masses:
        per[n] = per.get(n, 0.0) + kg * (g if grp == 'F' else gc)
    for n, kgg in sorted(per.items()):
        for d in range(3):
            if vec[d]:
                out.append('%d, %d, %.6g' % (n, d + 1, kgg * 1e-3 * G * vec[d]))
    return out

def frame_mass(m):
    kg = sum(k for _, k, g in m.masses if g == 'F')
    A_frame, A_so = 183.0, math.pi * (SO_D / 2) ** 2
    for name, area, rho in (('POST', A_frame, MATS['AL6063']['rho']), ('BARX', A_frame, MATS['AL6063']['rho']),
                            ('BARY', A_frame, MATS['AL6063']['rho']), ('STANDOFF', A_so, MATS['G10']['rho'])):
        for _, c in m.els.get(name, []):
            a, b = m.nodes[c[0] - 1], m.nodes[c[2] - 1]
            kg += math.dist(a, b) * area * rho * 1e3
    return kg

def parse_modes(dat):
    """[(mode, Hz, [effective mass kg in X, Y, Z])] from a *FREQUENCY .dat."""
    freq, eff = {}, {}
    for l in dat.split('P A R T I C I P A T I O N')[0].splitlines():
        f = l.split()
        if len(f) == 5 and f[0].isdigit():
            freq[int(f[0])] = float(f[3])          # cycles/time
    blk = dat.split('E F F E C T I V E   M O D A L   M A S S')
    if len(blk) > 1:
        for l in blk[1].splitlines():
            f = l.split()
            if len(f) == 7 and f[0].isdigit():
                eff[int(f[0])] = [float(x) * 1e3 for x in f[1:4]]   # t -> kg
    return [(k, freq[k], eff.get(k, [0.0, 0.0, 0.0])) for k in sorted(freq)]

def total_mass(m):
    kg = sum(k for _, k, g in m.masses if g == 'C') + frame_mass(m) + SMEAR_KG + wall_volume(m) * MATS['AL6061']['rho'] * 1e3
    return kg

# ------------------------------------------------------------------ main
def main():
    wd = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else 'build_fe')
    os.makedirs(wd, exist_ok=True)
    m = build()
    ids = elsets_by_id(m)
    base, _ = write_inp(m, None, 'model')
    total_kg = total_mass(m)
    print('model: %d nodes, %d elements, %d point masses, mass %.1f kg; lid %g mm, ribs %g mm, standoffs %g mm, frame allowables %s; feet at the %ss' % (
        len(m.nodes), len(ids), len(m.masses), total_kg, LID_T, RIB_H, SO_D, FRAME_MAT, FEET_AT))

    def job(name, steps):
        with open(os.path.join(wd, name + '.inp'), 'w') as fh:
            fh.write('\n'.join(base + steps) + '\n')
        return run_ccx(name, wd)

    # LC0: one atmosphere on every wall, vacuum inside
    walls = ['WALL', 'LID', 'FLOOR']
    if 'lc0' in CASES:
        _lc0(m, ids, job, walls)
    if 'lc1' in CASES:
        _lc1(job)
    if 'lc2' in CASES:
        _lc2(m, ids, job)
    if 'lc3' in CASES:
        _lc3(m, ids, job, wd, total_kg)

def _lc0(m, ids, job, walls):
    dat = job('lc0_pressure', ['*STEP', '*STATIC', '*DLOAD'] + ['%s, P, -0.101325' % s for s in walls] +
              ['*NODE PRINT, NSET=VP', 'U', '*EL PRINT, ELSET=ESTR', 'S', '*END STEP'])
    u = [l.split() for l in dat.splitlines() if re.match(r'\s+%d\s' % m.nsets['VP'][0], l)]
    uz = float(u[-1][3]) if u else float('nan')
    print('\nLC0 one atmosphere: viewport moves %.3f mm along Z (limit 0.25 mm)' % uz)
    show('', margins(parse_stress(dat), ids))

def _lc1(job):
    # LC1: modes
    modes = parse_modes(job('lc1_modes', ['*STEP', '*FREQUENCY', '30', '*END STEP']))
    print('\nLC1 modes (fixed at the feet): first %.1f Hz (limit 40 Hz)' % modes[0][1])
    print('  mode   Hz    effective mass kg  X     Y     Z')
    for k, f, e in modes:
        print('  %3d %7.1f                %6.2f %6.2f %6.2f' % (k, f, *e))

def _lc2(m, ids, job):
    # LC2: quasi-static
    for name, vec, g in (('lc2_axial', (0, 0, -1), 10.0), ('lc2_x', (1, 0, 0), 18.8), ('lc2_y', (0, 1, 0), 18.8)):
        dat = job(name, ['*STEP', '*STATIC'] + inertia(m, g, vec) + ['*EL PRINT, ELSET=ESTR', 'S', '*END STEP'])
        show('\nLC2 %s, %.1f g' % (name[4:], g), margins(parse_stress(dat), ids))

def _lc3(m, ids, job, wd, total_kg):
    # LC3: random. The printer is two subsystems: the frame on its standoffs, and
    # the chamber. Each takes the 3-sigma Miles load of its own dominant mode in
    # each direction, from modal runs of each alone (the frame with the standoff
    # feet fixed; the chamber with the frame's mass at those feet); both loads
    # are applied together, which is conservative.
    def sub(name, text):
        with open(os.path.join(wd, name + '.inp'), 'w') as fh:
            fh.write('\n'.join(text + ['*STEP', '*FREQUENCY', '20', '*END STEP']) + '\n')
        return parse_modes(run_ccx(name, wd))
    fk = frame_mass(m)
    mf = sub('lc3_frame_modes', write_inp(m, None, 'frame', FRAME_SETS, 'F', 'SOB')[0])
    mc = sub('lc3_chamber_modes', write_inp(m, None, 'chamber', CHAMBER_SETS, 'C', 'FEET',
                                            [(n, fk / 4) for n in m.nsets['SOB']])[0])
    print('\nLC3 subsystems: frame on standoffs %.1f kg, first mode %.1f Hz; chamber, first mode %.1f Hz'
          % (fk, mf[0][1], mc[0][1]))
    asd = lambda f: max(asd_rideshare(f), asd_gevs(f, total_kg))
    for q in (10, 20):
        print('\nLC3 random, Q = %d (mass for the GEVS reduction %.1f kg)' % (q, total_kg))
        for d, vec in ((0, (1, 0, 0)), (1, (0, 1, 0)), (2, (0, 0, 1))):
            kf, ff, _ = max(mf, key=lambda t: t[2][d])
            kc, fc, _ = max(mc, key=lambda t: t[2][d])
            gf, gc = 3 * miles(ff, asd(ff), q), 3 * miles(fc, asd(fc), q)
            dat = job('lc3_%s_q%d' % ('xyz'[d], q), ['*STEP', '*STATIC'] + inertia(m, gf, vec, gc) +
                      ['*EL PRINT, ELSET=ESTR', 'S', '*END STEP'])
            show('  %s: frame mode %.1f Hz, %.1f g; chamber mode %.1f Hz, %.1f g' % ('XYZ'[d], ff, gf, fc, gc),
                 margins(parse_stress(dat), ids))

if __name__ == '__main__':
    main()
