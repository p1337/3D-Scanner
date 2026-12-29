"""Camera texture alignment, occlusion, seam fallback and container conformance."""
from pathlib import Path
import ctypes as c
import json,struct,zlib,zipfile,io,subprocess,tempfile,sys
import numpy as np
from PIL import Image
from fusion import Mesh,data

ptr,i,f=c.c_void_p,c.c_int32,c.c_float
class Texture(c.Structure):
    _fields_=[('side',i),('tile',i),('rgb',ptr)]

class Cached(c.Structure):
    _fields_=[('mesh',Mesh),('fused',i),('photos',i),('coverage',i)]

def load(tmp):
    file=Path(tmp)/'paint.so'
    subprocess.run(['c++','-std=c++17','-pthread','-O3','-Wall','-Wextra','-Werror','-shared','-fPIC',
        'App/Surface.cpp','App/Paint.cpp','App/SurfaceCache.cpp','App/Fusion.cpp','App/USDZ.cpp','App/ModelFiles.cpp',
        '-lz','-o',str(file)],check=True)
    lib=c.CDLL(str(file))
    def call(name,result,*args):
        fun=getattr(lib,name)
        fun.restype=result
        fun.argtypes=list(args)
    call('rsStoreSurface',i,Cached,c.c_uint32,c.c_char_p)
    call('rsReadSurface',Cached,c.c_uint32,c.c_char_p)
    call('rsBeginPaint',ptr,Mesh,i,f)
    call('rsRankPhoto',i,ptr,i,ptr,i,i,i,ptr,ptr)
    call('rsPlanPaint',i,ptr)
    call('rsNeedsPhoto',i,ptr,i)
    call('rsApplyPhoto',i,ptr,i,ptr,i,ptr,i,i,i)
    call('rsPhotoTexture',Texture,Mesh)
    call('rsEndPaint',Mesh,ptr)
    call('rsFreePaint',None,ptr)
    call('rsExpandUV',i,Mesh,ptr,i)
    call('freeSurface',None,Mesh)
    call('rsBeginFusion',ptr,ptr,i,f)
    call('rsIntegrate',i,ptr,ptr,i,i,i,ptr,ptr,f,i)
    call('rsExtractFusion',Mesh,ptr,i)
    call('rsFreeFusion',None,ptr)
    for name in ['saveUSDZ','saveOBJ','saveGLB']:call(name,i,Mesh,c.c_char_p)
    return lib

def texture(lib,m):
    t=lib.rsPhotoTexture(m)
    assert t.rgb and t.side<=4096 and 4<=t.tile<=24
    return np.ctypeslib.as_array(c.cast(t.rgb,c.POINTER(c.c_uint8)),shape=(t.side,t.side,3)).copy(),t.tile

