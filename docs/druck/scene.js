'use strict';
// A single orthographic camera for the measured points, the finished body
// and the software fallback. Never rotate or scale the underlying export.
class PrintScene {
  constructor(canvas) {
    this.canvas=canvas;
    this.devices=new Map();
    this.gl=canvas.getContext('webgl2',{alpha:true,antialias:true,preserveDrawingBuffer:false});
    if(this.gl)this.setup();
    else this.ctx=canvas.getContext('2d');
    canvas.addEventListener('webglcontextlost',event=>event.preventDefault());
    canvas.addEventListener('webglcontextrestored',()=>{
      this.setup();
      if(this.model)this.upload();
      this.schedule();
    });
    this.observer=new ResizeObserver(()=>this.resize());
    this.observer.observe(canvas);
    this.interactions();
    this.reset();
  }
  setup(){
    const gl=this.gl;
    const shader=(type,source)=>{
      const s=gl.createShader(type);
      gl.shaderSource(s,source);
      gl.compileShader(s);
      if(!gl.getShaderParameter(s,gl.COMPILE_STATUS))throw Error(gl.getShaderInfoLog(s));
      return s;
    };
    const vert=shader(gl.VERTEX_SHADER,'#version 300 es\n'+
      'layout(location=0) in vec3 position;\n'+
      'layout(location=1) in vec3 normal;\n'+
      'uniform vec3 center, side, top, eye, scale;\n'+
      'uniform vec2 offset; uniform float radius;\n'+
      'out vec3 local;\n'+
      'void main(){vec3 p=position-center;\n'+
      ' vec3 coord=vec3(dot(side,p),dot(top,p),-dot(eye,p))*scale;\n'+
      ' gl_Position=vec4(coord.xy+offset,coord.z,1.); gl_PointSize=radius;\n'+
      ' local=radius>0.?normal:vec3(dot(side,normal),dot(top,normal),dot(eye,normal));}');
    const frag=shader(gl.FRAGMENT_SHADER,'#version 300 es\n'+
      'precision highp float; in vec3 local; uniform vec3 paint; uniform float radius; out vec4 result;\n'+
      'void main(){if(radius>0.) {vec2 q=gl_PointCoord-.5;if(dot(q,q)>.25)discard;result=vec4(local,1.);return;}\n'+
      ' vec3 n=normalize(local); float front=max(0.,dot(n,vec3(-.44,.63,.64)));\n'+
      ' float fill=max(0.,dot(n,vec3(.69,.26,.67)));float rim=pow(1.-clamp(n.z,0.,1.),3.);\n'+
      ' float spec=pow(max(0.,dot(n,vec3(-.249,.339,.906))),26.);\n'+
      ' float light=.49+.47*front+.21*fill+.09*n.y;\n'+
      ' result=vec4(paint*light+vec3(.072*spec)+vec3(.082,.10,.118)*rim,1.);}');
    const program=gl.createProgram();gl.attachShader(program,vert);gl.attachShader(program,frag);
    gl.linkProgram(program);
    if(!gl.getProgramParameter(program,gl.LINK_STATUS))throw Error(gl.getProgramInfoLog(program));
    gl.useProgram(program);
    gl.deleteShader(vert);gl.deleteShader(frag);
    this.uniform={};
    for(const name of ['center','side','top','eye','scale','offset','radius','paint'])
      this.uniform[name]=gl.getUniformLocation(program,name);
    this.coords=gl.createBuffer();this.faces=gl.createBuffer();
    gl.bindBuffer(gl.ARRAY_BUFFER,this.coords);
    gl.enableVertexAttribArray(0);gl.enableVertexAttribArray(1);
    gl.vertexAttribPointer(0,3,gl.FLOAT,false,24,0);gl.vertexAttribPointer(1,3,gl.FLOAT,false,24,12);
    gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER,this.faces);
    gl.enable(gl.DEPTH_TEST);
    gl.clearColor(0,0,0,0);
  }
  set(model,reset=true){
    this.model=model;
    if(model?.meta) {
      this.center=[0,model.meta.height*.0005,0];
      this.span=[model.meta.width,model.meta.height,model.meta.depth].map(v=>v*.001);
    } else if(model) {
      this.center=model.center;this.span=model.span;
    }
    if(this.gl)this.upload();
    if(reset)this.reset();
    else this.schedule();
  }
  reset() {
    this.angle=.20;this.pitch=.26;this.zoom=1;this.x=0;this.y=0;
    this.resize();
  }
  resize() {
    const rect=this.canvas.getBoundingClientRect();
    if(!rect.width || !rect.height)return;
    const pixel=Math.min(devicePixelRatio||1,this.gl?2.75:1.55,
                         Math.sqrt(3200000/(rect.width*rect.height)));
    this.pixel=pixel;
    this.canvas.width=Math.round(rect.width*pixel);
    this.canvas.height=Math.round(rect.height*pixel);
    this.schedule();
  }
  upload() {
    const gl=this.gl;
    gl.bufferData(gl.ARRAY_BUFFER,this.model?.vertices || 0,gl.STATIC_DRAW);
    gl.bufferData(gl.ELEMENT_ARRAY_BUFFER,this.model?.order || 0,gl.STATIC_DRAW);
  }
  schedule(){
    if(!this.frame)this.frame=requestAnimationFrame(()=>{this.frame=null;this.draw();});
  }
  draw(){
    const gl=this.gl,c=this.canvas,m=this.model,w=c.width,h=c.height;
    if(gl) {
      gl.viewport(0,0,w,h);
      gl.clear(gl.COLOR_BUFFER_BIT|gl.DEPTH_BUFFER_BIT);
    } else this.ctx.clearRect(0,0,w,h);
    if(!m || !this.pixel || !w || !h)return;
    const a=Math.sin(this.angle),b=Math.cos(this.angle),e=Math.sin(this.pitch),d=Math.cos(this.pitch);
    const right=[b,0,-a],up=[-a*e,d,-b*e],eye=[a*d,e,b*d];
    const [sx,sy,sz]=this.span,base=m.meta?.diameter;
    const wide=base?Math.max(sx,sz,(m.meta.shadow||0)*.001):Math.max(sx,sz)*1.055;
    const scale=.90*Math.min(w/Math.max(.00001,wide),h/Math.max(.00001,sy+.28*sz))*this.zoom;
    const px=this.x*this.pixel,py=this.y*this.pixel;
    const radius=m.order?0:Math.min(14,Math.max(1.7,this.zoom*2.7))*this.pixel;
    if(!gl)return this.raster(right,up,eye,scale,px,py,radius);
    const u=this.uniform;
    gl.uniform3fv(u.center,this.center);
    gl.uniform3fv(u.side,right);
    gl.uniform3fv(u.top,up);
    gl.uniform3fv(u.eye,eye);
    gl.uniform3f(u.scale,2*scale/w,2*scale/h,1.9/Math.hypot(...this.span));
    gl.uniform2f(u.offset,2*px/w,-2*py/h);
    gl.uniform1f(u.radius,radius);
    if(m.order){
      gl.enable(gl.CULL_FACE);
      let offset=0;
      for(let i=0;i<m.sizes.length;i++) {
        const col=m.colors,count=m.sizes[i],start=i*3;
        gl.uniform3f(u.paint,col[start]/255,col[start+1]/255,col[start+2]/255);
        gl.drawElements(gl.TRIANGLES,count,gl.UNSIGNED_INT,4*offset);
        offset+=count;
      }
    } else {
      gl.disable(gl.CULL_FACE);
      gl.drawArrays(gl.POINTS,0,m.used);
    }
  }
  // With WebGL disabled draw the same facets against an explicit depth buffer.
  raster(right,up,eye,scale,px,py,radius){
    const w=this.canvas.width,h=this.canvas.height,m=this.model,v=m.vertices,n=v.length/6;
    const [cx,cy,cz]=this.center;
    const data=this.ctx.createImageData(w,h),pixels=data.data,depth=new Float32Array(w*h).fill(-Infinity);
    const xp=new Float32Array(n),yp=new Float32Array(n),zp=new Float32Array(n);
    const shade=new Float32Array(n);
    for(let i=0;i<n;i++) {
      const o=6*i,x=v[o]-cx,y=v[o+1]-cy,z=v[o+2]-cz;
      const sx=xp[i]=w/2+px+scale*(x*right[0]+z*right[2]);
      const sy=yp[i]=h/2+py-scale*(x*up[0]+y*up[1]+z*up[2]);
      const dz=zp[i]=x*eye[0]+y*eye[1]+z*eye[2];
      if(!radius){
        const nx=v[o+3],ny=v[o+4],nz=v[o+5];
        const rx=nx*right[0]+nz*right[2],ry=nx*up[0]+ny*up[1]+nz*up[2],rz=nx*eye[0]+ny*eye[1]+nz*eye[2];
        shade[i]=.49+.47*Math.max(0,-.44*rx+.63*ry+.64*rz)+.21*Math.max(0,.69*rx+.26*ry+.67*rz)+.09*ry;
      } else {
        const r=radius*.5,rr=r*r;
        for(let row=Math.max(0,Math.ceil(sy-r));row<=Math.min(h-1,sy+r);row++)
          for(let col=Math.max(0,Math.ceil(sx-r));col<=Math.min(w-1,sx+r);col++){
            const id=row*w+col;
            if((col-sx)**2+(row-sy)**2>rr || depth[id]>=dz)continue;
            depth[id]=dz;pixels[4*id]=255*v[o+3];pixels[4*id+1]=255*v[o+4];pixels[4*id+2]=255*v[o+5];pixels[4*id+3]=255;
          }
      }
    }
    let from=0;
    if(!radius)for(let group=0;group<m.sizes.length;group++) {
      const r=m.colors[3*group],g=m.colors[3*group+1],b=m.colors[3*group+2],end=from+m.sizes[group];
      for(let f=from;f<end;f+=3) {
        const i=m.order[f],j=m.order[f+1],k=m.order[f+2];
        const x=xp[i],y=yp[i],ax=xp[j]-x,ay=yp[j]-y,bx=xp[k]-x,by=yp[k]-y;
        const det=ax*by-ay*bx;
        if(det>=-1e-8)continue;
        const x0=Math.max(0,Math.ceil(Math.min(x,xp[j],xp[k]))),x1=Math.min(w-1,Math.max(x,xp[j],xp[k]));
        const y0=Math.max(0,Math.ceil(Math.min(y,yp[j],yp[k]))),y1=Math.min(h-1,Math.max(y,yp[j],yp[k]));
        for(let row=y0;row<=y1;row++)for(let col=x0;col<=x1;col++){
          const a=((col-x)*by-(row-y)*bx)/det,c=((row-y)*ax-(col-x)*ay)/det,l=1-a-c;
          if(Math.min(a,c,l)<-1e-5)continue;
          const z=zp[i]*l+zp[j]*a+zp[k]*c,id=row*w+col;
          if(z<=depth[id])continue;
          const light=shade[i]*l+shade[j]*a+shade[k]*c;
          depth[id]=z;pixels[4*id]=r*light;pixels[4*id+1]=g*light;pixels[4*id+2]=b*light;pixels[4*id+3]=255;
        }
      }
      from=end;
    }
    this.ctx.putImageData(data,0,0);
  }
  interactions(){
    const surface=this.canvas,points=this.devices,limit=(x,a,b)=>Math.max(a,Math.min(x,b));
    const pair=()=>{
      const [a,b]=points.values();
      return b?[(a.x+b.x)/2,(a.y+b.y)/2,Math.max(1,Math.hypot(a.x-b.x,a.y-b.y))]:[a.x,a.y,1];
    };
    surface.addEventListener('pointerdown',e=>{
      if(!this.model)return;
      surface.setPointerCapture(e.pointerId);
      points.set(e.pointerId,{x:e.clientX,y:e.clientY});
    });
    surface.addEventListener('pointermove',e=>{
      if(!points.has(e.pointerId))return;
      const [ax,ay,ad]=pair();
      points.set(e.pointerId,{x:e.clientX,y:e.clientY});
      const [bx,by,bd]=pair();
      if(points.size>1 || e.shiftKey) {
        this.x+=bx-ax;this.y+=by-ay;
        this.zoom=limit(this.zoom*bd/ad,.24,16);
      } else {
        this.angle-=(bx-ax)*.009;
        this.pitch=limit(this.pitch+(by-ay)*.009,-1.56,1.56);
      }
      this.schedule();
    });
    for(const type of ['pointerup','lostpointercapture','pointercancel'])surface.addEventListener(type,e=>points.delete(e.pointerId));
    surface.addEventListener('dblclick',()=>this.reset());
    surface.addEventListener('wheel',e=>{
      e.preventDefault();this.zoom=limit(this.zoom*Math.exp(-e.deltaY*.0017),.24,16);this.schedule();
    },{passive:false});
    surface.addEventListener('keydown',e=>{
      if(e.key==='ArrowLeft')this.angle+=.1;
      else if(e.key==='ArrowRight')this.angle-=.1;
      else if(e.key==='ArrowUp')this.pitch=limit(this.pitch+.1,-1.56,1.56);
      else if(e.key==='ArrowDown')this.pitch=limit(this.pitch-.1,-1.56,1.56);
      else if(e.key==='+')this.zoom=limit(this.zoom*1.1,.24,16);
      else if(e.key==='-')this.zoom=limit(this.zoom/1.1,.24,16);
      else if(e.key==='Home')this.reset();
      else return;
      e.preventDefault();this.schedule();
    });
  }
}
