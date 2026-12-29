"""Independent geometry and image checks for the same project that ships in the app."""
from pathlib import Path
import struct,zlib,json,sys,tempfile
import numpy as np
from PIL import Image
import io
import print_mesh

def read():
    with open('App/Assets.xcassets/Practice.dataset/Orbit.raumscan','rb') as f:
        assert f.readline()==b'RAUMSCAN-2\n'
        def block():
            size,crc=struct.unpack('<II',f.read(8))
            data=f.read(size)
            assert zlib.crc32(data)==crc
            return data
        p=json.loads(block())
        points=np.frombuffer(block(),[('xyz','<f4',(3,)),('rgb','u1',(3,))])
        assert len(points)==p['count']
        assert np.allclose(points['xyz'].min(axis=0),p['extent']['low'])
        assert np.allclose(points['xyz'].max(axis=0),p['extent']['high'])
        assert p['frameCount']==28
        for i in range(p['frameCount']):
            m=json.loads(block())
            assert m['imageWidth']==m['height'] and m['imageHeight']==m['width']
            if i==0: assert np.allclose(m['cameraToScan'][12:15],[0,0,0])
            d=np.frombuffer(block(),[('z','<f4'),('c','u1',(3,)),('v','u1')]).reshape(m['height'],m['width'])
            im=np.asarray(Image.open(io.BytesIO(block())))
            assert np.abs(np.rot90(d['c'],-1).astype('i')-im).mean()<6
            assert np.count_nonzero(d['v'])>=1800
        assert not f.read(1)
        return p,points

if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        dest=Path(sys.argv[1]) if len(sys.argv)>1 else Path(tmp)
        p,points=read()
        lib=print_mesh.library(tmp)
        plan=print_mesh.Plan(110,5,72,1,1,1)
        print_mesh.verify(lib,dest,np.ascontiguousarray(points['xyz']),p['voxelSize'],plan,True)
