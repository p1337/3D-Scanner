"""Round printing option. Inspect exported Z-up files, not UI labels."""
import ctypes as c
from pathlib import Path
import math
import sys
import tempfile
import zipfile

import lib3mf
import manifold3d as mf
import numpy as np
import trimesh

import practice
import print_colors
import print_mesh

def circle(points):
    # Independent minimum circle for the small convex hull of a projection.
    from scipy.spatial import ConvexHull
    from scipy.optimize import minimize
    hull = points[ConvexHull(points).vertices].astype('f8')
    def sq(p):
        return np.square(hull-p).sum(axis=1)
    result = minimize(lambda v:v[2], np.r_[hull.mean(axis=0),np.max(sq(hull.mean(axis=0)))],
                      constraints={'type':'ineq','fun':lambda v:v[2]-sq(v[:2])},
                      method='SLSQP',options={'ftol':1.e-8,'maxiter':200})
    assert np.max(sq(result.x[:2])) <= result.x[2]+.002
    return result.x[:2],math.sqrt(result.x[2])

def shape(v,f,stand,total,strict=False,feet=False,bore=False):
    height=v[:,2]
    assert np.isfinite(v).all() and np.min(f)>=0 and np.max(f)<len(v)
    assert abs(height.min())<.0002 and abs(height.max()-total)<.001
    if stand:
        # The stand has two level rings. No voxel staircase on its wall.
        bottom=v[height<.001,:2]
        assert len(bottom)>=510
        radial=np.linalg.norm(bottom,axis=1)
        assert np.min(radial)<.001 and (radial<.001).sum()==1
        radius=np.max(radial)
        assert np.ptp(radial[radial>.001])<.001
        assert np.max(np.abs(np.ptp(bottom,axis=0)-2*radius))<.001
        assert not np.any((height>.001)&(height<4.999))
        assert np.sum(np.abs(height-5)<.001)>=len(bottom)-1
        center,r=circle(v[height>5.0001,:2])
        assert np.linalg.norm(center)<.01,(center,r)
        assert abs(radius/r-1.5)<.0001,(radius,r)
    if strict:
        m=trimesh.Trimesh(v,f,process=False)
        assert m.is_volume and m.is_watertight and m.is_winding_consistent and m.body_count==1
        body=mf.Manifold(mf.Mesh(vert_properties=np.ascontiguousarray(v,'f4'),
                                 tri_verts=np.ascontiguousarray(f,'u4')))
        assert body.status()==mf.Error.NoError and body.volume()>0 and len(body.decompose())==1
        assert np.isclose(body.volume(),m.volume,rtol=.00001)
        if stand:
            for z in (.01,2.5,4.99):
                layer=body.slice(z)
                assert layer.num_contour()==1 and abs(layer.area()/(math.pi*radius**2)-1)<.0001
            assert 0<body.slice(5.01).area()<math.pi*radius**2*.70
        if feet:
            # One printable part with distinct boot soles just above the disk.
            for height in ([5.01,6.6,15,24] if stand else [1.6,10,19]):
                assert body.slice(height).num_contour()==2,('merged boot soles',height)
        if bore:
            assert body.slice(total*.5).num_contour()==2,'real opening filled'
        return float(body.volume())

def read_3mf(path,n):
    with zipfile.ZipFile(path) as a:
        assert a.testzip() is None
    model=lib3mf.get_wrapper().CreateModel()
    reader=model.QueryReader('3mf')
    reader.SetStrictModeActive(True)
    reader.ReadFromFile(str(path))
    assert reader.GetWarningCount()==0 and model.GetUnit()==lib3mf.ModelUnit.MilliMeter
    items=model.GetMeshObjects()
    assert items.Count()==1 and items.MoveNext() and model.GetBuildItems().Count()==1
    obj=items.GetCurrentMeshObject()
    assert obj.IsValid() and obj.IsManifoldAndOriented() and obj.GetTriangleCount()==n
    assert model.GetBaseMaterialGroups().Count()==1

