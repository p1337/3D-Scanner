"""Production STL/3MF geometry, independent parser and manifold regression tests."""
import subprocess, tempfile, zipfile
from pathlib import Path
import lib3mf, trimesh
import ctypes as c
import numpy as np,time
class Mesh(c.Structure):
    _fields_ = [('vertices',c.c_void_p),('indices',c.c_void_p),('vertexCount',c.c_int32),('indexCount',c.c_int32),('pitch',c.c_float),('owner',c.c_void_p)]
class Plan(c.Structure):
    _fields_ = [('height',c.c_float),('thickness',c.c_float),('width',c.c_float),('base',c.c_int32),('detail',c.c_int32),('bridge',c.c_int32)]
class Model(c.Structure):
    _fields_ = [('surface',Mesh),('width',c.c_float),('depth',c.c_float),('height',c.c_float),('volume',c.c_float),('baseWidth',c.c_float),('retained',c.c_float),('islands',c.c_int32),('closed',c.c_int32)]
def setup(lib):
    lib.rsPrintable.argtypes=[c.c_void_p,c.c_int32,c.c_float,Plan]
    lib.rsPrintable.restype=Model
    lib.rsFreePrint.argtypes=[Model]
    lib.rsFreePrint.restype=None
    lib.rsWrite3MF.argtypes=[Model,c.c_char_p]
    lib.rsWriteSTL.argtypes=[Model,c.c_char_p]
    return lib
def ellipsoid(rx=.1,ry=.1,rz=.1,center=(0,0,0),n=105,m=154):
    t = np.linspace(0,np.pi,n)[:,None]
    angle = np.linspace(0,2*np.pi,m,endpoint=False)[None,:]
    xyz=np.stack([rx*np.sin(t)*np.cos(angle),ry*np.cos(t)+0*angle,rz*np.sin(t)*np.sin(angle)],axis=2)
    return np.ascontiguousarray(xyz.reshape(-1,3)+np.array(center),dtype='f4')
def read(p):
    s=p.surface
    vs=np.ctypeslib.as_array(c.cast(s.vertices,c.POINTER(c.c_float)),shape=(s.vertexCount,10))
    faces=np.ctypeslib.as_array(c.cast(s.indices,c.POINTER(c.c_uint32)),shape=(s.indexCount//3,3))
    return vs,faces

def mannequin():
    # A segmented standing pose with feet, legs, a loose coat, sleeves and head.
    parts=[ellipsoid(.26,.41,.155,(0,1.08,0),110,90),
           ellipsoid(.115,.155,.135,(0,1.62,0),64,64),
           ellipsoid(.082,.14,.08,(0,1.46,0),40,36)]
    for sign in (-1,1):
        parts.extend([
            ellipsoid(.103,.49,.108,(sign*.128,.49,0),120,65),
            ellipsoid(.099,.08,.157,(sign*.13,.081,-.045),50,50),
            ellipsoid(.086,.34,.094,(sign*.249,1.082,0),90,48)])
    xyz=np.concatenate(parts)
    # Include tiny floating spots that should not produce separate shells.
    return np.ascontiguousarray(np.concatenate([xyz,np.array([[.37,.11,-.23],[-.37,.22,.21]])]),dtype='f4')

def library(d):
    path=str(Path(d)/'print.so')
    subprocess.run(['c++','-std=c++17','-Wall','-Wextra','-O3','-fPIC','-shared','App/Printer.cpp',
                    'App/PrintFiles.cpp','-lz','-o',path],check=True)
    return setup(c.CDLL(path))

def verify(lib,folder,points,voxel,plan,export):
    start=time.perf_counter()
    res=lib.rsPrintable(points.ctypes.data,len(points),voxel,plan)
    try:
        assert res.closed==1 and res.volume>0 and res.retained>0.95
        assert abs(res.height-(plan.height+(plan.thickness if plan.base else 0)))<.02
        t=time.perf_counter()-start
        vs,faces=read(res)
        assert np.isfinite(vs).all() and (faces<res.surface.vertexCount).all()
        assert np.allclose(np.linalg.norm(vs[:,3:6],axis=1),1,atol=.001)
        obj=trimesh.Trimesh(vs[:,:3].copy(),faces.copy(),process=False)
        assert obj.is_volume and obj.is_watertight and obj.is_winding_consistent and obj.body_count==1
        assert np.isclose(obj.volume*1e6,res.volume,rtol=0.001)
        if plan.base:
            bottom=vs[vs[:,1]<0.00005]
            assert len(bottom)>20 and np.ptp(bottom[:,0])*1000>plan.width*0.70
        print(f'{len(points)} pts · base {plan.base} · {len(faces)} faces · {res.height:.1f} mm · {res.volume:.1f} cm³ · retained {res.retained:.1%} · {t:.2f} s',flush=True)
        if not export:return
        paths=[Path(folder)/f'print-{plan.base}.{ext}' for ext in ('stl','3mf')]
        stl,mf=paths
        assert lib.rsWriteSTL(res,str(stl).encode())==1 and lib.rsWrite3MF(res,str(mf).encode())==1
        assert stl.stat().st_size==84+50*len(faces)
        readback=trimesh.load_mesh(stl)
        assert readback.is_volume and readback.is_watertight and readback.is_winding_consistent
        assert readback.body_count==1 and np.isclose(readback.volume*0.001,res.volume,rtol=0.001)
        assert np.allclose(readback.extents,[res.width,res.depth,res.height],atol=.01) and abs(readback.bounds[0][2])<0.0001
        with zipfile.ZipFile(mf) as z:
            assert z.testzip() is None and len(z.namelist())==3
        wrapper=lib3mf.get_wrapper()
        model=wrapper.CreateModel()
        reader=model.QueryReader('3mf')
        reader.SetStrictModeActive(True)
        reader.ReadFromFile(str(mf))
        assert not reader.GetWarningCount() and model.GetUnit()==lib3mf.ModelUnit.MilliMeter
        iterator=model.GetMeshObjects()
        assert iterator.Count()==1 and iterator.MoveNext()
        obj=iterator.GetCurrentMeshObject()
        assert obj.IsValid() and obj.IsManifoldAndOriented() and obj.GetTriangleCount()==len(faces)
        assert model.GetBuildItems().Count()==1
        print('3MF strict validation and STL reread OK',flush=True)
    finally:
        lib.rsFreePrint(res)

if __name__=='__main__':
    with tempfile.TemporaryDirectory() as d:
        lib=library(d)
        source=ellipsoid()
        for base in [0,1,2]:
            verify(lib,d,source,.004,Plan(160,6,120,base,0,1),base!=1)
        verify(lib,d,mannequin(),.012,Plan(180,6,78,1,1,1),True)
        cut=source[source[:,1]>-0.085].copy()
        verify(lib,d,cut,.004,Plan(130,4,80,2,1,2),False)
        invalid=np.zeros((100,3),dtype='f4')
        assert not lib.rsPrintable(invalid.ctypes.data,len(invalid),.01,Plan(100,0,0,0,1,1)).closed
        bad=source.copy()
        bad[45,0]=float('nan')
        assert not lib.rsPrintable(bad.ctypes.data,len(bad),.01,Plan(100,0,0,0,1,1)).closed
