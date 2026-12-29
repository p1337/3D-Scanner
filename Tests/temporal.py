"""Verify the display history follows the camera and never creates measured geometry."""
import ctypes as c
from tempfile import TemporaryDirectory
import sys
import numpy as np
from odometry import I, width, height, transform, focal
import refinement as r


def verify(name):
    r.prepare(name)
    i, v = c.c_int32, c.c_void_p
    lib = r.lib
    lib.rsMapStabilize.argtypes = [v, v, c.c_double, v, i]
    lib.rsMapStabilize.restype = i
    lib.rsMapPaintMode.argtypes = [v, i]
    lib.rsMapPaintMode.restype = None

    def apply(m, time, pixels=None, pose=I):
        raw = m.cover if pixels is None else pixels
        dst = raw.copy()
        n = lib.rsMapStabilize(m.map, pose.ctypes.data, time, dst.ctypes.data, dst.nbytes)
        assert n >= 0
        assert np.array_equal(dst[:, :, 3] > 0, raw[:, :, 3] > 0)
        return dst, n

    rng = np.random.default_rng(42)
    m = r.Map()
    lib.rsMapPaintMode(m.map, 2)
    raw, result = [], []
    for frame in range(23):
        noise = rng.normal(0, .0014, (height, width))
        m.frame(1.85+noise)
        pre = m.copy()
        fixed, n = apply(m, frame/20)
        assert np.array_equal(pre, m.copy())
        assert not n if frame == 0 else n > height*width*.85
        raw.append(m.cover[8:-8, 8:-8, :3])
        result.append(fixed[8:-8, 8:-8, :3])
    def delta(frames):
        return np.mean(np.abs(np.diff(np.array(frames, dtype=float), axis=0)))
    before, after = delta(raw), delta(result)
    print(f'Normals, 23 noisy views: raw delta {before:.2f} vs stabilized {after:.2f} ({1-after/before:.1%} reduction)')
    assert before > 1 and after/before < .75

    # A new confirmed observation every fourth exposure on the same surface.
    # Three in-between mapped returns must not flash the whole area mapped.
    for rate in (10, 15, 22):
        m = r.Map()
        m.frame(1.85)
        stable = m.cover.copy()
        mapped = m.cover.copy()
        stable[:] = (140, 105, 217, 123)
        mapped[:] = (181, 153, 235, 119)
        baseline, sequence = [], []
        for j in range(rate*2):
            x = stable if j % 4 == 0 else mapped
            smoothed, _ = apply(m, j/rate, x)
            baseline.append(x[20, 70, :3])
            sequence.append(smoothed[20, 70, :3])
        reduction = 1-delta(sequence)/delta(baseline)
        assert reduction > .87 and max(s[1] for s in sequence)<115
        print(f'{rate} fps · confirmed/mapped alternation softened {reduction:.1%}')
        for j in range(rate*2, rate*4):
            released, _ = apply(m, j/rate, mapped)
        assert abs(float(released[20, 70, 1])-153) <= 2 and released[20, 70, 2] >= 233
        apply(m, 4, stable)
        m.frame(.6)
        nearer, _ = apply(m, 4.05, mapped)
        assert np.array_equal(nearer, mapped)

    m = r.Map()
    lib.rsMapPaintMode(m.map, 2)
    m.frame(1.85)
    stripes = m.cover.copy()
    stripes[:, :118] = (220, 30, 0, 255)
    stripes[:, 118:] = (0, 30, 220, 255)
    _, n = apply(m, 1, stripes)
    assert not n
    move = transform(0, 0, (1.85*23/focal, 0, 0))
    z = np.full((height, width), 1.85)
    z[36:68, 42:93] = 0
    z[90:134, 135:181] = .7
    m.frame(z, move)
    black = m.cover.copy()
    black[:, :, :3] = 0
    still, n = apply(m, 1.05, black, move)
    assert n > 30000 and not np.any(still[36:68, 42:93])
    assert not np.any(still[90:134, 135:181, :3])
    assert np.min(still[10:20, 92:95, 0]) > 120
    assert np.max(still[10:20, 95:117, 0]) < 2
    assert np.min(still[10:20, 95:117, 2]) > 120
    assert not np.any(still[:, -23:, :3])
    lib.rsMapPaintMode(m.map, 1)
    for t in (1.1, 1.7, 1.65):
        fixed, n = apply(m, t, pose=move)
        assert not n and np.array_equal(fixed, m.cover)
    assert lib.rsMapStabilize(m.map, move.ctypes.data, 1.72, black.ctypes.data, black.nbytes-1) == -1
    print('23 px pan registered · no ghost at masked region, near object or new edge · style, pause and timestamp resets clean')


if __name__ == '__main__':
    if len(sys.argv)>1:
        verify(sys.argv[1])
    else:
        with TemporaryDirectory() as d:
            verify(r.compile_lib(d))
