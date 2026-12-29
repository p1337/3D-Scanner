"""Fixed station LiDAR checks over known rotations, noise and invalid motion."""
import ctypes as c
import numpy as np
import tempfile
import odometry as o

class Pivot(c.Structure):
    _fields_=[('ok',c.c_int32),('pairs',c.c_int32),('overlap',c.c_float),('agreement',c.c_float)]

def room(lib,pose,rng):
    directions=o.rays@pose[:3,:3].T
    pos=pose[:3,3]
    z=np.full((o.height,o.width),8.)
    for i,axis in [(0,2.4),(0,-2.8),(1,-1.45),(1,1.25),(2,-1.8),(2,1.8)]:
        with np.errstate(divide='ignore'):
            v=(axis-pos[i])/directions[:,:,i]
        z=np.minimum(z,np.where(v>0,v,8.))
    z+=rng.normal(0,.009,z.shape)
    return o.scan(lib,z,(rng.random(z.shape)>.085).astype('u1'))

def check(lib):
    lib.rsPivotCheck.argtypes=[o.Depth,o.Depth,c.c_void_p]
    lib.rsPivotCheck.restype=Pivot
    def compare(ref,current,pose):
        return lib.rsPivotCheck(ref,current,np.asfortranarray(pose,dtype=np.float32).ctypes.data)
    rng=np.random.default_rng(864)
    axis=[0,0,0]
    scores=[]
    for elevation in [0,.38,-.50]:
        prev=o.transform(0,elevation,axis)
        ref=room(lib,prev,rng)
        for degrees in range(10,361,10):
            pose=o.transform(np.deg2rad(degrees),elevation,axis)
            cur=room(lib,pose,rng)
            prior=o.transform(np.deg2rad(degrees+.25),elevation+.002,axis)
            r=compare(ref,cur,np.linalg.inv(prev)@prior)
            assert r.ok and r.overlap>.5 and r.agreement>.8,(degrees,r.agreement,r.overlap)
            scores.append(r.agreement)
            lib.rsFreeDepth(ref)
            prev,ref=pose,cur
        lib.rsFreeDepth(ref)
    print(f'{len(scores)} noisy rotations at three elevations accepted, min agreement {min(scores):.2%}')
    ref=o.render(lib,o.I,rng,.009,wall=True)
    view=o.transform(.24,.09,axis)
    wall=o.render(lib,view,rng,.009,wall=True)
    assert not lib.rsSupportsTracking(ref) and compare(ref,wall,view).ok
    wrong=o.transform(.24,.09,[0,0,-.165])
    shifted=o.render(lib,wrong,rng,.009,wall=True)
    assert not compare(ref,shifted,view).ok
    assert not compare(ref,shifted,wrong).ok
    assert not compare(ref,wall,o.transform(np.pi,0,axis)).ok
    invalid=o.I.copy(order='F')
    invalid[1,0]=np.nan
    assert not compare(ref,wall,invalid).ok
    empty=o.scan(lib,np.zeros((o.height,o.width)))
    assert not compare(empty,empty,o.I).ok
    # In-plane translation on an infinite flat patch is unobservable. It must
    # remain a stated assumption, never a hidden automatic tracking fallback.
    for frame in [ref,wall,shifted,empty]: lib.rsFreeDepth(frame)
    print('Fixed wall rotation accepted. Large depth mismatch, translation matrix, no overlap and corrupt inputs rejected.')

if __name__=="__main__":
    with tempfile.TemporaryDirectory() as d:
        check(o.library(d))
