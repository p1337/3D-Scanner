"""Verify the ZIP emitted by the native iOS review flow on the simulator."""
import json
import struct
import zlib
from io import BytesIO
from pathlib import Path
from sys import argv
from zipfile import ZipFile
from PIL import Image, ImageStat

folder = Path(argv[1])
with ZipFile(folder / 'Reviewed.zip') as archive:
    assert archive.namelist() == ['Fotos/000001.jpg']
    assert archive.testzip() is None
    content = archive.read('Fotos/000001.jpg')
    assert all(blob not in content.lower() for blob in (b'gpslatitude', b'cameraToScan'.lower(), b'werkstatt', b'room 217', b'raum 217'))
    with Image.open(BytesIO(content)) as jpg:
        assert jpg.size == (960, 1280) and jpg.format == 'JPEG'
        assert jpg.mode == 'RGB'
        assert 34853 not in jpg.getexif()       # GPS
        assert 37500 not in jpg.getexif()       # maker notes
        assert not jpg.info.get("xmp")
        redacted = jpg.crop((150, 446, 810, 601))
        assert max(hi for lo,hi in redacted.getextrema()) < 4
        intact = jpg.crop((145,674,816,855)).convert("L")
        lo,hi = intact.getextrema()
        assert lo<10 and hi>244 and ImageStat.Stat(intact).stddev[0] > 45
        assert all(186 < x < 203 for x in jpg.getpixel((40,150)))
        print('Reviewed ZIP: one JPEG, opaque letters fully masked, adjacent word visible, no GPS or depth payload')

# In the vision suite the app also backs up the same simulated door sign.
# The separate simulator assertion in Fixture.review checks the source
# photo byte for byte before and after the ZIP writer. Here we verify what
# a recipient can actually read in each of the two shared formats.
project = folder / 'Werkstatt.raumscan'
if (folder.parent / 'vision.ready').is_file():
    assert project.is_file(), 'The simulator finished text search without a project backup'
if project.is_file():
    with project.open('rb') as raw:
        assert raw.readline() == b'RAUMSCAN-2\n'

        def block():
            length, checksum = struct.unpack('<II', raw.read(8))
            assert 0 < length < 4_000_000
            payload = raw.read(length)
            assert len(payload) == length and zlib.crc32(payload) == checksum
            return payload

        meta = json.loads(block())
        assert meta['frameCount'] == 1 and meta['count'] == 256 * 192
        points = block()
        assert len(points) == meta['count'] * 15
        frame = json.loads(block())
        assert frame['hasImage'] and frame['width'] == 256 and frame['height'] == 192
        depth = block()
        assert len(depth) == frame['width'] * frame['height'] * 8
        assert abs(struct.unpack_from('<f', depth)[0] - 1.65) < .001
        source = block()
        assert source != content and not raw.read(1)
    with Image.open(BytesIO(source)) as original:
        assert original.size == (960, 1280)
        for rect in ((150, 446, 810, 601), (145, 674, 816, 855)):
            # Both regions retain the high-contrast original letters.
            sign = original.crop(rect).convert('L')
            lo, hi = sign.getextrema()
            assert lo < 60 and hi > 244 and ImageStat.Stat(sign).stddev[0] > 45
    print('Werkstatt project: both sign lines, 49,152 samples and 1.65 m depth preserved')
