"""Standard-library PNG, RGB-D and OpenCV pose checks for the native fixtures."""
import json
from pathlib import Path
import struct
import sys
import zipfile
import zlib


def png(data, bpp):
    assert data[:8] == b'\x89PNG\r\n\x1a\n'
    pos = 8
    compressed = b''
    while pos < len(data):
        size, tag = struct.unpack_from('>I4s', data, pos)
        pos += 8
        piece = data[pos:pos+size]
        crc, = struct.unpack_from('>I', data, pos+size)
        assert zlib.crc32(tag+piece) == crc
        pos += size+4
        if tag == b'IHDR':
            w, h, bits, color, comp, filtering, interlace = struct.unpack('>2I5B', piece)
            assert (bits, color) == {1: (8, 0), 2: (16, 0), 3: (8, 2)}[bpp]
            assert not (comp or filtering or interlace)
        elif tag == b'IDAT':
            compressed += piece
        else:
            assert tag == b'IEND' and size == 0 and pos == len(data)
    raw = zlib.decompress(compressed)
    stride = w*bpp+1
    assert len(raw) == stride*h
    decoded = bytearray()
    for i in range(0, len(raw), stride):
        row = bytearray(raw[i+1:i+stride])
        assert raw[i] == 1
        for j in range(bpp, len(row)):
            row[j] = (row[j]+row[j-bpp]) % 256
        decoded += row
    fmt = {1:'B',2:'>H',3:'3B'}[bpp]
    return w, h, [a[0] if bpp != 3 else a for a in struct.iter_unpack(fmt, decoded)]


def unproject(f, x, y, d):
    z = d/f['depth_scale']
    camera = (z*(x-f['cx'])/f['fx'], z*(y-f['cy'])/f['fy'], z, 1)
    return [sum(a*b for a, b in zip(row, camera)) for row in f['world_from_camera']]


def check(path, merged):
    with zipfile.ZipFile(path) as z:
        assert z.testzip() is None and len(z.namelist()) == 8
        meta = z.read('cameras.json')
        assert b'49.432198' not in meta and b'10.123789' not in meta and b'Lab' not in meta
        frames = json.loads(meta)['frames']
        assert [f['source_index'] for f in frames] == [1, 3]
        total = 0
        for k, f in enumerate(frames):
            assert f['has_color'] == (merged or k == 0)
            rows = [png(z.read(f[name]), bpp) for name, bpp in [('depth',2),('color',3),('confidence',1)]]
            assert all((w,h)==(12,16) for w,h,_ in rows)
            depth, rgb, quality = [a[2] for a in rows]
            assert sum(bool(d) for d in depth) == f['valid_pixels']
            total += f['valid_pixels']
            for j, d in enumerate(depth):
                u, v = j % 12, j // 12
                x, y = v, 11-u
                i = y*16+x
                if merged:
                    ok = k == 0 or x < 8
                else:
                    ok = i != 0 and y < 6
                if not ok:
                    assert d == quality[j] == 0 and rgb[j] == (0,0,0)
                    continue
                assert d == 1000+(i if merged else 0), (i, j, d)
                if merged:
                    assert quality[j] == 2 and rgb[j][1:] == (11,80)
                    a = .96 if k==0 else 1.04
                    z0 = d/1000
                    X = a*((x+.5)/16*z0-.5*z0+.1)
                    Y = a*((.5-(y+.5)/12)*z0/1.3+.2)
                    Z = a*(-z0+.3)
                    if k == 1:
                        X,Y,Z = Z+2,Y+.3,-X-1.7
                else:
                    assert quality[j] == (3 if k else (1+i%2))
                    assert rgb[j] == (30+60*k,90,170)
                    X,Y,Z = (x+.5)/16-.47+k*3,(.53-(y+.5)/12)/1.3,-1
                world = unproject(f,u,v,d)
                assert max(abs(p-q) for p,q in zip(world,(X,-Z,Y,1))) < .000002, world
    assert total == (288 if merged else 190)
    print(path.name, total, 'aligned 16-bit depths, RGB, flags, masks and Z-up metric transforms OK')


if __name__ == '__main__':
    root = Path(sys.argv[1])
    check(root/'RGBD.zip',False)
    check(root/'MergedRGBD.zip',True)
