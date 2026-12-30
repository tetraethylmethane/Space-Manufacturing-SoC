"""Local model of one standoff foot: the chamber floor, its doubler pad and the
G10 standoff, in solid elements, for the launch cases of trade study 05.

The global model (chamber_fe.py) joins each standoff beam to the floor shell at
one node, which overstates the floor stress there. This model replaces that
corner of the floor with solids and loads it in two ways:

- the cut faces of the floor patch move as the global model says they do
  (CalculiX *SUBMODEL, from the global run of the same case);
- the top of the standoff carries the force that the frame puts into it, from
  a run of the frame alone with the standoff feet fixed. No moment is applied
  at the top: the standoff is loaded as a cantilever. The frame's restraint,
  which lowers the moment at the foot, is ignored, so the result errs high.

The pad is machined in one piece with the floor (a boss), so no weld and no
hole through the floor. A central M8 bolt runs down through the standoff into
a helical insert in the pad. The joint is modelled bonded, which is right while
the bolt preload keeps it closed; the script checks that separately.

Usage: python cad/foot_fe.py [workdir]
Needs gmsh (pip install gmsh) and ccx (CCX env var or on the PATH).
Options (environment): FE_PAD_D (pad diameter, default 50 mm), FE_PAD_H (pad
height above the floor, default 12 mm; 0 puts the standoff straight on the
floor), FE_PAD_R (fillet at the pad's base, default 3 mm), FE_FOOT_H (element
size at the foot, default 1.5 mm), FE_FOOT_BOSS (depth of a mounting boss
machined on the floor's underside over the corner foot, default 0: the foot is
a fixed patch of the floor itself; the boss's bottom face is then the fixed
face), FE_FOOT_BOSS_R (fillet where the boss meets the floor, default 3 mm),
FE_FOOT_W as for chamber_fe.py, FE_FOOT_CASES
(default q10,q20), FE_FOOT_CORNERS (default all four, e.g. "++,+-"), and
FE_FEET as for chamber_fe.py (corner or standoff).
The global model is built with the proposed sizes unless FE_LID_T etc. are set.
"""
import math
import os
import sys

for k, v in (('FE_LID_T', '10'), ('FE_RIB_H', '30'), ('FE_STANDOFF_D', '30'), ('FE_FRAME_MAT', 'AL6061')):
    os.environ.setdefault(k, v)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import chamber_fe as fe   # noqa: E402

PAD_D = float(os.environ.get('FE_PAD_D', 50))
PAD_H = float(os.environ.get('FE_PAD_H', 12))
PAD_R = float(os.environ.get('FE_PAD_R', 3))
BOSS_H = float(os.environ.get('FE_FOOT_BOSS', 0))
BOSS_R = float(os.environ.get('FE_FOOT_BOSS_R', 3))
CASES = os.environ.get('FE_FOOT_CASES', 'q10,q20').split(',')
CORNERS = os.environ.get('FE_FOOT_CORNERS', '++,+-,-+,--').split(',')

T = fe.WALL
Z_BOT, Z_TOP = fe.Z_FLOOR - T / 2, fe.Z_FLOOR + T / 2      # floor faces, -63 and -58
Z_PAD = Z_TOP + PAD_H                                      # standoff seat
Z_FIX = Z_BOT - BOSS_H                                     # fixed face of the mounting foot
SO_R = fe.SO_D / 2
BORE_R = 4.5        # clearance for M8 through the standoff
TAP_R, TAP_L = 4.0, 14.0   # M8 helical insert, 1.5D = 12 mm, hole 14 mm deep
CUT_IN, CUT_OUT = 50.0, 145.0   # patch edges (|x|, |y|); the wall's inner face is at 150
H_FINE, H_COARSE, R_FINE = float(os.environ.get('FE_FOOT_H', 1.5)), 6.0, 34.0

# Allowables. The pad is machined with the floor, so the base metal's values
# hold. A welded pad would be limited by the heat-affected zone: the Aluminum
# Design Manual gives 24 ksi (165 MPa) ultimate for welded 6061-T6.
AL_FY, AL_FU, AL_FU_WELD = 240.0, 290.0, 165.0
G10_FU = 240.0
# Bolt: M8 A4-80 (ISO 3506-1, 0.2 % proof 600 MPa), stress area 36.6 mm^2,
# tightened to 70 % of proof; torque scatter +-25 %, so 0.75 x nominal is the
# lowest preload counted on.
BOLT_AS, BOLT_PROOF = 36.6, 600.0
PRELOAD = 0.7 * BOLT_PROOF * BOLT_AS
PRELOAD_MIN = 0.75 * PRELOAD


