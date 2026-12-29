"""Reproject metric rooms, depth errors, occlusions and pose errors through the native map."""
from odometry import Depth, transform, render, scan, rays, width, height, I, focal
import ctypes as c
from pathlib import Path
import tempfile, subprocess, time, sys
import numpy as np

i, f, ptr = c.c_int32, c.c_float, c.c_void_p
class Stats(c.Structure):
    _fields_ = [(name, i) for name in "count used added updated retired confirmed full".split()] + [("pitch",f)]
class Fit(c.Structure):
    _fields_ = [("applied",i),("pairs",i)] + [(name,f) for name in "before after overlap shift turn".split()]

def compile_lib(path):
    name = str(Path(path)/'map.so')
    subprocess.run(['c++','-std=c++17','-Wall','-Wextra','-Werror','-O3','-fPIC','-shared',
                    'App/Refinement.cpp','App/Odometry.cpp','-o',name],check=True)
    return name

def prepare(name):
    global lib
    lib = c.CDLL(name)
    for symbol,args,res in [
        ("rsDepth", [ptr,i,ptr,i,i,i,f,f,f,f],Depth), ("rsFreeDepth",[Depth],None),
        ("rsMapCreate",[f,f,i,i],ptr),("rsMapFree",[ptr],None),
        ("rsMapClip",[ptr,ptr,ptr],i),
        ("rsMapAlign",[ptr,Depth,ptr,ptr],Fit),
        ("rsMapIntegrate",[ptr,Depth,ptr,ptr,i,i,ptr,i],Stats),
        ("rsMapReplay",[ptr,ptr,i,i,i,ptr,f,ptr,ptr,i,i],Stats),
        ("rsMapCopy",[ptr,ptr,i],i),("rsMapJournal",[ptr,ptr,i],i),
        ("rsEstimateFaces",[ptr,i,f,ptr],i)
    ]:
        fn=getattr(lib,symbol); fn.argtypes=args;fn.restype=res
record=np.dtype([('p','3f4'),('rgb','3u1'),('flag','u1'),('n','3i1'),('grade','u1')])
sensor=np.dtype([('z','f4'),('rgb','3u1'),('valid','u1')])

