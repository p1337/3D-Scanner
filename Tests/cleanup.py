"""Cloud filtering must preserve objects on inclined tables and unrelated edits."""
from pathlib import Path
import tempfile,subprocess
import ctypes as c
import numpy as np
from time import perf_counter


class Result(c.Structure):
    _fields_=[("result",c.c_int32),("kept",c.c_int32),("components",c.c_int32),("x",c.c_float),
              ("z",c.c_float),("y",c.c_float),("support",c.c_float)]


def library(folder):
    file=Path(folder)/"cleanup.so"
    subprocess.run(["c++","-Wall","-Wextra","-Werror","-O3","-std=c++17","-fPIC","-shared","App/Cleanup.cpp","-o",str(file)],check=True)
    lib=c.CDLL(str(file))
    lib.rsSelect.restype=Result
    ptr,i,f=c.c_void_p,c.c_int32,c.c_float
    lib.rsSelect.argtypes=[ptr,i,i,ptr,f,f,i,f,ptr]
    return lib


def test(lib):
    def run(data,mode,seed=None,pitch=.01,radius=.04,minimum=20,margin=.008):
        raw=np.ascontiguousarray(data,dtype='f4')
        mask=np.zeros(len(data),dtype='u1')
        point=None if seed is None else np.ascontiguousarray(seed,dtype='f4')
        result=lib.rsSelect(raw.ctypes.data,len(raw),mode,point.ctypes.data if point is not None else None,
                            pitch,radius,minimum,margin,mask.ctypes.data)
        if result.result==1:
            assert mask.sum()==result.kept
        return result,mask.astype(bool)
    rng=np.random.default_rng(42)
    x,z=np.mgrid[-.72:.72:.009,-1.7:-.27:.009]
    bottom=lambda x,z: .042*x+.051*z-.74
    floor=np.stack((x,bottom(x,z)+rng.normal(0,.001,x.shape),z),axis=-1).reshape(-1,3)
    y,t=np.mgrid[.01:.35:.005,0:6.28:.05]
    def shell(x,r):
        a,b=r*np.sin(t)+x,r*np.cos(t)-1
        return np.stack((a,bottom(a,b)+y,b),axis=-1).reshape(-1,3)
    a=shell(-.23,.11)
    b=shell(.24,.07)[::2]
    all=np.vstack((floor,a,b))
    for mode,seed in [(4,None),(5,floor[9000])]:
        plane,mask=run(all,mode,seed)
        assert plane.result==1 and plane.kept==len(a)+len(b)
        assert np.allclose([plane.x,plane.z,plane.y],[.042,.051,-.74],atol=.0002)
        assert np.array_equal(all[mask],np.vstack((a,b)))
    print('Floor removed, both objects retained. Plane',plane.x,plane.z,plane.y)
    isolated=np.array([[1,.5,1],[-1,.5,1],[0,2,2],[0,1.999,2]])
    above=np.vstack((a,b,isolated))
    for mode,seed,expect in [(1,b[0],b),(2,None,a),(3,None,np.vstack((a,b)))]:
        result,mask=run(above,mode,seed,pitch=.012)
        assert result.result==1 and result.components==5
        assert np.array_equal(above[mask],expect)
    r,mask=run(above,0,a[0])
    # The scanner stores float32. Decide exact radius ties in these input coordinates.
    xyz=above.astype("f4").astype("f8")
    assert np.array_equal(np.linalg.norm(xyz-xyz[0],axis=1)>float(np.float32(.04)),mask)
    assert run(a,4)[0].result==-2
    assert run(floor,4)[0].result==-2
    assert run(all,0)[0].result==0
    assert run(np.full((6,3),float('nan')),1,np.zeros(3))[0].result==0
    assert run(a,2,pitch=0)[0].result==0
    grid=np.mgrid[:1000,:750].reshape(2,-1).T
    dense=np.column_stack((grid[:,0]*.01,grid[:,1]*.01,np.full(len(grid),-10)))
    start=perf_counter()
    r,_=run(dense,2,pitch=.011)
    assert r.kept==750000 and r.components==1
    print('Components, eraser, invalid inputs, full 750k point cloud OK in',round(perf_counter()-start,3),'s')


if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(library(tmp))
