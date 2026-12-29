"""Decode the native Filmstudio fixture, including the actual 3840 × 2160 bitstream."""
import json
from pathlib import Path
import subprocess
import sys
import numpy as np


def read(directory, name, size, seconds):
    target = directory / (name + ".mp4")
    stream, = json.loads(subprocess.check_output([
        'ffprobe', '-v', 'error', '-of', 'json', '-show_streams', str(target)]))['streams']
    assert stream['codec_name'] == 'h264' and stream['avg_frame_rate'] == '30/1'
    assert int(stream['nb_frames']) == 30 * seconds
    assert (stream['width'], stream['height']) == size
    assert abs(float(stream['duration'])-seconds) < .001
    w, h = round(size[0] * 288 / min(size)), round(size[1] * 288 / min(size))
    out = subprocess.check_output(['ffmpeg', '-xerror', '-v', 'error', '-i', str(target),
                                   '-vf', f'scale={w}:{h}', '-pix_fmt', 'rgb24', '-f', 'rawvideo', '-'])
    rgb = np.frombuffer(out, dtype='u1').reshape(seconds*30, h, w, 3).astype('f4')
    motion = np.abs(np.diff(rgb, axis=0)).mean(axis=(1, 2, 3))
    spread = (np.ptp(rgb, axis=(1, 2))).mean(axis=1)
    print(name, size, len(rgb), 'frames', 'motion', *np.round(np.percentile(motion, [0,50,100]), 3),
          'min spread', round(float(spread.min()), 3))
    assert np.median(motion) > .05 and spread.min() > 45
    return rgb


def check(directory):
    spin = read(directory, 'Drehung-4K', (3840,2160), 2)
    arc = read(directory, 'Bogen-HD', (1080,1080), 3)
    custom = read(directory, 'Eigene-Fahrt', (720,960), 2)
    read(directory, 'Scanweg-HD', (1080,1920), 2)
    read(directory, 'Panorama', (1280,720), 2)
    bg = spin[:, :24, :32, :].mean(axis=(0, 1, 2))
    print("Selected background RGB", np.round(bg, 1))
    assert max(abs(bg - np.array([.06, .12, .21]) * 255)) < 8
    # The stamp only appears on the 4K shot.
    mark = spin[:, -24:-8, -82:-6, :]
    assert (mark.mean(axis=3) > 160).mean() > 0.02
    assert (arc[:, -24:-8, -82:-6].mean(axis=3) > 160).mean() < 0.01
    # Shaded normals at midpoint have a blue component even on formerly red surfaces.
    centre = spin[:, 56:-56, 144:-144]
    blue = (centre[:, :, :, 2] - centre[:, :, :, 0] > 65).mean(axis=(1,2))
    print("Blue normal fraction vs start", blue[30], blue[0])
    assert blue[30] > blue[0] + .02
    # The returning arc visits matching views at mirrored time indices.
    paired = [np.abs(arc[i]-arc[-i]).mean() for i in range(1,45)]
    excursion = float(np.abs(arc[0]-arc[45]).mean())
    print("86 degree arc MAE", np.mean(paired), "vs", excursion)
    assert np.mean(paired) < 3 and excursion > 2
    # Custom route was recorded from the fitted square arc and then reversed in
    # portrait. A center crop is the same framing at the matched lens setting.
    k = (custom.shape[1]-288)//2
    portrait = custom[:, k:k+288]
    ids = np.rint(np.linspace(45,0,len(custom))).astype(int)
    correct = np.abs(arc[ids]-portrait).mean()
    false = np.abs(arc[ids[::-1]]-portrait).mean()
    print("Reverse camera path vs wrong order", correct, false)
    assert correct*1.7 < false
    print("Five native movies OK")


if __name__ == '__main__':
    check(Path(sys.argv[1]))
