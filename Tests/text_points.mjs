// Local point-cloud exchange between the already installed app and the viewer.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
const load=f=>readFileSync(new URL('../docs/ansicht/'+f,import.meta.url),'utf8');
const {parse}=runInNewContext(load('diagnose.js')+'\n'+load('reader.js')+'\nScanReader;',
  {TextEncoder,TextDecoder,DOMException});
const open=bytes=>parse(new Blob([bytes]));
const headings=n=>['ply','format ascii 1.0','comment meters Z up','element vertex '+n,'property float x',
  'property float y','property float z','property uchar red','property uchar green','property uchar blue','end_header',''].join('\n');
const ascii=headings(2)+'1 -2 3 0 128 255\n-1.25 1.0e-1 -5 0 1 4\n';
const pts='2\n1 -2 3 0 0 128 255\n-1.25 1.0e-1 -5 0 0 1 4\n';
const expected=[1,3,2,0,128/255,1,-1.25,-5,-.1,0,1/255,4/255].map(Math.fround);
for(const value of [pts,ascii,pts.replaceAll('\n','\r\n'),ascii.trim().replaceAll('\n','\r\n')]) {
  const data=await open(value);
  assert.deepEqual([...data.points],expected);
  assert.equal(data.report.visiblePoints,2);
  assert.equal(data.report.source,'points');
  assert.equal(data.report.pointSpacingMM,undefined);
  assert.ok(!data.source);
}
for(const bad of [
  pts.slice(0,-3),pts+'3 2 1 0 0 0 0\n',pts.replace('0 0 128','1 0 128'),
  pts.replace('1.0e-1','NaN'),pts.replace('-5','1e40'),pts.replace('-5','0x12'),
  pts.replace('2\n','750001\n'),pts.replace('1.0e-1','1'.repeat(262145)),
  ascii.replace('Z up','Y up'),ascii.replace('meters','mm'),ascii.replace('red','blue'),
  ascii.replace('255','256'),ascii.replace('128','1.2'),ascii.replace('vertex 2','vertex 1'),
  ascii.replace('vertex 2','vertex 3'),ascii.replace('end_header','element face 1\nend_header'),
  ascii.replace('float x','double x'),ascii.replace('float x','float z'),ascii.replace('1 -2','1e- -2'),
  'ply\nformat binary_little_endian 1.0\ncomment meters Z up\n','0\n',
  Buffer.concat([Buffer.from(ascii),Buffer.from([255])])
])await assert.rejects(open(bad));
const n=process.argv.includes('--large')?750000:20737;
const row='0.001 0.00023 2.3e-4 0 102 23 0\r\n';
const data=await open(n+'\r\n'+row.repeat(n));
assert.equal(data.used,n);
assert.deepEqual([...data.points.slice(-6)],[.001,.00023,-.00023,102/255,23/255,0].map(Math.fround));
for(const file of process.argv.slice(2).filter(x=>!x.startsWith('--'))) {
  const original=await open(readFileSync(file));
  for(const ext of ['ply','pts']) {
    const path=file.replace(/\.raumscan$/,'.'+ext);
    const reloaded=await open(readFileSync(path));
    assert.deepEqual([...reloaded.points],[...original.points]);
    console.log(ext,original.used,'positions and colors match');
  }
}
console.log(n,'points · axes and colors intact · malformed and ambiguous inputs rejected');