# ------------------------------------------------------------------ mesh
def mesh(sx, sy):
    """Nodes {id: xyz}, elements [(id, mat, conn10)] of the corner at (sx, sy)."""
    import gmsh
    gmsh.initialize()
    gmsh.option.setNumber('General.Verbosity', 1)
    occ = gmsh.model.occ
    cx, cy = sx * fe.POST, sy * fe.POST
    xs = sorted((sx * CUT_IN, sx * CUT_OUT))
    ys = sorted((sy * CUT_IN, sy * CUT_OUT))
    al = occ.addBox(xs[0], ys[0], Z_BOT, xs[1] - xs[0], ys[1] - ys[0], T)
    if PAD_H > 0:
        pad = occ.addCylinder(cx, cy, Z_TOP, 0, 0, PAD_H, PAD_D / 2)
        (al,), _ = occ.fuse([(3, al)], [(3, pad)])
        al = al[1]
        occ.synchronize()
        if PAD_R > 0:
            r = PAD_D / 2 + 0.1
            edges = [e for _, e in gmsh.model.getEntitiesInBoundingBox(
                cx - r, cy - r, Z_TOP - 0.01, cx + r, cy + r, Z_TOP + 0.01, 1)]
            al = occ.fillet([al], edges, [PAD_R])[0][1]
        tap = occ.addCylinder(cx, cy, Z_PAD - TAP_L, 0, 0, TAP_L, TAP_R)
        al = occ.cut([(3, al)], [(3, tap)])[0][0][1]
    if BOSS_H > 0 and fe.FEET_AT == 'corner':
        # The mounting foot as a boss under the corner, from the foot's inner
        # edge out to the patch's cut, filleted where it meets the floor.
        e = fe.HX - fe.FOOT
        bx = sorted((sx * e, sx * CUT_OUT))
        by = sorted((sy * e, sy * CUT_OUT))
        boss = occ.addBox(bx[0], by[0], Z_FIX, bx[1] - bx[0], by[1] - by[0], BOSS_H)
        (al,), _ = occ.fuse([(3, al)], [(3, boss)])
        al = al[1]
        occ.synchronize()
        if BOSS_R > 0:
            # the two inner edges of the boss at the floor's underside
            edges = []
            for _, ed in gmsh.model.getEntitiesInBoundingBox(min(xs + bx) - 1, min(ys + by) - 1, Z_BOT - 0.01,
                                                             max(xs + bx) + 1, max(ys + by) + 1, Z_BOT + 0.01, 1):
                b0 = gmsh.model.getBoundingBox(1, ed)
                mx, my = (b0[0] + b0[3]) / 2, (b0[1] + b0[4]) / 2
                on_x = abs(abs(mx) - e) < 0.01 and abs(b0[0] - b0[3]) < 0.01
                on_y = abs(abs(my) - e) < 0.01 and abs(b0[1] - b0[4]) < 0.01
                inside = sx * mx >= e - 0.01 and sy * my >= e - 0.01
                if (on_x or on_y) and inside:
                    edges.append(ed)
            al = occ.fillet([al], edges, [BOSS_R])[0][1]
    so = occ.addCylinder(cx, cy, Z_PAD, 0, 0, -Z_PAD, SO_R)
    if PAD_H > 0:
        bore = occ.addCylinder(cx, cy, Z_PAD, 0, 0, -Z_PAD, BORE_R)
        so = occ.cut([(3, so)], [(3, bore)])[0][0][1]
    out, _ = occ.fragment([(3, al)], [(3, so)])
    occ.synchronize()
    # which volume is which: the standoff's centre of mass is above the seat
    mats = {}
    for _, v in out:
        z = occ.getCenterOfMass(3, v)[2]
        mats[v] = 'G10' if z > Z_PAD + 1 else 'AL'
    f = gmsh.model.mesh.field
    b = f.add('Ball')
    f.setNumber(b, 'XCenter', cx); f.setNumber(b, 'YCenter', cy); f.setNumber(b, 'ZCenter', Z_TOP)
    f.setNumber(b, 'Radius', R_FINE); f.setNumber(b, 'Thickness', 25)
    f.setNumber(b, 'VIn', H_FINE); f.setNumber(b, 'VOut', H_COARSE)
    f.setAsBackgroundMesh(b)
    gmsh.option.setNumber('Mesh.MeshSizeExtendFromBoundary', 0)
    gmsh.option.setNumber('Mesh.MeshSizeFromPoints', 0)
    gmsh.option.setNumber('Mesh.MeshSizeFromCurvature', 0)
    gmsh.option.setNumber('Mesh.ElementOrder', 2)
    gmsh.option.setNumber('Mesh.Optimize', 1)
    gmsh.model.mesh.generate(3)
    tags, xyz, _ = gmsh.model.mesh.getNodes()
    nodes = {int(t): tuple(xyz[3 * i:3 * i + 3]) for i, t in enumerate(tags)}
    els = []
    for v, mat in mats.items():
        types, etags, conn = gmsh.model.mesh.getElements(3, v)
        for ty, et, cn in zip(types, etags, conn):
            assert ty == 11, 'expected 10-node tetrahedra'
            for i, e in enumerate(et):
                els.append((int(e), mat, [int(n) for n in cn[10 * i:10 * i + 10]]))
    gmsh.finalize()
    return nodes, [(e, mat, to_ccx(nodes, c)) for e, mat, c in els]


