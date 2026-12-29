"""iPhone-sized local print UI. Verify actual downloads with two independent readers."""
import argparse
from functools import partial
from http.server import ThreadingHTTPServer
import os
from pathlib import Path
import tempfile
from threading import Thread
from urllib.parse import urlparse
import zipfile

from playwright.sync_api import sync_playwright,expect
from web_view import Quiet

def inspect(stem,base,height,materials):
    import lib3mf
    import trimesh
    from round_stand import shape
    import numpy as np
    stl=Path(str(stem)+'.stl')
    mf=Path(str(stem)+'.3mf')
    with zipfile.ZipFile(mf) as z:
        assert z.testzip() is None
        assert '3D/3dmodel.model' in z.namelist()
    model=lib3mf.get_wrapper().CreateModel()
    reader=model.QueryReader('3mf')
    reader.SetStrictModeActive(True)
    reader.ReadFromFile(str(mf))
    assert reader.GetWarningCount()==0 and model.GetUnit()==lib3mf.ModelUnit.MilliMeter
    items=model.GetMeshObjects()
    assert items.Count()==1 and items.MoveNext() and model.GetBuildItems().Count()==1
    obj=items.GetCurrentMeshObject()
    assert obj.IsValid() and obj.IsManifoldAndOriented()
    assert model.GetBaseMaterialGroups().Count()==(1 if materials else 0)
    mesh=trimesh.load_mesh(stl)
    assert obj.GetTriangleCount()==len(mesh.faces)
    assert stl.stat().st_size==84+50*len(mesh.faces)
    volume=shape(np.asarray(mesh.vertices),np.asarray(mesh.faces),base,height,True)
    print(stem.name,'·',len(mesh.faces),'triangles ·',round(volume/1000,2),'cm³ · one solid · 3MF and STL verified',flush=True)

