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
    page.screenshot(path=folder/(name+'-ready.png'))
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
    expect(page.locator('#count')).to_contain_text('159.760',timeout=30000)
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
