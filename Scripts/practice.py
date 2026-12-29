"""Generate an original, deterministic synthetic RGB-D project. Requires NumPy and FFmpeg."""
from pathlib import Path
import ctypes as c
import numpy as np
import struct, json, subprocess, tempfile, zlib


def generate(where,tmp):
    lib=Path(tmp)/"rig.so"
    subprocess.run(["c++","-std=c++17","-O3","-shared","-fPIC","Scripts/Practice.cpp","-o",str(lib)],check=True)
    rig=c.CDLL(str(lib))
    rig.sampleRig.argtypes=[c.c_int]*4+[c.c_void_p]*3
    w,h,n=160,120,28
    k=[1.04,1.04*w/h,.5,.5]
    y,x=np.mgrid[:h,:w]
    rays=np.stack([(x+.5-w*.5)/(w*k[0]),(h*.5-y-.5)/(h*k[1]),np.full_like(x,-1)],axis=-1).astype('f4')
    blocks=[]
    points=[]
    for i in range(n):
        pose=np.zeros(16,dtype='<f4')
        data=np.zeros((h,w,8),dtype='u1')
        rgb=np.zeros((w,h,3),dtype='u1')
        assert rig.sampleRig(i,n,w,h,pose.ctypes.data,data.ctypes.data,rgb.ctypes.data)>1800
        meta=dict(seconds=i/2,masked=False,viaAR=False,imageWidth=h,imageHeight=w,
                  cameraToScan=pose.tolist(),hasImage=True,gray=False,width=w,height=h,intrinsics=k,target=[0,0,-.46])
        z=data[:,:,:4].copy().view('<f4').reshape(h,w)
        m=pose.reshape(4,4).T
        assert np.allclose(m[:3,:3].T@m[:3,:3],np.eye(3),atol=1.e-6)
        xyz=(rays*z[...,None])@m[:3,:3].T+m[:3,3]
        valid=data[:,:,7]>0
        pts=np.empty(valid.sum(),[('xyz','<f4',(3,)),('rgb','u1',(3,))])
        pts['xyz']=xyz[valid]
        pts['rgb']=data[:,:,4:7][valid]
        points.append(pts)
        jpeg=subprocess.run(['ffmpeg','-loglevel','error','-f','rawvideo','-s',f'{h}x{w}','-pix_fmt','rgb24','-i','-',
            '-frames:v','1','-q:v','2','-pix_fmt','yuvj444p','-f','mjpeg','pipe:1'],input=rgb.tobytes(),stdout=subprocess.PIPE,check=True)
        blocks.extend([json.dumps(meta).encode(),data.tobytes(),jpeg.stdout])
    cloud=np.concatenate(points)
    _,order=np.unique(np.floor(cloud['xyz']/.0035).astype('i4'),axis=0,return_index=True)
    cloud=cloud[np.sort(order)]
    box=dict(low=cloud['xyz'].min(axis=0).tolist(),high=cloud['xyz'].max(axis=0).tolist())
    p=dict(id='F49C93B1-2FAA-420B-A34A-000000000001',name='Orbit · Übungsprojekt',labels=['Astronaut','Simulation'],
           count=len(cloud),frameCount=n,voxelSize=.0035,extent=box,crop=box,date=820108800,radius=.4,target=[0,0,-.46])
    where.parent.mkdir(exist_ok=True,parents=True)
    with where.open('wb') as file:
        file.write(b'RAUMSCAN-2\n')
        for block in (json.dumps(p).encode(),cloud.tobytes(),*blocks):
            file.write(struct.pack('<II',len(block),zlib.crc32(block)))
            file.write(block)
    print(where,len(cloud),'points',n,'views',where.stat().st_size,'bytes',box)


if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        generate(Path("App/Assets.xcassets/Practice.dataset/Orbit.raumscan"),tmp)
