"""Exercise the stand editor in touch layouts, including cancel, apply and actual downloads."""
import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import os
from pathlib import Path
import tempfile
from threading import Thread
from urllib.parse import urlparse
from playwright.sync_api import sync_playwright,expect
from web_view import Quiet

def run(pw,origin,folder,webkit,software):
    browser=(pw.webkit.launch(executable_path=os.environ.get('WEBKIT')) if webkit else
             pw.chromium.launch(executable_path=os.environ.get('CHROMIUM') or '/usr/bin/chromium',
                   args=['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader']))
    name=('webkit' if webkit else 'chrome')+('-cpu' if software else '')
    page=browser.new_page(viewport={'width':390,'height':844},is_mobile=True,has_touch=True,
                          accept_downloads=True,device_scale_factor=1,locale='de-DE',ignore_https_errors=True)
    page.set_default_timeout(65000)
    if software:
        page.add_init_script("""const previous=HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext=function(name,...args) {
          if(name==='webgl2')return null; return previous.call(this,name,...args);
        }""")
    requests,errors=[],[]
    page.on('pageerror',lambda e: errors.append(str(e)))
    page.on('request',lambda r:requests.append((r.method,r.url)) if r.url.startswith('http') else None)
    def el(name): return page.locator('#'+name)
    def capture(tag):
        page.evaluate('() => new Promise(ok=>requestAnimationFrame(()=>requestAnimationFrame(()=>ok(1))))')
        page.screenshot(path=str(folder/(name+'-'+tag+'.png')))
    try:
        page.goto(origin+'?scan=orbit&sockel=1&v=6',wait_until='domcontentloaded')
        page.wait_for_selector('#standPanel')
        expect(el('standSize')).to_have_text('Ø 101,61 mm · 115 mm gesamt')
        expect(el('factor')).to_have_value('1.5')
        expect(el('thickness')).to_have_value('5')
        capture('default')
        start=el('standScene').screenshot()
        no_network=len(requests)
        el('factor').fill('0.9')
        expect(el('factorLabel')).to_have_text('0,9 ×')
        capture('narrow')
        small=el('standScene').screenshot()
        assert start!=small
        el('thickness').fill('8.5')
        expect(el('standSize')).to_have_text('Ø 60,97 mm · 118,5 mm gesamt')
        capture('thick')
        assert small!=el('standScene').screenshot()
        el('factor').fill('2.5')
        el('thickness').fill('30')
        expect(el('standSize')).to_have_text('Ø 169,35 mm · 140 mm gesamt')
        capture('max')
        for w,h in [(320,568),(844,390),(1280,800)]:
            page.set_viewport_size(dict(width=w,height=h))
            capture('width'+str(w))
            assert page.evaluate("""() => ['standTune','standPanel','standScene','applyStand','removeStand'].every(id=>{
              const el=document.getElementById(id),r=el.getBoundingClientRect();
              return el.scrollWidth<=el.clientWidth+1 && r.left>=-1 && r.right<=innerWidth+1 &&
                     r.top>=-1 && r.bottom<=innerHeight+1 && r.height>=40;
            })"""),w
        page.set_viewport_size(dict(width=390,height=844))
        el('standReset').tap()
        expect(el('standSize')).to_have_text('Ø 101,61 mm · 115 mm gesamt')
        el('factor').fill('1.75')
        before=el('mf').get_attribute('href')
        el('standTune .dismiss').tap()
        expect(el('standTune')).to_be_hidden()
        assert el('mf').get_attribute('href')==before
        el('quickBase').tap()
        expect(el('factor')).to_have_value('1.5')
        el('factor').fill('0.9')
        el('thickness').fill('8.5')
        assert no_network==len(requests)
        el('applyStand').tap()
        page.wait_for_selector('#stl[href]')
        expect(el('details')).to_contain_text('118,5 mm · Ø 61 × 8,5 mm')
        capture('ready')
        for link,ext in [('mf','3mf'),('stl','stl')]:
            with page.expect_download() as save:el(link).tap()
            item=save.value
            assert '118.5mm.' in item.suggested_filename
            item.save_as(folder/(name+'-compact.'+ext))
        el('details').tap()
        expect(el('values')).to_contain_text('Ø 61 × 8,5 mm')
        el('cut').tap()
        expect(el('cutReport')).to_contain_text('2 Konturen',timeout=20000)
        expect(el('cutNumber')).to_have_text('8,6 mm')
        capture('contact')
        el('cutLow').tap()
        expect(el('cutReport')).to_contain_text('1 Kontur · 29,',timeout=20000)
        expect(el('cutNumber')).to_have_text('4,25 mm')
        el('cutMiddle').tap()
        expect(el('cutNumber')).to_have_text('63,5 mm')
        el('layers .dismiss').tap()
        el('metrics .dismiss').tap()
        el('options').tap()
        expect(el('standHint')).to_have_text('0,9 × Kontur · 8,5 mm dick')
        el('baseTune').tap()
        expect(el('factor')).to_have_value('0.9')
        el('removeStand').tap()
        expect(el('confirm')).to_have_text('Berechnen · 110 mm')
        el('base').tap()
        expect(el('confirm')).to_have_text('Berechnen · 118,5 mm')
        el('height').fill('80')
        el('detail label').first.tap()
        el('baseTune').tap()
        page.wait_for_selector('#standPanel')
        assert float(el('factor').get_attribute('min'))>=.5
        el('thickness').fill('12')
        el('factor').fill('1.6')
        el('applyStand').tap()
        expect(el('confirm')).to_have_text('Berechnen · 92 mm')
        capture('gear')
        el('config .dismiss').tap()
        expect(el('details')).to_contain_text('118,5 mm · Ø 61 × 8,5 mm')
        assert not errors,errors
        assert all(m=='GET' and urlparse(url).netloc==urlparse(origin).netloc for m,url in requests)
        print(name,'live diameter, thickness, viewports, controls, cancel, redraw, exports and cuts OK',flush=True)
    except Exception:
        print(errors,flush=True)
        page.screenshot(path=str(folder/(name+'-failure.png')))
        raise
    finally:
        browser.close()

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--url')
    parser.add_argument('--webkit',action='store_true')
    parser.add_argument('--software',action='store_true')
    parser.add_argument('--out',type=Path)
    opt=parser.parse_args()
    if not opt.url:
        server=ThreadingHTTPServer(('127.0.0.1',0),partial(Quiet,directory='docs'))
        Thread(target=server.serve_forever,daemon=True).start()
    try:
        with tempfile.TemporaryDirectory() as output,sync_playwright() as pw:
            target=opt.out or Path(output)
            target.mkdir(parents=True,exist_ok=True)
            run(pw,opt.url or f'http://127.0.0.1:{server.server_port}/druck/',target,opt.webkit,opt.software)
    finally:
        if not opt.url:server.shutdown()