def check(lib,points,pitch,height,base,tier,rgb=None,out=None,strict=False,feet=False,bore=False):
    points=np.ascontiguousarray(points,'f4')
    prefs=print_mesh.Plan(height,5,0,3 if base else 0,tier,1)
    args=(points.ctypes.data,len(points),pitch,prefs)
    if rgb is not None:
        rgb=np.ascontiguousarray(rgb,'u1')
        p=lib.rsPrintableRGB(args[0],rgb.ctypes.data,*args[1:],4)
    else:
        p=lib.rsPrintable(*args)
    try:
        assert p.closed==1 and p.retained>.94 and p.volume>0
        assert bool(p.baseWidth)==base
        assert abs(p.height-height-(5 if base else 0))<.001
        if base:
            assert max(abs(p.baseWidth-p.width),abs(p.baseWidth-p.depth))<.001
        vs,f=print_mesh.read(p)
        assert np.allclose(np.linalg.norm(vs[:,3:6],axis=1),1,atol=.001)
        v=np.ascontiguousarray(vs[:,[0,2,1]]*[1000,-1000,1000],dtype='f4')
        vol=shape(v,f,base,p.height,strict and not out,feet,bore)
        print(f'{len(points)} pts · quality {tier} · {len(f)} faces · {p.volume:.2f} cm³ · '
              f'Ø {p.baseWidth:.3f} × {5 if base else 0} mm · total {p.height:.2f} mm',flush=True)
        if out:
            assert rgb is not None
            out.mkdir(exist_ok=True,parents=True)
            stem=out/('Orbit-Rund' if base else 'Orbit-Ohne')
            stl=stem.with_suffix('.stl')
            m3=stem.with_suffix('.3mf')
            assert lib.rsWriteSTL(p,str(stl).encode())==1 and lib.rsWrite3MF(p,str(m3).encode())==1
            read_3mf(m3,len(f))
            assert stl.stat().st_size==84+50*len(f)
            model=trimesh.load_mesh(stl)
            assert len(model.faces)==len(f)
            vol=shape(np.asarray(model.vertices),np.asarray(model.faces),base,p.height,True,feet,bore)
            assert np.allclose(model.bounds,[v.min(axis=0),v.max(axis=0)],atol=.001)
            print(stem.name,'3MF strict lib3mf and STL slices, one volume, millimetres and Z up OK',flush=True)
        if vol is not None:assert np.isclose(vol/1000,p.volume,rtol=.0001)
        return p.volume
    finally:
        lib.rsFreePrint(p)

if __name__=='__main__':
    with tempfile.TemporaryDirectory() as temp:
        app=print_colors.api(print_mesh.library(temp))
        dest=Path(sys.argv[1]) if len(sys.argv)>1 else Path(temp)
        project,orbit=practice.read()
        volumes=[]
        for q in (0,1,2):
            volumes.append(check(app,orbit['xyz'],project['voxelSize'],110,True,q,orbit['rgb'],
                                 dest if q==2 else None,strict=True,feet=True))
        # A hole in the helmet must not turn its interior into a second wall.
        assert min(volumes)>170 and max(volumes)<1.17*min(volumes)
        bare=check(app,orbit['xyz'],project['voxelSize'],110,False,2,orbit['rgb'],dest,feet=True)
        assert 135<bare<165 and 32<volumes[-1]-bare<50
        angle=math.radians(37)
        c,s=math.cos(angle),math.sin(angle)
        tilted=orbit['xyz']@np.array([[c,0,s],[0,1,0],[-s,0,c]])
        rotated=check(app,tilted,project['voxelSize'],110,True,2,strict=True,feet=True)
        assert abs(rotated-volumes[-1])<2
        for h in (35,180,360):
            check(app,print_mesh.mannequin(),.012,h,True,1,strict=h==180)
        ball=print_mesh.ellipsoid(.08,.14,.12,(.3,-1.7,-.85))
        cap=ball[ball[:,1]<-1.5602]
        filled=check(app,cap,.004,110,True,1,strict=True)
        full=check(app,ball,.004,110,True,1)
        assert .95<filled/full<1.05
        # The missing cap is wide enough to let a plain flood reach the
        # centre. Its repaired volume must stay close to the intact body.
        open_ball=ball[ball[:,1]<-1.566]
        repaired=check(app,open_ball,.004,110,True,1,strict=True)
        assert .92<repaired/full<1.12,(repaired,full)
        # A through-hole with support on the inner wall is a real feature.
        u,v=np.meshgrid(np.linspace(0,2*np.pi,196,endpoint=False),
                        np.linspace(0,2*np.pi,80,endpoint=False))
        ring=.11+.033*np.cos(v)
        torus=np.stack((ring*np.cos(u),.033*np.sin(v),ring*np.sin(u)),axis=-1).reshape(-1,3)
        check(app,torus,.004,45,False,1,strict=True,bore=True)
        # Completely flat, invalid and insufficient inputs are not solids.
        for points in (ball[:20],np.zeros((128,3),'f4'),ball*np.float32('nan')):
            q=np.ascontiguousarray(points,'f4')
            assert not app.rsPrintable(q.ctypes.data,len(q),.004,print_mesh.Plan(110,5,0,3,1,1)).closed
