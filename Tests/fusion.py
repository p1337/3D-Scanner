"""Reproject analytic RGB-D views and check TSDF sign, scale, support and colours."""
import ctypes as c
from pathlib import Path
import tempfile
import subprocess
import numpy as np


class Mesh(c.Structure):
    _fields_ = [('vertices',c.c_void_p),('indices',c.c_void_p),('vertexCount',c.c_int32),
                ('indexCount',c.c_int32),('pitch',c.c_float),('owner',c.c_void_p)]


def load(tmp):
    path = str(Path(tmp) / 'fusion.so')
    subprocess.run(['c++','-std=c++17','-pthread','-O3','-Wall','-Wextra','-Werror','-shared','-fPIC',
                    'App/Surface.cpp','App/Fusion.cpp','-o',path],check=True)
    lib=c.CDLL(path)
    ptr,i,f=c.c_void_p,c.c_int32,c.c_float
    lib.rsBeginFusion.argtypes=[ptr,i,f]
    lib.rsBeginFusion.restype=ptr
    lib.rsBeginFineFusion.argtypes=[ptr,i,f,i]
    lib.rsBeginFineFusion.restype=ptr
    lib.buildFineSurface.argtypes=[ptr,ptr,i,f,i]
    lib.buildFineSurface.restype=Mesh
    lib.rsUseNormalDistance.argtypes=[ptr]
    lib.rsUseNormalDistance.restype=i
    lib.rsFreeFusion.argtypes=[ptr]
    lib.rsFreeFusion.restype=None
    lib.rsIntegrate.argtypes=[ptr,ptr,i,i,i,ptr,ptr,f,i]
    lib.rsIntegrate.restype=i
    lib.rsExtractFusion.argtypes=[ptr,i]
    lib.rsExtractFusion.restype=Mesh
    lib.freeSurface.argtypes=[Mesh]
    lib.freeSurface.restype=None
    return lib


