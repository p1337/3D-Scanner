"""Rigid alignment must preserve scale, reject ambiguous marks and never force ICP."""
from pathlib import Path
import tempfile,subprocess
import ctypes as c
import numpy as np
from time import perf_counter

class Stats(c.Structure):
    _fields_=[('status',c.c_int32),('matches',c.c_int32),('rms',c.c_float),('max',c.c_float),
              ('overlap',c.c_float),('before',c.c_float),('after',c.c_float)]

def library(folder):
    file=Path(folder)/"register.so"
    subprocess.run(["c++","-Wall","-Wextra","-Werror","-O3","-std=c++17","-fPIC","-shared","App/Register.cpp","-o",str(file)],check=True)
    lib=c.CDLL(str(file))
    lib.rsRegister.restype=Stats
    lib.rsPolish.restype=Stats
    ptr,i,f=c.c_void_p,c.c_int32,c.c_float
    lib.rsRegister.argtypes=[ptr,ptr,i,i,ptr]
    lib.rsPolish.argtypes=[ptr,i,ptr,i,ptr,ptr,i,i,f,ptr]
    return lib
def test(lib):
    def aspoints(a):return np.array(a,dtype='f4',order='C')
    def fit(target,marks,gravity=False,data=None,cell=.008):
        a,b=aspoints(target),aspoints(marks)
        matrix=np.zeros((4,4),dtype='f4')
        args=[a.ctypes.data,b.ctypes.data,len(b),int(gravity)]
        if data is None:res=lib.rsRegister(*args,matrix.ctypes.data)
        else:
            fixed,moving=map(aspoints,data)
            res=lib.rsPolish(fixed.ctypes.data,len(fixed),moving.ctypes.data,len(moving),*args,cell,matrix.ctypes.data)
        return res,matrix.T
    rng=np.random.default_rng(42)
    for gravity in [False,True]:
        for n in range(3,8):
            for _ in range(40):
                src=rng.uniform(-1,1,(n,3))
                src[:3]=[[1,.2,0],[.1,1,1],[0,0,.1]]
                if gravity:
                    angle=rng.uniform(-np.pi,np.pi)
                    co,si=np.cos(angle),np.sin(angle)
                    r=np.array([[co,0,si],[0,1,0],[-si,0,co]])
                else:
                    r,_=np.linalg.qr(rng.normal(size=(3,3)))
                    if np.linalg.det(r)<0:r[:,0]*=-1
                t=rng.uniform(-10,10,3)
                expected=src@r.T+t
                result,mat=fit(expected,src,gravity)
                assert result.status==1 and result.max<2.e-6
                assert np.allclose(mat[:3,:3],r,atol=2.e-6)
                assert np.allclose(mat[:3,3],t,atol=2.e-6) and np.array_equal(mat[3],[0,0,0,1])
    print("400 rigid fits, full 3D and gravity-locked OK")
    a=np.array([[0,0,0],[1,.1,0],[0,.1,1],[0,1,0.]])
    assert fit(a[:2],a[:2])[0].status==0
    assert fit(a,np.zeros_like(a))[0].status==0
    assert fit(a,np.full_like(a,np.nan))[0].status==0
    assert fit(a,np.column_stack([np.arange(4),np.zeros((4,2))]))[0].status==0
    assert fit(a*1.25,a)[0].max>.1
    assert fit(a*np.array([-1,1,1]),a)[0].max>.2
    # Four unscaled references paired with small common pointing errors.
    # Three perpendicular walls overlap. 30% of the moving scan is unrelated.
    walls=[]
    for i in range(3):
        part=rng.uniform(0,1,(18000,3))
        part[:,i]=0
        walls.append(part)
    fixed=np.vstack(walls)
    moving=np.vstack([fixed[:40000],rng.uniform(1,2,(18000,3))])
    co,si=np.cos(.69),np.sin(.69)
    r=np.array([[co,0,si],[0,1,0],[-si,0,co]])
    t=np.array([.38,-.15,-.57])
    targets=a+np.array([.009,.008,-.006])
    marks=(a-t)@r
    moving=(moving-t)@r+rng.normal(0,.0007,moving.shape)
    for lock in [True,False]:
        start=perf_counter()
        stats,mat=fit(targets,marks,lock,(fixed,moving))
        print("ICP",stats.status,"coverage",round(stats.overlap,3),"before",round(stats.before,5),"after",
              round(stats.after,5),"time",round(perf_counter()-start,3),"s")
        assert stats.status==2 and .5<stats.overlap<.8 and stats.after<stats.before*.9
        assert np.linalg.norm(t-mat[:3,3])<.009
        assert abs(np.linalg.det(mat[:3,:3])-1)<1e-5
        if lock:assert np.array_equal(mat[:3,1],[0,1,0])
    stats,mat=fit(a,marks,True,(fixed,moving+10))
    assert stats.status==1 and stats.matches==0 and np.allclose(mat[:3,3],t)
    print("No overlap, collinear, reflection and scale mismatch checks OK")
if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(library(tmp))
