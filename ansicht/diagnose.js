'use strict';
// A numeric allow-list. The original archive name, IDs, free text, absolute
// dates, photo payloads, sensor poses and location never enter these files.
const ScanPacket = (() => {
  const num = (value, max = 1e14, min = 0) =>
    typeof value === 'number' && value >= min && value <= max ? value : undefined;
  const count = (value,max) => Number.isSafeInteger(value) ? num(value,max) : undefined;
  const mm = value => num(value,10,1e-5) ? Math.round(value*1e6)/1000 : undefined;
  function counters(source,names) {
    const row={};
    for (const key of names.split(' ')) row[key]=count(source?.[key]);
    return row;
  }
  function capture(input) {
    if (!Array.isArray(input?.windows) || input.windows.length>120 ||
        !count(input.interval,4096) || input.interval<2 || count(input.elapsed,86400)==null ||
        count(input.interrupted,1e6)==null || count(input.build,2147483647)==null) return;
    const windows=[];
    let previous=-1;
    for(const entry of input.windows) {
      const row=counters(entry,'second tracked untracked dim gray losses fused empty ar warm atCapacity points');
      if(Object.values(row).some(v=>v==null) || row.second<=previous || row.second>input.elapsed ||
         row.gray>row.tracked+row.untracked || row.points>750000)return;
      previous=row.second;
      if(entry.alignment) {
        const a=counters(entry.alignment,'samples confirmed retired matchedFrames overlapPermilleSum adjustments residualBeforeMicrons residualAfterMicrons maxShiftMicrons maxRotationMillidegrees');
        if(!Object.values(a).some(v=>v==null) && a.confirmed<=a.samples &&
           a.overlapPermilleSum<=1000*a.matchedFrames && a.adjustments<=a.matchedFrames &&
           a.residualAfterMicrons<=a.residualBeforeMicrons && a.residualBeforeMicrons<=a.adjustments*100000 &&
           a.maxShiftMicrons<=100000 && a.maxRotationMillidegrees<=3000) row.alignment=a;
      }
      windows.push(row);
    }
    return {...counters(input,'build elapsed interrupted interval'),
      direct:input.direct===true,writeIssue:input.writeIssue===true,windows};
  }
  function summary(meta,visible) {
    const selected=Array.isArray(meta.versions) && typeof meta.selectedVersion==='string'
      ? meta.versions.find(s=>s?.id===meta.selectedVersion):null;
    const choices=['points','preview','depth','geometry','texture','edited','earlier'];
    const report={schema:2,source:'local-archive',pointCount:meta.count,visiblePoints:visible,
      frameCount:count(meta.frameCount,1000000)??0,
      pointSpacingMM:mm(meta.voxelSize),requestedSpacingMM:mm(meta.requestedVoxel),
      rangeMeters:num(meta.maxRange,5,.3),minimumConfidence:count(meta.minimumConfidence,2),
      groundAligned:meta.groundAligned===true,wallAligned:meta.wallAligned===true,
      correctedFrames:count(meta.correctedFrames),retiredPoints:count(meta.retiredPoints),
      capture:capture(meta.captureLog)};
    if(selected && choices.includes(selected.stage)) {
      report.selected={stage:selected.stage,quality:count(selected.recipe?.quality,2),
        pitchMM:mm(selected.pitch),faces:count(selected.triangles,1000000),
        photos:count(selected.photos,10000),texturePercent:count(selected.coverage,100),
        usesDepth:selected.recipe?.fusion===true,normalDistance:selected.recipe?.normalDistance===true,liveSupport:selected.recipe?.liveSupport===true};
    }
    return report;
  }

  // Seek across the RGB-D and photo blocks. Decode only a bounded sample
  // of the tiny JSON headers, just like DriveReport on the iPhone. Never
  // retain per-image camera transforms, absolute times or raw sensor data.
  async function inspect(blob,offset,n,crc,signal,progress) {
    const ok=value=>{if(!value)throw Error('Ungültige Bilddaten.');};
    ok(count(n,20000)>0);
    const sampled=Math.min(n,512),decoder=new TextDecoder('utf-8',{fatal:true});
    const result={sampled,photos:0,grayscale:0,manual:0,masked:0,unreadable:0};
    const totals={overlap:[],depthFraction:[],detail:[]};
    function active() {
      if(signal.aborted)throw new DOMException('Abgebrochen','AbortError');
    }
    async function read(length) {
      active();
      ok(offset+length<=blob.size);
      const data=await blob.slice(offset,offset+length).arrayBuffer();
      active();
      ok(data.byteLength===length);
      offset+=length;
      return data;
    }
    async function prefix(limit) {
      const head=new DataView(await read(8)),length=head.getUint32(0,true);
      ok(length>0 && length<=limit && offset+length<=blob.size);
      return [length,head.getUint32(4,true)];
    }
    let next=0,nextSample=0;
    for(let i=0;i<n;i++) {
      const [length,expected]=await prefix(65536);
      let pixels=0;
      if(i===next) {
        const bytes=new Uint8Array(await read(length));
        ok(crc(bytes)===expected);
        const h=JSON.parse(decoder.decode(bytes));
        ok(count(h.width,2048)>=8 && count(h.height,2048)>=8 && h.width*h.height<=1500000);
        pixels=h.width*h.height;
        for(const [key,field] of [['hasImage','photos'],['gray','grayscale'],['manual','manual'],['masked','masked']]) {
          ok((key==='manual' && h[key]==null) || typeof h[key]==='boolean');
          if(h[key]===true)result[field]++;
        }
        for(const [key,field] of [['overlap','overlap'],['depthFraction','depthFraction'],['detailScore','detail']])
          if(num(h[key],1)!=null)totals[field].push(h[key]);
        next=sampled===1 ? n:Math.floor((++nextSample)*(n-1)/(sampled-1));
      } else offset+=length;
      const [depthLength]=await prefix(12000000);
      ok(!pixels || depthLength===8*pixels);
      offset+=depthLength;
      const [photoLength]=await prefix(32*1024*1024);
      offset+=photoLength;
      if(i%16===0 || i===n-1)progress(i+1,n);
    }
    for(const [key,values] of Object.entries(totals))
      if(values.length)result[key]=values.reduce((a,b)=>a+b)/values.length;
    return result;
  }

  const bytes=text=>new TextEncoder().encode(text);
  function plyHeader(n) {
    return bytes(['ply','format binary_little_endian 1.0','comment metres Z up',
      'element vertex '+n,'property float x','property float y','property float z',
      'property uchar red','property uchar green','property uchar blue','end_header',''].join('\n'));
  }
  function ply(cloud) {
    const header=plyHeader(cloud.used);
    const output=new Uint8Array(header.length+15*cloud.used);
    output.set(header);
    const raw=new DataView(output.buffer),p=cloud.points;
    for(let i=0,k=header.length;i<p.length;i+=6,k+=15) {
      raw.setFloat32(k,p[i],true);
      raw.setFloat32(k+4,-p[i+2],true);
      raw.setFloat32(k+8,p[i+1],true);
      for(let j=0;j<3;j++)output[k+12+j]=Math.round(255*p[i+3+j]);
    }
    return output;
  }

  // Read only the fixed, stored three-file format produced here and on iOS.
  // Never extract paths or decode an embedded JPEG. Regenerate the preview
  // from validated coordinates and only forward explicitly permitted fields.
  function portable(data,packed,crc) {
    const ok=value=>{if(!value)throw Error('Das Diagnosepaket ist beschädigt oder hat ein anderes Format.');};
    const decoder=new TextDecoder('utf-8',{fatal:true});
    ok(data.length>32 && data.length<=16*1024*1024);
    let ply=data,log;
    if(packed) {
      const view=new DataView(data.buffer,data.byteOffset,data.byteLength);
      const short=i=>view.getUint16(i,true),long=i=>view.getUint32(i,true);
      let at=0;
      const rows=[];
      for(const [name,max] of [['Protokoll.json',1048576],['Ansichten.jpg',4194304],['Punktwolke.ply',11251024]]) {
        ok(at+30+name.length<=data.length && long(at)===0x04034b50);
        const flags=short(at+6),sum=long(at+14),size=long(at+18);
        ok((flags===0 || flags===2048) && short(at+8)===0 && size===long(at+22) &&
          size>0 && size<=max && short(at+26)===name.length && short(at+28)===0);
        const start=at+30+name.length;
        ok(start+size<=data.length && decoder.decode(data.subarray(at+30,start))===name);
        const body=data.subarray(start,start+size);
        ok(crc(body)===sum);
        if(name==='Protokoll.json')log=JSON.parse(decoder.decode(body));
        if(name==='Punktwolke.ply')ply=body;
        rows.push({name,offset:at,flags,sum,size});
        at=start+size;
      }
      const directory=at;
      for(const {name,offset,flags,sum,size} of rows) {
        const end=at+46+name.length;
        ok(end<=data.length && long(at)===0x02014b50 && short(at+8)===flags && short(at+10)===0 &&
          long(at+16)===sum && long(at+20)===size && long(at+24)===size && short(at+28)===name.length &&
          short(at+30)===0 && short(at+32)===0 && short(at+34)===0 && long(at+42)===offset &&
          decoder.decode(data.subarray(at+46,end))===name);
        at=end;
      }
      ok(at+22===data.length && long(at)===0x06054b50 && long(at+4)===0 &&
         short(at+8)===3 && short(at+10)===3 && long(at+12)===at-directory &&
         long(at+16)===directory && short(at+20)===0 && [1,2].includes(log?.schema));
    }
    const match=/\nelement vertex ([1-9]\d{0,5})\n/.exec(new TextDecoder().decode(ply.subarray(0,128)));
    const n=Number(match?.[1]),header=plyHeader(n);
    ok(n>0 && n<=750000 && ply.length===header.length+n*15 && header.every((c,i)=>c===ply[i]));
    const report={schema:2,source:'compact',visiblePoints:n,pointCount:n,frameCount:0};
    if(packed) {
      ok(count(log.pointCount,750000)>=n && (log.visiblePoints==null || log.visiblePoints===n));
      report.pointCount=log.pointCount;
      report.frameCount=count(log.frameCount,20000)??0;
      for(const key of ['pointSpacingMM','requestedSpacingMM'])report[key]=num(log[key],10000,.001);
      report.rangeMeters=num(log.rangeMeters,5,.3);
      report.minimumConfidence=count(log.minimumConfidence,2);
      report.wallAligned=log.wallAligned===true;
      report.groundAligned=log.groundAligned===true;
      report.retiredPoints=count(log.retiredPoints);
      report.correctedFrames=count(log.correctedFrames);
      report.capture=capture(log.capture);
      const f=log.frameSummary;
      if(f) {
        const stats=counters(f,'sampled photos grayscale manual masked unreadable');
        ok(Object.values(stats).every(x=>x!=null) && f.sampled+f.unreadable<=Math.min(report.frameCount,512) &&
          [f.photos,f.grayscale,f.manual,f.masked].every(x=>x<=f.sampled));
        for(const key of ['depthFraction','detail','overlap'])stats[key]=num(f[key],1);
        report.frameSummary=stats;
      }
      const t=log.selected;
      if(t && ['points','preview','depth','geometry','texture','edited','earlier'].includes(t.stage)) {
        report.selected={stage:t.stage,quality:count(t.quality,2),pitchMM:num(t.pitchMM,10000),
          faces:count(t.faces,10000000),photos:count(t.photos,20000),texturePercent:count(t.texturePercent,100),
          usesDepth:t.usesDepth===true,normalDistance:t.normalDistance===true,liveSupport:t.liveSupport===true};
      }
    }
    return {raw:ply.subarray(header.length),n,report};
  }

  // A separate z-buffer avoids exporting the viewer UI or other photos.
  async function overview(cloud) {
    const side=768,w=side*2+4,canvas=document.createElement('canvas');
    canvas.width=w;canvas.height=side;
    const ctx=canvas.getContext('2d',{alpha:false});
    if(!ctx)throw Error('Keine Vorschau verfügbar.');
    ctx.fillStyle='#111116';ctx.fillRect(0,0,w,side);
    ctx.fillStyle='#393744';ctx.fillRect(side,0,4,side);
    const image=ctx.getImageData(0,0,w,side),rgb=image.data;
    const data=cloud.points,[cx,cy,cz]=cloud.focus,[sx,sy,sz]=cloud.span;
    const room=Math.max(sx,sz)>1.35*sy;
    for(let pass=0;pass<2;pass++) {
      const yaw=pass?0:-.34,tilt=pass?Math.PI/2:(room ? .85 : .19);
      const u=Math.cos(yaw),v=Math.sin(yaw),s=Math.sin(tilt),c=Math.cos(tilt);
      const dx=Math.abs(u)*sx+Math.abs(v)*sz;
      const dy=Math.abs(s*v)*sx+Math.abs(c)*sy+Math.abs(s*u)*sz;
      const scale=side*.92/Math.max(.00001,dx,dy);
      const radius=Math.min(4,Math.max(1,Math.floor(scale*cloud.step*.59)));
      const depth=new Float32Array(side*side).fill(-Infinity);
      for(let i=0;i<data.length;i+=6) {
        const x=data[i]-cx,y=data[i+1]-cy,z=data[i+2]-cz;
        const col=Math.round((x*u-z*v)*scale+side/2);
        const row=Math.round(side/2-(y*c-(v*x+u*z)*s)*scale);
        const d=(v*x+u*z)*c+y*s;
        for(let b=-radius;b<=radius;b++)for(let a=-radius;a<=radius;a++) {
          const X=col+a,Y=row+b;
          if(X<0||Y<0||X>=side||Y>=side||a*a+b*b>radius*radius+1)continue;
          const index=Y*side+X;
          if(d<=depth[index])continue;
          depth[index]=d;
          const at=4*(w*Y+X+pass*(side+4));
          rgb[at]=data[i+3]*255;rgb[at+1]=data[i+4]*255;rgb[at+2]=data[i+5]*255;
        }
      }
    }
    ctx.putImageData(image,0,0);
    try {
      const photo=await new Promise(resolve=>canvas.toBlob(resolve,'image/jpeg',.9));
      if(!photo)throw Error('Die Vorschau konnte nicht gespeichert werden.');
      return new Uint8Array(await photo.arrayBuffer());
    } finally { canvas.width=canvas.height=1; }
  }

  // Three bounded files, fixed ASCII names and a constant DOS date. Store
  // entries without recompressing the JPEG or requiring a network library.
  function pack(files,crc) {
    let length=0,directoryLength=0;
    const parts=[],directory=[];
    function writer(size) {
      const view=new DataView(new ArrayBuffer(size));
      let offset=0;
      return {data:view.buffer,short:n=>{view.setUint16(offset,n,true);offset+=2;},
        long:n=>{view.setUint32(offset,n,true);offset+=4;}};
    }
    for (const [filename,contents] of files) {
      const name=bytes(filename),sum=crc(contents),local=writer(30),central=writer(46);
      local.long(0x04034b50);central.long(0x02014b50);central.short(20);
      for(const row of [local,central]) {
        row.short(20);row.short(0);row.short(0);row.short(0);row.short(33);
        row.long(sum);row.long(contents.length);row.long(contents.length);
        row.short(name.length);row.short(0);
      }
      central.short(0);central.short(0);central.short(0);central.long(0);central.long(length);
      parts.push(local.data,name,contents);
      directory.push(central.data,name);
      length+=30+name.length+contents.length;
      directoryLength+=46+name.length;
    }
    const end=writer(22);
    end.long(0x06054b50);end.short(0);end.short(0);end.short(files.length);end.short(files.length);
    end.long(directoryLength);end.long(length);end.short(0);
    return [...parts,...directory,end.data];
  }
  function unique() {
    return Array.from(crypto.getRandomValues(new Uint8Array(5)),x=>x.toString(16).padStart(2,'0')).join('');
  }
  async function file(cloud,onlyLog,crc) {
    const report=bytes(JSON.stringify(cloud.report,null,2));
    const stem='RaumScan-'+unique();
    if(onlyLog)return new File([report],stem+'.json',{type:'application/json'});
    const preview=await overview(cloud);
    const archive=pack([['Protokoll.json',report],['Ansichten.jpg',preview],['Punktwolke.ply',ply(cloud)]],crc);
    return new File(archive,stem+'.zip',{type:'application/zip'});
  }
  return Object.freeze({summary,file,inspect,portable});
})();