def exercise(pw,base,folder,webkit,solid,software,quick):
    browser=(pw.webkit.launch(executable_path=os.environ.get('WEBKIT')) if webkit else
             pw.chromium.launch(executable_path=os.environ.get('CHROMIUM') or '/usr/bin/chromium',
                   args=['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader']))
    name=('webkit' if webkit else 'chrome')+('-cpu' if software else '')
    page=browser.new_page(viewport={'width':390,'height':844},is_mobile=True,has_touch=True,
                          accept_downloads=True,device_scale_factor=1,locale='de-DE',ignore_https_errors=True)
    page.set_default_timeout(100000)
    if software:
        page.add_init_script("""const previous=HTMLCanvasElement.prototype.getContext;
        HTMLCanvasElement.prototype.getContext=function(name,...args) {
          if(name==='webgl2')return null; return previous.call(this,name,...args);
        }""")
    requests,errors=[],[]
    page.on('pageerror',lambda e: errors.append(str(e)))
    page.on('request',lambda r:requests.append((r.method,r.url)) if r.url.startswith('http') else None)
    def shot(tag):
        page.wait_for_timeout(240)
        page.screenshot(path=folder/(name+'-'+tag+'.png'))
    def saved(stem):
        page.wait_for_selector('#error:visible,#stl[href]')
        assert page.locator('#error').is_hidden(),page.locator('#error').inner_text()
        assert 'Geschlossen' in page.locator('#details').inner_text()
        assert page.locator('#mf').is_visible()
        for link,ext in [('mf','.3mf'),('stl','.stl')]:
            with page.expect_download() as save:
                page.locator('#'+link).tap()
            assert save.value.suggested_filename.endswith(ext)
            save.value.save_as(folder/(name+'-'+stem+ext))
    page.goto(base+'?scan=orbit',wait_until='domcontentloaded')
    saved('stand')
    assert '115 mm' in page.locator('#details').inner_text() and '× 5 mm' in page.locator('#details').inner_text()
    shot('body')
    page.locator('#details').tap()
    assert '23.734' in page.locator('#values').inner_text()
    assert page.locator('#swatches input').count()==4
    shot('measurements')
    page.locator('#cut').tap()
    expect(page.locator('#cutReport')).to_contain_text('2 Konturen',timeout=15000)
    expect(page.locator('#cutNumber')).to_have_text('5,1 mm')
    shot('boots')
    page.locator('#cutLow').tap()
    expect(page.locator('#cutReport')).to_contain_text('1 Kontur · 81,',timeout=10000)
    shot('disk')
    page.locator('#cutHeight').evaluate("""s=>{
      for(let i=0;i<200;i++){s.value=String(.5*i+.01);s.dispatchEvent(new Event('input'));}
      s.value='5.01';s.dispatchEvent(new Event('input'));
    }""")
    expect(page.locator('#cutReport')).to_contain_text('2 Konturen',timeout=15000)
    expect(page.locator('#cutNumber')).to_have_text('5,01 mm')
    page.locator('#cutHigh').tap()
    expect(page.locator('#cutReport')).to_contain_text('1 Kontur ·',timeout=15000)
    shot('helmet')
    page.locator('#layers .dismiss').tap()
    page.locator('#metrics .dismiss').tap()
    page.locator('#options').tap()
    assert page.locator('#base').is_checked()
    shot('gear')
    page.locator('#base').tap()
    expect(page.locator('#confirm')).to_have_text('Berechnen · 110 mm')
    page.locator('#height').fill('0')
    expect(page.locator('#confirm')).to_be_disabled()
    page.locator('#height').fill('84,5')
    expect(page.locator('#confirm')).to_have_text('Berechnen · 84,5 mm')
    page.locator('#detail label').first.tap()
    page.locator('#count').select_option('0')
    page.locator('#confirm').tap()
    saved('bare')
    assert '84,5 mm' in page.locator('#details').inner_text() and 'Ø' not in page.locator('#details').inner_text()
    shot('bare')
    page.locator('#details').tap()
    page.locator('#cut').tap()
    expect(page.locator('#cutTouch')).to_be_hidden()
    expect(page.locator('#cutReport')).to_contain_text('cm²',timeout=12000)
    expect(page.locator('#cutNumber')).to_have_text('42,25 mm')
    page.locator('#layers .dismiss').tap()
    page.locator('#metrics .dismiss').tap()
    if not quick:
        for w,h in [(320,568),(844,390),(1024,768)]:
            page.set_viewport_size(dict(width=w,height=h))
            page.locator('#options').tap()
            assert page.evaluate("""() => ['config','actions'].every(id=>{
              const el=document.getElementById(id);
              return el.scrollWidth<=el.clientWidth+1 && el.getBoundingClientRect().right<=innerWidth+1;
            })""")
            shot(str(w))
            page.locator('#config .dismiss').tap()
        page.set_viewport_size(dict(width=390,height=844))
        page.locator('#file').set_input_files('App/Assets.xcassets/Practice.dataset/Orbit.raumscan')
        expect(page.locator('#run')).to_be_enabled(timeout=20000)
        expect(page.locator('#run')).to_be_visible(timeout=20000)
        assert '23.734' in page.locator('#details').inner_text()
        shot('points')
        page.locator('#run').tap()
        page.locator('#stop').tap()
        expect(page.locator('#run')).to_be_enabled()
        page.locator('#options').tap()
        page.locator('#base').tap()
        page.locator('#height').fill('110')
        page.locator('#detail label').first.tap()
        page.locator('#confirm').tap()
        saved('uploaded')
        assert '115 mm' in page.locator('#details').inner_text()
        page.locator('#details').tap()
        page.locator('#swatches input').first.evaluate("""node=>{
          node.value='#1357aa';node.dispatchEvent(new Event('input',{bubbles:true}));
        }""")
        page.locator('#paint').tap()
        page.wait_for_selector('#mf[href]')
        with page.expect_download() as save:page.locator('#mf').tap()
        path=folder/(name+'-recolor.3mf')
        save.value.save_as(path)
        with zipfile.ZipFile(path) as z:
            assert b'#1357AA' in z.read('3D/3dmodel.model')[:2048]
        assert page.locator('#stl').is_visible()
        data=bytearray(Path('docs/druck/Orbit.raumscan').read_bytes())
        data[-78]^=1
        page.locator('#file').set_input_files({'name':'test.raumscan','mimeType':'application/octet-stream','buffer':bytes(data)})
        expect(page.locator('#error')).to_be_visible(timeout=22000)
        expect(page.locator('#mf')).to_be_hidden()
        page.locator('#error button').tap()
        expect(page.locator('#empty')).to_be_visible()
    assert not errors,errors
    for method,url in requests:
        assert method=='GET' and urlparse(url).netloc==urlparse(base).netloc,(method,url)
        assert 'Sockel' not in url
    print(name,'·',len(requests),'static GET requests, no upload · two exports · valid controls',flush=True)
    browser.close()
    if solid:
        inspect(folder/(name+'-stand'),True,115,4)
        inspect(folder/(name+'-bare'),False,84.5,0)
        if not quick:inspect(folder/(name+'-uploaded'),True,115,4)

if __name__=='__main__':
    parser=argparse.ArgumentParser()
    parser.add_argument('--url')
    parser.add_argument('--webkit',action='store_true')
    parser.add_argument('--solid',action='store_true')
    parser.add_argument('--software',action='store_true')
    parser.add_argument('--quick',action='store_true')
    parser.add_argument('--out',type=Path)
    opt=parser.parse_args()
    if not opt.url:
        server=ThreadingHTTPServer(('127.0.0.1',0),partial(Quiet,directory='docs'))
        Thread(target=server.serve_forever,daemon=True).start()
    try:
        with tempfile.TemporaryDirectory() as output,sync_playwright() as pw:
            target=opt.out or Path(output)
            target.mkdir(parents=True,exist_ok=True)
            exercise(pw,opt.url or f'http://127.0.0.1:{server.server_port}/druck/',target,
                     opt.webkit,opt.solid,opt.software,opt.quick)
    finally:
        if not opt.url:server.shutdown()