def orientation(lib):
    # A front-facing triangle at z=-1. A second one is hidden behind it.
    v=np.array([[x,y,z,0,0,1,.1,.2,.3,1] for z in [-1,-2] for x,y in
                [(-.3,.3),(.3,.3),(-.3,-.3)]],dtype='f4')
    indices=np.arange(6,dtype='u4')
    src=Mesh(v.ctypes.data,indices.ctypes.data,6,6,.007,v.ctypes.data)
    k=np.array([1,1,.5,.5],dtype='f4')
    pose=np.eye(4,dtype='f4')
    w,h=160,120
    d=np.zeros((h,w,8),dtype='u1')
    d[:,:,:4]=np.array([1],dtype='f4').view('u1')
    d[:,:,7]=2
    rgba=np.zeros((w,h,4),dtype='u1')
    rgba[:,:,0]=((np.arange(h)+.5)/h*255).round()
    rgba[:,:,1]=((np.arange(w)[:,None]+.5)/w*255).round()
    rgba[:,:,2]=61
    rgba[:,:,3]=255
    a=lib.rsBeginPaint(src,2,1)
    def rank(idx):
        return lib.rsRankPhoto(a,idx,d.ctypes.data,d.nbytes,w,h,k.ctypes.data,pose.ctypes.data)
    assert a and rank(0)==1
    d[:,:,7]=130
    assert rank(1)==0
    d[:,:,7]=2
    assert lib.rsPlanPaint(a)==1 and lib.rsNeedsPhoto(a,0) and not lib.rsNeedsPhoto(a,1)
    assert not lib.rsEndPaint(a).owner
    assert lib.rsApplyPhoto(a,0,d.ctypes.data,d.nbytes,rgba.ctypes.data,rgba.nbytes-1,h,w)==-1
    assert lib.rsApplyPhoto(a,0,d.ctypes.data,d.nbytes,rgba.ctypes.data,rgba.nbytes,h,w)==1
    result=lib.rsEndPaint(a)
    assert result.owner and not lib.rsEndPaint(a).owner
    lib.rsFreePaint(a)
    try:
        pixels,tile=texture(lib,result)
        for x,y in [(4,4),(12,4),(5,11)]:
            s=(x-1)/(tile-3)
            r=(y-1)/(tile-3)
            expect=[(.8-.6*r)*255,(.2+.6*s)*255,61]
            assert np.allclose(pixels[y,x],expect,atol=1.1),(pixels[y,x],expect)
        assert np.allclose(pixels[3,tile+4],[26,51,77],atol=1)
        assert lib.rsExpandUV(result,None,20)==0
        print('Portrait mapping, occlusion, masking, fallback and native buffer guards OK')
    finally:
        lib.freeSurface(result)
    a=lib.rsBeginPaint(src,1,1)
    d[:,:,7]=130
    assert rank(0)==0 and lib.rsPlanPaint(a)==0 and not lib.rsEndPaint(a).owner
    lib.rsFreePaint(a)

def practice():
    with open('App/Assets.xcassets/Practice.dataset/Orbit.raumscan','rb') as file:
        assert file.readline()==b'RAUMSCAN-2\n'
        def block():
            size,crc=struct.unpack('<II',file.read(8))
            raw=file.read(size)
            assert zlib.crc32(raw)==crc
            return raw
        project=json.loads(block())
        points=np.frombuffer(block(),[('xyz','<f4',(3,)),('rgb','u1',(3,))])
        frames=[]
        for _ in range(project['frameCount']):
            m=json.loads(block())
            d=np.frombuffer(block(),dtype='u1')
            rgba=np.array(Image.open(io.BytesIO(block())).convert("RGBA"))
            k=np.array(m['intrinsics'],dtype='f4')
            pose=np.array(m['cameraToScan'],dtype='f4')
            frames.append((d,rgba,m['width'],m['height'],k,pose))
        return np.ascontiguousarray(points['xyz']),project['voxelSize'],frames

def roundtrip(lib,folder,surface,photos,coverage):
    name=folder/'mesh-test.rss'
    path=str(name).encode()
    h=183_004
    test=Cached(surface,28,photos,coverage)
    assert lib.rsStoreSurface(test,h,path)==1
    assert not lib.rsReadSurface(h+1,path).mesh.owner
    loaded=lib.rsReadSurface(h,path)
    assert loaded.mesh.owner and loaded.mesh.owner!=surface.owner
    try:
        assert (loaded.fused,loaded.photos,loaded.coverage)==(28,photos,coverage)
        for a,b in zip(data(surface),data(loaded.mesh)):
            assert np.array_equal(a,b)
        assert surface.pitch==loaded.mesh.pitch
        if photos:
            a,ta=texture(lib,surface)
            b,tb=texture(lib,loaded.mesh)
            assert ta==tb and np.array_equal(a,b)
    finally:
        lib.freeSurface(loaded.mesh)
    blob=name.read_bytes()
    for chunk in (blob[:42],blob[:-1],blob+b'x',blob[:64]+b'!' +blob[65:]):
        name.write_bytes(chunk)
        assert not lib.rsReadSurface(h,path).mesh.owner
    # Mutations with matching checksum still have to pass structural checks.
    for offset,value in [(12,50000000),(16,7),(20,65536),(24,1),(28,0x7f800000),
                        (32,0xffffffff),(40,102),(44,0x7fc00000),(44+surface.vertexCount*40,0xffffffff)]:
        forged=bytearray(blob)
        struct.pack_into('<I',forged,offset,value)
        struct.pack_into('<I',forged,len(blob)-4,zlib.crc32(memoryview(forged)[:-4]))
        name.write_bytes(forged)
        assert not lib.rsReadSurface(h,path).mesh.owner,offset
    name.unlink()
    print('Local model cache',photos,'photos,',len(blob),'bytes, stale settings, corrupt input and all indices checked')

