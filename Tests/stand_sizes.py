"""Verify the fitted stand, the live rim displacement and its exported Z-up files."""
import argparse
import ctypes as c
import math
from pathlib import Path
import tempfile

import manifold3d as mf
import numpy as np
import trimesh

import practice
import print_colors
import print_mesh
import print_sections
import round_stand


class Info(c.Structure):
    _fields_ = [('shadow', c.c_float), ('minimum', c.c_float),
                ('start', c.c_int32), ('fixed', c.c_int32)]


class Fit(c.Structure):
    _fields_ = [(name, c.c_float) for name in ('right', 'left', 'up', 'down', 'nearest')]


def api(lib):
    print_sections.api(print_colors.api(lib))
    lib.rsPrintableFitted.argtypes = lib.rsPrintableRGB.argtypes + [c.c_float]
    lib.rsPrintableFitted.restype = print_mesh.Model
    lib.rsPrintStandInfo.argtypes = [print_mesh.Model]
    lib.rsPrintStandInfo.restype = Info
    lib.rsPrintFit.argtypes = [print_mesh.Model, c.c_void_p, c.c_int32]
    lib.rsPrintFit.restype = Fit
    return lib


def check_view(lib, model, vertices, faces, thickness):
    # Compare native layout with an independent projection in screen space.
    # The editor should frame both slider extremes, and the final print
    # should fit only the chosen dimensions.
    meta = lib.rsPrintStandInfo(model)
    back = np.array([.20, .28, 1.])
    back /= np.linalg.norm(back)
    right = np.cross([0, 1, 0], back)
    right /= np.linalg.norm(right)
    up = np.cross(back, right)
    ty = math.tan(math.radians(43)/2) * .9
    for editor in (0, 1):
        points = vertices[:, :3].astype('f8')
        if editor and meta.start:
            points[meta.start:, (0, 2)] *= 2.5 * meta.shadow / model.baseWidth
            points[meta.start::2, 1] = (thickness - 30) / 1000
        for aspect in (.48, .85, 1.4):
            axes = np.array([right/(ty*aspect), up/ty, back], dtype='f4')
            fit = lib.rsPrintFit(model, axes.ctypes.data, editor)
            actual = [fit.right, fit.left, fit.up, fit.down, fit.nearest]
            x, y, z = (points @ axes.T).T
            expected = [maxima.max() for maxima in (z+x, z-x, z+y, z-y, z)]
            assert np.allclose(actual, expected, rtol=2e-6, atol=1e-6)
    paint = lib.rsPrintColors(model)
    if paint.count and meta.fixed:
        # A partial per-colour element must never include a movable face.
        ids = np.ctypeslib.as_array(paint.face, shape=(len(faces),))
        end = meta.fixed // 3
        assert np.all(ids[end:] == paint.base)
        total = 0
        for i in range(paint.count):
            group = np.flatnonzero(ids == i)
            fixed = len(group) - np.count_nonzero(ids[end:] == i)
            assert np.array_equal(group[:fixed], np.flatnonzero(ids[:end] == i))
            total += fixed
        assert total == end


def inspect_body(vertices, faces, diameter, thickness, height, volume):
    # This examines the exported STL coordinates as well as native geometry.
    radius = diameter / 2
    z = vertices[:, 2]
    assert np.isclose(np.min(z), 0, atol=.0002)
    assert abs(np.max(z) - height - thickness) < .001
    low = vertices[z < .001, :2]
    assert len(low) >= 510 and np.allclose(np.ptp(low, axis=0), diameter, atol=.001)
    radii = np.linalg.norm(low, axis=1)
    assert (radii < .001).sum() == 1
    assert np.max(np.abs(radii[radii > .001] - radius)) < .001
    assert not np.any((z > .001) & (z < thickness - .001))
    body = mf.Manifold(mf.Mesh(vert_properties=np.ascontiguousarray(vertices, 'f4'),
                               tri_verts=np.ascontiguousarray(faces, 'u4')))
    assert body.status() == mf.Error.NoError and body.volume() > 0
    assert len(body.decompose()) == 1
    assert np.isclose(body.volume(), volume * 1000, rtol=.0001)
    for level in (.01, thickness / 2, thickness - .01):
        cut = body.slice(level)
        assert cut.num_contour() == 1
        assert np.isclose(cut.area(), math.pi * radius ** 2, rtol=.0001)
    for level in (.1, 1.6, 10, 19):
        assert body.slice(thickness + level).num_contour() == 2, 'joined or missing boots'


def thin_connection(lib):
    # A thin rod links the ends of two different size ellipsoids. Before
    # checking the smoothing step this silently lost the entire small end
    # (and shrank the fitted disk), despite 100% input sample retention.
    body = print_mesh.ellipsoid(.042, .04, .035, (0, .04, 0), 86, 145)
    tip = print_mesh.ellipsoid(.019, .019, .019, (.16, .04, 0), 49, 77)
    t = np.linspace(0, .16, 220)
    rod = np.stack((t, 0*t + .04, 0*t), axis=1)
    for linked in (True, False):
        group = [body, tip, rod] if linked else [body, tip]
        points = np.ascontiguousarray(np.vstack(group), 'f4')
        for detail in range(3):
            for stand in (0, 3):
                plan = print_mesh.Plan(80, 5, 0, stand, detail, 1)
                args = (len(points), .00065, plan)
                if stand:
                    out = lib.rsPrintableFitted(points.ctypes.data, None, *args, 0, .9)
                else:
                    out = lib.rsPrintable(points.ctypes.data, *args)
                try:
                    assert out.closed and abs(out.height - (85 if stand else 80)) < .001
                    vs, faces = print_mesh.read(out)
                    v = np.ascontiguousarray(vs[:, :3] * 1000, dtype='f4')
                    model = mf.Manifold(mf.Mesh(vert_properties=v, tri_verts=np.ascontiguousarray(faces,'u4')))
                    assert model.status() == mf.Error.NoError and len(model.decompose()) == 1
                    motif = v[v[:, 1] > 5.1] if stand else v
                    extent = np.ptp(motif[:, 0])
                    if linked:
                        assert out.retained > .99 and 205 < extent < 225, extent
                        if stand:
                            assert 185 < out.baseWidth < 202
                    else:
                        # A real separation must never be filled to pass this check.
                        assert out.retained < .85 and 78 < extent < 95, extent
                        if stand:
                            assert out.baseWidth < 90
                finally:
                    lib.rsFreePrint(out)
    print('Thin connection preserved, detached end discarded · all three tiers with and without a base', flush=True)


