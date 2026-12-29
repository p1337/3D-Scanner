"""Local-only import, privacy and cross-browser Drive packet checks."""
import argparse
import functools
from http.server import ThreadingHTTPServer
import io
import json
import os
from pathlib import Path
import struct
import tempfile
import threading
import zipfile
import zlib

import numpy as np
from PIL import Image
from playwright.sync_api import sync_playwright, expect
from web_view import Quiet


def fixture(file,large=False):
    data = Path('docs/demo/Atelier.raumscan').read_bytes()
    signature = b'RAUMSCAN-2\n'
    assert data.startswith(signature)
    n = struct.unpack_from('<I',data,len(signature))[0]
    meta = json.loads(data[19:19+n])
    cloud = data[19+n:19+n+8+15*meta['count']]
    meta.update({
        'id':'PRIVATE-ID','location':{'latitude':48.112345,'longitude':9.388922},
        'crop':{**meta['crop'],'high':[1,1,1]},
        'name':'PRIVATE NAME WITH /path','labels':['PRIVATE-LABEL'],
        'frameCount':28,'selectedVersion':'PRIVATE-VERSION',
        'versions':[{'id':'PRIVATE-VERSION','stage':'texture','triangles':43012,'pitch':.014,
                     'photos':19,'coverage':95,'date':'PRIVATE'}],
        'captureLog': {'build':44,'direct':True,'interrupted':2,'elapsed':2,'interval':2,'PRIVATE':'PRIVATE',
                       'windows':[{'second':0,'tracked':12,'untracked':1,'dim':4,'gray':2,'losses':1,
                                   'fused':8,'warm':0,'ar':8,'atCapacity':0,'points':2198,'empty':2,
                                   'note':'PRIVATE','alignment':{'PRIVATE':'PRIVATE'}}]}
    })
    block=json.dumps(meta).encode()
    with file.open('wb') as stream:
        stream.write(signature+struct.pack('<II',len(block),zlib.crc32(block))+block+cloud)
        end=stream.tell()
        stream.write(b'PRIVATE ORIGINAL PHOTO')
        if large:
            stream.truncate(828_100_000)
    points=np.ndarray((meta['count'],3),dtype='<f4',buffer=cloud,offset=8,strides=[15,4])
    colors=np.ndarray((meta['count'],3),dtype='u1',buffer=cloud,offset=20,strides=[15,1])
    keep=(points<=np.array([1.,1.,1.])).all(axis=1)
    return points[keep][:,[0,2,1]]*[1,-1,1],colors[keep],end


def check(log,points):
    assert not any(term in log for term in (b'PRIVATE',b'48.112345',b'location',b'latitude',b'photo.jpg'))
    report=json.loads(log)
    assert report['visiblePoints']==len(points) and report['pointCount']==159760
    assert report['selected']['faces']==43012 and report['selected']['texturePercent']==95
    assert report['capture']['windows'][0]['tracked']==12


def metrics(page,folder,name):
    """The optional inspection reads header records, never images or depth."""
    source=Path('docs/demo/LiveColor.raumscan')
    data=source.read_bytes()
    offset=11
    expected=[(0,offset)]
    def read(raw=True):
        nonlocal offset
        length=struct.unpack_from('<I',data,offset)[0]
        expected.append((offset,offset+8))
        offset+=8
        if raw:
            expected.append((offset,offset+length))
        offset+=length
        return data[offset-length:offset] if raw else None
    meta=json.loads(read())
    read()
    headers=[]
    for _ in range(meta['frameCount']):
        headers.append(json.loads(read()))
        read(False)
        read(False)
    page.evaluate('fileReads=[]')
    page.locator('#file').set_input_files(source)
    expect(page.locator('#count')).to_contain_text(f"{meta['count']:,}".replace(',','.'))
    expect(page.locator('#send')).to_be_enabled()
    page.locator('#metrics').tap()
    expect(page.locator('#analysis')).to_contain_text('im Protokoll',timeout=20000)
    expect(page.locator('#values')).to_contain_text('Gültige Tiefe')
    page.screenshot(path=folder/(name+'-values.png'))
    assert page.evaluate('fileReads')==[list(pair) for pair in expected]
    page.locator('#metricsDone').tap()
    page.locator('#onlyLog').tap()
    expect(page.locator('#send')).to_contain_text('JSON')
    with page.expect_download(timeout=20000) as downloaded:
        page.locator('#send').tap()
    output=Path(downloaded.value.path()).read_bytes()
    assert not any(word in output for word in (b'cameraToScan',b'intrinsics',b'pose',b'filename',b'seconds',b'location'))
    f=json.loads(output)['frameSummary']
    assert f['sampled']==f['photos']==len(headers)==28 and f['grayscale']==0
    for key,out in [('depthFraction','depthFraction'),('detailScore','detail')]:
        assert abs(f[out]-np.mean([h[key] for h in headers]))<1e-6
    print(name,'frame headers · verified',len(headers),'depth / still payloads skipped ·',
          sum(b-a for a,b in expected[5:]),'extra bytes',flush=True)