def data(mesh):
    assert mesh.owner
    vs=np.ctypeslib.as_array(c.cast(mesh.vertices,c.POINTER(c.c_float)),shape=(mesh.vertexCount,10))
    faces=np.ctypeslib.as_array(c.cast(mesh.indices,c.POINTER(c.c_uint32)),shape=(mesh.indexCount//3,3))
    assert np.isfinite(vs).all() and (faces<mesh.vertexCount).all()
    assert np.allclose(np.linalg.norm(vs[:,3:6],axis=1),1,atol=1.e-5)
    assert np.all((vs[:,6:]>=0) & (vs[:,6:]<=1))
    return vs,faces


W,H=160,120
K=np.array([.88,1.05,.5,.5],dtype='f4')
V,U=np.mgrid[0:H,0:W]
X,Y=((U+.5)/W-K[2])/K[0],(K[3]-(V+.5)/H)/K[1]


def add(lib,volume,pose,z,mask=False,scale=1):
    m=np.ascontiguousarray(pose.T,dtype='f4')
    rgbd=np.zeros((H,W,8),dtype='u1')
    rgbd[:,:,:4]=np.ascontiguousarray(z,dtype='f4').view('u1').reshape(H,W,4)
    rgbd[:,:,4:]=[40,125,236,2]
    if mask:
        rgbd[:,W//2:,7] |= 128
    return lib.rsIntegrate(volume,rgbd.ctypes.data,rgbd.size,W,H,K.ctypes.data,m.ctypes.data,scale,int(mask))


def plane(lib):
    # A cropped planar surface in a project which was rescaled around the origin.
    scale=1.27
    pose=np.eye(4)
    pose[0,3]=0.035
    z=np.full_like(X,1.)
    cloud=(np.stack((X+pose[0,3],Y,-z),axis=-1)*scale).reshape(-1,3)
    cloud=np.ascontiguousarray(cloud[cloud[:,1]<0.16],dtype='f4')
    volume=lib.rsBeginFusion(cloud.ctypes.data,len(cloud),0.012)
    assert volume
    assert add(lib,volume,pose,z,True,scale)>3000
    assert not lib.rsExtractFusion(volume,2).owner
    assert add(lib,volume,pose,z,True,scale)>3000
    mesh=lib.rsExtractFusion(volume,2)
    lib.rsFreeFusion(volume)
    try:
        vs,faces=data(mesh)
        assert len(faces)>4000 and vs[:,0].max()<pose[0,3]*scale+0.001 and vs[:,1].max()<0.17
        assert np.allclose(vs[:,2],-scale,atol=1.e-5)
        assert np.mean(vs[:,5]>.9999)>.99
        assert np.allclose(vs[:,6:9]*255,[40,125,236],atol=1)
        print('Calibrated masked plane',len(faces),'triangles, orientation, colour, two views and crop OK')
    finally:
        lib.freeSurface(mesh)
    cloud[0,0]=np.nan
    assert not lib.rsBeginFusion(cloud.ctypes.data,len(cloud),.01)


def sphere(lib,level=0,normal=False):
    r,d=.21,.68
    angles=np.linspace(0,2*np.pi,240,endpoint=False)
    t=np.linspace(-np.pi/2,np.pi/2,120)[:,None]
    xyz=np.stack((r*np.cos(t)*np.cos(angles),r*np.sin(t)+0*angles,r*np.cos(t)*np.sin(angles)),axis=2)
    cloud=np.ascontiguousarray(xyz.reshape(-1,3),dtype='f4')
    volume=lib.rsBeginFineFusion(cloud.ctypes.data,len(cloud),.007,level) if level else lib.rsBeginFusion(cloud.ctypes.data,len(cloud),.007)
    if normal:assert lib.rsUseNormalDistance(volume)==1
    a=1+X*X+Y*Y
    disc=d*d-a*(d*d-r*r)
    z=np.where(disc>0,(d-np.sqrt(np.maximum(0,disc)))/a,0)
    rng=np.random.default_rng(77)
    for i,angle in enumerate(np.linspace(0,2*np.pi,24,endpoint=False)):
        elev=[.5,0,-.5][i%3]
        back=np.array([np.sin(angle)*np.cos(elev),np.sin(elev),np.cos(angle)*np.cos(elev)])
        right=np.array([np.cos(angle),0,-np.sin(angle)])
        pose=np.eye(4)
        pose[:3,:3]=np.column_stack([right,np.cross(back,right),back])
        pose[:3,3]=d*back
        error=rng.normal(0,.0018,size=z.shape)
        assert add(lib,volume,pose,z+error)>3000
    mesh=lib.rsExtractFusion(volume,2)
    lib.rsFreeFusion(volume)
    try:
        vs,faces=data(mesh)
        radius=np.linalg.norm(vs[:,:3],axis=1)
        err=np.abs(radius-r)
        outward=(vs[:,:3]*vs[:,3:6]).sum(axis=1)/radius
        print('Sphere, 24 views',len(faces),'triangles, radius error median and p99 (mm)',
              np.quantile(err*1000,[.5,.99]),'outward fraction',np.mean(outward>.8))
        assert len(faces)>20000 and np.quantile(err,.99)<.004 and np.mean(outward>.8)>.90
        assert np.allclose(vs[:,:3].max(axis=0),r,atol=.02)
        return mesh.pitch,len(faces),np.median(err),np.mean(outward>.8)
    finally:
        lib.freeSurface(mesh)


def sloped(lib,level):
    # A slope with a cutout and a separate, farther surface to the right.
    # Neither a tilted view nor smoothing should invent an intermediate wall.
    z=1.0/(1+1.30*X)
    z[X>.21]=1.75
    valid=(X>-.2)&(X<.36)&(np.abs(Y)<.3)
    panel=np.stack((X*z,Y*z,-z),axis=2)
    cloud=np.ascontiguousarray(panel[valid],dtype="f4")
    blocked=(np.abs(X)<.064)&(np.abs(Y)<.093)
    pose=np.eye(4,dtype="f4")
    volume=lib.rsBeginFineFusion(cloud.ctypes.data,len(cloud),.016,level) if level else lib.rsBeginFusion(cloud.ctypes.data,len(cloud),.016)
    assert volume and lib.rsUseNormalDistance(volume)==1
    try:
        for i in range(5):
            # Synthetic calibrated subpixel translations across a fixed plane.
            shift=(i-2)*.002
            moved=(1.0-1.30*shift)/(1+1.30*X)
            moved[X>.21]=1.75
            rgba=np.zeros((H,W,8),dtype="u1")
            rgba[:,:,:4]=np.ascontiguousarray(moved,dtype="f4").view("u1").reshape(H,W,4)
            rgba[:,:,4:]=[255,85,255,2]
            rgba[blocked,7]|=128
            rgba[~valid,7]=0
            pose[3,0]=shift
            assert lib.rsIntegrate(volume,rgba.ctypes.data,rgba.size,W,H,K.ctypes.data,pose.ctypes.data,1,1)>3000
            assert lib.rsUseNormalDistance(volume)==0
            if not i:
                assert not lib.rsExtractFusion(volume,2).owner
        first=lib.rsExtractFusion(volume,2)
        again=lib.rsExtractFusion(volume,2)
        try:
            v,f=data(first)
            b,g=data(again)
            assert np.array_equal(v,b) and np.array_equal(f,g)
            assert len(f)>5000 and np.all(v[:,6]>.9999) and np.all(v[:,8]>.9999)
            x,y,z=v[:,:3].T
            assert not np.any((np.abs(x/z)<.049)&(np.abs(y/z)<.075))
            assert np.max(np.ptp(v[f,2],axis=1))<.055
            far=z<-1.60
            assert far.sum()>500 and (~far).sum()>2000
            assert np.max(np.abs(z[far]+1.75))<.0001
            near=(~far)&(np.abs(x/z)<.18)&(np.abs(y/z)<.28)
            error=np.abs(z[near]+1-1.3*x[near])/np.hypot(1,1.30)
            assert np.quantile(error,.99)<.0025
            print("Slope, mask, step, saturation, repeated extraction",level,len(f),"faces, p99 error [mm]",round(1000*np.quantile(error,.99),3))
        finally:
            lib.freeSurface(first)
            lib.freeSurface(again)
    finally:
        lib.rsFreeFusion(volume)


def corridor(lib):
    # Same patch with an isolated distant wall and empty intervening slices.
    # A dense grid limited by the longest side previously lost small features.
    z=np.ones_like(X)
    xyz=np.stack((X,Y,-z),axis=-1).reshape(-1,3)
    cloud=np.ascontiguousarray(np.concatenate([xyz,xyz+[0,0,14.6]]),dtype='f4')
    rgb=np.full((len(cloud),3),155,dtype='u1')
    p=[]
    for level in range(3):
        v=lib.rsBeginFineFusion(cloud.ctypes.data,len(cloud),.05,level) if level else lib.rsBeginFusion(cloud.ctypes.data,len(cloud),.05)
        for k in [0,14.6]:
            pose=np.eye(4)
            pose[2,3]=k
            for _ in range(2): assert add(lib,v,pose,z)>100
        out=lib.rsExtractFusion(v,2)
        lib.rsFreeFusion(v)
        other=lib.buildFineSurface(cloud.ctypes.data,rgb.ctypes.data,len(cloud),.05,level)
        try:
            vs,tris=data(out)
            assert np.ptp(vs[tris,2],axis=1).max()<1.e-4
            assert np.ptp(vs[:,2])>14.5
            data(other)
            p.append([out.pitch,other.pitch])
        finally:
            lib.freeSurface(out)
            lib.freeSurface(other)
    print("14.6 m corridor pitches, depth + points [mm]",(np.array(p)*1000).round(2))
    assert (np.diff(p,axis=0)<0).all() and p[2][0]<.02
    assert not lib.rsBeginFineFusion(cloud.ctypes.data,len(cloud),.05,0)
    assert not lib.rsBeginFineFusion(cloud.ctypes.data,len(cloud),.05,3)
    cloud[1,0]=np.inf
    assert not lib.rsBeginFineFusion(cloud.ctypes.data,len(cloud),.05,2)


if __name__=='__main__':
    with tempfile.TemporaryDirectory() as tmp:
        impl=load(tmp)
        plane(impl)
        sizes=[sphere(impl,i) for i in range(3)]
        assert sizes[0][0]>sizes[1][0]>sizes[2][0] and sizes[0][1]<sizes[1][1]<sizes[2][1]
        assert impl.rsUseNormalDistance(None)==0
        for i in range(3):
            revised=sphere(impl,i,True)
            assert revised[1]>sizes[i][1]
            assert revised[2]<sizes[i][2] and revised[3]>=sizes[i][3]
            sloped(impl,i)
        corridor(impl)
