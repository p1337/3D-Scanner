"""Cross-check a native simulator export of one painted surface in three formats."""
from pathlib import Path
import tempfile,sys,zipfile
import numpy as np
from pxr import Usd,UsdGeom,UsdShade,UsdValidation
import trimesh

def check(folder,base):
    usdz=folder/(base+'.usdz')
    with zipfile.ZipFile(usdz) as usd, zipfile.ZipFile(folder/(base+'.zip')) as obj:
        assert set(obj.namelist())=={'RaumScan.obj','RaumScan.mtl','color.png'}
        assert set(usd.namelist())=={'scene.usda','color.png'}
        assert usd.read('color.png')==obj.read('color.png')
        assert b'map_Kd color.png' in obj.read('RaumScan.mtl')
        with tempfile.TemporaryDirectory() as output:
            obj.extractall(output)
            original=trimesh.load(Path(output)/'RaumScan.obj',force='mesh',process=False)
            assert original.visual.uv.shape[1]==2 and original.visual.material.image.size==(4096,4096)
    gltf=trimesh.load(folder/(base+'.glb'),force='mesh',process=False)
    stage=Usd.Stage.Open(str(usdz))
    assert UsdGeom.GetStageMetersPerUnit(stage)==1 and UsdGeom.GetStageUpAxis(stage)=='Y'
    geometry=UsdGeom.Mesh.Get(stage,'/RaumScan/Scan')
    assert UsdShade.MaterialBindingAPI(geometry.GetPrim()).ComputeBoundMaterial()[0].GetPath()=='/RaumScan/Albedo'
    indices=np.asarray(geometry.GetFaceVertexIndicesAttr().Get()).reshape(-1,3)
    coords=np.asarray(geometry.GetPointsAttr().Get())[indices]
    assert len(indices)==len(gltf.faces)==len(original.faces)>1000
    np.testing.assert_allclose(coords,gltf.triangles,atol=1.1e-6)
    np.testing.assert_allclose(coords,original.triangles,atol=1.1e-6)
    st=np.asarray(UsdGeom.PrimvarsAPI(geometry).GetPrimvar('st').Get()).reshape(-1,3,2)
    assert np.all((st>=0)&(st<=1))
    np.testing.assert_allclose(st,original.visual.uv[original.faces],atol=1.1e-6)
    np.testing.assert_allclose(st,gltf.visual.uv[gltf.faces],atol=1.1e-6)
    validators=UsdValidation.ValidationRegistry().GetOrLoadAllValidators()
    issues=UsdValidation.ValidationContext(validators).Validate(stage)
    assert not issues,[(i.GetName(),i.GetMessage()) for i in issues]
    print('OBJ/GLB/USDZ',len(indices),'identical triangles + UVs, matching OBJ + USDZ texture,',len(validators),'OpenUSD validators OK')

if __name__=='__main__':
    check(Path(sys.argv[1]),sys.argv[2] if len(sys.argv)>2 else 'Textured')
