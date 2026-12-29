"""Decode the two iOS H.264 camera journeys and compare independently sampled time ranges."""
import json
from pathlib import Path
import subprocess
import sys
import numpy as np


def decode(path, shape, count, scale):
    stream, = json.loads(subprocess.check_output([
        'ffprobe', '-v', 'error', '-of', 'json', '-show_streams', str(path)]))['streams']
    assert stream['codec_name'] == 'h264' and stream['avg_frame_rate'] == '30/1'
    assert int(stream['nb_frames']) == count
    assert (stream['width'], stream['height']) == shape
    assert abs(float(stream['duration'])-count/30) < .001
    out = subprocess.check_output(['ffmpeg', '-loglevel', 'error', '-i', str(path), '-vf',
                                   f'scale={scale}:288', '-pix_fmt', 'rgb24', '-f', 'rawvideo', '-'])
    images = np.frombuffer(out, dtype='u1').reshape(count, 288, scale, 3)
    mid = (scale-216)//2
    frames = images[:, :, mid:mid+216, :].astype('f4')
    valid = (frames.max(axis=3) > 85).mean(axis=(1, 2))
    changes = np.abs(np.diff(frames, axis=0)).mean(axis=(1, 2, 3))
    print(path.name, shape, count, 'frames · subject range', valid.min(), valid.max(),
          'temporal change', changes.min(), np.median(changes), changes.max())
    assert valid.min() > 0.06 and valid.max() < .9
    assert changes.min() > 0.03 and np.median(changes) > 1
    assert (np.ptp(frames, axis=3) > 60).mean() > 0.02
    return frames


def verify(directory):
    movie = decode(directory/'Fahrt.mp4', (1080, 1440), 240, 216)
    back = decode(directory/'Rueckweg.mp4', (640, 360), 60, 512)
    # After an aspect-correct center crop, each reverse frame must depict
    # the expected part of the full 3D flight, independently of resolution.
    indices = np.rint(np.linspace(.61, .11, len(back)) * (len(movie)-1)).astype(int)
    aligned = np.abs(back - movie[indices]).mean(axis=(1, 2, 3))
    reversed_order = np.abs(back - movie[indices[::-1]]).mean(axis=(1, 2, 3))
    print('Reverse section MAE', aligned.mean(), 'max', aligned.max(),
          'vs wrong time direction', reversed_order.mean())
    assert aligned.mean() < 12 and aligned.max() < 24
    assert aligned.mean()*1.8 < reversed_order.mean()
    assert np.abs(movie[0]-movie[-1]).mean() > 2


if __name__ == '__main__':
    verify(Path(sys.argv[1]))
