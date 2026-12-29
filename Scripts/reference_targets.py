"""Generate the RaumScan 100 mm reference sphere and a synthetic 3-point project.

    PYTHONPATH=... python3 Scripts/reference_targets.py docs/demo
Requires numpy and trimesh. Geometry and dimensions in millimetres for printing,
metres for the project. Every plate makes one target. No camera data is used.
"""
from pathlib import Path
import math
import io
import json
import struct
import sys
import zipfile
import zlib

import numpy as np
import trimesh


def entry(archive, name, data):
    info = zipfile.ZipInfo(name, (2026, 12, 29, 0, 0, 0))
    info.compress_type = zipfile.ZIP_DEFLATED
    archive.writestr(info, data)


def targets():
    # Equators on bed, opening with a lead-in, 6.5 mm straight and 45 degree roof.
    socket = [(0, 11.7), (5.2, 6.5), (5.2, .5), (5.7, 0), (49.7, 0)]
    def arc(stop, n):
        return [(50*math.cos(t), 50*math.sin(t)) for t in np.linspace(.006, stop, n+1)]
    cap = socket + arc(math.pi/2, 70)
    cap[-1] = (0, 50)
    # The lower part follows the same sphere to 40 mm below its centre.
    # A tapered neck and 64 mm flat foot complete the profile.
    base = socket + arc(math.asin(.8), 44) + [(20, 50), (32, 62), (32, 64), (0, 64)]
    pin = [(0, 0), (4.50, 0), (5, .50), (5, 11.50), (4.50, 12), (0, 12)]
    for name, profile, segments, xy in [('Kappe', cap, 160, (52, 52)),
                                        ('Unterteil', base, 160, (128, 128)),
                                        ('Stift', pin, 80, (128, 52))]:
        part = trimesh.creation.revolve(np.asarray(profile), sections=segments)
        assert part.is_volume and part.euler_number == 2 and part.body_count == 1
        part.apply_translation([*xy, 0])
        yield name, part


def plate(dest):
    content = '''<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/>
</Types>'''
    rel = '''<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/>
</Relationships>'''
    xml = io.StringIO()
    xml.write('<?xml version="1.0" encoding="UTF-8"?>\n')
    xml.write('<model unit="millimeter" xml:lang="de-DE" xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">\n')
    xml.write('<metadata name="Title">RaumScan · Referenzkugel 100 mm</metadata><resources>\n')
    with zipfile.ZipFile(dest/'Referenz-STL.zip', 'w') as archive:
        for i, (name, mesh) in enumerate(targets(), 1):
            entry(archive, name+'.stl', trimesh.exchange.stl.export_stl(mesh))
            xml.write(f'<object id="{i}" type="model" name="{name}"><mesh><vertices>\n')
            for x, y, z in mesh.vertices:
                xml.write(f'<vertex x="{x:.6f}" y="{y:.6f}" z="{z:.6f}"/>\n')
            xml.write('</vertices><triangles>\n')
            for a, b, c in mesh.faces:
                xml.write(f'<triangle v1="{a}" v2="{b}" v3="{c}"/>\n')
            xml.write('</triangles></mesh></object>\n')
            print(name, len(mesh.faces), 'triangles', np.round(mesh.extents, 4), 'mm')
    xml.write('</resources><build><item objectid="1"/><item objectid="2"/><item objectid="3"/></build></model>')
    with zipfile.ZipFile(dest/'Referenz.3mf', 'w') as archive:
        entry(archive, '[Content_Types].xml', content)
        entry(archive, '_rels/.rels', rel)
        entry(archive, '3D/3dmodel.model', xml.getvalue())


def demo(dest):
    # A-B 800, A-C 600 and B-C 1000 mm. The triangle is tilted toward the
    # viewer to separate the targets clearly in the app's initial view.
    poses = [(-.4, -.21, -1.2), (.4, -.21, -1.2), (-.4, .15, -1.68)]
    colors = [(255, 139, 43), (54, 222, 181), (255, 83, 148)]
    samples = []
    for origin, color in zip(poses, colors):
        for j in range(6000):
            y = 1-1.8*(j+.5)/6000
            rad = math.sqrt(1-y*y)
            t = j*2.399963229728653
            xyz = np.array([rad*math.sin(t), y, rad*math.cos(t)])
            shade = .64+.36*max(0, np.dot(xyz, [-.44, .56, .7]))
            samples.append((origin+.05*xyz, np.array(color)*shade))
        for j in range(13):
            h = 40+2*j
            rad = (30-(h-40) if h < 50 else min(32, 20+h-50))*.001
            for t in np.arange(76)*math.tau/76:
                pos = origin+np.array([rad*math.sin(t), -.001*h, rad*math.cos(t)])
                samples.append((pos, np.array(color)*.51))
    coords = np.array([p for p, _ in samples], dtype='<f4')
    box = dict(low=coords.min(0).tolist(), high=coords.max(0).tolist())
    info = dict(name='Drei Kugeln · Maßstab', count=len(samples), voxelSize=.0025,
                date=820215041.2, labels=['Simulation', '100 mm', 'Referenzen'], extent=box, crop=box,
                id='C29EF01C-1365-409D-8F38-D28163F567C0')
    raw = b''.join(struct.pack('<fffBBB', *p, *np.uint8(c)) for p, c in samples)
    with (dest/'Kugeln.raumscan').open('wb') as out:
        out.write(b'RAUMSCAN-2\n')
        for block in (json.dumps(info, ensure_ascii=False).encode(), raw):
            out.write(struct.pack('<II', len(block), zlib.crc32(block)))
            out.write(block)
    print(info['name'], info['count'], 'points')


if __name__ == '__main__':
    dest = Path(sys.argv[1])
    dest.mkdir(exist_ok=True, parents=True)
    plate(dest)
    demo(dest)
