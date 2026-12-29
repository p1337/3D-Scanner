'use strict';
// Shared bounded reader for the viewer and the on-device print worker.
const ScanReader = (()=>{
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
  // Match Project.export exactly. The iPhone writes Y-up metres as
  // (x, -z, y), followed by an optional PTS intensity of zero and sRGB.
  // Read incrementally so a full 750k point dump needs no giant string
  // or per-point string array in Safari. Refuse meshes and other units.
  async function textPoints(blob,ply) {
    valid(blob.size<=64*1024*1024);
    const decoder=new TextDecoder('utf-8',{fatal:true,ignoreBOM:true});
    const header=['ply','format ascii 1.0','comment meters Z up',null,
      'property float x','property float y','property float z','property uchar red',
      'property uchar green','property uchar blue','end_header'];
    let line=0,n=0,used=0,raw,values,partial='';
    const scalar=/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$/;
    function consume(row) {
      if(row.endsWith('\r'))row=row.slice(0,-1);
      valid(row.length>0 && row.length<=128);
      if(line<(ply?header.length:1)) {
        const wanted=ply?header[line]:null;
        if(wanted===null) {
          const count=ply?/^element vertex ([1-9]\d{0,5})$/:/^([1-9]\d{0,5})$/;
          n=Number(count.exec(row)?.[1]);
          valid(n>0 && n<=750000 && blob.size>=n*(ply?12:14)-1);
          raw=new Uint8Array(n*15);values=new DataView(raw.buffer);
        } else valid(row===wanted);
        line++;
        return;
      }
      valid(used<n);
      const fields=row.trim().split(/[ \t]+/);
      valid(fields.length===(ply?6:7) && (ply || fields[3]==='0'));
      for(let j=0;j<3;j++) {
        const token=fields[j],channel=fields[(ply?3:4)+j];
        valid(token.length<=24 && scalar.test(token) && /^\d{1,3}$/.test(channel));
        const value=Math.fround(Number(token)),color=Number(channel);
        valid(Math.abs(value)<10000 && color<=255);
        values.setFloat32(15*used+4*j,value,true);
        raw[15*used+12+j]=color;
      }
      used++;
    }
    const chunk=256*1024;
    for(let i=0;i<blob.size;i+=chunk) {
      const bytes=await blob.slice(i,i+chunk).arrayBuffer();
      const text=partial+decoder.decode(bytes);
      let from=0,end;
      while((end=text.indexOf('\n',from))!==-1) {
        consume(text.slice(from,end));
        from=end+1;
      }
      partial=text.slice(from);
      valid(partial.length<=129);
    }
    if(partial)consume(partial);
    valid(n>0 && used===n);
    const model=geometry(raw,n,null,undefined);
    // No original voxel size or acquisition metadata is stored in either
    // export. Keep the same fallback pitch as a bare binary point cloud.
    return {...model,report:{schema:2,source:'points',visiblePoints:n,pointCount:n,frameCount:0}};
  }
  async function parse(blob) {
    const decoder=new TextDecoder('utf-8',{fatal:true});
    const signature='RAUMSCAN-2\n';
    let cursor=signature.length;
    const start=await blob.slice(0,cursor).text(),zip=start.startsWith('PK\x03\x04');
    if(/^[1-9]\d{0,5}\r?\n/.test(start))return textPoints(blob,false);
    if(start.startsWith('ply\n') || start.startsWith('ply\r\n')) {
      const format=await blob.slice(0,40).text();
      if(/^ply\r?\nformat ascii 1\.0\r?\n/.test(format))return textPoints(blob,true);
    }
    if(zip || start.startsWith('ply\n')) {
      if(blob.size>16*1024*1024)throw Error('Bitte nur eine kompakte RaumScan-Diagnose öffnen.');
      const {raw,n,report}=ScanPacket.portable(new Uint8Array(await blob.arrayBuffer()),zip,crc);
      const model=geometry(raw,n,null,report.pointSpacingMM/1000);
      return {...model,report};
    }
    if(start!==signature)throw Error('Bitte RaumScan-Projekt, Diagnose-ZIP oder PLY/PTS aus RaumScan wählen.');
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

  return Object.freeze({parse,crc});
})();
