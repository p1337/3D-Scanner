"""Reproduce the store's original, procedural test scan. No device data."""
import ctypes as c
import subprocess
from pathlib import Path
import tempfile
import uuid
import os
import numpy as np
from pxr import Usd, UsdGeom
from PIL import Image
import moderngl as gl
import surface

out=Path(os.environ.get("DEMO_DIR","/tmp/scan-demo"))
out.mkdir(exist_ok=True,parents=True)

def write_points(tmp, xyz, rgb):
    path = str(Path(tmp)/'demo-e57.so')
    subprocess.run(['c++','-std=c++17','-O2','-fPIC','-shared','App/E57.cpp','-o',path], check=True)
    lib=c.CDLL(path)
    f=lib.writeE57
    f.argtypes=[c.c_char_p,c.c_void_p,c.c_void_p,c.c_int,c.c_char_p,c.c_char_p]
    zup=np.ascontiguousarray(xyz[:,[0,2,1]])
    zup[:,1]*=-1
    assert f(str(out/'Vase.e57').encode(),zup.ctypes.data,rgb.ctypes.data,len(xyz),
        str(uuid.uuid4()).encode(),str(uuid.uuid4()).encode())
    import pye57
    with pye57.E57(str(out/'Vase.e57')) as e:
        scan=e.read_scan_raw(0)
        np.testing.assert_array_equal(scan['cartesianZ'],xyz[:,1])
        np.testing.assert_array_equal(scan['colorRed'],rgb[:,0])

def generate():
    xyz,rgb=surface.vase()
    # Add an asymmetric cobalt slip pattern to show orientation.
    a=np.arctan2(xyz[:,2],xyz[:,0])
    h=xyz[:,1]
    stripe=0.185+0.042*np.sin(a+0.6)+0.011*np.sin(a*3)
    terracotta=rgb.astype(float)
    inside=np.abs(h-stripe)<0.031
    terracotta[inside]=np.array([41,106,113])*((terracotta[inside,0]/225.)[:,None])
    accent=(np.abs(h-stripe-0.041)<0.003)|(np.abs(h-stripe+0.041)<0.003)
    terracotta[accent]=np.array([243,207,146])
    return xyz,np.ascontiguousarray(terracotta,dtype=np.uint8)

def render(xyz,rgb):
    stage=Usd.Stage.Open(str(out/'Vase.usdz'))
    mesh=UsdGeom.Mesh.Get(stage,'/RaumScan/Scan')
    vertex=np.array(mesh.GetPointsAttr().Get(),np.float32)
    normal=np.array(mesh.GetNormalsAttr().Get(),np.float32)
    index=np.array(mesh.GetFaceVertexIndicesAttr().Get(),np.uint32)
    uv=np.array(UsdGeom.PrimvarsAPI(mesh).GetPrimvar("st").Get(),np.float32)
    import zipfile,io
    with zipfile.ZipFile(out/'Vase.usdz') as z:
        img=Image.open(io.BytesIO(z.read('color.png'))).convert("RGB")
    ctx=gl.create_standalone_context(backend="egl")
    size=1080
    fbo=ctx.simple_framebuffer((size,size),components=3)
    fbo.use()
    prog=ctx.program(vertex_shader="""#version 330
        in vec3 p;
        in vec3 normal;
        in vec2 uv0;
        in vec3 diffuse;
        uniform float az;
        uniform float el;
        out vec3 n;
        out vec2 tex;
        out vec3 col;
        out vec3 eye;
        out float height;
        void main(){
            float s=sin(az),c=cos(az);
            float e=sin(el),d=cos(el);
            mat3 yaw=mat3(c,0.,s, 0.,1.,0., -s,0.,c);
            mat3 pitch=mat3(1.,0.,0.,0.,d,e,0.,-e,d);
            vec3 q=pitch*yaw*(p-vec3(0.,0.185,0.));
            float depth=1.0-q.z;
            gl_Position=vec4(q.xy*3.93,-q.z,depth);
            n=pitch*yaw*normal;
            eye=vec3(0.,0.,1.)-q;
            tex=uv0;
            col=diffuse;
            height=p.y;
        }""",fragment_shader="""#version 330
        uniform sampler2D albedo;
        uniform int cloud;
        uniform float plane;
        in vec3 n;
        in vec2 tex;
        in vec3 col;
        in vec3 eye;
        in float height;
        out vec4 result;
        void main(){
            if(cloud==1){
                if(height<=plane || length(gl_PointCoord-vec2(.5))>.48)discard;
                result=vec4(col,1.);
            }else{
                if(height>plane) discard;
                vec3 N=normalize(n), V=normalize(eye);
                vec3 L=normalize(vec3(-.6,.8,.64));
                float a=max(0.,dot(N,L));
                float rim=pow(1.-clamp(dot(N,V),0.,1.),3.);
                vec3 rgb=texture(albedo,tex).rgb;
                rgb*=.72+.44*a;
                rgb+=.07*pow(max(0.,dot(N,normalize(L+V))),12.);
                rgb+=rim*vec3(.11,.08,.07);
                result=vec4(rgb,1.);
            }
        }""")
    colors=ctx.texture(img.size,3,img.transpose(Image.Transpose.FLIP_TOP_BOTTOM).tobytes())
    colors.filter=(gl.LINEAR,gl.LINEAR)
    colors.use()
    def array(a):
        return ctx.vertex_array(prog,[(ctx.buffer(a.astype('f4').tobytes()),'3f 3f 2f 3f','p','normal','uv0','diffuse')])
    triangles=array(np.column_stack([vertex[index],normal[index],uv,np.zeros((len(uv),3))]))
    points=array(np.column_stack([xyz,np.zeros((len(xyz),5)),rgb/255]))
    ctx.enable(gl.DEPTH_TEST)
    ctx.point_size=3.7
    def frame(t):
        fbo.clear(0.048,0.079,0.095,1.0)
        prog['az']=float(2*np.pi*t+0.3)
        prog['el']=float(0.23+0.13*np.cos(2*np.pi*t))
        prog['plane']=float(np.clip((t-0.13)*2.65,-0.05,0.45))
        prog['cloud']=0
        if t>=0.1:triangles.render(gl.TRIANGLES)
        prog['cloud']=1
        if t<0.30:points.render(gl.POINTS)
        return fbo.read(components=3,alignment=1)
    Image.frombytes('RGB',(size,size),frame(.85)).transpose(Image.Transpose.FLIP_TOP_BOTTOM).save(out/'Vase.jpg',quality=90)
    Image.frombytes('RGB',(size,size),frame(.02)).transpose(Image.Transpose.FLIP_TOP_BOTTOM).save(out/'Punkte.jpg',quality=90)
    if os.environ.get('STILL'): return
    encoder=subprocess.Popen(['ffmpeg','-hide_banner','-loglevel','error','-y','-f','rawvideo','-pix_fmt','rgb24','-s','1080x1080','-r','30','-i','-','-vf','vflip','-pix_fmt','yuv420p','-c:v','libx264','-preset','fast','-crf','19','-movflags','+faststart',str(out/'Vase.mp4')],stdin=subprocess.PIPE)
    for i in range(240):
        encoder.stdin.write(frame(i/240))
    encoder.stdin.close()
    assert encoder.wait()==0

if __name__=="__main__":
    with tempfile.TemporaryDirectory() as tmp:
        lib=surface.load(tmp)
        xyz,rgb=generate()
        surface.verify(lib,out/'Vase.usdz',xyz,rgb,0.007)
        write_points(tmp,xyz,rgb)
        render(xyz,rgb)