class Map:
    def __init__(self,spacing=0.01,distance=5,adaptive=False,limit=750000):
        self.map=lib.rsMapCreate(spacing,distance,adaptive,limit)
        assert self.map
        self.n=0
    def __del__(self):
        if self.map: lib.rsMapFree(self.map)
    def frame(self,depth,pose=I,correct=False,rgb=None,stride=1):
        if not isinstance(depth,Depth): depth=scan(lib,depth)
        m=pose.copy(order='F')
        self.fit=None
        if correct:
            self.fit=lib.rsMapAlign(self.map,depth,pose.ctypes.data,m.ctypes.data)
        self.pose=m
        pixels=np.zeros(((height+stride-1)//stride,(width+stride-1)//stride,4),'u1')
        samples=None
        if rgb is not None:
            samples=np.zeros(pixels.shape[:2],dtype=[('p','3f4'),('rgb','3u1'),('flag','u1')])
            samples['flag']=1
            samples['rgb']=rgb
        self.stat=lib.rsMapIntegrate(self.map,depth,m.ctypes.data,
            samples.ctypes.data if rgb is not None else None,pixels.size//4,stride,
            pixels.ctypes.data,pixels.nbytes)
        assert self.stat.count>=0
        self.n=self.stat.count
        self.cover=pixels
        lib.rsFreeDepth(depth)
        return self.stat
    def copy(self,limit=750000):
        p=np.zeros(min(limit,self.n),record)
        assert lib.rsMapCopy(self.map,p.ctypes.data,len(p))==len(p)
        return p
    def replay(self,z,pose=I,align=True,gray=False,scale=1):
        raw=np.zeros((height,width),sensor)
        raw['z']=z
        raw['valid'][raw['z']>0]=3 if gray else 2
        raw['rgb']=(108,87,32)
        k=np.array([focal/width,focal/height,.5,.5],np.float32)
        m=pose.copy(order='F')
        stat=lib.rsMapReplay(self.map,raw.ctypes.data,raw.nbytes,width,height,k.ctypes.data,
                             scale,pose.ctypes.data,m.ctypes.data,align,gray)
        assert stat.count>=0
        self.n=stat.count
        self.pose=m
        return stat

def wall_test(offset,replay=False):
    m=Map()
    true=4.5
    near=1.35
    for j in range(5):
        d=true+offset
        if replay:m.replay(d)
        else:m.frame(d,rgb=(255,4,0),correct=True)
    region=lambda p:p[(abs(p['p'][:,0])<0.7)&(abs(p['p'][:,1])<0.5)]
    p=region(m.copy())
    assert len(p)>2000 and np.abs(p['p'][:,2]+true+offset).max()<1e-5
    if not replay: assert m.cover[height//2,width//2,3]==83 and m.cover[height//2,width//2,0]>210
    t=transform(0,0,(0,0,-true+near))
    if replay: m.replay(near,t)
    else: m.frame(near,t,correct=True,rgb=(0,99,248))
    q=region(m.copy())
    assert sum(abs(q['p'][:,2]+true)>0.02)>=.90*len(p), "deleted after one contradiction"
    for j in range(5):
        if replay:m.replay(near,t)
        else:m.frame(near,t,correct=True,rgb=(0,99,248))
        assert np.allclose(m.pose,t,atol=.0002), 'far surface biased the current camera'
    q=region(m.copy())
    assert abs(q['p'][:,2]+true).max()<.0001, np.percentile(q['p'][:,2],[0,1,50,90,100])
    if not replay:
        assert np.all(q['rgb']==np.array([0,99,248]))
        assert (q['grade']==3).mean()>.995 and np.all(q['n'][:,2]>122)
        assert m.cover[height//2,width//2,3]==123 and m.cover[height//2,width//2,1]<115
    # Return to the distant viewpoint. The newly refined wall must stay put.
    for j in range(3):
        if replay:m.replay(d)
        else:m.frame(d,rgb=(255,4,0),correct=True)
    r=region(m.copy())
    assert abs(r['p'][:,2]+true).max()<.001, np.percentile(r['p'][:,2],[0,1,50,90,100])
    print("RGB-D replay" if replay else "Live",f"{true+offset:.2f} → {near:.2f} → {true+offset:.2f} m · {len(p)} old, {len(q)} refined, zero old-layer returns")

def occlusion():
    m=Map()
    for _ in range(5): m.frame(4.5)
    before=m.copy()
    p=transform(0,0,[0,0,-3])
    for _ in range(10): m.frame(.92,p)
    after=m.copy()
    assert sum(abs(after['p'][:,2]+4.5)<.00001)==len(before)
    assert sum(abs(after['p'][:,2]+3.92)<.00001)>3000
    print("Preserved",len(before),"occluded points behind a real object")
    for _ in range(5):m.frame(0,p)
    assert np.all(m.cover==0) and m.n==len(after)
    # A distant poor depth estimate cannot erode a detailed near object.
    for _ in range(7):m.frame(4.45)
    assert sum(abs(m.copy()['p'][:,2]+3.92)<.00001)>3000

def range_test():
    m=Map(distance=1.3)
    z=np.full((height,width),1.22)
    z[60:90,110:145]=0
    mask=(np.linalg.norm(rays,axis=2)*z<=1.3)&(z>0)
    for step in (1,2):
        m.frame(z,rgb=(19,234,98),stride=step)
        assert np.array_equal(m.cover[:,:,3]>0,mask[::step,::step])
        assert np.linalg.norm(m.copy()['p'],axis=1).max()<=1.30001
    n=m.n
    m.frame(1.31)
    assert m.n==n and np.all(m.cover==0)
    assert np.all(m.copy()['rgb']==[19,234,98])
    m.frame(1.22)
    assert np.all(m.copy()['rgb'][:n]==[19,234,98])
    small=m.copy(128)
    assert len(small)==128 and np.ptp(small['p'][:,0])>.7
    p=m.copy()
    journal=np.empty(m.n,dtype=[('p','3f4'),('rgb','3u1')])
    assert not lib.rsMapJournal(m.map,journal.ctypes.data,journal.nbytes-1)
    assert lib.rsMapJournal(m.map,journal.ctypes.data,journal.nbytes)
    assert np.array_equal(journal['p'],p['p']) and np.array_equal(journal['rgb'],p['rgb'])
    print("Radial clip 1.30 m and RGB overlay mask, gray preserves RGB, journal verified")
    assert not lib.rsMapCreate(.01,5.1,1,750000)

def alignment():
    rng=np.random.default_rng(42)
    m=Map(spacing=.012)
    for _ in range(4): m.frame(render(lib,I,rng,.0015),correct=True)
    true=transform(.038,-.012,[.02,.04,.058])
    drift=transform(.047,-.019,[.041,.025,.089])
    m.frame(render(lib,true,rng,.0015),drift,True)
    fit=m.fit
    print("Overlap",fit.overlap,"pairs",fit.pairs,"RMS",fit.before,"→",fit.after,
          "pose error",np.linalg.norm(m.pose[:3,3]-true[:3,3]))
    assert fit.applied and fit.after<.0055 and fit.after<.35*fit.before
    assert np.linalg.norm(m.pose[:3,3]-true[:3,3])<.006
    assert np.max(np.abs(m.pose[:3,:3]-true[:3,:3]))<.004
    # No reliable support. Keep the prior exactly, no injected motion.
    other=transform(-.1,0,[0,0,-1.2])
    m.frame(0,other,True)
    assert not m.fit.applied and np.array_equal(m.pose,other)
    m=Map()
    for j in range(3):m.frame(1.9)
    drift=transform(0,0,[.1,-.12,.035])
    m.frame(1.9,drift,True)
    print("Single plane",m.pose[:3,3])
    assert m.fit.applied and abs(m.pose[2,3])<.001 and np.allclose(m.pose[:2,3],drift[:2,3],atol=1.e-6,rtol=0)
    assert np.max(abs(m.pose[:3,:3]-I[:3,:3]))<.001

def capacity():
    m=Map(.004,5,True,50000)
    for i in range(8):
        m.frame(2,transform(.42*i,0,[0,0,0]))
        assert m.n<=50000
    assert m.stat.pitch>.004
    print("Adaptive grid",m.stat.pitch,m.n)
    m=Map(.004,5,False,2000)
    m.frame(3.9)
    assert m.n==2000 and m.stat.full
    m.frame(3.9)
    assert m.n==2000 and m.stat.updated>0
    # At full capacity better quality can still free slots.
    m.frame(.5,transform(0,0,[0,0,-3.3]))
    assert m.n<=2000

def verify():
    range_test()
    alignment()
    for side in (-.075,.075):
        wall_test(side)
        wall_test(side,True)
    occlusion()
    capacity()

if __name__=='__main__':
    with tempfile.TemporaryDirectory() as path:
        prepare(compile_lib(path) if len(sys.argv)==1 else sys.argv[1])
        verify()
