"""The print extent belongs to the retained object, not distant LiDAR returns."""
import ctypes as c
import numpy as np
import tempfile
import sys
import print_colors
import print_mesh
import practice

def capture(lib,xyz,rgb,pitch,stand=True,detail=2,bridge=1):
    xyz=np.ascontiguousarray(xyz,'f4')
    rgb=np.ascontiguousarray(rgb,'u1')
    job=print_mesh.Plan(110,5,0,3 if stand else 0,detail,bridge)
    p=lib.rsPrintableRGB(xyz.ctypes.data,rgb.ctypes.data,len(xyz),pitch,job,4)
    try:
        assert p.closed and 0<p.retained<=1 and abs(p.height-(115 if stand else 110))<.001
        v,f=print_mesh.read(p)
        palette=lib.rsPrintColors(p)
        assert palette.count>0
        data=(v.tobytes(),f.tobytes(),c.string_at(palette.face,len(f)),
              c.string_at(palette.rgb,3*palette.count),p.baseWidth,p.volume)
        return data,p.islands,p.retained,len(f)
    finally:
        lib.rsFreePrint(p)

def verify(lib):
    project,orbit=practice.read()
    xyz,rgb,pitch=orbit['xyz'],orbit['rgb'],project['voxelSize']
    # Preserve the input ordering of measured points but interleave unrelated
    # returns. Their bright red color must not leak into the face palette.
    rng=np.random.default_rng(42)
    for base,d in ((True,2),(False,1)):
        expected,islands,retained,triangles=capture(lib,xyz,rgb,pitch,base,d)
        assert islands==0 and retained==1
        for n in (1,45,1000):
            indices=rng.integers(0,len(xyz)+1,size=n)
            outside=rng.uniform(-1.5,1.5,size=(n,3))
            outside[:,2]-=2.7
            if n==1: outside[0]=[0,4.0,2.1]
            red=np.tile([255,0,0],(n,1))
            mixed=np.insert(xyz,indices,outside,axis=0)
            colors=np.insert(rgb,indices,red,axis=0)
            actual,islands,retained,faces=capture(lib,mixed,colors,pitch,base,d)
            assert islands>=1 and abs(retained-len(xyz)/len(mixed))<1e-6
            assert actual==expected and faces==triangles,(n,base,faces,triangles)
            print(n,'outliers, retained',round(retained*100,3),'%,',
                  faces,'facets, vertices, colours and volume identical',flush=True)
    # A missing 10-mm strip on the 364-mm source once discarded one half.
    stripe=np.abs(xyz[:,0])>.005
    body,islands,retained,faces=capture(lib,xyz[stripe],rgb[stripe],pitch)
    assert retained>.99 and body[5]>170 and 99<body[4]<105
    print('Missing strip rejoined before pruning,',faces,'triangles,',round(body[5],2),'cm³',flush=True)
    # Truly separate objects must remain separate. Only the main one prints.
    dot=print_mesh.ellipsoid(.02,.02,.02,(.01,.34,-.42),24,36)
    actual,n,fraction,_=capture(lib,np.vstack((xyz,dot)),np.vstack((rgb,np.zeros((len(dot),3)))),pitch)
    assert n>=1 and np.isclose(fraction,len(xyz)/(len(xyz)+len(dot)))
    print('Separate second object rejected, retained',round(fraction*100,2),'%')

if __name__=='__main__':
    with tempfile.TemporaryDirectory() as tmp:
        base=print_mesh.setup(c.CDLL(sys.argv[1])) if len(sys.argv)>1 else print_mesh.library(tmp)
        verify(print_colors.api(base))
