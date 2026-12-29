// Optional on-device diagnostics for RAUMSCAN-2, with no network or renderer.
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
import {crc32} from 'node:zlib';
import assert from 'node:assert/strict';

const script=readFileSync(new URL('../docs/ansicht/diagnose.js',import.meta.url),'utf8');
const {inspect,portable}=runInNewContext(script+'\nScanPacket;', {TextDecoder,TextEncoder,DOMException});
function block(data) {
  const b=Buffer.alloc(8);
  b.writeUInt32LE(data.byteLength);
  b.writeUInt32LE(crc32(data),4);
  return Buffer.concat([b,data]);
}
const data=[],permitted=new Map(),offset=33,depth=block(Buffer.alloc(512)),photo=block(Buffer.from('PRIVATE JPEG'));
let end=offset;
for(let i=0;i<733;i++) {
  const header=block(Buffer.from(JSON.stringify({width:8,height:8,hasImage:true,gray:i%7===0,
    masked:false,manual:i===732,detailScore:i/732,depthFraction:i%2?0.25:0.75,
    overlap:i===732?1:undefined,description:'PRIVATE NAME',cameraToScan:[55,31,9]})));
  permitted.set(end,end+8);
  permitted.set(end+8,end+header.length);
  end+=header.length;
  for(const payload of [depth,photo]){
    permitted.set(end,end+8);end+=payload.length;
  }
  data.push(header,depth,photo);
}
const file=new Blob([Buffer.alloc(offset),...data]);
const reads=[];
const wrapper={size:file.size,slice:(a,b)=>{
  // No read may touch an image or a depth value.
  assert.equal(permitted.get(a),b);
  reads.push([a,b]);
  return file.slice(a,b);
}};
const pos=Array.from({length:512},(_,i)=>Math.floor(i*732/511));
const signal=new AbortController().signal;
const f=await inspect(wrapper,offset,733,crc32,signal,()=>{});
assert.equal(f.sampled,512);
assert.equal(f.photos,512);
assert.equal(f.grayscale,pos.filter(i=>i%7===0).length);
assert.equal(f.manual,1);
assert.equal(f.overlap,1);
assert.equal(f.masked,0);
assert.ok(Math.abs(f.detail-pos.reduce((a,i)=>a+i/732,0)/512)<1e-8);
assert.ok(Math.abs(f.depthFraction-pos.reduce((a,i)=>a+(i%2 ? .25 : .75),0)/512)<1e-8);
assert.equal(reads.length,733*3+512);
assert.doesNotMatch(JSON.stringify(f),/PRIVATE|cameraToScan/);
const stop=new AbortController();
await assert.rejects(inspect(file,offset,733,crc32,stop.signal,()=>stop.abort()),{name:'AbortError'});
for(const n of [-1,0,20001,3.33,'733'])await assert.rejects(inspect(file,offset,n,crc32,signal,()=>{}));
await assert.rejects(inspect(file.slice(0,-1),offset,733,crc32,signal,()=>{}));
await assert.rejects(inspect(file,offset,733,()=>0,signal,()=>{}));
console.log('Drive header statistics · 512/733, first and last, cancellation, limits, CRC and truncated file OK');

// Only the documented compact Z-up PLY is accepted. An arbitrary mesh
// or a misleading vertex count must never be treated as a saved scan.
const ply=Buffer.concat([Buffer.from(['ply','format binary_little_endian 1.0','comment metres Z up',
  'element vertex 1','property float x','property float y','property float z','property uchar red',
  'property uchar green','property uchar blue','end_header',''].join('\n')),Buffer.alloc(15)]);
assert.equal(portable(ply,false,crc32).n,1);
assert.throws(()=>portable(ply.slice(0,-1),false,crc32));
assert.throws(()=>portable(Buffer.concat([ply,Buffer.alloc(15)]),false,crc32));
assert.throws(()=>portable(ply,true,crc32));
for(const file of process.argv.slice(2)){
  const archive=readFileSync(file);
  const x=portable(archive,true,crc32);
  assert.equal(x.n*15,x.raw.length);
  assert.equal(x.n,x.report.visiblePoints);
  assert.throws(()=>portable(archive.slice(0,-1),true,crc32));
  for(const field of ['Protokoll.json','Ansichten.jpg','Punktwolke.ply']){
    for(const i of [archive.indexOf(field),archive.lastIndexOf(field),archive.indexOf(field)+field.length+3]){
      const copy=Buffer.from(archive);
      copy[i]^=1;
      assert.throws(()=>portable(copy,true,crc32));
    }
  }
  console.log('Compact ZIP ·',x.n,'points · both headers, CRC, size and fixed file names verified');
}