def reopen(page,packet):
    send=page.locator('#send')
    with zipfile.ZipFile(packet) as z:
        ply=z.read('Punktwolke.ply')
        original=json.loads(z.read('Protokoll.json'))
    log=dict(original,location=[49,53],cameraToScan=[1,2],freeText='PRIVATE')
    edited=io.BytesIO()
    with zipfile.ZipFile(edited,'w') as archive:
        archive.writestr('Protokoll.json',json.dumps(log))
        archive.writestr('Ansichten.jpg',b'PRIVATE IMAGE')
        archive.writestr('Punktwolke.ply',ply)
    corrupt=bytearray(edited.getvalue())
    corrupt[corrupt.index(b'end_header')+19]^=1
    page.locator('#file').set_input_files({'name':'test.zip','mimeType':'application/zip','buffer':bytes(corrupt)})
    expect(page.locator('#startInfo')).to_have_attribute('data-error','true')
    expect(send).to_be_disabled()
    for name,mime,contents in [('check.zip','application/zip',edited.getvalue()),
                                ('points.ply','application/octet-stream',ply)]:
        page.locator('#file').set_input_files({'name':name,'mimeType':mime,'buffer':contents})
        expect(page.locator('#subject')).to_have_text('Diagnose')
        expect(send).to_be_enabled()
        page.locator('#bundle').tap()
        expect(send).to_contain_text('ZIP')
        expect(send).to_be_enabled()
        with page.expect_download(timeout=20000) as downloaded:
            send.tap()
        with zipfile.ZipFile(downloaded.value.path()) as z:
            assert z.testzip() is None and z.read('Punktwolke.ply')==ply
            data=z.read('Protokoll.json')
            assert b'PRIVATE' not in data and b'location' not in data and b'cameraToScan' not in data
            assert b'PRIVATE IMAGE' not in z.read('Ansichten.jpg')
            output=json.loads(data)
            assert output['visiblePoints']==original['visiblePoints']
            if name.endswith('.zip'):
                assert output['selected']['faces']==original['selected']['faces']
                assert output['capture']==original['capture']
        page.locator('#file').set_input_files({'name':'reset','mimeType':'application/octet-stream','buffer':b'INVALID'})
        expect(page.locator('#startInfo')).to_have_attribute('data-error','true')
        expect(send).to_be_disabled()
    print('ZIP + PLY reopened · Z up and colors byte-identical · invalid CRC, camera poses and unrelated image rejected',flush=True)


