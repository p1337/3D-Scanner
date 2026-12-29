"""Cross-check the production mesher and USDZ files using OpenUSD and Pillow."""
import ctypes as c
from io import BytesIO
from pathlib import Path
import tempfile
import zipfile
import subprocess
import numpy as np
from pxr import Usd, UsdGeom, UsdShade, UsdUtils
from PIL import Image

class Mesh(c.Structure):
    _fields_ = [('vertices',c.c_void_p),('indices',c.c_void_p),('vertexCount',c.c_int32),
                ('indexCount',c.c_int32),('pitch',c.c_float),('owner',c.c_void_p)]

def load(tmp):
    path = str(Path(tmp) / 'surface.so')
    subprocess.run(['c++','-std=c++17','-pthread','-O3','-shared','-fPIC','App/Surface.cpp','App/USDZ.cpp','-lz','-o',path], check=True)
    lib=c.CDLL(path)
    lib.buildSurface.restype=Mesh
    lib.buildSurface.argtypes=[c.c_void_p,c.c_void_p,c.c_int32,c.c_float]
    lib.freeSurface.argtypes=[Mesh]
    lib.freeSurface.restype=None
    lib.saveUSDZ.argtypes=[Mesh,c.c_char_p]
    lib.saveUSDZ.restype=c.c_int
    return lib

def vase():
    t = np.linspace(0,1,105)[:,None]
    angle = np.linspace(0,2*np.pi,154,endpoint=False)[None,:]
    u = np.clip((t-0.22)/0.36,0,1)
    f = np.clip((t-0.58)/0.42,0,1)
    r = (44-13*np.minimum(t,0.22)+55*u*u*(3-2*u)-46*f*f+0.9*np.cos(angle*26))*0.0016
    xyz=np.stack([r*np.cos(angle),0.37*(1-t)+0*angle,r*np.sin(angle)],axis=2)
    color=np.array([229,112,64]) * (0.85+0.13*np.cos(angle*26)+0.04*t)[...,None]
    return np.ascontiguousarray(xyz.reshape(-1,3),dtype='f4'),np.ascontiguousarray(color.reshape(-1,3),dtype='u1')

def verify(lib, out, xyz, rgb, pitch):
    mesh=lib.buildSurface(xyz.ctypes.data,rgb.ctypes.data,len(xyz),pitch)
    assert mesh.owner
    try:
        vs=np.ctypeslib.as_array(c.cast(mesh.vertices,c.POINTER(c.c_float)),shape=(mesh.vertexCount,10))
        faces=np.ctypeslib.as_array(c.cast(mesh.indices,c.POINTER(c.c_uint32)),shape=(mesh.indexCount,))
        assert np.isfinite(vs).all() and (faces<mesh.vertexCount).all()
        assert np.allclose(np.linalg.norm(vs[:,3:6],axis=1),1,atol=1e-5)
        assert np.allclose(vs[:,:3].max(axis=0),xyz.max(axis=0),atol=2*mesh.pitch)
        assert np.allclose(vs[:,:3].min(axis=0),xyz.min(axis=0),atol=2*mesh.pitch)
        assert lib.saveUSDZ(mesh,str(out).encode())==1
        with zipfile.ZipFile(out) as z:
            assert z.testzip() is None and z.namelist()==['scene.usda','color.png']
            with open(out,'rb') as raw:
                for entry in z.infolist():
                    assert entry.compress_type==zipfile.ZIP_STORED
                    raw.seek(entry.header_offset+26)
                    start=entry.header_offset+30+int.from_bytes(raw.read(2),'little')+int.from_bytes(raw.read(2),'little')
                    assert start%64==0
            image=Image.open(BytesIO(z.read('color.png')))
            image.load()
        stage=Usd.Stage.Open(str(out))
        assert stage.GetDefaultPrim().GetName()=='RaumScan'
        assert UsdGeom.GetStageMetersPerUnit(stage)==1 and UsdGeom.GetStageUpAxis(stage)=='Y'
        geometry=UsdGeom.Mesh.Get(stage,'/RaumScan/Scan')
        assert len(geometry.GetPointsAttr().Get())==mesh.vertexCount
        assert np.allclose(np.asarray(geometry.GetPointsAttr().Get()),vs[:,:3])
        assert np.array_equal(np.asarray(geometry.GetFaceVertexIndicesAttr().Get()),faces)
        assert UsdShade.MaterialBindingAPI(geometry.GetPrim()).ComputeBoundMaterial()[0].GetPath()=='/RaumScan/Albedo'
        uv=np.asarray(UsdGeom.PrimvarsAPI(geometry).GetPrimvar('st').Get())
        assert len(uv)==mesh.indexCount and np.all((uv>0)&(uv<1))
        for i in [0,len(uv)//2,len(uv)-1]:
            x,y=uv[i]
            rgb=image.getpixel((int(x*image.width),int((1-y)*image.height)))
            assert np.allclose(vs[faces[i],6:9]*255,rgb,atol=1)
        if not hasattr(UsdUtils,'ComplianceChecker'):
            from pxr import UsdValidation
            validators=UsdValidation.ValidationRegistry().GetOrLoadAllValidators()
            errors=UsdValidation.ValidationContext(validators).Validate(stage)
            print(len(validators),'validators',[(x.GetName(),x.GetMessage()) for x in errors])
            assert not errors
        else:
            checker=UsdUtils.ComplianceChecker(arkit=True,skipARKitRootLayerCheck=True)
            checker.CheckCompliance(str(out))
            print('OpenUSD',checker.GetFailedChecks(),checker.GetErrors())
            assert not checker.GetErrors() and not checker.GetFailedChecks()
        print('USDZ OK',mesh.vertexCount,'vertices',mesh.indexCount//3,'triangles',out.stat().st_size,'bytes')
    finally:
        lib.freeSurface(mesh)

if __name__=='__main__':
    with tempfile.TemporaryDirectory() as tmp:
        impl=load(tmp)
        xyz,rgb=vase()
        verify(impl,Path(tmp)/'Vase.usdz',xyz,rgb,0.007)
        xyz[0][0]=np.nan
        assert not impl.buildSurface(xyz.ctypes.data,rgb.ctypes.data,len(xyz),0.007).owner
        assert not impl.buildSurface(None,None,0,0).owner