def to_ccx(nodes, c):
    """gmsh tet10 -> CalculiX C3D10 order (midsides 1-2 2-3 3-1 1-4 2-4 3-4),
    found from the midside positions, with a positive volume."""
    p = [nodes[n] for n in c]
    mid = lambda i, j: tuple((p[i][k] + p[j][k]) / 2 for k in range(3))
    def at(q):
        return min(range(4, 10), key=lambda k: sum((p[k][d] - q[d]) ** 2 for d in range(3)))
    a, b_, cc, d = 0, 1, 2, 3
    v = [[p[i][k] - p[a][k] for k in range(3)] for i in (b_, cc, d)]
    det = (v[0][0] * (v[1][1] * v[2][2] - v[1][2] * v[2][1]) - v[0][1] * (v[1][0] * v[2][2] - v[1][2] * v[2][0])
           + v[0][2] * (v[1][0] * v[2][1] - v[1][1] * v[2][0]))
    if det < 0:
        b_, cc = cc, b_
    corners = [a, b_, cc, d]
    pairs = [(corners[0], corners[1]), (corners[1], corners[2]), (corners[2], corners[0]),
             (corners[0], corners[3]), (corners[1], corners[3]), (corners[2], corners[3])]
    return [c[i] for i in corners] + [c[at(mid(i, j))] for i, j in pairs]


# ------------------------------------------------------------------ global runs
def load_cases(m, total_kg, wd):
    """[(name, gf, gc, vec)] for LC3 at each Q asked for, from the subsystem
    modal runs, as chamber_fe does."""
    def sub(name, text):
        with open(os.path.join(wd, name + '.inp'), 'w') as fh:
            fh.write('\n'.join(text + ['*STEP', '*FREQUENCY', '20', '*END STEP']) + '\n')
        return fe.parse_modes(fe.run_ccx(name, wd))
    fk = fe.frame_mass(m)
    mf = sub('g_frame_modes', fe.write_inp(m, None, 'frame', fe.FRAME_SETS, 'F', 'SOB')[0])
    mc = sub('g_chamber_modes', fe.write_inp(m, None, 'chamber', fe.CHAMBER_SETS, 'C', 'FEET',
                                             [(n, fk / 4) for n in m.nsets['SOB']])[0])
    asd = lambda f: max(fe.asd_rideshare(f), fe.asd_gevs(f, total_kg))
    cases = []
    for c in CASES:
        q = int(c[1:])
        for d, vec in ((0, (1, 0, 0)), (1, (0, 1, 0)), (2, (0, 0, 1))):
            ff = max(mf, key=lambda t: t[2][d])[1]
            fc = max(mc, key=lambda t: t[2][d])[1]
            cases.append(('lc3_%s_q%d' % ('xyz'[d], q), 3 * fe.miles(ff, asd(ff), q),
                          3 * fe.miles(fc, asd(fc), q), vec))
    return cases


