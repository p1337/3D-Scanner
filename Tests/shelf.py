"""Read the native point-only share and verify all metadata and point bytes."""
import json
from pathlib import Path
import struct
import sys
import uuid
import zlib

import numpy as np
from live_color import unpack


def check(root):
    original, cloud, frames = unpack(root/'Orbit.raumscan')
    assert len(frames) == 28
    expected = cloud[cloud['xyz'][:, 1] > 0]
    with (root/'Punkte.raumscan').open('rb') as f:
        assert f.readline() == b'RAUMSCAN-2\n'

        def block():
            size, crc = struct.unpack('<II', f.read(8))
            data = f.read(size)
            assert len(data) == size and zlib.crc32(data) == crc
            return data

        meta = json.loads(block())
        assert set(meta) == {'id', 'name', 'date', 'count', 'crop', 'extent', 'frameCount', 'voxelSize'}
        assert uuid.UUID(meta['id']) != uuid.UUID(original['id'])
        assert meta['name'] == 'Geteilte Punktwolke'
        assert meta['count'] == len(expected) < len(cloud)
        assert meta['frameCount'] == 0 and meta['voxelSize'] == original['voxelSize']
        assert meta['crop'] == meta['extent'] and set(meta['crop']) == {'low', 'high'}
        assert np.allclose(meta['extent']['low'], expected['xyz'].min(axis=0))
        assert np.allclose(meta['extent']['high'], expected['xyz'].max(axis=0))
        assert block() == expected.tobytes()
        assert not f.read(1)
    print(f'{len(expected)} of {len(cloud)} points matched byte-for-byte, no frames, identifiers or GPS inherited')


if __name__ == '__main__':
    check(Path(sys.argv[1]))
