"""Synthetic LiDAR geometry with known ground truth, padded rows and missing returns."""
import ctypes as c
import numpy as np
from pathlib import Path
import tempfile, subprocess, time

class Depth(c.Structure):
    _fields_=[('owner',c.c_void_p),('gray',c.c_void_p),('width',c.c_int32),('height',c.c_int32),('count',c.c_int32)]
class Score(c.Structure):
    _fields_=[('ok',c.c_int32),('pairs',c.c_int32),('overlap',c.c_float),('rms',c.c_float),('structure',c.c_float)]
def library(folder):
    fname=str(Path(folder)/'libdepth.so')
    subprocess.run(['c++','-O3','-Wall','-Wextra','-std=c++17','-fPIC','-shared','App/Odometry.cpp','-o',fname],check=True)
    lib=c.CDLL(fname)
    lib.rsDepth.argtypes=[c.c_void_p,c.c_int32,c.c_void_p,c.c_int32,c.c_int32,c.c_int32]+[c.c_float]*4
    lib.rsDepth.restype=Depth
    lib.rsFreeDepth.argtypes=[Depth]
    lib.rsFreeDepth.restype=None
    lib.rsSupportsTracking.argtypes=[Depth]
    lib.rsSupportsTracking.restype=c.c_int32
    lib.rsTrack.argtypes=[Depth,Depth,c.c_void_p,c.c_void_p,c.c_int32]
    lib.rsTrack.restype=Score
    lib.rsGrayPoints.argtypes=[Depth,c.c_void_p,c.c_void_p,c.c_int32]
    lib.rsGrayPoints.restype=c.c_int32
    return lib
width=256
height=192
focal=212
y,x=np.mgrid[:height,:width]
rays=np.stack([(x-(width-1)/2)/focal,((height-1)/2-y)/focal,-np.ones_like(x)],axis=-1)
I=np.eye(4,dtype=np.float32,order='F')
def transform(a,b,t):
    m=I.copy(order='F')
    ca,sa,cb,sb=np.cos(a),np.sin(a),np.cos(b),np.sin(b)
    m[:3,:3]=np.array([[ca,0,sa],[0,1,0],[-sa,0,ca]])@np.array([[1,0,0],[0,cb,-sb],[0,sb,cb]])
    m[:3,3]=t
    return m
def scan(lib,z,q=None):
    if q is None:q=np.ones((height,width+4),dtype='u1')
    data=np.zeros((height,width+8),dtype='f4')
    data[:,:width]=z
    return lib.rsDepth(data.ctypes.data,data.strides[0],q.ctypes.data,q.strides[0],
                       width,height,focal/width,focal/height,0.5,0.5)
def render(lib,m,rng,noise=0,wall=False):
    pos=m[:3,3]
    directions=rays@m[:3,:3].T
    with np.errstate(divide='ignore'):
        z=(-2.65-pos[2])/directions[:,:,2]
        if not wall:
            for i,axis in [(0,0.87),(1,-0.65),(0,-1.23)]:
                other=(axis-pos[i])/directions[:,:,i]
                z=np.minimum(z,np.where(other>0,other,10))
        z+=rng.normal(0,noise,z.shape)
    return scan(lib,z,(rng.random(z.shape)>0.025).astype('u1'))
def align(lib,ref,cur,guess,imu=True):
    out=np.zeros_like(I)
    result=lib.rsTrack(ref,cur,guess.ctypes.data,out.ctypes.data,imu)
    return result,out

def verify(lib):
    rng=np.random.default_rng(42)
    test=np.full((height,width),5,dtype='f4')
    test[5,5]=np.nan
    test[50,50]=np.inf
    test[12,12]=1.0
    test[10,12]=0.1
    test[10,10]=0.6
    q=np.ones_like(test,dtype='u1')
    q[10,10]=0
    d=scan(lib,test,q)
    assert d.count==1
    storage=np.zeros((4,4),dtype='f4')
    assert lib.rsGrayPoints(d,I.ctypes.data,storage.ctypes.data,4)==1
    rgb=storage[0,3:].view('u1')
    assert rgb[0]==rgb[1]==rgb[2] and rgb[3]==1
    assert np.allclose(storage[0,:3],rays[12,12],atol=1.e-6)
    lib.rsFreeDepth(d)
    row=np.linspace(0.25,4,width)
    d=scan(lib,np.tile(row,(height,1)))
    values=np.ctypeslib.as_array(c.cast(d.gray,c.POINTER(c.c_uint8)),shape=(height,width))
    assert np.all(np.diff(values[96].astype(int))<=0)
    lib.rsFreeDepth(d)
    for noise in [0,0.001,0.002,0.003,0.005,0.01]:
        flat=render(lib,I,rng,noise,wall=True)
        other=render(lib,transform(0,0,[0.05,0,0]),rng,noise,wall=True)
        assert not lib.rsSupportsTracking(flat)
        score,pose=align(lib,flat,other,I)
        assert not score.ok and not pose.any(), ("plane",noise)
        lib.rsFreeDepth(flat)
        lib.rsFreeDepth(other)
    empty=scan(lib,np.zeros((height,width)))
    assert not align(lib,empty,empty,I)[0].ok
    lib.rsFreeDepth(empty)
    for noise in [0,0.002,0.005]:
        ref=render(lib,I,rng,noise=noise)
        assert lib.rsSupportsTracking(ref) and lib.rsSupportsTracking(ref)
        errors=[]; ms=[]
        for i in range(25):
            a,b=rng.uniform(-0.1,0.1,2)
            actual=transform(a,b,rng.uniform(-0.065,0.065,3))
            prior=transform(a+0.001,b-0.002,[0,0,0])
            cur=render(lib,actual,rng,noise=noise)
            t=time.perf_counter()
            score,pose=align(lib,ref,cur,prior)
            ms.append(1000*(time.perf_counter()-t))
            assert score.ok,(noise,i,score.pairs,score.rms,score.structure)
            errors.append(np.linalg.norm(pose[:3,3]-actual[:3,3]))
            lib.rsFreeDepth(cur)
        lib.rsFreeDepth(ref)
        print(f'{len(errors)} poses, simulated noise {noise*1000:.0f} mm, max translation error {max(errors)*1000:.2f} mm, median {np.median(ms):.2f} ms')
        assert max(errors)<0.001+2.5*noise
    print('Flat wall, range, empty input, luminance, confidence and stride checks passed.')
if __name__=='__main__':
    with tempfile.TemporaryDirectory() as tmp:
        verify(library(tmp))
