"""Metric orientation tests for slanted rooms, sparse floors and isolated faces."""
import ctypes as c
import numpy as np
from pathlib import Path
import tempfile, subprocess, sys
f,i,v=c.c_float,c.c_int32,c.c_void_p
class Basis(c.Structure):
    _fields_=[('ground',i),('walls',i)]+[(s,f) for s in 'level angle fe we'.split()]
class Patch(c.Structure):
    _fields_=[('n',i)]+[(s,f) for s in 'x y z a b c e r'.split()]
def run(name):
    lib=c.CDLL(name)
    basis=lib.rsRoomBasis
    basis.argtypes=[v,i,f,f];basis.restype=Basis
    local=lib.rsLocalPlane
    local.argtypes=[v,i,f,v,f,i];local.restype=Patch
    rng=np.random.default_rng(42)
    def packed(p):
        return np.ascontiguousarray(np.pad(p,((0,0),(0,2))),np.float32)
    def detect(p,pitch=0.02,eye=0):
        m=packed(p)
        return basis(m.ctypes.data,len(m),pitch,eye)
    def plane(p,hit,kind=1,size=.38,pitch=.012):
        m=packed(p)
        x=np.array(hit,np.float32)
        return local(m.ctypes.data,len(m),pitch,x.ctypes.data,size,kind)
    def room(n=48000,angle=0,noise=.006,level=-1.52):
        def points(o,u,w):
            return np.array(o)+rng.uniform(-1,1,(n,1))*u+rng.uniform(-1,1,(n,1))*w
        y=level+1.35
        p=np.concatenate([points([0,level,0],[2.5,0,0],[0,0,2]),
                          points([0,y,2],[2.5,0,0],[0,1.35,0]),
                          points([2.5,y,0],[0,0,2],[0,1.35,0]),
                          points([0,level+.76,0],[.8,0,0],[0,0,.4])])
        p+=rng.normal(0,noise,p.shape)
        a=np.radians(angle)
        return p @ [[np.cos(a),0,np.sin(a)],[0,1,0],[-np.sin(a),0,np.cos(a)]]
    errors=[]
    for a in [-82,-41,-27.5,-11,-1,0,3.8,19.5,34.8,45,68,124,179]:
        p=room(angle=a)
        q=np.concatenate([p,rng.uniform([-3,-2,-3],[3,1.6,3],(850,3))])
        b=detect(q)
        err=abs((np.degrees(b.angle)-a+45)%90-45)
        errors.append(err)
        assert b.walls>40 and err<.22 and b.ground>30 and abs(b.level+1.52)<.009,(a,b.walls,np.degrees(b.angle),b.ground,b.level)
    print('13 irregular noisy room captures incl. furniture and outliers, max yaw error',round(max(errors),4),'degrees')
    for pitch in [.005,.012,.02,.05,.08]:
        p=room(angle=-17,n=int(min(120000,18/pitch**2)),noise=.009)
        b=detect(p,pitch)
        assert abs(b.level+1.52)<.009 and b.walls>15 and abs(np.degrees(b.angle)+17)<.4,(pitch,b.ground,b.level,b.walls,np.degrees(b.angle))
    print('5–80 mm storage and 9 mm depth scatter')
    p=room()
    wall=p[48000:96000]
    top=p[-48000:]
    assert detect(top).ground==0
    assert detect(wall).ground==0 and detect(wall).walls>20
    assert detect(np.concatenate([wall,top])).ground==0
    assert detect(p[:48000]).walls==0 and detect(p[:48000]).ground>0
    assert detect(p[::2],eye=.1).ground>10
    assert detect(np.array([[np.nan,1,3]]*2500)).walls==0
    for noise in [.003,.01]:
        p=room(noise=noise)
        q=plane(p,[0,0,2])
        assert q.n>600 and abs(q.c)>.999 and q.e<.012,(q.n,q.c,q.e)
        g=plane(p,[1,-1.52,1],kind=2)
        assert g.n>500 and abs(g.b)>.999
        assert plane(p,[0,0,2],kind=2).n==0
        assert plane(p,[1,-1.52,1],kind=1).n==0
        assert plane(p,[0,0,5]).n==0
        j=plane(p,[2.46,.03,2],kind=1)
        assert j.n>210 and abs(j.c)>.997
    tiny=wall*.09
    assert plane(tiny,[0,0,.18],kind=0,size=.045,pitch=.005).n>700
    assert plane(np.array([[0,0,k*.001] for k in range(500)]),[0,0,.2],0).n==0
    print('Local multi-point pick: walls, floors, corners, object faces, missing, line, wrong orientation and tabletop rejected')
if __name__=="__main__":
    if len(sys.argv)>1:run(sys.argv[1])
    else:
        with tempfile.TemporaryDirectory() as d:
            lib=str(Path(d)/'axes.so')
            subprocess.run(['c++','-std=c++17','-Wall','-Wextra','-Werror','-O3','-fPIC','-shared',
                            'App/RoomAxes.cpp','-o',lib],check=True)
            run(lib)
