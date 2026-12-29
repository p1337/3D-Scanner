"""Cross-check OpenCV PNG decoding and Open3D reconstruction against source RGB-D samples."""
import json
from pathlib import Path
import struct
import sys
import zlib

import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'Scripts'))
from rgbd_open3d import clouds


def verify(project, archive):
    with open(project, 'rb') as f:
        assert f.readline() == b'RAUMSCAN-2\n'

        def block():
            size, crc = struct.unpack('<II', f.read(8))
            data = f.read(size)
            assert len(data) == size and zlib.crc32(data) == crc
            return data

        meta = json.loads(block())
        block()
        count = 0
        peak = 0
        index = 0
        views = 0
        for frame, cloud in clouds(archive):
            while index < frame['source_index']:
                pose = json.loads(block())
                raw = block()
                block()
                index += 1
            views += 1
            w, h = pose['width'], pose['height']
            sensor = np.frombuffer(raw, [('z', '<f4'), ('rgb', '3u1'), ('flags', 'u1')]).reshape(h,w)
            z = sensor['z']
            # Evaluate the crop in the original Float32 phase. On a
            # synthetic flat wall dozens of rays lie exactly on its edge.
            yy, xx = np.indices(z.shape,dtype='f4')
            fx, fy, cx, cy = np.array(pose['intrinsics'],dtype='f4')
            ray = np.stack([((xx+.5)/w-cx)/fx, (cy-(yy+.5)/h)/fy, -np.ones_like(z)],axis=-1)
            src = np.stack([((xx+.5)/w-cx)*z/fx, (cy-(yy+.5)/h)*z/fy, -z], axis=-1)
            m = np.array(pose['cameraToScan'],dtype='f4').reshape(4,4).T
            scale = np.float32(pose.get('relativeScale',1))*np.float32(meta.get('scaleFromSensor',1))
            xyz = ((src[:,:,0,None]*m[:3,0]+src[:,:,1,None]*m[:3,1]) + src[:,:,2,None]*m[:3,2]+m[:3,3])*scale
            accepted = ((sensor['flags'] & 3)>0)&((sensor['flags'] & 128)==0)
            accepted &= (z>=.2)&((src*src).sum(axis=-1)<=25)
            lo,hi = [np.array(meta['crop'][key],dtype='f4') for key in ('low','high')]
            for side, key, sign in ((lo,'low',-1),(hi,'high',1)):
                edge = side == np.array(meta['extent'][key],dtype='f4')
                side[edge] += sign*np.maximum(1e-6,3*np.abs(np.spacing(side[edge])))
            bounded = accepted&(xyz>=lo).all(axis=-1)&(xyz<=hi).all(axis=-1)
            candidate = np.rot90(xyz,-1)[np.rot90(bounded,-1)][:,[0,2,1]]
            candidate[:,1] *= -1
            rgb = np.rot90(sensor['rgb'],-1)[np.rot90(bounded,-1)]
            actual = np.asarray(cloud.points)
            assert len(actual)==len(candidate), (index,len(actual),len(candidate))
            dist=np.linalg.norm(actual-candidate,axis=1)
            assert np.array_equal(np.rint(255*np.asarray(cloud.colors)).astype('u1'),rgb)
            assert dist.max() <= scale * .000501 * np.max(np.linalg.norm(ray,axis=-1)) + .000002
            peak = max(peak,dist.max())
            count += len(actual)
        assert count>0
        print(archive, views, 'views',count,'measurements · max XYZ deviation from float32 raw',round(peak*1000,4),'mm')


if __name__ == '__main__':
    assert len(sys.argv)%2==1 and len(sys.argv)>=3
    for i in range(1,len(sys.argv),2):
        verify(sys.argv[i],sys.argv[i+1])
