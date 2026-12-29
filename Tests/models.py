"""Reopen the Wavefront, glTF and original scanner data with independent readers."""
import ctypes as c
from pathlib import Path
import tempfile, subprocess, zipfile, json, struct, sys
import numpy as np
from PIL import Image
import trimesh
from fusion import Mesh,data
from practice import read


def library(tmp):
    file=Path(tmp)/'model.so'
    subprocess.run(['c++','-std=c++17','-pthread','-O3','-Wall','-Wextra','-Werror','-shared','-fPIC',
        'App/Surface.cpp','App/ModelFiles.cpp','-lz','-o',str(file)],check=True)
    lib=c.CDLL(str(file))
    lib.buildSurface.restype=Mesh
    lib.buildSurface.argtypes=[c.c_void_p,c.c_void_p,c.c_int32,c.c_float]
    lib.freeSurface.argtypes=[Mesh]
    lib.freeSurface.restype=None
    for func in [lib.saveGLB,lib.saveOBJ]:
        func.argtypes=[Mesh,c.c_char_p]
        func.restype=c.c_int
    return lib


def verify(lib,folder):
    p,cloud=read()
    pos,rgb=np.ascontiguousarray(cloud['xyz']),np.ascontiguousarray(cloud['rgb'])
    mesh=lib.buildSurface(pos.ctypes.data,rgb.ctypes.data,len(pos),p['voxelSize'])
    try:
        vs,faces=data(mesh)
        glb=folder/'Orbit.glb'
        obj=folder/'Orbit-OBJ.zip'
        assert lib.saveGLB(mesh,str(glb).encode())==1 and lib.saveOBJ(mesh,str(obj).encode())==1
        assert lib.saveGLB(Mesh(),str(glb).encode())==0
        assert lib.saveOBJ(mesh,None)==0
        raw=glb.read_bytes()
        magic,version,size,chunk,typ=struct.unpack_from('<4sIII4s',raw)
        assert magic==b'glTF' and version==2 and size==len(raw) and typ==b'JSON'
        header=json.loads(raw[20:20+chunk])
        assert header['accessors'][0]['count']==mesh.vertexCount
        assert header['accessors'][3]['count']==mesh.indexCount
        assert raw[24+chunk:28+chunk]==b'BIN\x00'
        file=trimesh.load_mesh(glb,process=False)
        assert np.allclose(file.vertices,vs[:,:3]) and np.array_equal(file.faces,faces)
        buf=memoryview(raw)[28+chunk:]
        gltf=np.frombuffer(buf,dtype=[('p','<f4',3),('n','<f4',3),('c','<u2',4)],count=mesh.vertexCount)
        assert np.allclose(gltf['n'],vs[:,3:6])
        linear=gltf['c'][:,:3]/65535
        srgb=np.where(linear<=.0031308,12.92*linear,1.055*linear**(1/2.4)-.055)
        assert np.allclose(srgb,vs[:,6:9],atol=.0002)
        assert np.array_equal(np.frombuffer(buf,dtype='<u4',offset=32*mesh.vertexCount),faces.flatten())
        with zipfile.ZipFile(obj) as archive:
            assert archive.namelist()==['RaumScan.obj','RaumScan.mtl','color.png']
            assert archive.testzip() is None
            archive.extractall(folder)
        assert 'map_Kd color.png' in (folder/'RaumScan.mtl').read_text()
        objmesh=trimesh.load_mesh(folder/'RaumScan.obj',process=False,maintain_order=False)
        assert len(objmesh.faces)==mesh.indexCount//3 and np.allclose(objmesh.bounds,file.bounds)
        assert objmesh.visual.kind=='texture' and objmesh.visual.uv is not None
        image=Image.open(folder/'color.png')
        uvs=np.asarray(objmesh.visual.uv)[objmesh.faces]
        assert np.allclose(np.asarray(objmesh.vertices)[objmesh.faces],vs[faces,:3],atol=.000001)
        for i in [0,len(faces)//3,len(faces)-1]:
            for j in range(3):
                u,v=uvs[i,j]
                color=image.getpixel((int(u*image.width),int((1-v)*image.height)))
                assert np.allclose(color,vs[faces[i,j],6:9]*255,atol=1)
        print('GLB / OBJ, colours, texture and geometry OK',len(faces),'triangles',len(raw),'GLB bytes',obj.stat().st_size,'OBJ ZIP bytes')
    finally:
        lib.freeSurface(mesh)


if __name__=='__main__':
    with tempfile.TemporaryDirectory() as tmp:
        verify(library(tmp),Path(sys.argv[1]) if len(sys.argv)>1 else Path(tmp))
