"""Geometry integrity, noise, volume, cancellation and export regression tests."""
import ctypes as C
from pathlib import Path
import subprocess
import tempfile
import time
import numpy as np
from pxr import Usd, UsdGeom
from surface import Mesh,vase

Callback=C.CFUNCTYPE(C.c_int32,C.c_void_p,C.c_float)


def configure(lib):
    lib.rsEditSurface.argtypes=[Mesh,C.c_int32,C.c_int32,Callback,C.c_void_p]
    lib.rsEditSurface.restype=Mesh
    lib.freeSurface.argtypes=[Mesh]
    lib.freeSurface.restype=None
    lib.buildSurface.restype=Mesh
    lib.buildSurface.argtypes=[C.c_void_p,C.c_void_p,C.c_int32,C.c_float]
    lib.saveUSDZ.argtypes=[Mesh,C.c_char_p]
    lib.saveUSDZ.restype=C.c_int32


def extract(m):
    assert m.vertices and m.indices and m.vertexCount>=3 and m.indexCount%3==0
    v=np.ctypeslib.as_array(C.cast(m.vertices,C.POINTER(C.c_float)),shape=(m.vertexCount,10))
    f=np.ctypeslib.as_array(C.cast(m.indices,C.POINTER(C.c_uint32)),shape=(m.indexCount//3,3))
    return v.copy(),f.copy()


def volume(v,f):
    a,b,c=v[f,:3].transpose(1,0,2).astype('f8')
    return np.sum(a*np.cross(b,c))/6


def analyze(v,f):
    assert f.max()<len(v) and np.isfinite(v).all()
    assert np.allclose(np.linalg.norm(v[:,3:6],axis=1),1,atol=1e-5)
    assert (v[:,6:]>=0).all() and (v[:,6:]<=1).all()
    a,b,c=v[f,:3].transpose(1,0,2)
    assert (np.linalg.norm(np.cross(b-a,c-a),axis=1)>1.e-10).all()
    canon=np.sort(f,axis=1)
    assert len(np.unique(canon,axis=0))==len(f)
    # Every undirected edge occurs twice with opposite directions or belongs
    # to the boundary. All radii are measured from the returned samples.
    edges=np.concatenate((f[:,[0,1]],f[:,[1,2]],f[:,[2,0]]))
    assert len(np.unique(edges,axis=0))==len(edges)
    keys,counts=np.unique(np.sort(edges,axis=1),axis=0,return_counts=True)
    assert counts.max()<=2
    border=np.unique(keys[counts==1])
    return len(v)-len(keys)+len(f),border


def grid(n,wrap):
    x,y=np.meshgrid(np.arange(n),np.arange(n))
    if wrap:
        t,u=x*2*np.pi/n,y*2*np.pi/n
        xyz=np.stack([(0.9+0.33*np.cos(t))*np.cos(u),(0.9+0.33*np.cos(t))*np.sin(u),0.33*np.sin(t)],axis=-1)
    else:
        z=np.random.default_rng(744).normal(size=(n,n))*.0013
        xyz=np.stack((x/(n-1),y/(n-1),z),axis=-1)
    v=np.zeros((n*n,10),'f4')
    v[:,:3]=xyz.reshape(-1,3)
    v[:,6:9]=np.clip(.5+.32*v[:,:3],0,1)
    v[:,9]=1
    i=np.arange(n*n,dtype='u4').reshape(n,n)
    j,k=np.roll(i,-1,axis=1),np.roll(i,-1,axis=0)
    l=np.roll(k,-1,axis=1)
    a=np.stack([i,j,k,k,j,l],axis=2)
    if not wrap:a=a[:-1,:-1]
    return v,np.ascontiguousarray(a.reshape(-1,3))


def test(lib,tmp):
    @Callback
    def monitor(_,fraction):
        updates.append(fraction)
        return 1
    @Callback
    def cancel(_,fraction):
        return fraction<.1
    for ring in [False,True]:
        v,f=grid(96,ring)
        inp=Mesh(v.ctypes.data,f.ctypes.data,len(v),f.size,0.015,None)
        for smooth,remain in [(3,100),(0,40),(2,20)]:
            updates=[]
            prior=extract(inp)
            out=lib.rsEditSurface(inp,smooth,remain,monitor,None)
            try:
                assert out.owner
                assert updates[0]==0 and updates[-1]==1 and min(np.diff(updates))>=0
                w,k=extract(out)
                assert np.array_equal(prior[0],v) and np.array_equal(prior[1],f)
                euler,border=analyze(w,k)
                ratio=len(k)/len(f)
                assert len(k)*100>=remain*len(f) and ratio<remain/100+.025
                if ring:
                    assert len(border)==0 and euler==0
                    loss=abs(1-volume(w,k)/volume(v,f))
                    print("Torus",len(f),len(k),"pairs",smooth,"volume change",round(loss*100,4),"%")
                    assert loss<.017
                else:
                    assert euler==1 and len(border)==4*95
                    boundary=np.where(np.logical_or(v[:,:2]==0,v[:,:2]==1).any(axis=1))[0]
                    assert set(map(tuple,w[border,:3]))==set(map(tuple,v[boundary,:3]))
                    before=np.std(v[:,2])
                    after=np.std(w[:,2])
                    print("Plane",len(f),len(k),"pairs",smooth,"rms mm",before*1000,after*1000)
                    if remain==100:assert after<.74*before
                if remain==20 and ring:
                    filename=tmp/'Reduced.usdz'
                    assert lib.saveUSDZ(out,str(filename).encode())==1
                    stage=Usd.Stage.Open(str(filename))
                    surf,=[UsdGeom.Mesh(p) for p in stage.Traverse() if p.IsA(UsdGeom.Mesh)]
                    assert len(surf.GetFaceVertexCountsAttr().Get())==len(k)
            finally:lib.freeSurface(out)
        assert not lib.rsEditSurface(inp,3,50,cancel,None).owner
        for a,b in [(-1,50),(20,100),(1,4),(1,130)]:
            assert not lib.rsEditSurface(inp,a,b,monitor,None).owner
    xyz,rgb=vase()
    original=lib.buildSurface(xyz.ctypes.data,rgb.ctypes.data,len(xyz),.004)
    try:
        updates=[]
        started=time.monotonic()
        out=lib.rsEditSurface(original,2,35,monitor,None)
        try:
            w,k=extract(out)
            assert np.isfinite(w).all() and k.max()<len(w)
            assert len(k)<.6*original.indexCount/3
            print("Measured vase",original.indexCount//3,len(k),"faces in",round(time.monotonic()-started,3),"s")
        finally:lib.freeSurface(out)
    finally:lib.freeSurface(original)


if __name__=="__main__":
    with tempfile.TemporaryDirectory() as d:
        path=Path(d)/'edit.so'
        subprocess.run(['c++','-std=c++17','-pthread','-Wall','-Wextra','-Werror','-O3','-fPIC','-shared',
                        'App/MeshEditing.cpp','App/Surface.cpp','App/USDZ.cpp','-lz','-o',str(path)],check=True)
        lib=C.CDLL(str(path))
        configure(lib)
        test(lib,Path(d))
