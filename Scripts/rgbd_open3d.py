"""Reproject a RaumScan 16-bit PNG ZIP with OpenCV and Open3D. No network access."""
import argparse
import json
from pathlib import Path
import struct
import zipfile

import cv2
import numpy as np
import open3d as o3d


def check(ok, reason):
    if not ok:
        raise ValueError(reason)


def read_blob(archive, name, maximum):
    entry = archive.getinfo(name)
    check(0 < entry.file_size <= maximum, 'Ungültige Dateigröße')
    return archive.read(entry)


def read_image(archive, name, w, h):
    data = read_blob(archive, name, 12_000_000)
    check(data[:8] == b'\x89PNG\r\n\x1a\n' and data[12:16] == b'IHDR' and
          struct.unpack_from('>2I', data, 16) == (w, h), 'Unerwartetes Bildformat')
    image = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_UNCHANGED)
    check(image is not None, 'Fehler beim Öffnen des Bildes')
    return image


def clouds(source):
    """Yield each RGB-D cloud in project metres, X right, Y forward, Z up."""
    with zipfile.ZipFile(source) as archive:
        info = json.loads(read_blob(archive, 'cameras.json', 32_000_000))
        check(info['format'] == 'RaumScan-RGBD-1' and 0 < len(info['frames']) <= 20_000,
              'Erwartet wird das Archiv „16-Bit-Tiefe und RGB als PNG“.')
        for f in info['frames']:
            w, h = int(f['width']), int(f['height'])
            check(8 <= w <= 2048 and 8 <= h <= 2048 and w*h <= 1_500_000, 'Ungültige Auflösung')
            scale = float(f['depth_scale'])
            view = np.asarray(f['world_from_camera'], dtype='f8')
            check(view.shape == (4, 4) and np.isfinite(view).all() and
                  np.allclose(view[3], [0, 0, 0, 1]) and 9.999 <= scale <= 100001,
                  'Ungültige Kameraposition oder Skalierung')
            params = [float(f[k]) for k in ('fx', 'fy', 'cx', 'cy')]
            check(np.isfinite(params).all() and min(params[:2]) > 0, 'Ungültige Kalibrierung')
            d = read_image(archive, f['depth'], w, h)
            bgr = read_image(archive, f['color'], w, h)
            confidence = read_image(archive, f['confidence'], w, h)
            check(d.shape == (h, w) and d.dtype == np.uint16 and d.max() <= 5000 and
                  bgr.shape == (h, w, 3) and bgr.dtype == np.uint8 and
                  confidence.shape == d.shape and confidence.dtype == np.uint8 and
                  confidence.max() <= 3 and np.array_equal(d > 0, confidence > 0),
                  'Ungültige oder nicht zusammenpassende Messdaten')
            if not np.any(d):
                continue
            rgb = cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB)
            image = o3d.geometry.RGBDImage.create_from_color_and_depth(
                o3d.geometry.Image(rgb), o3d.geometry.Image(d),
                depth_scale=scale, depth_trunc=5001.0/scale,
                convert_rgb_to_intensity=False)
            intrinsics = o3d.camera.PinholeCameraIntrinsic(w, h, *params)
            cloud = o3d.geometry.PointCloud.create_from_rgbd_image(image, intrinsics)
            cloud.transform(view)
            check(len(cloud.points) == f['valid_pixels'], 'Unerwartete Anzahl an 3D-Punkten')
            yield f, cloud


def convert(source, dest):
    """Write all valid observations. One frame in memory, no assumed voxel size."""
    check(dest.suffix.lower() == '.ply', 'Bitte eine .ply-Datei als Ziel wählen')
    count, frames = 0, 0
    with dest.open('xb') as out:
        try:
            out.write(b'ply\nformat binary_little_endian 1.0\ncomment metres, project origin, Z up\nelement vertex ')
            offset = out.tell()
            out.write(b'               0\nproperty float x\nproperty float y\nproperty float z\n'
                      b'property uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n')
            for _, cloud in clouds(source):
                block = np.empty(len(cloud.points), dtype=[('xyz', '<f4', (3,)), ('rgb', '3u1')])
                block['xyz'] = np.asarray(cloud.points)
                block['rgb'] = np.rint(255*np.asarray(cloud.colors)).astype('u1')
                out.write(block.tobytes())
                count += len(block)
                frames += 1
            check(count > 0, 'Keine gültigen Punkte gefunden')
            out.seek(offset)
            out.write(f'{count:16d}'.encode('ascii'))
            out.flush()
        except BaseException:
            out.close()
            dest.unlink(missing_ok=True)
            raise
    print(f'{frames} Bilder · {count} Messungen · {dest}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='RaumScan RGB-D aus PNG in eine farbige PLY-Datei umrechnen.')
    parser.add_argument('source', type=Path, help='ZIP aus „16-Bit-Tiefe und RGB als PNG“')
    parser.add_argument('dest', type=Path, help='Neuer Pfad für die PLY-Datei')
    args = parser.parse_args()
    convert(args.source, args.dest)
