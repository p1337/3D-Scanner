"""Compare live sections against Manifold's independent cuts of exported coordinates."""
import ctypes as c
from pathlib import Path
import tempfile
import time
import sys

import manifold3d as mf
import numpy as np
import practice
import print_mesh

class Section(c.Structure):
    _fields_ = [('xy',c.POINTER(c.c_float)),('offsets',c.POINTER(c.c_uint32)),
                ('points',c.c_int32),('loops',c.c_int32),('area',c.c_float),
                ('perimeter',c.c_float),('owner',c.c_void_p)]

def api(lib):
    lib.rsPrintSection.argtypes = [print_mesh.Model,c.c_float]
    lib.rsPrintSection.restype = Section
    lib.rsFreePrintSection.argtypes = [Section]
    lib.rsFreePrintSection.restype = None
    return lib

def inspect(lib,model,z):
    cut=lib.rsPrintSection(model,z)
    try:
        assert cut.owner and cut.points>=3 and cut.loops>=1,(z,cut.points)
        xy=np.ctypeslib.as_array(cut.xy,shape=(cut.points*2,)).reshape(-1,2).astype('f8')
        indices=np.ctypeslib.as_array(cut.offsets,shape=(cut.loops+1,))
        assert indices[0]==0 and indices[-1]==cut.points
        assert np.isfinite(xy).all() and (np.diff(indices.astype(int))>=3).all()
        a=p=0.
        for start,end in zip(indices[:-1],indices[1:]):
            pts=xy[start:end]
            other=np.roll(pts,1,axis=0)
            a+=np.sum(pts[:,0]*other[:,1]-pts[:,1]*other[:,0])/2
            p+=np.sum(np.linalg.norm(pts-other,axis=1))
        assert np.isclose(abs(a),cut.area,atol=.0002,rtol=.0001)
        assert np.isclose(p,cut.perimeter,atol=.002,rtol=.0001)
        return cut.loops,cut.area,cut.perimeter
    finally:
        lib.rsFreePrintSection(cut)

def run(lib,xyz,pitch,base,ring=False):
    points=np.ascontiguousarray(xyz,'f4')
    p=lib.rsPrintable(points.ctypes.data,len(points),pitch,print_mesh.Plan(110,5,0,3 if base else 0,2,1))
    try:
        assert p.closed
        v,f=print_mesh.read(p)
        vertex=np.ascontiguousarray(v[:,[0,2,1]]*[1000,-1000,1000],'f4')
        shape=mf.Manifold(mf.Mesh(vert_properties=vertex,tri_verts=np.ascontiguousarray(f,'u4')))
        assert shape.status()==mf.Error.NoError
        for invalid in [-1, -float('inf'),float('nan'),float('inf'),p.height,p.height+1]:
            result=lib.rsPrintSection(p,invalid)
            assert not result.owner and not result.points
            lib.rsFreePrintSection(result)
        if base:
            for z in [0,.001,2.5,4.99]:
                n,a,l=inspect(lib,p,z)
                assert n==1 and np.isclose(a,np.pi*p.baseWidth**2/4,rtol=.0001)
                assert np.isclose(l,np.pi*p.baseWidth,rtol=.0001)
            assert all(inspect(lib,p,z)[0]==2 for z in [5,5.01,5.1,5.5,11,15,24])
        if ring:
            assert inspect(lib,p,55)[0]==2
        times=[]
        for z in np.linspace(.0512,p.height-.0617,43):
            t=time.perf_counter()
            n,a,l=inspect(lib,p,z)
            times.append(time.perf_counter()-t)
            oracle=shape.slice(float(np.float32(z)))
            assert np.isclose(a,oracle.area(),rtol=.00002,atol=.0001),(z,a,oracle.area())
            assert n==oracle.num_contour(),(z,n,oracle.num_contour())
        print(('Disk' if base else 'Ring' if ring else 'Bare'),len(f),'triangles, 43 reference sections OK',
              round(np.median(times)*1e3,1),'ms per cut incl. ctypes and NumPy checks',flush=True)
    finally:
        lib.rsFreePrint(p)

def check_orbit_presets(lib, xyz, pitch):
    # The editor suggests 180 mm for this fixture. The store's downloadable
    # Orbit examples use 110 mm. Check both at HD, Fein and Max.
    points = np.ascontiguousarray(xyz, "f4")
    for height in (110, 180):
        for tier in range(3):
            plan = print_mesh.Plan(height, 5, 0, 3, tier, 1)
            p = lib.rsPrintable(points.ctypes.data, len(points), pitch, plan)
            try:
                assert p.closed and abs(p.height - (height + 5)) < 0.001
                base, footprint, _ = inspect(lib, p, 2.5)
                contacts, contact_area, _ = inspect(lib, p, 5.1)
                assert base == 1 and contacts == 2, (height, tier, base, contacts)
                assert np.isclose(footprint, np.pi * p.baseWidth**2 / 4, rtol=0.0001)
                assert 0 < contact_area < footprint
            finally:
                lib.rsFreePrint(p)
    print("Both Orbit sizes · all three quality levels · round base and two boots OK", flush=True)


if __name__=='__main__':
    with tempfile.TemporaryDirectory() as tmp:
        lib=api(print_mesh.setup(c.CDLL(sys.argv[1])) if len(sys.argv)>1 else print_mesh.library(tmp))
        project,orbit=practice.read()
        check_orbit_presets(lib, orbit['xyz'], project['voxelSize'])
        run(lib,orbit['xyz'],project['voxelSize'],True)
        run(lib,orbit['xyz'],project['voxelSize'],False)
        u,v=np.meshgrid(np.linspace(0,2*np.pi,196,endpoint=False),np.linspace(0,2*np.pi,80,endpoint=False))
        r=.060+.024*np.cos(v)
        torus=np.stack((r*np.cos(u),.024*np.sin(v),r*np.sin(u)),axis=-1).reshape(-1,3)
        run(lib,torus,.002,False,True)