def exercise(pw,base,folder,resolution,webkit=False,large=False):
    browser=(pw.webkit.launch(executable_path=os.environ.get('WEBKIT')) if webkit else
             pw.chromium.launch(executable_path=os.environ.get('CHROMIUM') or '/usr/bin/chromium',
                   args=['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader']))
    width,height=resolution
    page=browser.new_page(viewport={'width':width,'height':height},is_mobile=True,has_touch=True,
                          accept_downloads=True,device_scale_factor=1,ignore_https_errors=True)
    net=[]
    errors=[]
    page.on('pageerror',lambda e: errors.append(str(e)))
    page.on('request',lambda r:net.append(r.url) if r.url.startswith('http') else None)
    page.add_init_script("""
      window.fileReads=[];
      const slice=Blob.prototype.slice;
      Blob.prototype.slice=function(a,b,type) {
        if(this instanceof File)fileReads.push([a,b]);
        return slice.call(this,a,b,type);
      }
    """)
    name=('webkit' if webkit else 'chrome')+'-'+str(width)
    page.goto(base+'?drive=1',wait_until='networkidle',timeout=45000)
    expect(page.locator('#driveIntro')).to_be_visible()
    def fits():
        assert page.evaluate('document.documentElement.scrollWidth <= innerWidth'),resolution
        assert page.evaluate('document.documentElement.scrollHeight <= innerHeight+2'),resolution
    fits()
    page.screenshot(path=folder/(name+'-start.png'))
    doc=folder/'PRIVATE-PROJECT.raumscan'
    points,rgb,end=fixture(doc,large)
    before=len(net)
    with page.expect_file_chooser() as picker:
        page.locator('#startLoad').tap()
    picker.value.set_files(doc,timeout=60000)
    send=page.locator('#send')
    expect(send).to_be_enabled(timeout=40000)
    expect(send).to_contain_text('ZIP')
    fits()
    ready=page.screenshot(path=folder/(name+'-ready.png'))
    # The stage must already show the actual geometry when the primary
    # action becomes active, including on the initial WebKit composite.
    box=page.locator('#scene').bounding_box()
    x,y,w,h=[int(box[k]) for k in ('x','y','width','height')]
    pixels=np.array(Image.open(io.BytesIO(ready)))[y+h//4:y+3*h//4,x+w//4:x+3*w//4]
    assert (pixels[:,:,0]>110).mean()>0.03,(name,pixels.max())
    reads=page.evaluate('fileReads')
    assert len(reads)==5 and max(b for a,b in reads)==end,reads
    with page.expect_download(timeout=20000) as downloaded:
        send.tap()
    assert downloaded.value.suggested_filename.endswith('.zip')
    path=folder/(name+'.zip')
    downloaded.value.save_as(path)
    with zipfile.ZipFile(path) as archive:
        assert archive.testzip() is None
        assert set(archive.namelist())=={'Punktwolke.ply','Protokoll.json','Ansichten.jpg'}
        jpeg=Image.open(io.BytesIO(archive.read('Ansichten.jpg')))
        assert jpeg.format=='JPEG' and jpeg.size==(1540,768) and 34853 not in jpeg.getexif()
        for view in (np.array(jpeg)[:,:768],np.array(jpeg)[:,-768:]):
            assert (view[:,:,0]>80).sum()>10000
        log=archive.read('Protokoll.json')
        check(log,points)
        header,body=archive.read('Punktwolke.ply').split(b'end_header\n',1)
        assert len(body)==len(points)*15 and ('element vertex '+str(len(points))).encode() in header
        assert np.array_equal(np.ndarray(points.shape,'<f4',body,0,(15,4)),points)
        assert np.array_equal(np.ndarray(rgb.shape,'u1',body,12,(15,1)),rgb)
    page.locator('#onlyLog').tap()
    expect(send).to_contain_text('JSON')
    with page.expect_download(timeout=20000) as downloaded:
        send.tap()
    assert downloaded.value.suggested_filename.endswith('.json')
    assert Path(downloaded.value.path()).read_bytes()==log
    page.locator('#metrics').tap()
    expect(page.locator('#analysis')).to_contain_text('unvollständig')
    expect(page.locator('#analysis')).to_have_attribute('data-error','true')
    page.locator('#metricsDone').tap()
    if width in (390,430):
        reopen(page,path)
    if width in (390,430,844):
        metrics(page,folder,name)
    # Emulate only the two outcomes of the OS share extension, not an actual upload.
    page.evaluate("""() => {
      Object.defineProperty(navigator,'canShare',{value:({files})=>files.length===1});
      Object.defineProperty(navigator,'share',{value:async ({files})=>{
        if(!navigator.userActivation?.isActive && navigator.userActivation)throw new Error('not tapped');
        window.sent=files[0].name;
        if(!window.finish)throw new DOMException('Cancel','AbortError');
      }});
    }""")
    page.locator('#bundle').tap()
    expect(send).to_contain_text('Teilen')
    send.tap()
    expect(page.locator('#progress')).to_contain_text('abgebrochen')
    assert page.evaluate('sent.endsWith(".zip")')
    page.evaluate('window.finish=true')
    send.tap()
    expect(page.locator('#progress')).to_contain_text('Prüfe den Upload')
    page.locator('#file').set_input_files({'name':'test.raumscan','mimeType':'application/octet-stream',
        'buffer':b'RAUMSCAN-2\n'+bytes(8)})
    expect(page.locator('#startInfo')).to_have_attribute('data-error','true')
    expect(send).to_be_disabled()
    assert not page.locator('#save').get_attribute('href')
    assert len(net)==before,net[before:]
    assert not errors,errors
    page.locator('#startDemo').tap()
    expect(page.locator('#count')).to_contain_text('23.079',timeout=30000)
    expect(send).to_be_enabled()
    print(name,'read',end,'of',doc.stat().st_size,'bytes · cropped XYZRGB, 2 views, log only, no network, ZIP and cancellation OK',flush=True)
    browser.close()


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--url')
    parser.add_argument('--webkit',action='store_true')
    parser.add_argument('--large',action='store_true')
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    if args.url:
        base=args.url
    else:
        handler=functools.partial(Quiet,directory='docs')
        server=ThreadingHTTPServer(('127.0.0.1',0),handler)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        base=f'http://127.0.0.1:{server.server_port}/ansicht/'
    try:
        with tempfile.TemporaryDirectory() as output,sync_playwright() as pw:
            folder=args.out or Path(output)
            folder.mkdir(parents=True,exist_ok=True)
            sizes=[(430,932)] if args.url else [(390,844),(320,568),(844,390),(1024,760)]
            for index,size in enumerate(sizes):
                exercise(pw,base,folder,size,args.webkit,args.large and index==0)
    finally:
        if not args.url:server.shutdown()
