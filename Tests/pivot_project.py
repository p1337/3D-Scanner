"""Cross-check every ray and every stored point from the native iOS fixture."""
from pathlib import Path
import numpy as np
from PIL import Image
import io, json, struct, sys, zlib

def measure(xyz):
    lo=np.array([-2.6,-1.45,-1.8])
    hi=np.array([2.6,1.25,1.8])
    distance=np.min(np.minimum(np.abs(xyz-lo),np.abs(xyz-hi)),axis=1)
    assert np.min(xyz-lo)>-1.e-5 and np.min(hi-xyz)>-1.e-5
    assert (np.linalg.norm(xyz,axis=1)<=5.).all()
    assert distance.max()<0.00001
    return distance.max()

def validate(path):
    with open(path,'rb') as f:
        assert f.readline()==b'RAUMSCAN-2\n'
        def block():
            size,crc=struct.unpack('<II',f.read(8))
            data=f.read(size)
            assert len(data)==size and zlib.crc32(data)==crc
            return data
        p=json.loads(block())
        assert p['frameCount']==25 and p['fixedStation']
        cloud=np.frombuffer(block(),[('xyz','<f4',(3,)),('rgb','3u1')])
        coords=cloud['xyz'].astype(float)
        assert len(coords)==p['count']>60000
        assert np.allclose(coords.min(axis=0),p['extent']['low'])
        assert np.allclose(coords.max(axis=0),p['extent']['high'])
        assert not np.ptp(cloud['rgb'],axis=1).any()
        print('Cloud',len(cloud),'points',p['extent'],'max room residual',measure(coords))
        angles=[]
        errors=[]
        times=[]
        total=0
        for i in range(25):
            h=json.loads(block())
            assert h['gray'] and not h['hasImage'] and not h['viaAR']
            m=np.array(h['cameraToScan']).reshape(4,4).T
            assert np.array_equal(m[:,3],[0,0,0,1])
            assert np.allclose(m.T@m,np.eye(4),atol=2.e-6)
            assert np.isclose(np.linalg.det(m),1)
            angles.append(np.arctan2(-m[0,2],m[2,2]))
            times.append(h['seconds'])
            d=np.frombuffer(block(),[('z','<f4'),('c','u1',(3,)),('v','u1')]).reshape(h['height'],h['width'])
            png=Image.open(io.BytesIO(block()))
            assert png.size==(h['height'],h['width']) and png.format=='PNG'
            png.verify()
            valid=d['v']!=0
            assert valid.sum()>48000
            total+=valid.sum()
            y,x=np.nonzero(valid)
            z=d['z'][valid].astype(float)
            fx,fy,cx,cy=h['intrinsics']
            rays=np.column_stack(((x+0.5)/h['width']-cx,cy-(y+0.5)/h['height'],-np.ones_like(x)))
            points=rays/[fx,fy,1]*z[:,None]
            errors.append(measure(points@m[:3,:3].T))
        assert np.allclose(np.diff(times),0.6)
        assert np.allclose(np.diff(np.unwrap(angles)),np.pi/12,atol=1.e-5)
        if p.get("hasViewData"):
            packed=np.frombuffer(block(),dtype=np.int8).reshape((-1,4))
            assert len(packed)==len(cloud)
            assert np.all((packed[:,3]>=1)&(packed[:,3]<=3))
            assert np.abs(np.linalg.norm(packed[:,:3].astype(float),axis=1)-127).max()<1.1
        assert not f.read(1)
        print('Fixed origin · full sweep · 25 PNG ·',total,'rays · max absolute error',max(errors),'m')

if __name__=='__main__': validate(Path(sys.argv[1]))
