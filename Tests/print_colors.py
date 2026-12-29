"""Facet properties must add neither seams nor a separate disconnected base."""
import ctypes as c
from pathlib import Path
import tempfile,sys,time,zipfile,collections
from xml.etree import ElementTree as ET
import numpy as np
import lib3mf
import print_mesh,practice

class Palette(c.Structure):
    _fields_ = [('count',c.c_int32),('base',c.c_int32),('rgb',c.POINTER(c.c_uint8)),('face',c.POINTER(c.c_uint8))]

def api(lib):
    lib.rsWrite3MFRGB.argtypes=[print_mesh.Model,c.c_char_p,c.c_void_p,c.c_int32]
    lib.rsPrintColors.argtypes=[print_mesh.Model]
    lib.rsPrintColors.restype=Palette
    lib.rsPrintableRGB.argtypes=[c.c_void_p,c.c_void_p,c.c_int32,c.c_float,print_mesh.Plan,c.c_int32]
    lib.rsPrintableRGB.restype=print_mesh.Model
    return lib

def parse(path):
    model=lib3mf.get_wrapper().CreateModel()
    reader=model.QueryReader('3mf')
    reader.SetStrictModeActive(True)
    reader.ReadFromFile(str(path))
    assert not reader.GetWarningCount() and model.GetUnit()==lib3mf.ModelUnit.MilliMeter
    it=model.GetMeshObjects()
    assert it.Count()==1 and it.MoveNext()
    obj=it.GetCurrentMeshObject()
    assert obj.IsValid() and obj.IsManifoldAndOriented() and model.GetBuildItems().Count()==1
    assert model.GetBaseMaterialGroups().Count()==1
    with zipfile.ZipFile(path) as archive:
        assert archive.testzip() is None
        with archive.open('3D/3dmodel.model') as stream:
            materials=[]
            faces=bytearray()
            for _,node in ET.iterparse(stream):
                tag=node.tag.rsplit('}',1)[-1]
                if tag=='base':
                    code=node.attrib['displaycolor']
                    assert len(code)==7 and code[0]=='#'
                    materials.append(tuple(bytes.fromhex(code[1:])))
                if tag=='triangle':
                    assert node.attrib['pid']=='1' and 'p2' not in node.attrib and 'p3' not in node.attrib
                    faces.append(int(node.attrib['p1']))
                node.clear()
    assert len(set(materials))==len(materials) and set(faces)==set(range(len(materials)))
    assert obj.GetTriangleCount()==len(faces)
    return materials,faces

def check(lib,points,rgb,voxel,plan,limit,target=None,oracle=False):
    points=np.ascontiguousarray(points,dtype=np.float32)
    rgb=np.ascontiguousarray(rgb,dtype=np.uint8)
    assert points.shape==rgb.shape
    args=(points.ctypes.data,len(points),voxel,plan)
    plain=lib.rsPrintable(*args)
    assert plain.closed==1
    assert not lib.rsPrintColors(plain).count
    start=time.perf_counter()
    model=lib.rsPrintableRGB(args[0],rgb.ctypes.data,*args[1:],limit)
    elapsed=time.perf_counter()-start
    try:
        assert model.closed and model.volume==plain.volume
        v,ind=print_mesh.read(model)
        v0,ind0=print_mesh.read(plain)
        assert np.array_equal(v,v0) and np.array_equal(ind,ind0)
        data=lib.rsPrintColors(model)
        n=data.count
        assert 1<=n<=limit and ((data.base>=0)==bool(plan.base))
        palette=np.ctypeslib.as_array(data.rgb,shape=(n,3))
        indexes=np.ctypeslib.as_array(data.face,shape=(len(ind),))
        assert indexes.min()==0 and indexes.max()==n-1
        print('3MF',len(points),'points',len(ind),'facets',palette.tolist(),'base',data.base,'counts',np.bincount(indexes).tolist(),f'{elapsed:.2f} s',flush=True)
        if oracle:
            centers=v[ind,:3].mean(axis=1)
            assert n==2
            above=(centers[:,1]>(plan.thickness+10)*.001)
            red=above & (centers[:,0]<-.008)
            blue=above & (centers[:,0]>.008)
            assert red.sum()>1000 and blue.sum()>1000
            assert np.mean(palette[indexes[red],0]>220)>.998
            assert np.mean(palette[indexes[blue],2]>180)>.998
            if plan.base:
                floor=centers[:,1]<plan.thickness*.00065
                assert floor.sum()>500 and (indexes[floor]==data.base).all()
        if target:
            assert lib.rsWrite3MF(model,str(target).encode())==1
            readback,ids=parse(target)
            assert np.array_equal(readback,palette) and ids==indexes.tobytes()
            if oracle:
                path=target.with_name("swap.3mf")
                swapped=np.ascontiguousarray(palette[::-1])
                assert not lib.rsWrite3MFRGB(model,str(path).encode(),swapped.ctypes.data,n+1)
                assert not path.exists()
                assert lib.rsWrite3MFRGB(model,str(path).encode(),swapped.ctypes.data,n)
                alt,ids2=parse(path)
                assert ids2==ids and np.array_equal(alt,swapped)
                assert np.array_equal(palette,readback)  # source is immutable
            print('ISO 3MF, strict lib3mf + independent facet comparison, OK',flush=True)
        return n
    finally:
        lib.rsFreePrint(plain)
        lib.rsFreePrint(model)

if __name__=='__main__':
    with tempfile.TemporaryDirectory() as temp:
        lib=api(print_mesh.library(temp))
        pts=print_mesh.ellipsoid(.103,.14,.12,center=(.415,-1.28,-.85))
        rgb=np.where((pts[:,0]<.415)[:,None],np.array([240,55,33]),np.array([12,58,188])).astype('u1')
        p=print_mesh.Plan(110,6,95,1,0,1)
        check(lib,pts,rgb,.004,p,4,Path(temp)/'two.3mf',True)
        p.base=2
        check(lib,pts,rgb,.004,p,2,oracle=True)
        p.base=0
        check(lib,pts,rgb,.004,p,8,oracle=True)
        assert check(lib,pts,np.full_like(rgb,120),.004,p,8,Path(temp)/'one.3mf')==1
        for invalid in [0,1,9]:
            assert not lib.rsPrintableRGB(pts.ctypes.data,rgb.ctypes.data,len(pts),.004,p,invalid).closed
        assert not lib.rsPrintableRGB(pts.ctypes.data,None,len(pts),.004,p,4).closed
        project,points=practice.read()
        p=print_mesh.Plan(110,5,72,1,1,1)
        dest=Path(sys.argv[1]) if len(sys.argv)>1 else Path(temp)/'Orbit.3mf'
        assert check(lib,points['xyz'],points['rgb'],project['voxelSize'],p,4,dest)==4
