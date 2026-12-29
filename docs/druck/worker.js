'use strict';
// A single calculation owns this worker, the Emscripten memory and MEMFS.
// Closing it on cancel also frees the mesh without waiting for reconstruction.
importScripts('../ansicht/diagnose.js?v=4','../ansicht/reader.js?v=2','print-engine.js?v=6');
let target=null;
let prints=null;

function requireValue(condition,reason) {
  if(!condition) throw Error(reason || 'Druckmodell konnte nicht berechnet werden.');
}
function allocate(engine,n) {
  const pointer=engine._malloc(n);
  requireValue(pointer,'Zu wenig Arbeitsspeicher. Wähle eine kleinere Qualitätsstufe.');
  return pointer;
}
function build(engine,cloud,plan) {
  const {used,points}=cloud;
  requireValue(used>=24 && used<=750000,'Bitte ein einzelnes Motiv mit mehr Messpunkten wählen.');
  const pitch=Math.max(.0001,Math.min(.2,cloud.step));
  const xyz=allocate(engine,used*12),rgb=plan.colors ? allocate(engine,used*3):0;
  let ptr;
  try {
    const floats=engine.HEAPF32,bytes=engine.HEAPU8;
    for(let i=0;i<used;i++) {
      for(let j=0;j<3;j++) {
        floats[(xyz>>>2)+i*3+j]=points[i*6+j];
        if(rgb)bytes[rgb+i*3+j]=Math.round(255*points[i*6+j+3]);
      }
    }
    ptr=engine._rsWebBuild(xyz,rgb,used,pitch,plan.height,+plan.stand,plan.detail,plan.bridge,plan.colors,plan.factor,plan.thickness);
  } finally {engine._free(xyz); if(rgb)engine._free(rgb);}
  requireValue(ptr,'Kein geschlossener Körper. Motiv enger zuschneiden, weitere Seiten scannen oder den Lückenschluss erhöhen.');
  const p=ptr>>>2,u=engine.HEAPU32,f=engine.HEAPF32,b=engine.HEAPU8;
  const [vertex,indices,n,k,labels,rgbOut,count,base]=u.subarray(p,p+8);
  const [width,depth,height,diameter,volume,retained]=f.subarray(p+8,p+14);
  const shadow=f[p+14],minimum=f[p+15],rimStart=u[p+16];
  const thickness=plan.stand?plan.thickness:0;
  if(plan.stand)requireValue(shadow>0 && minimum>0 && rimStart>0 && rimStart<n-3 &&
    Math.abs(diameter-Math.max(shadow*plan.factor,minimum))<.025);
  requireValue(n>3 && k>=12 && k%3===0 && k<=3150000 && count<=8 &&
    Math.abs(height-plan.height-thickness)<.051 && (diameter>0)===plan.stand && volume>0);
  const vertices=new Float32Array(6*n);
  for(let i=0;i<n;i++) {
    const from=(vertex>>>2)+i*10;
    for(let j=0;j<6;j++)vertices[i*6+j]=f[from+j];
  }
  const materials=count || 1;
  const colors=count?b.slice(rgbOut,rgbOut+count*3):new Uint8Array([200,211,226]);
  const sizes=new Uint32Array(materials),order=new Uint32Array(k);
  if(count) {
    // All triangles share one vertex buffer. Reorder only the presentation
    // indices so WebGL needs one draw call per colour, not per face.
    for(let i=0;i<k/3;i++) {
      const id=b[labels+i];
      requireValue(id<count);
      sizes[id]+=3;
    }
    const offset=new Uint32Array(count);
    for(let i=1;i<count;i++) offset[i]=offset[i-1]+sizes[i-1];
    for(let i=0;i<k;i+=3) {
      const id=b[labels+i/3],index=offset[id],from=(indices>>>2)+i;
      order[index]=u[from];order[index+1]=u[from+1];order[index+2]=u[from+2];
      offset[id]+=3;
    }
  } else {
    sizes[0]=k;order.set(u.subarray(indices>>>2,(indices>>>2)+k));
  }
  prints={count,triangles:k/3};
  postMessage({type:'mesh',vertices,order,sizes,colors,meta:{
    width,depth,height,diameter,volume,retained,shadow,minimum,rimStart,thickness,triangles:k/3,used,base:base|0,materials:count}},
    [vertices.buffer,order.buffer,sizes.buffer,colors.buffer]);
}
function write(engine,kind,swatches) {
  const path='/print.'+kind,n=swatches?.length??0;
  requireValue(!n || n===prints.count*3,'Farben konnten nicht zugeordnet werden.');
  const ptr=n ? allocate(engine,n):0;
  try {
    if(n)engine.HEAPU8.set(swatches,ptr);
    requireValue(engine._rsWebExport(+(kind==='3mf'),ptr,n/3),
      'Druckdatei konnte nicht geschrieben werden.');
    const data=engine.FS.readFile(path);
    if(kind==='stl') requireValue(data.length===84+prints.triangles*50);
    else requireValue(data.length>100 && data[0]===80 && data[1]===75);
    postMessage({type:'file',kind,data},[data.buffer]);
  } finally {
    if(ptr)engine._free(ptr);
    try {engine.FS.unlink(path);} catch {}
  }
}
function section({serial,z}) {
  // Compute one section at a time. The native mesh remains in the worker.
  // A missing plane must never invalidate an otherwise good download.
  try {
    const ptr=target._rsWebSection(z);
    if(!ptr)throw Error();
    const u=target.HEAPU32,f=target.HEAPF32,start=ptr>>>2;
    const [xy,offset,n,loops]=u.subarray(start,start+4);
    if(!xy || !offset || n<3 || loops<1 || n>250000 || loops*3>n)throw Error();
    const vertices=f.slice(xy>>>2,(xy>>>2)+2*n);
    const offsets=u.slice(offset>>>2,(offset>>>2)+loops+1);
    postMessage({type:'section',serial,z,vertices,offsets,area:f[start+4],perimeter:f[start+5]},
                [vertices.buffer,offsets.buffer]);
  } catch {
    postMessage({type:'section',serial,z});
  }
}
self.onmessage=async({data})=>{
  if(data.type==='section')return section(data);
  try {
    if(data.type==='recolor') {
      requireValue(prints && prints.count>0);
      write(target,'3mf',data.colors);
      return;
    }
    const cloud=await ScanReader.parse(data.file);
    requireValue(cloud.used>=24 && Math.min(...cloud.span)>.0001,
      'Es fehlen räumliche Messpunkte. Bitte ein einzelnes Objekt von mehreren Seiten scannen.');
    if(data.type==='open') {
      postMessage({type:'points',vertices:cloud.points,used:cloud.used,span:cloud.span,
        center:cloud.focus},[cloud.points.buffer]);
      return;
    }
    target=await createPrintEngine({locateFile:name=>new URL(name+'?v=6',self.location.href).href});
    build(target,cloud,data.plan);
    if(data.type==='preview')return;
    write(target,'3mf');
    write(target,'stl');
  } catch(e) {
    const normal=e instanceof Error && (e.name==='Error' || e.name==='SyntaxError');
    const message=normal && e.name!=='SyntaxError' && !e.message.includes('Aborted') ?
      e.message : 'Datei oder Speicher prüfen. Versuche eine niedrigere Qualitätsstufe.';
    postMessage({type:'error',message});
  }
};
