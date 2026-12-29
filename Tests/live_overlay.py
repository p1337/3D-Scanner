"""Check registration, transparency and no mutation during an inspection pass."""
import refinement as r
from odometry import Depth, I, transform, scan, width, height, rays
import ctypes as c
from tempfile import TemporaryDirectory
import numpy as np
import sys
def verify(dll):
    r.prepare(dll)
    i,v=c.c_int32,c.c_void_p
    lib=r.lib
    lib.rsMapReproject.argtypes=[v,Depth,v,i,v,i]
    lib.rsMapReproject.restype=i
    lib.rsMapPaintMode.argtypes=[v,i]
    lib.rsMapPaintMode.restype=None
    lib.rsMapTriangles.argtypes=[v,v,i,v,i,v,i]
    lib.rsMapTriangles.restype=i
    z=np.full((height,width),2.65,dtype=np.float32)
    z[60:140,:82]=0
    z[:,154:]=1.20
    def inspect(m,depth,pose=I,step=1):
        d=scan(lib,depth)
        pix=np.zeros(((height+step-1)//step,(width+step-1)//step,4),'u1')
        try:
            n=lib.rsMapReproject(m.map,d,pose.ctypes.data,step,pix.ctypes.data,pix.nbytes)
            assert n==np.sum(pix[:,:,3]>0)
            return pix
        finally: lib.rsFreeDepth(d)
    m=r.Map(spacing=.006)
    modes=[]
    for mode in [0,1,2]:
        lib.rsMapPaintMode(m.map,mode)
        for _ in range(3): m.frame(z,rgb=(99,182,32))
        modes.append(m.cover.copy())
        assert np.all((m.cover[:,:,3]>0)==(z>0))
        v=np.empty((height*width,7),'f4')
        idx=np.empty(height*width*6,'u4')
        def mesh(n=len(idx)):
            return lib.rsMapTriangles(m.map,m.cover.ctypes.data,z.size,v.ctypes.data,v.size,idx.ctypes.data,n)
        assert mesh(3)<0
        count=mesh()
        assert count>z.size*4 and count%3==0
        assert np.all(idx[:count]<len(v))
        q=v[idx[:count]].reshape(-1,3,7)
        assert np.all(q[:,:,6]>0)
        assert np.max(np.ptp(q[:,:,2],axis=1))<.0001
        assert np.array_equal(v[:,6]>0,z.ravel()>0)
        assert np.max(np.abs(v[:,:3].reshape(height,width,3)-rays*z[:,:,None]))<1e-5
        assert np.all((q[:,:,3:]>=0)&(q[:,:,3:]<=1))
    assert np.abs(modes[1].astype(float)-modes[0]).mean()>25
    assert np.abs(modes[2].astype(float)-modes[1]).mean()>20
    print('Camera-anchored surface:',count//3,'triangles, 3 styles, no contour, occlusion or hole bridges')
    before=m.copy()
    p=inspect(m,z)
    assert np.array_equal(p[:,:,3]>0,z>0)
    # The current foreground hides a valid wall. Its data must survive.
    test=z.copy()
    test[10:80,75:145]=.52
    p=inspect(m,test)
    assert not p[10:80,75:145].any()
    assert p[140:,190:,3].min()>0
    assert not inspect(m,np.zeros_like(z)).any()
    assert not inspect(m,z,transform(np.pi,0,(0,0,0))).any()
    assert inspect(m,z,step=2)[:,:,3].mean()>70
    assert np.array_equal(before,m.copy())
    room=r.Map(spacing=.008)
    inp=np.full((height,width),1.85,dtype=np.float32)
    inp[:,108:]=0
    room.frame(inp)
    shift=transform(0,0,(1.85*23/212,0,0))
    p=inspect(room,np.full_like(inp,1.85),shift)
    assert p[:,:84,3].min()>0 and p[:,86:,3].max()==0
    print('Paused reprojection follows a 23-pixel camera shift, rejects nearer occluders and preserves every saved point')
if __name__=='__main__':
    if len(sys.argv)>1: verify(sys.argv[1])
    else:
        with TemporaryDirectory() as d:verify(r.compile_lib(d))