def global_run(m, name, gf, gc, vec, wd):
    """Whole printer: displacements to the .frd for the submodel."""
    text = fe.write_inp(m, None, name)[0]
    steps = ['*STEP', '*STATIC'] + fe.inertia(m, gf, vec, gc) + ['*NODE FILE', 'U', '*END STEP']
    with open(os.path.join(wd, 'g_' + name + '.inp'), 'w') as fh:
        fh.write('\n'.join(text + steps) + '\n')
    fe.run_ccx('g_' + name, wd)
    return 'g_' + name + '.frd'


def standoff_forces(m, name, gf, vec, wd):
    """{(sx, sy): force the frame puts on the top of that standoff (N)}, from the
    frame alone with the standoff feet fixed."""
    text = fe.write_inp(m, None, 'frame', fe.FRAME_SETS, 'F', 'SOB')[0]
    steps = ['*STEP', '*STATIC', '*DLOAD', 'EFR, GRAV, %g, %g, %g, %g' % (gf * fe.G, *vec), '*CLOAD']
    for n, kg, grp in m.masses:
        if grp == 'F':
            for d in range(3):
                if vec[d]:
                    steps.append('%d, %d, %.6g' % (n, d + 1, kg * 1e-3 * fe.G * gf * vec[d]))
    steps += ['*NODE PRINT, NSET=SOB', 'RF', '*END STEP']
    with open(os.path.join(wd, 'f_' + name + '.inp'), 'w') as fh:
        fh.write('\n'.join(text + steps) + '\n')
    dat = fe.run_ccx('f_' + name, wd)
    rf = {}
    for l in dat.splitlines():
        f = l.split()
        if len(f) == 4 and f[0].isdigit() and int(f[0]) in m.nsets['SOB']:
            rf[int(f[0])] = [float(x) for x in f[1:]]
    out = {}
    for n in m.nsets['SOB']:
        x, y, _ = m.nodes[n - 1]
        out[(1 if x > 0 else -1, 1 if y > 0 else -1)] = [-v for v in rf[n]]   # reaction -> load on the standoff
    return out


# ------------------------------------------------------------------ local runs
def on_foot(dx, dy, ax, ay, tol=0.0):
    """Is a point of the floor's underside on the mounting foot? (dx, dy from
    the standoff's axis; ax, ay mirrored into the + + corner.)"""
    if fe.FEET_AT == 'standoff':
        return abs(dx) <= fe.FOOT_HALF + tol and abs(dy) <= fe.FOOT_HALF + tol
    return ax >= fe.HX - fe.FOOT - tol and ay >= fe.HX - fe.FOOT - tol


