"""Scan a tilted room with noise, clutter, a door and a high window sill."""
import ctypes as c
from pathlib import Path
import tempfile,subprocess
import numpy as np
from time import perf_counter

class Edge(c.Structure):
    _fields_=[('a',c.c_float*2),('b',c.c_float*2),('count',c.c_int32),('rms',c.c_float)]
class Slice(c.Structure):
    _fields_=[('points',c.c_void_p),('edges',c.POINTER(Edge)),('count',c.c_int32),
              ('lines',c.c_int32),('observed',c.c_int32),('grid',c.c_float),('owner',c.c_void_p)]
def load(tmp):
    file=Path(tmp)/'plan.so'
    subprocess.run(['c++','-std=c++17','-O3','-Wall','-Wextra','-Werror','-shared','-fPIC','App/Plan.cpp','-o',str(file)],check=True)
    lib=c.CDLL(str(file))
    lib.rsSection.restype=Slice
    lib.rsSection.argtypes=[c.c_void_p,c.c_int32]+[c.c_float]*4
    lib.rsFreeSection.argtypes=[Slice]
    lib.rsFreeSection.restype=None
    return lib
def test(lib):
    rng=np.random.default_rng(77)
    def sample(data,level=1.2,span=.18,pitch=.012,minimum=.35):
        points=np.ascontiguousarray(data,dtype='f4')
        item=lib.rsSection(points.ctypes.data,len(points),level-span/2,level+span/2,pitch,minimum)
        try:
            if not item.owner:return [],0
            edges=[]
            for e in item.edges[:item.lines]:
                edges.append((np.array(e.a),np.array(e.b),e.count,e.rms))
            assert item.observed>=item.count
            return edges,item.observed
        finally:
            lib.rsFreeSection(item)
    walls=[]
    for a,b in [((0,0),(2,0)),((2.9,0),(6,0)),((6,0),(6,3)),((6,3),(0,3)),((0,3),(0,0))]:
        a,b=np.array(a),np.array(b)
        n=int(np.linalg.norm(b-a)*470)
        xy=a+(b-a)*rng.random((n,1))+rng.normal(0,.003,(n,2))
        walls.append(np.column_stack((xy,rng.uniform(1,1.4,n))))
    floor=np.column_stack((rng.uniform(0,6,40000),rng.uniform(0,3,40000),rng.uniform(-.002,.002,40000)))
    noise=np.column_stack((rng.uniform(0,6,1800),rng.uniform(0,3,1800),rng.uniform(1,1.4,1800)))
    room=np.vstack([*walls,floor,noise])
    for angle in [0,.28,.74,1.42]:
        r=np.array([[np.cos(angle),-np.sin(angle)],[np.sin(angle),np.cos(angle)]])
        data=room.copy()
        data[:,:2]=data[:,:2]@r+[1,-2]
        rng.shuffle(data)
        edges,n=sample(data)
        assert 3700<n<4900
        lengths=sorted([np.linalg.norm(b-a) for a,b,_,_ in edges])
        print('angle',angle,'measurements',n,'edges',np.round(lengths,3))
        assert np.allclose(lengths,[2,3,3,3.1,6],atol=.2)
        for a,b,support,rms in edges:
            wall=(np.array([a,b])-[1,-2])@r.T
            assert rms<.009 and support>55
            if np.abs(wall[:,1]).max()<.03:
                assert wall[:,0].max()<2.12 or wall[:,0].min()>2.78
    assert sample(room,level=5)==([],0)
    assert sample(room,pitch=-.1)==([],0)
    assert sample(np.full((80,3),float('nan')))==([],0)
    dense=np.column_stack((rng.uniform(-3,3,750000),rng.uniform(-3,3,750000),rng.uniform(-.001,.001,750000)))
    t=perf_counter()
    edges,n=sample(dense,level=0)
    print("Flat floor, no fabricated wall segments:",n,len(edges),round(perf_counter()-t,3),"s")
    assert n==750000 and len(edges)==0
if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        test(load(tmp))
