"""Offline responsive and privacy tests for the GitHub Pages point cloud viewer."""
import argparse
import functools
from http.server import SimpleHTTPRequestHandler,ThreadingHTTPServer
import io
import os
from pathlib import Path
import threading
import numpy as np
from PIL import Image
from playwright.sync_api import sync_playwright,expect


class Quiet(SimpleHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass


def test(pw, url, width, height, output, lite=False, webkit=False):
    if webkit:
        browser=pw.webkit.launch(headless=True,executable_path=os.environ.get('WEBKIT'))
    else:
        browser=pw.chromium.launch(headless=True,executable_path=os.environ.get('CHROMIUM') or '/usr/bin/chromium',
            args=['--no-sandbox','--disable-webgl'] if lite else
            ['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader'])
    page=browser.new_page(viewport={'width':width,'height':height},is_mobile=True,has_touch=True,
                          device_scale_factor=1,ignore_https_errors=True)
    errors=[]
    network=[]
    page.on('pageerror',lambda error: errors.append(str(error)))
    page.on('request',lambda r:network.append((r.method,r.url)))
    page.goto(url,wait_until='networkidle',timeout=45000)
    expect(page.locator('#count')).to_contain_text('23.079',timeout=20000)
    assert not errors,errors
    assert page.evaluate('document.documentElement.scrollWidth <= innerWidth'), width
    canvas=page.locator('#scene')
    assert canvas.evaluate("el=>!!el.getContext('webgl2')")== (not lite)
    def snap(key):
        # Wait for the compositor to present, with no interaction that could
        # itself trigger a redraw and hide a stale first-frame bug.
        page.evaluate("""()=>new Promise(resolve=>{
            let i=0;
            function tick(){if(++i===8)resolve();else requestAnimationFrame(tick)}
            tick();
        })""")
        data=page.screenshot(full_page=True)
        if output:(output/(key+'-'+str(width)+'.png')).write_bytes(data)
        return np.array(Image.open(io.BytesIO(data)).convert('RGB')).astype('i2')
    image=snap('figur')
    box=canvas.bounding_box()
    x,y=box['width']/2,box['height']/2
    frame=image[int(box['y']+65):int(box['y']+box['height']-55),int(.24*width):int(.76*width)]
    count=((frame[:,:,0]>115)&(frame[:,:,0]>1.45*frame[:,:,1])).sum()
    assert count>350,(width,count)
    page.locator('#measure').click()
    canvas.click(position={'x':x,'y':y})
    assert 'Zweiten' in page.locator('#message').inner_text(),page.locator('#message').inner_text()
    canvas.click(position={'x':x,'y':y+28})
    assert 'Abstand' in page.locator('#message').inner_text()
    expect(page.locator('#ruler')).to_have_attribute('data-count','2')
    expect(page.locator('#ruler')).to_be_visible()
    page.locator('#measure').click()
    page.evaluate('()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)))')
    expect(page.locator('#ruler')).not_to_be_visible()
    page.locator('#plan').click()
    assert page.locator('#plan').get_attribute('aria-pressed') == 'true'
    page.locator('#reset').click()
    page.locator('#info').click()
    page.locator('#close').click()
    for key,n in [('dunkel','156.245'), ('raum','159.760'), ('stand','172.848'),('boden','46.565'),('kugeln','20.964')]:
        page.locator('[data-scan="'+key+'"]').click()
        expect(page.locator('#count')).to_contain_text(n,timeout=20000)
        page.evaluate('()=>new Promise(resolve=>requestAnimationFrame(()=>requestAnimationFrame(resolve)))')
        if key=='dunkel':
            depth=snap(key)
            crop=depth[int(box['y']+.15*box['height']):int(box['y']+.84*box['height']),
                       int(box['x']+.08*box['width']):int(box['x']+.82*box['width'])]
            gray=((np.ptp(crop,axis=2)<3)&(crop[:,:,0]>62)).sum()
            assert gray>600,(width,gray,'Expected visible grayscale depth with no RGB carryover')
        elif output:snap(key)
        if lite:break
    page.locator('[data-mode="1"]').click()
    page.locator('#clip').fill('40')
    assert 'm' in page.locator('#height').inner_text()
    page.locator('#size').fill('2')
    before=len(network)
    page.locator('#file').set_input_files('docs/demo/Werkstatt.raumscan')
    expect(page.locator('#count')).to_contain_text('49.152')
    page.locator('#file').set_input_files({'name':'test.raumscan','mimeType':'application/octet-stream',
        'buffer':b'RAUMSCAN-2\n'+bytes(8)})
    expect(page.locator('#message')).to_have_attribute('data-error','true')
    assert not errors,errors
    assert all(v[0]=='GET' for v in network)
    assert len(network)==before,network[before:]
    print(width,height,'fallback' if lite else 'WebGL2','orange',count,
          'measurement, clipping, reset, demo, local file, corrupt file and no upload OK',flush=True)
    browser.close()


if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--url')
    parser.add_argument('--webkit',action='store_true')
    parser.add_argument('--out',type=Path)
    args=parser.parse_args()
    if args.out:args.out.mkdir(parents=True,exist_ok=True)
    if args.url:
        base=args.url
    else:
        handler=functools.partial(Quiet,directory='docs')
        server=ThreadingHTTPServer(('127.0.0.1',0),handler)
        threading.Thread(target=server.serve_forever,daemon=True).start()
        base=f'http://127.0.0.1:{server.server_port}/ansicht/'
    try:
        with sync_playwright() as pw:
            if args.webkit: test(pw,base,430,932,args.out,webkit=True)
            elif args.url: test(pw,base,430,932,args.out)
            else:
                for w,h in [(430,932),(320,640),(1280,920),(812,375)]:
                    test(pw,base,w,h,args.out)
                test(pw,base,390,844,args.out,lite=True)
    finally:
        if not args.url:server.shutdown()
