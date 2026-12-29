"""Validate the actual Gaussian engine, rasterizer, fit and interoperable files."""
import ctypes as c
from pathlib import Path
import tempfile, subprocess, time
import numpy as np
from plyfile import PlyData

class Scene(c.Structure):
    _fields_=[('owner',c.c_void_p),('data',c.c_void_p),('count',c.c_int32),('pitch',c.c_float)]
class Score(c.Structure):
    _fields_=[('pixels',c.c_int32),('updated',c.c_int32),('mse',c.c_float)]

def library(folder):
    fname=str(Path(folder)/'libsplat.so')
    subprocess.run(['c++','-O3','-Wall','-Wextra','-Werror','-std=c++17','-pthread','-fPIC','-shared',
                    'App/Splat.cpp','App/SplatFit.cpp','App/SplatFile.cpp','-o',fname],check=True)
    lib=c.CDLL(fname)
    ptr,i,f=c.c_void_p,c.c_int32,c.c_float
    lib.rsCreateSplats.argtypes=[ptr,ptr,i,f,i]
    lib.rsCreateSplats.restype=Scene
    lib.rsFreeSplats.argtypes=[Scene]
    lib.rsFreeSplats.restype=None
    lib.rsFitSplats.argtypes=[Scene,ptr,i,i,i,ptr,ptr,f,f]
    lib.rsFitSplats.restype=Score
    lib.rsOrderSplats.argtypes=[Scene,f,f,f,ptr,i]
    lib.rsOrderSplats.restype=i
    lib.rsExportSplats.argtypes=[Scene,c.c_char_p,i]
    lib.rsExportSplats.restype=i
    return lib
def snapshot(scene):
    return np.frombuffer(c.string_at(scene.data,scene.count*64),dtype='<f4').reshape(-1,16).copy()

def check(lib,folder):
    w,h=96,72
    y,x=np.mgrid[:h,:w]
    z=np.full((h,w),1.85,dtype=np.float32)
    k=np.array([.89,1.14,.5,.5],np.float32)
    xyz=np.stack([((x+.5)/w-.5)*z/k[0],(.5-(y+.5)/h)*z/k[1],-z],axis=-1).astype('f4').reshape(-1,3)
    rgb=np.tile(np.array([60,191,195],np.uint8),(len(xyz),1))
    scene=lib.rsCreateSplats(xyz.ctypes.data,rgb.ctypes.data,len(xyz),.020,9000)
    assert scene.count==len(xyz)
    try:
        g=snapshot(scene)
        assert np.isfinite(g).all() and (g[:,4:7]>0).all() and (g[:,6]<g[:,4]).all()
        assert np.allclose(np.linalg.norm(g[:,8:12],axis=1),1,atol=.00001)
        assert np.allclose(g[:,:3],xyz,atol=1e-5)
        assert np.allclose(g[:,12:15],rgb/255,atol=1e-5)
        order=np.zeros(len(g),dtype=np.uint32)
        assert lib.rsOrderSplats(scene,1,0,0,order.ctypes.data,len(order))
        assert np.all(np.diff(g[order,0])<=1.e-5) and np.array_equal(np.sort(order),np.arange(len(order)))
        assert not lib.rsOrderSplats(scene,1,0,0,order.ctypes.data,len(order)-1)
        raw=np.zeros((h,w,8),np.uint8)
        raw[:,:,:4]=z.view('u1').reshape(h,w,4)
        raw[:,:,4:]=[208,124,80,2]
        m=np.eye(4,dtype=np.float32,order="F")
        def update(rate):
            return lib.rsFitSplats(scene,raw.ctypes.data,raw.nbytes,w,h,k.ctypes.data,m.ctypes.data,1,rate)
        start=update(0)
        assert start.pixels==w*h and start.mse>.05
        raw[:,:,7]=130
        assert update(.5).updated==0
        raw[:,:,7]=2
        m[2,3]=.55
        assert update(.5).updated==0
        assert np.array_equal(snapshot(scene),g)
        m[2,3]=0
        for _ in range(14): assert update(.45).updated>6500
        finish=update(0)
        print(f'{scene.count} gaussians · RGB-D loss {start.mse:.6f} -> {finish.mse:.6f}')
        assert finish.mse < .003 and finish.mse<.1*start.mse
        trained=snapshot(scene)
        assert np.array_equal(g[:,:3],trained[:,:3]) and np.array_equal(g[:,4:12],trained[:,4:12])
        for ply,ext in [(1,'ply'),(0,'splat')]:
            path=Path(folder)/('Test.'+ext)
            assert lib.rsExportSplats(scene,str(path).encode(),ply)
            if ply:
                parsed=PlyData.read(path)['vertex'].data
                assert len(parsed)==scene.count and len(parsed.dtype.names)==62
                assert np.allclose(parsed['x'],g[:,0]) and np.allclose(parsed['z'],g[:,1])
                assert np.allclose(parsed['y'],-g[:,2])
                assert np.allclose(np.exp(parsed['scale_0']),g[:,4])
                assert np.allclose(parsed['f_dc_0']*.28209479177+.5,trained[:,12])
                assert np.allclose(1/(1+np.exp(-parsed['opacity'])),trained[:,3])
                assert np.allclose(abs(parsed['ny']),1,atol=1e-5)
            else:
                assert path.stat().st_size==32*len(g)
                splats=np.fromfile(path,dtype=[('v','<f4',(6,)),('rgba','u1',(4,)),('q','u1',(4,))])
                assert np.allclose(splats['v'][:,1:3],-trained[:,1:3])
                assert np.max(abs(splats['rgba'][:,:3]/255-trained[:,12:15]))<.003
    finally:
        lib.rsFreeSplats(scene)
    print("Splat covariance, sorting, occlusion gate, gradients, PLY and 32-byte SPLAT OK")
    # Real-scale ceiling with a tilted, corrugated room wall.
    y,x=np.mgrid[:750,:1000]
    xyz=np.stack([x*.005,y*.005,-2+.37*x*.005+.02*np.sin(y*.08)],axis=-1).astype('f4').reshape(-1,3)
    rgb=np.tile(np.array([97,127,244],np.uint8),(len(xyz),1))
    t=time.perf_counter()
    scene=lib.rsCreateSplats(xyz.ctypes.data,rgb.ctypes.data,len(xyz),.005,120000)
    try:
        g=snapshot(scene)
        assert 50000<scene.count<=120000 and np.isfinite(g).all()
        assert np.max(np.abs(np.linalg.norm(g[:,8:12],axis=1)-1))<.0001
        assert np.all(g[:,6]<g[:,4])
        print(f'{len(xyz):,} points -> {scene.count:,} Gaussians, {(time.perf_counter()-t):.3f}s desktop')
    finally:
        lib.rsFreeSplats(scene)
if __name__=='__main__':
    with tempfile.TemporaryDirectory() as d:
        check(library(d),d)