def local_inp(nodes, els, sx, sy, frd, force, gf, gc, vec):
    cx, cy = sx * fe.POST, sy * fe.POST
    tol = 1e-4
    cut, foot, top = [], [], []
    for n, (x, y, z) in nodes.items():
        ax, ay = sx * x, sy * y
        if z > -tol and (x - cx) ** 2 + (y - cy) ** 2 <= (SO_R + tol) ** 2:
            top.append(n)
        elif abs(z - Z_FIX) < tol and on_foot(x - cx, y - cy, ax, ay, tol):
            foot.append(n)
        elif z > Z_BOT - tol and min(abs(ax - CUT_IN), abs(ax - CUT_OUT), abs(ay - CUT_IN), abs(ay - CUT_OUT)) < tol:
            # the floor's cut faces; a boss's cut faces are left free (in the
            # global model the boss's region is fixed)
            cut.append(n)
    ref, rot = max(nodes) + 1, max(nodes) + 2
    lines = ['*HEADING', 'Standoff foot %s%s' % ('+-'[sx < 0], '+-'[sy < 0]), '*NODE']
    lines += ['%d, %.6f, %.6f, %.6f' % (n, *p) for n, p in sorted(nodes.items())]
    lines += ['%d, %.6f, %.6f, 0.0' % (ref, cx, cy), '%d, %.6f, %.6f, 0.0' % (rot, cx, cy)]
    for mat in ('AL', 'G10'):
        lines.append('*ELEMENT, TYPE=C3D10, ELSET=E%s' % mat)
        lines += ['%d, %s' % (e, ', '.join(map(str, c))) for e, mt, c in els if mt == mat]
    def nset(name, ids):
        lines.append('*NSET, NSET=%s' % name)
        lines.extend(', '.join(map(str, ids[i:i + 12])) for i in range(0, len(ids), 12))
    nset('CUT', cut); nset('FOOTB', foot); nset('TOP', top)
    al, g10 = fe.MATS['AL6061'], fe.MATS['G10']
    lines += ['*MATERIAL, NAME=AL', '*ELASTIC', '%g, %g' % (al['E'], al['nu']), '*DENSITY', '%g' % al['rho'],
              '*MATERIAL, NAME=G10', '*ELASTIC', '%g, %g' % (g10['E'], g10['nu']), '*DENSITY', '%g' % g10['rho'],
              '*SOLID SECTION, ELSET=EAL, MATERIAL=AL', '*SOLID SECTION, ELSET=EG10, MATERIAL=G10',
              '*RIGID BODY, NSET=TOP, REF NODE=%d, ROT NODE=%d' % (ref, rot),
              '*SUBMODEL, TYPE=NODE, INPUT=%s' % frd, 'CUT',
              '*STEP', '*STATIC', '*BOUNDARY, SUBMODEL, STEP=1', 'CUT, 1, 3',
              '*BOUNDARY', 'FOOTB, 1, 3',
              '*CLOAD'] + ['%d, %d, %.6g' % (ref, d + 1, force[d]) for d in range(3)] + [
              '*DLOAD', 'EAL, GRAV, %g, %g, %g, %g' % (gc * fe.G, *vec),
              'EG10, GRAV, %g, %g, %g, %g' % (gf * fe.G, *vec),
              '*EL PRINT, ELSET=EAL', 'S', '*EL PRINT, ELSET=EG10', 'S', '*END STEP']
    return lines, len(cut), len(foot), len(top)


def centroids(nodes, els):
    return {e: tuple(sum(nodes[n][k] for n in c[:4]) / 4 for k in range(3)) for e, _, c in els}


def peaks(dat, nodes, els, sx, sy):
    """Peak von Mises in the floor plate, the pad and the standoff. Elements
    within 2 mm of the edge of the standoff's seat are left out: a bonded edge
    between two materials is a singularity, and the real seat is a contact."""
    vm = fe.parse_stress(dat)
    cen = centroids(nodes, els)
    mat = {e: mt for e, mt, _ in els}
    cx, cy = sx * fe.POST, sy * fe.POST
    best = {}
    for e, v in vm.items():
        x, y, z = cen[e]
        r = math.hypot(x - cx, y - cy)
        if math.hypot(r - SO_R, z - Z_PAD) < 2.0:
            continue
        ax, ay = sx * x, sy * y
        if mat[e] == 'G10':
            part = 'standoff'
        elif z < Z_FIX + 3 and near_foot_edge(x - cx, y - cy, ax, ay):
            part = 'foot edge'   # edge of the fixed mounting face: a singularity of the support
        elif z < Z_BOT:
            part = 'boss'
        else:
            part = 'floor' if z < Z_TOP else 'pad'
        if v > best.get(part, (0,))[0]:
            best[part] = (v, r, z)
    return best


def near_foot_edge(dx, dy, ax, ay, band=3.0):
    if fe.FEET_AT == 'standoff':
        h = fe.FOOT_HALF
        return max(abs(dx), abs(dy)) < h + band and max(abs(dx), abs(dy)) > h - band
    e = fe.HX - fe.FOOT
    return ax > e - band and ay > e - band and (ax < e + band or ay < e + band)


def bolt_check(force, gf, vec):
    """Seat of the standoff on the pad: the moment there with the standoff as a
    cantilever, and the preload that keeps the seat closed."""
    L = 0.0 - Z_PAD
    so_kg = fe.MATS['G10']['rho'] * 1e3 * math.pi * (SO_R ** 2 - BORE_R ** 2) * L
    F = [force[d] + so_kg * 1e-3 * fe.G * gf * vec[d] for d in range(3)]   # at the seat
    V = math.hypot(F[0], F[1])
    M = V * L + so_kg * 1e-3 * fe.G * gf * math.hypot(vec[0], vec[1]) * L / 2
    A = math.pi * (SO_R ** 2 - BORE_R ** 2)
    I = math.pi / 4 * (SO_R ** 4 - BORE_R ** 4)
    N_up = max(0.0, F[2])          # pulls the standoff off the pad
    need = M * SO_R * A / I + N_up   # edge of the seat just stays in contact
    return dict(V=V, M=M, N=F[2], need=need, ms_sep=PRELOAD_MIN / need - 1,
                bolt_max=PRELOAD * 1.25 + N_up, bearing=PRELOAD * 1.25 / A + M * SO_R / I)


