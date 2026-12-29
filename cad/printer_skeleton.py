"""Build the printer testbed's CAD skeleton in Autodesk Fusion.

Run it in Fusion (Utilities > Scripts and Add-Ins, or through the Fusion MCP
server). It opens a new design and builds, from data/printer_params.json:
the frame, the CoreXY gantry, the hot end envelope, the bed and Z lead
screw, the build volume, the chamber with its lid window, the motors outside
the chamber, and the camera with its capture window.

Every size is a user parameter. Values from printer_params.json keep their
id; the sizes that file does not hold yet are marked "Skeleton assumption"
in the Parameters dialog. Every sketch is fully constrained, so changing a
parameter moves the model. The design is Z up, with the origin at the centre
of the frame base, and the bed is shown at its lowest position.

When printer_params.json changes, run the script again, or edit the
parameter in Fusion by hand and keep the two the same.
"""
import adsk.core, adsk.fusion, json, os

# This file sits in cad/; set PRINTER_PARAMS to read the values from elsewhere.
try:
    _HERE = os.path.dirname(os.path.abspath(__file__))
except NameError:   # run as a string, without a file
    _HERE = 'C:/work/space-am-soc/cad'
PARAMS = os.environ.get('PRINTER_PARAMS', os.path.join(_HERE, '..', 'data', 'printer_params.json'))
VI = adsk.core.ValueInput
P3 = adsk.core.Point3D

# Values the skeleton needs that printer_params.json does not hold yet (mm).
ASSUME = [
    ('ext',        '20 mm', 'Frame extrusion section (2020)'),
    ('head_w',     '50 mm', 'Carriage and hot end envelope, X'),
    ('head_d',     '50 mm', 'Carriage and hot end envelope, Y'),
    ('head_h',     '60 mm', 'Nozzle tip to underside of the gantry'),
    ('clr',        '15 mm', 'Clearance between the head envelope and the frame'),
    ('zcar',       '30 mm', 'Room under the bed at its lowest (Z carriage)'),
    ('bed_t',      '10 mm', 'Bed plate and heater'),
    ('bed_margin', '10 mm', 'Bed beyond the build area, each side'),
    ('rail_w',     '15 mm', 'Gantry rail section'),
    ('gantry_h',   '20 mm', 'Gantry rail height'),
    ('ch_clr',     '30 mm', 'Chamber wall to frame'),
    ('wall',       '5 mm',  'Chamber wall'),
    ('motor',      '42 mm', 'NEMA 17 face'),
    ('motor_l',    '40 mm', 'NEMA 17 body length'),
    ('cam_dist',   '200 mm','Camera lens above the nozzle plane (top layer stays at this plane)'),
    ('cam_body',   '30 mm', 'Camera body'),
]
DERIVED = [
    ('frame_x',  'build_x + head_w + 2 * clr + 2 * ext', 'Frame outside, X'),
    ('frame_y',  'build_y + head_d + 2 * clr + 2 * ext', 'Frame outside, Y'),
    ('z_nozzle', 'ext + zcar + bed_t + build_z',         'Nozzle tip plane above the frame base'),
    ('frame_h',  'z_nozzle + head_h + gantry_h + ext',   'Frame outside, Z'),
    ('ch_x',     'frame_x + 2 * (ch_clr + wall)',        'Chamber outside, X'),
    ('ch_y',     'frame_y + 2 * (ch_clr + wall)',        'Chamber outside, Y'),
    ('ch_h',     'frame_h + 2 * (ch_clr + wall)',        'Chamber outside, Z'),
    ('cam_fov_x','cam_window_w / cam_px_mm * 1 mm',      'Capture window on the part, X'),
    ('cam_fov_y','cam_window_h / cam_px_mm * 1 mm',      'Capture window on the part, Y'),
]

