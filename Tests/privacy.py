"""Verify the ZIP emitted by the native iOS review flow on the simulator."""
from io import BytesIO
from pathlib import Path
from sys import argv
from zipfile import ZipFile
from PIL import Image, ImageStat

with ZipFile(Path(argv[1]) / 'Reviewed.zip') as archive:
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
