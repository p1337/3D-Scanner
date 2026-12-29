'use strict';
// This page reads the first two blocks and, on request, frame headers.
// No upload, analytics, third-party library or persisted copy of a scan.
(() => {
  const $ = id => document.getElementById(id);
  const scene = $('scene'), overlay = $('overlay'), ruler = $('ruler');
  const presets = {
    figur: ['LiveColor', 'Orbit', -.24, .12, 100, 0],
    dunkel: ['Dunkel', 'LiDAR bei Dunkelheit', -.39, .27, 100, 2],
    raum: ['Atelier', 'Atelier', -.50, .78, 64, 0],
    stand: ['Standscan', 'Standscan', -.53, .78, 77, 1],
    boden: ['Gefaelle', 'Gefälle', -.43, .81, 100, 1],
    kugeln: ['Kugeln', 'Drei Referenzkugeln', 0, Math.atan2(.8,.6), 100, 0],
  };
  const decimal = (x, digits) => x.toLocaleString('de-DE',{minimumFractionDigits:digits,maximumFractionDigits:digits});
  const clamp = (x,a,b) => Math.min(b,Math.max(a,x));
  let cloud, active='', yaw=0, pitch=0, zoom=1, panX=0, panY=0, mode=0;
  let spinning=false, measuring=false, marks=[], limit=Infinity, scale=1, diameter=1;
  let token=0, abort=null, scheduled=false, lastTime=0, settle=0;
  let width=1,height=1,dpr=1, right,up,eye;
  const query=new URLSearchParams(location.search);
  let driveMode=query.get('drive')==='1',onlyLog=false,revision=0,fileToShare=null;
  const pointers=new Map();
  const valid = ok => {if (!ok) throw Error('Die Punktwolke fehlt oder ist beschädigt.');};
  const table = Uint32Array.from({length:256},(_,i) => {
    for(let k=0;k<8;k++) i=(i>>>1) ^ ((i&1)?0xedb88320:0);
    return i>>>0;
  });
  function crc(data) {
    let c=0xffffffff;
    for(let i=0;i<data.length;i++) c=table[(c^data[i])&255]^(c>>>8);
    return (c^0xffffffff)>>>0;
  }
  async function parse(blob) {
    const decoder=new TextDecoder('utf-8',{fatal:true});
    const signature='RAUMSCAN-2\n';
    let cursor=signature.length;
    const start=await blob.slice(0,cursor).text(),zip=start.startsWith('PK\x03\x04');
    if(zip || start.startsWith('ply\n')) {
      if(blob.size>16*1024*1024)throw Error('Bitte nur eine kompakte RaumScan-Diagnose öffnen.');
      const {raw,n,report}=ScanPacket.portable(new Uint8Array(await blob.arrayBuffer()),zip,crc);
      const model=geometry(raw,n,null,report.pointSpacingMM/1000);
      return {...model,report};
    }
    if(start!==signature)throw Error('Bitte ein RaumScan-Projekt oder eine kompakte Diagnose wählen.');
    async function block(maximum) {
      const prefix=await blob.slice(cursor,cursor+8).arrayBuffer();
      valid(prefix.byteLength===8);
      const data=new DataView(prefix), length=data.getUint32(0,true);
      cursor+=8;
      valid(length>0 && length<=maximum && cursor+length<=blob.size);
      const bytes=await blob.slice(cursor,cursor+length).arrayBuffer();
      valid(bytes.byteLength===length && crc(new Uint8Array(bytes))===data.getUint32(4,true));
      cursor+=length;
      return bytes;
    }
    const meta=JSON.parse(decoder.decode(await block(1048576)));
    const n=meta.count;
    valid(Number.isInteger(n) && n>0 && n<=750000);
    const raw=await block(n*15);
    valid(raw.byteLength===n*15);
    valid(meta.crop||meta.extent);
    const model=geometry(new Uint8Array(raw),n,meta.crop||meta.extent,meta.voxelSize);
    return {...model,source:blob,frameOffset:cursor,report:ScanPacket.summary(meta,model.used)};
  }
  function geometry(rgba,n,bounds,step) {
    const data=new DataView(rgba.buffer,rgba.byteOffset,rgba.byteLength),zUp=bounds===null;
    const min=[Infinity,Infinity,Infinity], max=[-Infinity,-Infinity,-Infinity];
    if(!zUp)for(let a=0;a<3;a++) valid(Number.isFinite(bounds?.low?.[a]) && Number.isFinite(bounds?.high?.[a]) &&
      bounds.high[a]>=bounds.low[a]);
    const samples=new Float32Array(6*n);
    let used=0;
    for(let i=0;i<n;i++) {
      let inside=true;
      for(let a=0;a<3;a++) {
        // PLY uses (x, -z, y). The native archive already uses Y up.
        const axis=zUp && a>0 ? 3-a:a;
        const p=data.getFloat32(i*15+4*axis,true)*(zUp && a===2 ? -1 : 1);
        valid(Math.abs(p)<10000);
        // Match the exact single-precision crop used by the native exporter.
        if(!zUp && (p<Math.fround(bounds.low[a]) || p>Math.fround(bounds.high[a])))inside=false;
        samples[6*used+a]=p;
        samples[6*used+3+a]=rgba[15*i+12+a]/255;
      }
      if (!inside) continue;
      for(let a=0;a<3;a++) {
        const p=samples[used*6+a];
        min[a]=Math.min(min[a],p);max[a]=Math.max(max[a],p);
      }
      used++;
    }
    if (!used) throw Error('Im gespeicherten Ausschnitt liegen keine Punkte.');
    const focus=max.map((x,i)=>(x+min[i])/2), span=max.map((x,i)=>x-min[i]);
    const size=Math.max(.001,Math.hypot(...span));
    return {points:samples.subarray(0,6*used),used,focus,span,size,min,max,
      step:Number.isFinite(step) && step>0 && step<10 ? step : size/220};
  }

  // Orthographic projection, with the closest sample winning the z-test.
  // Rendering and hit-testing use identical axes, scale, slice and camera.
  function axes() {
    const a=Math.sin(yaw), b=Math.cos(yaw), c=Math.sin(pitch), d=Math.cos(pitch);
    right=[b,0,-a]; up=[-a*c,d,-b*c]; eye=[a*d,c,b*d];
  }
  function dot(axis,x,y,z) {return axis[0]*x+axis[1]*y+axis[2]*z;}
  function project(p) {
    const [x,y,z]=p.map((v,i)=>v-cloud.focus[i]);
    return [width/2+panX+scale*dot(right,x,y,z),height/2+panY-scale*dot(up,x,y,z)];
  }
  function metrics() {
    const [x,y,z]=cloud.span, basis=Math.max(.001,Math.hypot(x,z));
    const v=Math.max(.001,Math.abs(up[0])*x+Math.abs(up[1])*y+Math.abs(up[2])*z);
    const base=active==='figur' ? Math.min((width-48)/basis,(height-112)/(y+.33*z)) :
        Math.min((width-38)/basis,(height-90)/Math.max(v,cloud.size*.53));
    const inset=active==='kugeln' && height<width*1.35 ? Math.min(1,(width-114)/(width-38)) : 1;
    scale=Math.max(.01,base*inset)*zoom;
    diameter=clamp(cloud.step*scale*1.65,1.8,14)*Number($('size').value);
  }
  function buildGL(ctx) {
    const shader=(type,source)=>{
      const s=ctx.createShader(type);
      ctx.shaderSource(s,source);ctx.compileShader(s);
      if (!ctx.getShaderParameter(s,ctx.COMPILE_STATUS)) throw Error(ctx.getShaderInfoLog(s));
      return s;
    };
    const vert=shader(ctx.VERTEX_SHADER,`#version 300 es
      precision highp float;
      layout(location=0) in vec3 position;
      layout(location=1) in vec3 color;
      uniform vec3 center, right, up, eye;
      uniform vec2 factor,pan;
      uniform float pointSize,cut,lo,span,dist;
      uniform int mode;
      out vec3 tint;
      void main(){
        vec3 delta=position-center;
        vec2 xy=vec2(dot(delta,right),dot(delta,up))*factor+pan;
        gl_Position=vec4(xy,-dot(delta,eye)/dist,1.);
        if (position.y>cut) gl_Position=vec4(0.,0.,2.,1.);
        gl_PointSize=pointSize;
        float t=clamp((position.y-lo)/span,0.,1.);
        vec3 ramp=mix(vec3(.28,.225,.52),vec3(.93,.87,1.),t);
        tint=mode==0?color:(mode==1?ramp:vec3(dot(color,vec3(.2126,.7152,.0722))));
      }`);
    const frag=shader(ctx.FRAGMENT_SHADER,`#version 300 es
      precision mediump float;
      in vec3 tint;out vec4 result;
      void main(){
        vec2 d=gl_PointCoord*2.-1.;
        float r=dot(d,d);
        if(r>1.) discard;
        result=vec4(tint*(1.025-.14*r),1.);
      }`);
    const program=ctx.createProgram();
    ctx.attachShader(program,vert);ctx.attachShader(program,frag);ctx.linkProgram(program);
    if (!ctx.getProgramParameter(program,ctx.LINK_STATUS)) throw Error(ctx.getProgramInfoLog(program));
    ctx.useProgram(program);
    const u={};
    for (const name of ['center','right','up','eye','factor','pan','pointSize','cut','lo','span','dist','mode'])
      u[name]=ctx.getUniformLocation(program,name);
    const buf=ctx.createBuffer();
    ctx.bindBuffer(ctx.ARRAY_BUFFER,buf);
    for(let i=0;i<2;i++){
      ctx.vertexAttribPointer(i,3,ctx.FLOAT,false,24,i*12);
      ctx.enableVertexAttribArray(i);
    }
    ctx.enable(ctx.DEPTH_TEST);
    let source;
    return function draw(){
      if(source!==cloud.points) {source=cloud.points;ctx.bufferData(ctx.ARRAY_BUFFER,source,ctx.STATIC_DRAW);}
      ctx.viewport(0,0,scene.width,scene.height);
      ctx.clear(ctx.COLOR_BUFFER_BIT|ctx.DEPTH_BUFFER_BIT);
      ctx.uniform3fv(u.center,cloud.focus); ctx.uniform3fv(u.right,right);
      ctx.uniform3fv(u.up,up);ctx.uniform3fv(u.eye,eye);
      ctx.uniform2f(u.factor,scale*2/width,scale*2/height);
      ctx.uniform2f(u.pan,2*panX/width,-2*panY/height);
      ctx.uniform1f(u.dist,cloud.size);
      ctx.uniform1f(u.pointSize,dpr*diameter);
      ctx.uniform1f(u.cut,limit);ctx.uniform1f(u.lo,cloud.min[1]);
      ctx.uniform1f(u.span,Math.max(.000001,cloud.span[1]));
      ctx.uniform1i(u.mode,mode);ctx.drawArrays(ctx.POINTS,0,cloud.used);
    };
  }
  const gl=scene.getContext('webgl2',{alpha:true,antialias:false,preserveDrawingBuffer:false});
  let drawScene;
  if (gl) {
    try {drawScene=buildGL(gl);} catch {}
    scene.addEventListener('webglcontextlost',event=>{
      event.preventDefault();spin(false);message('3D-Anzeige unterbrochen. Bitte kurz warten.');
    });
    scene.addEventListener('webglcontextrestored',()=>{
      drawScene=buildGL(gl);message('');redraw();
    });
  }
  // Also usable in Safari when GPU acceleration is unavailable.
  const canvas2d=drawScene ? null : (gl?overlay:scene).getContext('2d');
  function fallback() {
    const w=scene.width,h=scene.height,frame=canvas2d.createImageData(w,h);
    const zbuffer=new Float32Array(w*h).fill(-Infinity);
    const src=cloud.points,r=clamp(Math.round(.5*diameter*dpr),1,12);
    const [cx,cy,cz]=cloud.focus;
    const step=6*Math.max(1,Math.ceil(cloud.used/(spinning||pointers.size ? 42000:320000)));
    for(let i=0;i<src.length;i+=step) {
      if(src[i+1]>limit)continue;
      const x=src[i]-cx,y=src[i+1]-cy,z=src[i+2]-cz;
      const a=Math.round(dpr*(width/2+panX+scale*dot(right,x,y,z)));
      const b=Math.round(dpr*(height/2+panY-scale*dot(up,x,y,z)));
      if(a < -r || b < -r || a>=w+r || b>=h+r)continue;
      const t=dot(eye,x,y,z);
      let red=src[i+3],green=src[i+4],blue=src[i+5];
      if(mode===1) {
        const q=(src[i+1]-cloud.min[1])/Math.max(.000001,cloud.span[1]);
        red=.28+.65*q;green=.225+.645*q;blue=.52+.48*q;
      } else if(mode===2)red=green=blue=red*.2126+green*.7152+blue*.0722;
      for(let v=Math.max(0,b-r);v<=Math.min(h-1,b+r);v++){
        for(let u=Math.max(0,a-r);u<=Math.min(w-1,a+r);u++){
          const j=v*w+u;
          if ((u-a)**2+(v-b)**2>r*r || zbuffer[j]>=t)continue;
          zbuffer[j]=t;
          frame.data[j*4]=red*255;frame.data[j*4+1]=green*255;
          frame.data[j*4+2]=blue*255;frame.data[j*4+3]=255;
        }
      }
    }
    canvas2d.putImageData(frame,0,0);
  }
  // Nominal distances of the generated demo only. Never infer a scale,
  // position or measured distance on an imported project from these guides.
  function targetGuide(){
    const guide=$('targets');
    const on=active==='kugeln' && !measuring && +$('clip').value===100;
    if(guide.dataset.show!==String(on))guide.dataset.show=String(on);
    if(!on)return;
    const c=[[-.4,-.21,-1.2],[.4,-.21,-1.2],[-.4,.15,-1.68]].map(project);
    const xy=(el,x,y,suffix='')=>{
      el.setAttribute('x'+suffix,x);el.setAttribute('y'+suffix,y);
    };
    [[0,1],[0,2],[1,2]].forEach(([a,b],i)=>{
      const [x,y]=c[a],[u,v]=c[b],length=Math.hypot(u-x,v-y);
      const edge=guide.children[i],text=guide.children[3+i];
      const available=length-Math.max(0,scale*.1);
      const inset=Math.min(.5,(scale*.05+3)/Math.max(1,length));
      xy(edge,x+(u-x)*inset,y+(v-y)*inset,1);
      xy(edge,u-(u-x)*inset,v-(v-y)*inset,2);
      xy(text,(x+u)/2,(y+v)/2);
      text.setAttribute('visibility',available>80?'visible':'hidden');
      xy(guide.children[6+i],...c[i]);
    });
  }
  function drawMarks(){
    targetGuide();
    const coords=marks.map(project);
    ruler.dataset.count=String(coords.length);
    coords.forEach(([x,y],i)=>{
      const circle=ruler.children[2+i];
      circle.setAttribute('cx',x);circle.setAttribute('cy',y);
      for(const line of [ruler.children[0],ruler.children[1]]){
        line.setAttribute('x'+(i+1),x);line.setAttribute('y'+(i+1),y);
      }
    });
  }
  function draw(now) {
    scheduled=false;
    if (!cloud) return;
    if (spinning && lastTime && !document.hidden) yaw+=Math.min(.08,(now-lastTime)*.00048);
    lastTime=now;axes();metrics();
    if (drawScene) drawScene(); else fallback();
    drawMarks();
    if(document.hidden)return;
    if(spinning)redraw();
    else if(settle>0){settle--;queueFrame();}
  }
  function queueFrame(){
    if(!scheduled){scheduled=true;requestAnimationFrame(draw);}
  }
  function redraw(){
    // Some WebKit compositors display the previous WebGL buffer until
    // another frame is submitted. Present a final still after the gesture,
    // a file switch or the initial load. Never keep a stationary GPU busy.
    settle=drawScene?2:0;
    queueFrame();
  }
  function resize(){
    width=Math.max(1,scene.clientWidth);height=Math.max(1,scene.clientHeight);
    dpr=Math.min(drawScene?2.5:1.5,devicePixelRatio||1,Math.sqrt(4e6/(width*height)));
    // Setting an unchanged canvas size also clears it on WebKit.
    const w=Math.round(width*dpr),h=Math.round(height*dpr);
    for(const c of [scene,overlay]) {
      if(c.width!==w)c.width=w;
      if(c.height!==h)c.height=h;
    }
    redraw();
  }
  new ResizeObserver(resize).observe(scene);
  resize();

  function message(text,error=false) {
    const el=$('message');
    el.textContent=text;el.hidden=!text;
    el.dataset.error=String(error);el.dataset.pick=String(measuring&&!error);
  }
  function pick(px,py) {
    if(!cloud)return;
    axes();metrics();
    const [cx,cy,cz]=cloud.focus,src=cloud.points;
    const size=Math.max(2,diameter*.5);
    let best=Infinity,hit=null;
    for(let i=0;i<src.length;i+=6) {
      if(src[i+1]>limit)continue;
      const x=src[i]-cx,y=src[i+1]-cy,z=src[i+2]-cz;
      const dx=width/2+panX+scale*dot(right,x,y,z)-px;
      const dy=height/2+panY-scale*dot(up,x,y,z)-py;
      const offset=Math.hypot(dx,dy);
      if(offset>Math.max(size,14))continue;
      const cost=Math.max(0,offset-size)-dot(eye,x,y,z)/cloud.size;
      if(cost<best){best=cost;hit=[x+cx,y+cy,z+cz];}
    }
    if(!hit){message('Kein Punkt getroffen. Näher heranzoomen.');return;}
    if(marks.length===2)marks=[];
    marks.push(hit);
    if(marks.length===1)message('Zweiten Punkt wählen');
    else {
      const distance=Math.hypot(...marks[1].map((v,i)=>v-marks[0][i]));
      message('Abstand  '+decimal(distance,3)+' m');
    }
    redraw();
  }
  function toggle(id,v){$(id).setAttribute('aria-pressed',String(v));}
  function spin(value){spinning=value;lastTime=0;toggle('rotate',value);redraw();}
  function measure(value){
    measuring=value;marks=[];toggle('measure',value);
    scene.classList.toggle('picking',value);
    message(value?(active==='kugeln'?'Ersten Oberflächenpunkt wählen':'Ersten Punkt wählen'):'');
    if(value)spin(false);redraw();
  }
  function colors(n){
    mode=n;
    for(const el of document.querySelectorAll('[data-mode]'))
      el.setAttribute('aria-pressed',String(+el.dataset.mode===mode));
    redraw();
  }
  function section(){
    if(!cloud)return;
    const f=Number($('clip').value)/100;
    limit=f===1 ? 1e5 : cloud.min[1]+f*cloud.span[1];
    $('height').textContent=f===1 ? 'Alles' : decimal(limit,2)+' m';
    if(marks.some(p=>p[1]>limit))measure(measuring);
    redraw();
  }
  function orient(a,b){
    yaw=a;pitch=clamp(b,-Math.PI/2,Math.PI/2);
    toggle('plan',pitch===Math.PI/2);
    redraw();
  }
  function reset(){
    if(!cloud)return;
    const room=Math.max(cloud.span[0],cloud.span[2])>1.35*cloud.span[1];
    const cfg=driveMode ? [null,null,-.34,room ? .88 : .25,100,0]
      : presets[active] || [null,null,-.34,.32,100,0];
    spin(false);measure(false);panX=panY=0;zoom=1;
    $('size').value='1';$('clip').value=String(cfg[4]);section();
    colors(cfg[5]);orient(cfg[2],cfg[3]);
  }
  async function open(key,file) {
    const local=!!file;
    if(!local && !Object.hasOwn(presets,key))return;
    const id=++token;
    if(driveMode) {
      clearPacket();
      $('progress').textContent='Scan wird geöffnet …';
      $('startInfo').dataset.error='false';
      $('startInfo').textContent='Scan wird geöffnet …';
    }
    abort?.abort();abort=new AbortController();
    spin(false);measure(false);message('Punkte werden geladen …');
    try {
      if (!local) {
        const url='../demo/'+presets[key][0]+'.raumscan';
        const response=await fetch(url,{signal:abort.signal,credentials:'omit'});
        if(!response.ok)throw Error('Beispiel nicht verfügbar. Erneut versuchen.');
        file=await response.blob();
      }
      const result=await parse(file);
      if(id!==token)return;
      cloud=result;active=key;
      $('subject').textContent=local?(result.source?'Eigener Scan':'Diagnose'):presets[key][1];
      $('count').textContent=decimal(cloud.used,0)+' Punkte · '+(local?'Lokal geöffnet':key==='kugeln'?'Simulation · Sollmaße':'Simulation');
      for(const el of document.querySelectorAll('[data-scan]'))
        el.setAttribute('aria-pressed',String(el.dataset.scan===key));
      if(driveMode)showDrive();
      reset();
      if(driveMode)prepare();
    } catch(e) {
      if(id!==token)return;
      if(!cloud)$('count').textContent='Keine Datei geöffnet';
      const error=e instanceof SyntaxError ? 'Ungültige Projektdaten.' :
        e?.constructor===Error ? e.message:'Datei kann nicht gelesen werden.';
      if(driveMode) {
        cloud=null;
        showDrive();
        $('startInfo').dataset.error='true';
        $('startInfo').textContent=error;
      }
      message(error,true);
    }
  }
  document.querySelectorAll('[data-scan]').forEach(el=>el.onclick=()=>open(el.dataset.scan));
  document.querySelectorAll('[data-mode]').forEach(el=>el.onclick=()=>colors(+el.dataset.mode));
  $('reset').onclick=reset;
  $('measure').onclick=()=>measure(!measuring);
  $('rotate').onclick=()=>{if(measuring)measure(false);spin(!spinning);};
  $('plan').onclick=()=>{
    if(!cloud)return;
    spin(false);panX=panY=0;zoom=1;
    if(pitch===Math.PI/2){const cfg=presets[active];orient(cfg?.[2]??-.34,cfg?.[3]??.32);}
    else orient(0,Math.PI/2);
  };
  $('size').oninput=redraw;$('clip').oninput=section;
  $('info').onclick=()=>{$('about').showModal();spin(false);};
  $('close').onclick=()=>$('about').close();
  $('open').onclick=()=>$('file').click();
  $('file').onchange=e=>{
    const f=e.target.files[0];if(f)open('',f);
    e.target.value='';
  };
  function local(e){
    const box=scene.getBoundingClientRect();
    return {x:e.clientX-box.left,y:e.clientY-box.top};
  }
  function pinch(){
    const [a,b]=pointers.values();
    return {x:(a.x+b.x)/2,y:(a.y+b.y)/2,d:Math.max(1,Math.hypot(a.x-b.x,a.y-b.y))};
  }
  function magnify(ratio,from,to=from) {
    const next=clamp(zoom*ratio,.24,30), change=next/zoom;
    panX=to.x-width/2-(from.x-width/2-panX)*change;
    panY=to.y-height/2-(from.y-height/2-panY)*change;
    zoom=next;redraw();
  }
  scene.addEventListener('pointerdown',e=>{
    if(!cloud || pointers.size>=2)return;
    scene.setPointerCapture(e.pointerId);
    spin(false);const p=local(e);
    pointers.set(e.pointerId,{...p,initial:p,tap:true});
    if(pointers.size===2)for(const v of pointers.values())v.tap=false;
  });
  scene.addEventListener('pointermove',e=>{
    const v=pointers.get(e.pointerId);if(!v)return;
    const p=local(e),dx=p.x-v.x,dy=p.y-v.y;
    if(Math.hypot(p.x-v.initial.x,p.y-v.initial.y)>5)v.tap=false;
    const before=pointers.size===2 ? pinch():null;
    v.x=p.x;v.y=p.y;
    if(before){const after=pinch();magnify(after.d/before.d,before,after);}
    else if(e.shiftKey){panX+=dx;panY+=dy;redraw();}
    else if(!v.tap)orient(yaw-dx*.009,pitch+dy*.009);
  });
  for (const action of ['pointerup','pointercancel','lostpointercapture']) {
    scene.addEventListener(action,e=>{
      const v=pointers.get(e.pointerId);pointers.delete(e.pointerId);
      if(action==='pointerup' && v?.tap && measuring)pick(v.x,v.y);
      redraw();
    });
  }
  scene.addEventListener('wheel',e=>{
    e.preventDefault();magnify(Math.exp(-clamp(e.deltaY,-240,240)*.002),local(e));
  },{passive:false});
  scene.addEventListener('keydown',e=>{
    const delta={ArrowLeft:[-.12,0],ArrowRight:[.12,0],ArrowUp:[0,.12],ArrowDown:[0,-.12]}[e.key];
    if(delta){e.preventDefault();spin(false);orient(yaw+delta[0],pitch+delta[1]);}
    if(e.key.toLowerCase()==='r')reset();
  });
  document.addEventListener('visibilitychange',()=>{lastTime=0;redraw();});
  function showDrive(){
    document.title='Diagnose · RaumScan';
    $('driveIntro').hidden=!!cloud;
    document.querySelector('.stage').hidden=!cloud;
    $('open').hidden=!cloud;
    $('driveTools').hidden=!cloud;
    $('metrics').hidden=!cloud;
    document.querySelector('section.tools').hidden=true;
    resize();
  }
  let inspection;
  function showStats(report){
    const target=$('values'),f=report.frameSummary,t=report.selected;
    target.replaceChildren();
    function row(name,number,unit='',digits=0) {
      if(!Number.isFinite(number))return;
      const dt=document.createElement('dt'),dd=document.createElement('dd');
      dt.textContent=name;
      dd.textContent=decimal(number,digits)+unit;
      target.append(dt,dd);
    }
    row('Sichtbare Punkte',report.visiblePoints);
    if(report.pointCount!==report.visiblePoints)row('Gesamt',report.pointCount);
    row('Punktabstand',report.pointSpacingMM,' mm',1);
    row('Tiefenbilder',report.frameCount);
    if(f) {
      if(f.sampled!==report.frameCount)row('Ausgewertet',f.sampled);
      row('Fotos',f.photos);
      if(f.grayscale)row('In S/W',f.grayscale);
      if(f.manual)row('Manuell erfasst',f.manual);
      row('Gültige Tiefe',f.depthFraction*100,' %',1);
      row('Überlappung',f.overlap*100,' %',1);
    }
    row('Korrigierte Positionen',report.correctedFrames);
    row('Entfernte Punkte',report.retiredPoints);
    row('Dreiecke',t?.faces);
    row('Mit Fototextur',t?.texturePercent,' %');
    if(report.capture) {
      row('Aufnahmedauer',report.capture.elapsed,' s');
      row('Unterbrechungen',report.capture.interrupted);
    }
  }
  $('metricsDone').onclick=()=>$('measurements').close();
  $('measurements').onclose=()=>{inspection?.abort();};
  $('metrics').onclick=async()=>{
    if(!cloud)return;
    const project=cloud,report=project.report,info=$('analysis');
    spin(false);
    info.dataset.error='false';
    info.textContent='';
    showStats(report);
    $('measurements').showModal();
    $('measurements').scrollTop=0;
    const note=()=>{
      const f=report.frameSummary;
      if(!f)info.textContent=project.source?'Keine einzelnen Bildwerte gespeichert.':'Im Paket liegen nur zusammengefasste Messwerte vor.';
      else if(f.sampled<report.frameCount)info.textContent='Bildwerte aus einer gleichmäßig verteilten Stichprobe. Die Mittelwerte stehen im Protokoll.';
      else info.textContent='Bildwerte im Protokoll. Ohne Originalfotos oder Kamerapositionen.';
    };
    if(!project.source || !report.frameCount || report.frameSummary){note();return;}
    inspection?.abort();
    inspection=new AbortController();
    const {signal}=inspection;
    info.textContent='Bildwerte werden gelesen …';
    try {
      const stats=await ScanPacket.inspect(project.source,project.frameOffset,report.frameCount,crc,signal,
        (i,n)=>{info.textContent='Bildwerte · '+decimal(i,0)+' von '+decimal(n,0);});
      if(signal.aborted || project!==cloud)return;
      report.frameSummary=stats;
      showStats(report);
      note();
      prepare();
    } catch {
      if(signal.aborted || project!==cloud)return;
      info.dataset.error='true';
      info.textContent='Bildwerte unvollständig. Die übrigen Messwerte bleiben verfügbar.';
    }
  };
  function clearPacket(){
    revision++;
    fileToShare=null;
    $('send').disabled=true;
    $('send').textContent='Vorbereiten …';
    if($('save').hasAttribute('href'))URL.revokeObjectURL($('save').href);
    $('save').removeAttribute('href');
    $('save').hidden=true;
  }
  function canSend(file){
    try {return !!(navigator.share && navigator.canShare?.({files:[file]}));}
    catch {return false;}
  }
  function feedback(label,problem=false){
    $('progress').textContent=label;
    $('progress').dataset.error=String(problem);
  }
  async function prepare(){
    clearPacket();
    const id=revision;
    spin(false);
    toggle('bundle',!onlyLog);toggle('onlyLog',onlyLog);
    $('contents').textContent=onlyLog ? 'Messwerte ohne Punkte, Bilder oder Standort'
      : 'Punktwolke, zwei Ansichten und Messwerte';
    feedback('Lokal auf deinem Gerät');
    try {
      // Share a prepared file synchronously on the actual tap. iOS may
      // revoke user activation if the JPEG is still being rendered.
      // Give the newly visible viewport a first paint before rendering
      // the independent JPEG, especially on slower mobile GPUs.
      await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(done)));
      if(id!==revision)return;
      const file=await ScanPacket.file(cloud,onlyLog,crc);
      if(id!==revision)return;
      fileToShare=file;
      const size=file.size>=1e6 ? decimal(file.size/1e6,1)+' MB' : decimal(Math.max(1,file.size/1000),0)+' kB';
      $('save').href=URL.createObjectURL(file);
      $('save').download=file.name;
      const native=canSend(file);
      $('save').hidden=!native;
      $('send').textContent=(native?'Teilen':'Datei laden')+' · '+(onlyLog?'JSON':'ZIP')+' · '+size;
      feedback(native?'Im Teilen-Menü Google Drive auswählen.':'In „Dateien“ öffnen und mit Google Drive teilen.');
      // The final hint can wrap, changing the viewport's height. Wait for
      // the resized scene to be composited before enabling the action.
      resize();
      await new Promise(done=>requestAnimationFrame(()=>requestAnimationFrame(()=>requestAnimationFrame(done))));
      if(id===revision)$('send').disabled=false;
    } catch {
      if(id===revision)feedback('Vorbereitung fehlgeschlagen. Probiere „Nur Protokoll“.',true);
    }
  }
  $('drive').onclick=()=>{
    if(!cloud)return;
    // Respect a temporary horizontal cut as well as the saved project crop.
    if(limit<cloud.max[1]){
      const packed=new Float32Array(cloud.points.length);
      const min=[Infinity,Infinity,Infinity],max=[-Infinity,-Infinity,-Infinity];
      let used=0;
      for(let i=0;i<cloud.points.length;i+=6) {
        if(cloud.points[i+1]>limit)continue;
        for(let a=0;a<6;a++)packed[6*used+a]=cloud.points[i+a];
        for(let a=0;a<3;a++){
          min[a]=Math.min(min[a],cloud.points[i+a]);max[a]=Math.max(max[a],cloud.points[i+a]);
        }
        used++;
      }
      if(!used){message('Im Ausschnitt liegen keine Punkte.',true);return;}
      const focus=max.map((x,i)=>(x+min[i])/2), span=max.map((x,i)=>x-min[i]);
      cloud={...cloud,points:packed.subarray(0,6*used),used,focus,span,min,max,size:Math.max(.001,Math.hypot(...span)),
        report:{...cloud.report,visiblePoints:used}};
      $('count').textContent=decimal(used,0)+' Punkte · Ausschnitt';
    }
    driveMode=true;showDrive();reset();prepare();
  };
  $('startLoad').onclick=()=>$('file').click();
  $('startDemo').onclick=()=>open('figur');
  $('bundle').onclick=()=>{onlyLog=false;prepare();};
  $('onlyLog').onclick=()=>{onlyLog=true;prepare();};
  $('send').onclick=async()=>{
    if(!fileToShare)return;
    const id=revision;
    if(!canSend(fileToShare)){$('save').click();return;}
    $('send').disabled=true;
    try {
      await navigator.share({files:[fileToShare]});
      if(id===revision)feedback('Übergabe beendet. Prüfe den Upload in Drive.');
    } catch(e) {
      if(id===revision)feedback(e.name==='AbortError'?'Teilen abgebrochen.':'Mit dem Pfeil laden und in „Dateien“ teilen.',e.name!=='AbortError');
    } finally {if(id===revision)$('send').disabled=false;}
  };
  const key=query.get('scan');
  if(driveMode){showDrive();if(Object.hasOwn(presets,key))open(key);}
  else open(Object.hasOwn(presets,key)?key:'figur');
})();
