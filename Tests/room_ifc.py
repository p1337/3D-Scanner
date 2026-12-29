"""Verify CSG openings in actual IfcOpenShell solids and space quantities."""
import sys
import numpy as np
from pathlib import Path
import ifcopenshell.geom
import ifcopenshell.util.element
from ifc import validate

def solid(obj):
    settings=ifcopenshell.geom.settings()
    settings.set(settings.USE_WORLD_COORDS,True)
    result=ifcopenshell.geom.create_shape(settings,obj)
    vertices=np.array(result.geometry.verts).reshape(-1,3)
    triangles=np.array(result.geometry.faces).reshape(-1,3)
    a,b,c=vertices[triangles].transpose(1,0,2)
    vol=abs(np.sum(a*np.cross(b,c)))/6
    assert vol>0
    return vertices,vol

def check(folder):
    for name in ['Atelier-BIM','Reverse','L','Walls','Space']:
        model=validate(folder/(name+'.ifc'))
        rooms=model.by_type("IfcSpace")
        walls=model.by_type("IfcWall")
        bars=model.by_type("IfcOpeningElement")
        rect=name in ('Atelier-BIM','Reverse')
        assert len(rooms)==(name!='Walls')
        assert len(walls)==(4 if rect else 0 if name=='Space' else 6)
        assert len(bars)==(2 if rect else 0)
        if rect:
            assert {b.Name for b in bars}=={'Türöffnung','Fensteröffnung'}
            assert len(model.by_type('IfcRelVoidsElement'))==2
        floor=18.72 if rect else 16
        if rooms:
            points,volume=solid(rooms[0])
            assert abs(volume-2.7*floor)<.01,(volume,points)
            assert abs(points[:,2].min()+1.45)<1.e-5
            quantities=ifcopenshell.util.element.get_psets(rooms[0],qtos_only=True)['Qto_SpaceBaseQuantities']
            assert abs(quantities['NetVolume']-volume)<.0001
            assert abs(quantities['NetFloorArea']-floor)<.003
            assert abs(quantities['NetPerimeter']-(17.6 if rect else 18))<.003
        if walls:
            solids=[solid(obj) for obj in walls]
            total=sum(x[1] for x in solids)
            expected=(((5.2+.30)*(3.6+.30)-18.72)*2.7-(.90*2.12+1.82*1.34)*.15 if rect else (18*.15+.09)*2.7)
            assert abs(total-expected)<.01,(total,expected)
            if rect:
                pts=np.concatenate([x[0] for x in solids])
                assert np.allclose(pts.min(axis=0),[-2.55,-1.05,-1.45],atol=.001)
                assert np.allclose(pts.max(axis=0),[2.95,2.85,1.25],atol=.001)
        print(name,len(rooms),"spaces",len(walls),"walls",len(bars),"openings, CSG + EXPRESS + metric volumes OK")

if __name__=="__main__":
    check(Path(sys.argv[1]))