def verify(lib, folder, web=None):
    thin_connection(lib)
    project, cloud = practice.read()
    points = np.ascontiguousarray(cloud['xyz'], 'f4')
    rgb = np.ascontiguousarray(cloud['rgb'], 'u1')

    def make(factor, thickness, shape=3, colors=4):
        plan = print_mesh.Plan(110, thickness, 0, shape, 2, 1)
        return lib.rsPrintableFitted(points.ctypes.data, rgb.ctypes.data if colors else None,
                                     len(points), project['voxelSize'], plan, colors, factor)

    for args in [(float('nan'), 5), (1, float('inf')), (.45, 5), (2.55, 5),
                 (1.5, 0), (1.5, 31), (1, 5, 0), (1, 5, 3, 1)]:
        out = make(*args)
        try:
            assert not out.closed and not out.surface.owner and not lib.rsPrintStandInfo(out).start
        finally:
            lib.rsFreePrint(out)

    reference = None
    for factor, thickness, colors in [(1.5, 5, 4), (.9, 8.5, 4), (2.5, 30, 4), (.5, 1, 0)]:
        out = make(factor, thickness, 3, colors)
        try:
            assert out.closed and abs(out.height - thickness - 110) < .001
            meta = lib.rsPrintStandInfo(out)
            assert 0 < meta.start < out.surface.vertexCount
            assert 0 < meta.fixed < out.surface.indexCount and meta.fixed % 3 == 0
            vs, faces = print_mesh.read(out)
            check_view(lib, out, vs, faces, thickness)
            assert np.max(faces[:meta.fixed // 3]) < meta.start
            assert np.isfinite(vs).all() and np.max(faces) < len(vs)
            assert np.allclose(np.linalg.norm(vs[:, 3:6], axis=1), 1, atol=.001)
            v = np.ascontiguousarray(vs[:, [0, 2, 1]] * [1000, -1000, 1000], dtype='f4')
            # Independent circle uses only the actual object, excluding its planar support.
            center, radius = round_stand.circle(v[v[:, 2] > thickness + .0001, :2])
            assert np.linalg.norm(center) < .01 and abs(radius * 2 - meta.shadow) < .01
            assert abs(out.baseWidth - max(meta.minimum, factor * meta.shadow)) < .001
            if factor == .5:
                assert meta.minimum > factor * meta.shadow
            if reference is None:
                reference = v.copy(), faces.copy(), meta.start, out.baseWidth, thickness
            else:
                live, triangles, start, diameter, former = reference
                assert meta.start == start and np.array_equal(faces, triangles)
                moved = live.copy()
                moved[start:, :2] *= out.baseWidth / diameter
                moved[:, 2] += thickness - former
                moved[start::2, 2] = 0
                assert np.allclose(moved, v, atol=.001), 'preview differs from calculated mesh'
            inspect_body(v, faces, out.baseWidth, thickness, 110, out.volume)
            section = print_sections.inspect(lib, out, thickness / 2)
            assert section[0] == 1 and np.isclose(section[1], math.pi*(out.baseWidth/2)**2, rtol=.0001)
            assert print_sections.inspect(lib, out, thickness + .1)[0] == 2
            stl = folder / 'stand.stl'
            m3 = folder / 'stand.3mf'
            assert lib.rsWriteSTL(out, str(stl).encode()) == 1
            assert lib.rsWrite3MF(out, str(m3).encode()) == 1
            files = [(stl, m3)]
            if web and factor == .9:
                files.append((web.with_suffix('.stl'), web.with_suffix('.3mf')))
            for shape, color in files:
                if colors:
                    round_stand.read_3mf(color, len(faces))
                model = trimesh.load_mesh(shape)
                assert len(model.faces) == len(faces)
                assert model.is_volume and model.is_winding_consistent and model.body_count == 1
                inspect_body(np.asarray(model.vertices), np.asarray(model.faces),
                             out.baseWidth, thickness, 110, out.volume)
                assert np.allclose(model.bounds, [v.min(axis=0), v.max(axis=0)], atol=.001)
            print(f'{factor}×, {thickness:g} mm · Ø {out.baseWidth:.3f} mm · '
                  f'{out.height:g} mm · one volume, live mesh and cuts OK', flush=True)
        finally:
            lib.rsFreePrint(out)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--web', type=Path, help='Also verify a web_stand.py download pair, e.g. /tmp/out/webkit-compact')
    with tempfile.TemporaryDirectory() as work:
        verify(api(print_mesh.library(work)), Path(work), parser.parse_args().web)
