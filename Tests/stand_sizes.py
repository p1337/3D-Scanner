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


def api(lib):
    print_sections.api(print_colors.api(lib))
    lib.rsPrintableFitted.argtypes = lib.rsPrintableRGB.argtypes + [c.c_float]
    lib.rsPrintableFitted.restype = print_mesh.Model
    lib.rsPrintStandInfo.argtypes = [print_mesh.Model]
    lib.rsPrintStandInfo.restype = Info
    return lib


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


def verify(lib, folder, web=None):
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
