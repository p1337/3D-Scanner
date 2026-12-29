"""A distant return must not change the user's 3MF or STL, even via Safari."""
import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import io
import json
from pathlib import Path
import struct
import tempfile
from threading import Thread
import zlib

from playwright.sync_api import sync_playwright,expect
from web_view import Quiet
import os

def noisy():
    source=io.BytesIO(Path('docs/druck/Orbit.raumscan').read_bytes())
    signature=source.readline()
    assert signature==b'RAUMSCAN-2\n'
    def read():
        size,checksum=struct.unpack('<2I',source.read(8))
        data=source.read(size)
        assert zlib.crc32(data)==checksum
        return data
    def block(data):
        return struct.pack('<2I',len(data),zlib.crc32(data))+data
    meta=json.loads(read())
    pts=read()
    assert len(pts)==15*meta['count']
    # Unmistakable pink noise outside the object, included by the crop.
    meta['count']+=1
    for name in ('crop','extent'):
        meta[name]['high']=[1,4,2]
    pts=pts[:15*900]+struct.pack('<fffBBB',1,4,2,255,0,180)+pts[15*900:]
    return signature+block(json.dumps(meta).encode())+block(pts)+source.read()

def verify(root,tmp):
    with sync_playwright() as pw:
        browser=pw.webkit.launch(executable_path=os.environ.get('WEBKIT'))
        page=browser.new_page(viewport={'width':393,'height':852},is_mobile=True,
                              has_touch=True,locale='de-DE',ignore_https_errors=True)
        page.set_default_timeout(120000)
        errors=[]
        page.on('pageerror',lambda e: errors.append(str(e)))
        page.goto(root+'?v=4',wait_until='domcontentloaded')
        page.locator('#file').set_input_files({'name':'Test.raumscan','mimeType':'application/octet-stream',
                                               'buffer':noisy()})
        expect(page.locator('#run')).to_be_enabled(timeout=40000)
        expect(page.locator('#run')).to_be_visible(timeout=40000)
        expect(page.locator('#details')).to_contain_text('23.735')
        page.locator('#options').tap()
        page.locator('#detail label').last.tap()
        page.locator('#base').tap()
        page.locator('#height').fill('110')
        page.locator('#confirm').tap()
        page.wait_for_selector('#error:visible,#stl[href]')
        assert page.locator('#error').is_hidden(),page.locator('#error').inner_text()
        expect(page.locator('#details')).to_contain_text('101,6 × 5 mm')
        for link,ext in [('mf','.3mf'),('stl','.stl')]:
            with page.expect_download() as save:
                page.locator('#'+link).tap()
            file=tmp/('verified'+ext)
            save.value.save_as(file)
            if ext=='.3mf':
                assert file.read_bytes()==Path('docs/demo/Orbit-Rund.3mf').read_bytes()
            else:
                import zipfile
                with zipfile.ZipFile('docs/demo/Orbit-Rund-STL.zip') as archive:
                    assert file.read_bytes()==archive.read('Orbit-Rund.stl')
        assert not errors,errors
        print('Safari engine, outlier at 4 m. Max detail, Ø 101.6 mm, both exports byte-identical to clean files.')
        browser.close()

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--url')
    opt=parser.parse_args()
    if not opt.url:
        server=ThreadingHTTPServer(('127.0.0.1',0),partial(Quiet,directory='docs'))
        Thread(target=server.serve_forever,daemon=True).start()
    try:
        with tempfile.TemporaryDirectory() as output:
            verify(opt.url or f'http://127.0.0.1:{server.server_port}/druck/',Path(output))
    finally:
        if not opt.url:server.shutdown()
