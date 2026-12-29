"""Strict 3MF reader and independent STL mesh checks for one reference sphere."""
from pathlib import Path
import sys
import io
import zipfile

import lib3mf
import numpy as np
import trimesh

root = Path(sys.argv[1]) if len(sys.argv)>1 else Path('docs/demo')
model = lib3mf.get_wrapper().CreateModel()
reader = model.QueryReader('3mf')
reader.SetStrictModeActive(True)
reader.ReadFromFile(str(root/'Referenz.3mf'))
assert not reader.GetWarningCount() and model.GetUnit()==lib3mf.ModelUnit.MilliMeter
assert model.GetBuildItems().Count()==3
it = model.GetMeshObjects()
assert it.Count()==3
parts = {}
with zipfile.ZipFile(root/'Referenz-STL.zip') as archive:
    assert archive.testzip() is None and len(archive.namelist())==3
    for name,height in zip(['Kappe','Unterteil','Stift'],[50,64,12]):
        assert it.MoveNext()
        obj=it.GetCurrentMeshObject()
        assert obj.IsValid() and obj.IsManifoldAndOriented() and obj.GetName()==name
        mesh = trimesh.load_mesh(io.BytesIO(archive.read(name+'.stl')),file_type='stl')
        assert mesh.is_volume and mesh.body_count==1 and mesh.euler_number==2
        assert np.isclose(mesh.bounds[0,2],0) and np.isclose(mesh.extents[2],height)
        assert np.allclose(mesh.extents[:2],10 if name=='Stift' else 100,atol=.005)
        assert len(mesh.faces)==obj.GetTriangleCount()
        assert np.all(mesh.bounds[0]>=0) and np.all(mesh.bounds[1]<=178.01)
        center=np.array(mesh.bounds.mean(axis=0)[:2])
        r=np.linalg.norm(mesh.vertices[:,:2]-center,axis=1)
        z=mesh.vertices[:,2]
        if name!='Stift':
            # Verify fitted sphere, socket and flat seating face.
            rim=(r>26)&(z>.01)&(z<=40 if name=='Unterteil' else z<=50)
            assert len(r[rim])>5000 and np.abs(np.hypot(r[rim],z[rim])-50).max()<.0001
            assert np.isclose(r[np.isclose(z,6.5)],5.2,atol=.00002).all()
            assert np.isclose(r,5.2,atol=2e-5).sum()>=320
            assert np.isclose(r[np.isclose(z,0)].min(),5.7,atol=.0001)
            assert np.isclose(r[np.isclose(z,0)].max(),49.7,atol=.0001)
        if name=='Unterteil':
            assert np.isclose(r[np.isclose(z,64)].max(),32,atol=.0001)
        for previous, radius in parts.values():
            assert np.linalg.norm(center-previous)>radius+max(r)+6
        parts[name]=(center,max(r))
        print(name,len(mesh.faces),'closed, millimetres, single solid, dimensions',mesh.extents)
print('Independent STL, strict 3MF, 0 warnings, three separate bodies with clearances OK')