def verify(lib,folder):
    xyz,voxel,frames=practice()
    volume=lib.rsBeginFusion(xyz.ctypes.data,len(xyz),voxel)
    assert volume
    for d,_,w,h,k,pose in frames:
        assert lib.rsIntegrate(volume,d.ctypes.data,d.nbytes,w,h,k.ctypes.data,pose.ctypes.data,1,1)>0
    mesh=lib.rsExtractFusion(volume,2)
    lib.rsFreeFusion(volume)
    assert mesh.owner
    p=lib.rsBeginPaint(mesh,len(frames),1)
    for j,(d,_,w,h,k,pose) in enumerate(frames):
        assert lib.rsRankPhoto(p,j,d.ctypes.data,d.nbytes,w,h,k.ctypes.data,pose.ctypes.data)>=0
    needed=lib.rsPlanPaint(p)
    assert needed>mesh.indexCount//6
    done=0
    photos=0
    for j,(d,rgba,*_) in enumerate(frames):
        if lib.rsNeedsPhoto(p,j):
            photos+=1
            added=lib.rsApplyPhoto(p,j,d.ctypes.data,d.nbytes,rgba.ctypes.data,rgba.nbytes,rgba.shape[1],rgba.shape[0])
            assert added>0
            done+=added
    assert done==needed
    painted=lib.rsEndPaint(p)
    lib.rsFreePaint(p)
    assert painted.owner and painted.owner!=mesh.owner
    p1,f1=data(mesh)
    p2,f2=data(painted)
    assert np.array_equal(f1,f2) and np.array_equal(p1,p2)
    roundtrip(lib,folder,mesh,0,0)
    roundtrip(lib,folder,painted,photos,100*done//(mesh.indexCount//3))
    lib.freeSurface(mesh)
    expanded=np.empty((painted.indexCount,8),dtype='f4')
    assert lib.rsExpandUV(painted,expanded.ctypes.data,expanded.size)==1
    assert np.array_equal(expanded[:,:6],p2[f2.flatten(),:6])
    textureData,tile=texture(lib,painted)
    print('Painted',done,'/',painted.indexCount//3,'triangles using',photos,'photos, side',len(textureData),'tile',tile)
    glb=folder/'Orbit-Photo.glb'
    obj=folder/'Orbit-Photo-OBJ.zip'
    usdz=folder/'Orbit-Photo.usdz'
    try:
        for fn,output in [(lib.saveGLB,glb),(lib.saveOBJ,obj),(lib.saveUSDZ,usdz)]:
            assert fn(painted,str(output).encode())==1
        raw=glb.read_bytes()
        meta=json.loads(raw[20:20+struct.unpack_from('<I',raw,12)[0]])
        buf=memoryview(raw)[28+struct.unpack_from('<I',raw,12)[0]:]
        img=meta['bufferViews'][1]
        png=bytes(buf[img['byteOffset']:img['byteOffset']+img['byteLength']])
        vert=np.frombuffer(buf,dtype='f4',count=expanded.size).reshape(expanded.shape)
        assert np.allclose(vert[:,:7],expanded[:,:7]) and np.allclose(vert[:,7],1-expanded[:,7])
        assert np.array_equal(np.array(Image.open(io.BytesIO(png))),textureData)
        for path in [obj,usdz]:
            with zipfile.ZipFile(path) as z:
                assert z.testzip() is None
                assert z.read(next(n for n in z.namelist() if n.endswith('.png')))==png
        print('Exact geometry, PNG and texture coordinates retained across USDZ, GLB, OBJ')
    finally:
        lib.freeSurface(painted)

if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        lib=load(tmp)
        orientation(lib)
        verify(lib,Path(sys.argv[1]) if len(sys.argv)>1 else Path(tmp))