def run(_context: str):
    app = adsk.core.Application.get()
    app.documents.add(adsk.core.DocumentTypes.FusionDesignDocumentType)
    des = adsk.fusion.Design.cast(app.activeProduct)
    des.designType = adsk.fusion.DesignTypes.ParametricDesignType
    des.fusionUnitsManager.distanceDisplayUnits = adsk.fusion.DistanceUnits.MillimeterDistanceUnits
    um = des.unitsManager
    up = des.userParameters
    root = des.rootComponent

    src = {p['id']: p for p in json.load(open(PARAMS, encoding='utf-8'))['params']}
    for k in ('build_x', 'build_y', 'build_z'):
        p = src[k]
        up.add(k, VI.createByString('%s mm' % p['value']), 'mm', 'printer_params.json, %s' % p['status'])
    for k in ('cam_px_mm', 'cam_window_w', 'cam_window_h'):
        p = src[k]
        up.add(k, VI.createByReal(float(p['value'])), '', 'printer_params.json, %s, %s' % (p['unit'], p['status']))
    for n, e, c in ASSUME:
        up.add(n, VI.createByString(e), 'mm', 'Skeleton assumption: ' + c)
    for n, e, c in DERIVED:
        up.add(n, VI.createByString(e), 'mm', c)

    ev = lambda e: um.evaluateExpression(e, 'mm')   # internal cm

    def comp(name):
        occ = root.occurrences.addNewComponent(adsk.core.Matrix3D.create())
        occ.component.name = name
        return occ.component

    def rect(c, name, cx, cy, z0, w, d):
        z0v = ev(z0)
        if abs(z0v) < 1e-9:
            pl = c.xYConstructionPlane
        else:
            pi = c.constructionPlanes.createInput()
            pi.setByOffset(c.xYConstructionPlane, VI.createByString(z0))
            pl = c.constructionPlanes.add(pi)
            pl.name = name + ' base'
            pl.isLightBulbOn = False
        sk = c.sketches.add(pl)
        sk.name = name
        cxv, cyv, wv, dv = ev(cx), ev(cy), ev(w), ev(d)
        a = sk.modelToSketchSpace(P3.create(cxv - wv / 2, cyv - dv / 2, z0v))
        b = sk.modelToSketchSpace(P3.create(cxv + wv / 2, cyv + dv / 2, z0v))
        lines = sk.sketchCurves.sketchLines.addTwoPointRectangle(a, b)
        gc = sk.geometricConstraints
        for l in lines:
            if abs(l.startSketchPoint.geometry.y - l.endSketchPoint.geometry.y) < 1e-9:
                gc.addHorizontal(l)
            else:
                gc.addVertical(l)
        dims = sk.sketchDimensions
        H = adsk.fusion.DimensionOrientations.HorizontalDimensionOrientation
        V = adsk.fusion.DimensionOrientations.VerticalDimensionOrientation
        hl = [l for l in lines if abs(l.startSketchPoint.geometry.y - l.endSketchPoint.geometry.y) < 1e-9][0]
        vl = [l for l in lines if abs(l.startSketchPoint.geometry.x - l.endSketchPoint.geometry.x) < 1e-9][0]
        t = P3.create(a.x - 1, a.y - 1, 0)
        dims.addDistanceDimension(hl.startSketchPoint, hl.endSketchPoint, H, t).parameter.expression = w
        dims.addDistanceDimension(vl.startSketchPoint, vl.endSketchPoint, V, t).parameter.expression = d
        pts = [l.startSketchPoint for l in lines]
        corner = min(pts, key=lambda p: p.geometry.distanceTo(a))
        if abs(cxv - wv / 2) > 1e-9:
            dims.addDistanceDimension(sk.originPoint, corner, H, t).parameter.expression = 'abs(%s - (%s) / 2)' % (cx, w)
        if abs(cyv - dv / 2) > 1e-9:
            dims.addDistanceDimension(sk.originPoint, corner, V, t).parameter.expression = 'abs(%s - (%s) / 2)' % (cy, d)
        return sk

    def box(c, name, cx, cy, z0, w, d, h, op=adsk.fusion.FeatureOperations.NewBodyFeatureOperation, only=None):
        sk = rect(c, name, cx, cy, z0, w, d)
        ei = c.features.extrudeFeatures.createInput(sk.profiles.item(0), op)
        ei.setDistanceExtent(False, VI.createByString(h))
        if only is not None:
            ei.participantBodies = [only]   # a cut must not reach into other components
        f = c.features.extrudeFeatures.add(ei)
        f.name = name
        if op == adsk.fusion.FeatureOperations.NewBodyFeatureOperation:
            f.bodies.item(0).name = name
            return f.bodies.item(0)

    # Frame: four posts, four bars at the base, four at the top
    fr = comp('Frame')
    px, py = 'frame_x / 2 - ext / 2', 'frame_y / 2 - ext / 2'
    for sx in ('', '-'):
        for sy in ('', '-'):
            box(fr, 'Post %s%s' % ('+X' if not sx else '-X', '+Y' if not sy else '-Y'),
                '%s(%s)' % (sx, px), '%s(%s)' % (sy, py), '0 mm', 'ext', 'ext', 'frame_h')
    for lvl, z0 in (('base', '0 mm'), ('top', 'frame_h - ext')):
        for s in ('', '-'):
            box(fr, 'X bar %s %sY' % (lvl, '+' if not s else '-'), '0 mm', '%s(%s)' % (s, py), z0, 'frame_x - 2 * ext', 'ext', 'ext')
            box(fr, 'Y bar %s %sX' % (lvl, '+' if not s else '-'), '%s(%s)' % (s, px), '0 mm', z0, 'ext', 'frame_y - 2 * ext', 'ext')

    # CoreXY gantry: two Y rails and the X beam, under the top bars
    g = comp('CoreXY gantry')
    gz = 'frame_h - ext - gantry_h'
    rx = 'frame_x / 2 - ext - rail_w / 2'
    for s in ('', '-'):
        box(g, 'Y rail %sX' % ('+' if not s else '-'), '%s(%s)' % (s, rx), '0 mm', gz, 'rail_w', 'frame_y - 2 * ext', 'gantry_h')
    box(g, 'X beam', '0 mm', '0 mm', gz, 'frame_x - 2 * ext - 2 * rail_w', '20 mm', 'gantry_h')

    h = comp('Hot end envelope')
    box(h, 'Carriage and hot end', '0 mm', '0 mm', 'z_nozzle', 'head_w', 'head_d', 'head_h')

    # Bed, shown at its lowest: the end of a full-height print
    b = comp('Bed')
    box(b, 'Bed plate', '0 mm', '0 mm', 'z_nozzle - build_z - bed_t', 'build_x + 2 * bed_margin', 'build_y + 2 * bed_margin', 'bed_t')
    box(b, 'Z lead screw', '0 mm', 'frame_y / 2 - ext - 10 mm', '-(ch_clr + wall)', '8 mm', '8 mm', 'frame_h - ext - gantry_h + ch_clr + wall')

    v = comp('Build volume')
    vb = box(v, 'Build volume', '0 mm', '0 mm', 'z_nozzle - build_z', 'build_x', 'build_y', 'build_z')
    vb.opacity = 0.3

    # Chamber: closed box, window in the lid over the bed
    ch = comp('Chamber')
    cb = box(ch, 'Chamber', '0 mm', '0 mm', '-(ch_clr + wall)', 'ch_x', 'ch_y', 'ch_h')
    cut = adsk.fusion.FeatureOperations.CutFeatureOperation
    box(ch, 'Chamber inside', '0 mm', '0 mm', '-ch_clr', 'ch_x - 2 * wall', 'ch_y - 2 * wall', 'frame_h + 2 * ch_clr', cut, cb)
    box(ch, 'Lid window', '0 mm', '0 mm', 'frame_h + ch_clr', 'build_x', 'build_y', 'wall', cut, cb)
    cb.opacity = 0.25

    # Motors, all outside the chamber (PR-ARC-03); shafts mark the wall crossings
    m = comp('Motors')
    lid = 'frame_h + ch_clr + wall'
    for s, n in (('', 'A'), ('-', 'B')):
        mx, my = '%s(frame_x / 2 - motor / 2)' % s, 'frame_y / 2 - motor / 2'
        box(m, 'Motor %s' % n, mx, my, lid, 'motor', 'motor', 'motor_l')
        box(m, 'Motor %s shaft through lid' % n, mx, my, gz, '5 mm', '5 mm', 'ext + gantry_h + ch_clr + wall')
    box(m, 'Motor Z', '0 mm', 'frame_y / 2 - ext - 10 mm', '-(ch_clr + wall) - motor_l', 'motor', 'motor', 'motor_l')
    box(m, 'Motor E (Bowden)', 'ch_x / 2 + motor_l / 2', '0 mm', 'frame_h / 2', 'motor_l', 'motor', 'motor')

    # Camera above the lid window, looking down; capture window drawn on the nozzle plane
    cam = comp('Camera')
    box(cam, 'Camera', '0 mm', '0 mm', 'z_nozzle + cam_dist', 'cam_body', 'cam_body', '40 mm')
    rect(cam, 'Capture window 320 x 240', '0 mm', '0 mm', 'z_nozzle', 'cam_fov_x', 'cam_fov_y')

    des.computeAll()
    app.activeViewport.fit()
    bb = root.boundingBox
    print('bodies', root.bRepBodies.count, 'components', root.occurrences.count)
    print('bbox mm', [round(x * 10, 1) for x in (bb.minPoint.x, bb.minPoint.y, bb.minPoint.z, bb.maxPoint.x, bb.maxPoint.y, bb.maxPoint.z)])
    for n in ('frame_x', 'frame_y', 'frame_h', 'z_nozzle', 'ch_x', 'ch_y', 'ch_h', 'cam_fov_x', 'cam_fov_y'):
        print(n, round(up.itemByName(n).value * 10, 1))
    for c in des.allComponents:
        for bd in c.bRepBodies:
            if bd.volume <= 0: print('EMPTY', c.name, bd.name)
    print('volumes cm3', {c.name: round(sum(b.volume for b in c.bRepBodies), 1) for c in des.allComponents if c.bRepBodies.count})
