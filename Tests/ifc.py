"""Read exported STEP geometry with IfcOpenShell, audit schema, topology and units."""
from pathlib import Path
import numpy as np
import sys
import ifcopenshell
import ifcopenshell.validate
import ifcopenshell.geom
import ifcopenshell.util.unit

def validate(path):
    model=ifcopenshell.open(str(path))
    assert model.schema=='IFC4'
    assert ifcopenshell.util.unit.calculate_unit_scale(model)==1
    logger=ifcopenshell.validate.json_logger()
    ifcopenshell.validate.validate(model,logger,express_rules=True)
    for problem in logger.statements[:4]:
        print(problem['level'],problem['message'][:420])
    assert not logger.statements,len(logger.statements)
    ids=[e.GlobalId for e in model.by_type('IfcRoot')]
    assert len(set(ids))==len(ids)
    assert all(len(ifcopenshell.guid.expand(i))==32 for i in ids)
    site,=model.by_type('IfcSite')
    assert site.RefLatitude is None and site.RefLongitude is None
    return model

def check(folder):
    assert (folder/'guid.txt').read_text().strip("'")==ifcopenshell.guid.compress("b076a9207b6f43358559196cce7a4831")
    f=validate(folder/'Mesh.ifc')
    assert f.by_type('IfcProject')[0].Name=="Tür · Or't \\ Terrasse",repr(f.by_type('IfcProject')[0].Name)
    mesh,=f.by_type('IfcTriangulatedFaceSet')
    coords=np.array(mesh.Coordinates.CoordList)
    faces=np.array(mesh.CoordIndex)
    vertices=np.fromfile(folder/'vertices.bin',dtype='<f4').reshape(-1,10)
    indices=np.fromfile(folder/'indices.bin',dtype='<u4').reshape(-1,3)
    np.testing.assert_allclose(coords,vertices[:,[0,2,1]]*[1,-1,1],atol=5.1e-7)
    np.testing.assert_array_equal(faces,indices+1)
    cm,=f.by_type('IfcIndexedColourMap')
    assert cm.MappedTo==mesh and cm.Opacity==1
    assert len(cm.ColourIndex)==len(faces)
    rgb=np.array(cm.Colours.ColourList)[np.array(cm.ColourIndex)-1]
    expected=vertices[indices,:][:,:,6:9].mean(axis=1)
    np.testing.assert_allclose(rgb,expected,atol=.017)
    obj,=f.by_type('IfcBuildingElementProxy')
    settings=ifcopenshell.geom.settings()
    settings.set(settings.USE_WORLD_COORDS,True)
    result=ifcopenshell.geom.create_shape(settings,obj)
    actual=np.array(result.geometry.verts).reshape(-1,3)
    np.testing.assert_allclose([actual.min(axis=0),actual.max(axis=0)],[coords.min(axis=0),coords.max(axis=0)],atol=.00002)
    print("IFC4 STEP validation, geometry, origin and colours OK",len(coords),"vertices",len(faces),"faces",len(cm.Colours.ColourList),"colours")
    print("Rendered extent",actual.min(axis=0),actual.max(axis=0))

if __name__=="__main__":
    check(Path(sys.argv[1]))