def main():
    wd = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else 'build_foot')
    os.makedirs(wd, exist_ok=True)
    m = fe.build()
    total = fe.total_mass(m)
    print('foot: pad %s, standoff %g mm G10 %g mm long; global model %.1f kg, feet at the %ss' % (
        ('%g mm dia x %g mm, fillet %g mm, machined with the floor' % (PAD_D, PAD_H, PAD_R)) if PAD_H > 0
        else 'none, standoff on the 5 mm floor', fe.SO_D, -Z_PAD, total, fe.FEET_AT))
    if fe.FEET_AT == 'corner':
        print('mounting foot: %g mm square from the wall%s' % (
            fe.FOOT, (', a boss %g mm deep under the floor, fillet %g mm' % (BOSS_H, BOSS_R)) if BOSS_H > 0
            else ', a fixed patch of the floor'))
    meshes = {}
    for c in CORNERS:
        sx, sy = (1 if c[0] == '+' else -1), (1 if c[1] == '+' else -1)
        meshes[(sx, sy)] = mesh(sx, sy)
    n0, e0 = meshes[next(iter(meshes))]
    print('local mesh: %d nodes, %d tetrahedra (10-node), %.1f mm at the foot' % (len(n0), len(e0), H_FINE))
    worst = {}
    for name, gf, gc, vec in load_cases(m, total, wd):
        frd = global_run(m, name, gf, gc, vec, wd)
        forces = standoff_forces(m, name, gf, vec, wd)
        print('\n%s: frame %.1f g, chamber %.1f g' % (name, gf, gc))
        for (sx, sy), (nodes, els) in meshes.items():
            job = 'l_%s_%s%s' % (name, '+-'[sx < 0], '+-'[sy < 0])
            lines, ncut, nfoot, ntop = local_inp(nodes, els, sx, sy, frd, forces[(sx, sy)], gf, gc, vec)
            with open(os.path.join(wd, job + '.inp'), 'w') as fh:
                fh.write('\n'.join(lines) + '\n')
            pk = peaks(fe.run_ccx(job, wd), nodes, els, sx, sy)
            b = bolt_check(forces[(sx, sy)], gf, vec)
            f = forces[(sx, sy)]
            print('  corner %s%s: load on standoff top %6.0f %6.0f %6.0f N; seat moment %5.1f N m' % (
                '+-'[sx < 0], '+-'[sy < 0], f[0], f[1], f[2], b['M'] / 1e3))
            for part in ('floor', 'pad', 'boss', 'standoff', 'foot edge'):
                if part in pk:
                    v, r, z = pk[part]
                    fu = G10_FU if part == 'standoff' else AL_FU
                    ms_u = fu / (fe.FS_U * v) - 1
                    ms_y = AL_FY / (fe.FS_Y * v) - 1 if part != 'standoff' else None
                    print('    %-9s %6.1f MPa at r %4.1f mm, z %6.1f   MS yield %s   MS ultimate %+.2f%s' % (
                        part, v, r, z, ('%+.2f' % ms_y) if ms_y is not None else '  n/a', ms_u,
                        ('   (welded pad: %+.2f)' % (AL_FU_WELD / (fe.FS_U * v) - 1)) if part == 'floor' else ''))
                    key = (name[-3:], part)
                    if v > worst.get(key, (0,))[0]:
                        worst[key] = (v, name, '%s%s' % ('+-'[sx < 0], '+-'[sy < 0]))
            print('    seat: preload needed %.1f kN, lowest preload %.1f kN, MS %+.2f; bolt up to %.1f kN; G10 bearing %.0f MPa' % (
                b['need'] / 1e3, PRELOAD_MIN / 1e3, b['ms_sep'], b['bolt_max'] / 1e3, b['bearing']))
    print('\nworst cases')
    for (q, part), (v, name, c) in sorted(worst.items()):
        print('  %s %-8s %6.1f MPa (%s, corner %s)' % (q, part, v, name, c))


if __name__ == '__main__':
    main()
