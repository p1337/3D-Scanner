"""Exercise the phone-only setup in a real browser with disposable, local inputs."""
from base64 import b64decode, b64encode
from pathlib import Path
from http.server import ThreadingHTTPServer, SimpleHTTPRequestHandler
from functools import partial
import os, subprocess, tempfile, threading, secrets, plistlib, datetime, uuid, sys
from playwright.sync_api import sync_playwright

root = Path(__file__).resolve().parents[1]
def run(*cmd, data=None, env=None, ok=True):
    proc = subprocess.run(cmd, input=data, capture_output=True, env=env)
    if ok and proc.returncode:
        raise RuntimeError(proc.stderr.decode())
    return proc.stdout
def setup(tmp, browser):
    server=ThreadingHTTPServer(('127.0.0.1',0),partial(SimpleHTTPRequestHandler,directory=str(root/'docs')))
    thread=threading.Thread(target=server.serve_forever,daemon=True)
    thread.start()
    try:
        base='http://127.0.0.1:'+str(server.server_port)
        context=browser.new_context(viewport={'width':393,'height':852},has_touch=True,is_mobile=True)
        context.grant_permissions(['clipboard-read','clipboard-write'],origin=base)
        p=context.new_page()
        outward=[]
        p.on("request", lambda r: outward.append(r.url) if not r.url.startswith((base,"blob:")) else None)
        p.on("pageerror", lambda e: print("UI error:",e))
        p.goto(base+'/apple.html')
        p.set_default_timeout(10000)
        assert p.evaluate('document.documentElement.scrollWidth <= window.innerWidth')
        password=secrets.token_urlsafe(27)
        env={**os.environ,'DEMO_PASS':password}
        p.fill('#mail','demo@example.org')
        p.fill('#password',password)
        p.fill('#again',password+'different')
        p.click('#create')
        assert p.is_hidden('#created')
        p.fill('#again',password)
        p.click('#create')
        p.wait_for_selector('#created')
        for id in ['key','csr']:
            with p.expect_download() as grab:
                p.click('#'+id)
            grab.value.save_as(tmp/id)
        p.click('#copy')
        p.wait_for_selector('#copy.filled')
        value=p.evaluate('navigator.clipboard.readText()')
        assert b64decode(value,validate=True)==(tmp/'key').read_bytes()
        pem=run('openssl','pkcs8','-inform','DER','-passin','env:DEMO_PASS','-in',tmp/'key',env=env)
        run('openssl','req','-in',tmp/'csr','-noout','-verify')
        pub=run('openssl','req','-in',tmp/'csr','-pubkey','-noout')
        assert pub==run('openssl','pkey','-pubout',data=pem)
        (tmp/'temporary.pem').write_bytes(pem)
        cert=run('openssl','x509','-req','-in',tmp/'csr','-signkey',tmp/'temporary.pem','-days','1','-outform','DER')
        def choose(raw):
            payload=plistlib.dumps({'application-identifier':'89B3TGN3YC.de.p1337.raumscan','DeveloperCertificates':[raw],'ProvisionedDevices':['Test']})
            p.set_input_files('#profile',{'name':'Test.mobileprovision','mimeType':'application/octet-stream','buffer':payload})
            return payload
        choose(b'incorrect')
        p.wait_for_function('document.querySelector("#check").textContent.includes("nicht")')
        assert not p.is_visible('#copyProfile')
        payload=choose(cert)
        p.wait_for_selector('#copyProfile')
        p.click('#copyProfile')
        p.wait_for_selector('#copyProfile.filled')
        assert b64decode(p.evaluate('navigator.clipboard.readText()'))==payload
        p.reload()
        p.click('#recover summary')
        p.set_input_files('#import',{'name':'RaumScan.test.p8.enc','mimeType':'application/octet-stream','buffer':(tmp/'key').read_bytes()})
        p.click('#recopy')
        p.wait_for_selector('#recopy.filled')
        assert p.evaluate('navigator.clipboard.readText()')==value
        # Use a test CMS payload to exercise exactly the same import path as CI.
        profile = plistlib.dumps({
            'UUID': str(uuid.uuid4()),
            'DeveloperCertificates':[cert], 'ProvisionedDevices':['Test'],
            'Entitlements':{'get-task-allow':False,'application-identifier':'89B3TGN3YC.de.p1337.raumscan'},
            'ExpirationDate': datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)+datetime.timedelta(days=1)})
        (tmp/'temporary.crt').write_bytes(run('openssl','x509','-inform','DER','-outform','PEM',data=cert))
        raw=run('openssl','cms','-sign','-binary','-nodetach','-outform','DER','-signer',tmp/'temporary.crt','-inkey',tmp/'temporary.pem',data=profile)
        work=tmp/'runner'
        work.mkdir()
        signin={**os.environ,'RAUMSCAN_KEY_BASE64':value,'RAUMSCAN_KEY_PASSWORD':password,
                 'PROFILE_BASE64':b64encode(raw).decode('ascii')}
        run(sys.executable,root/'Scripts/signing.py',work,env=signin)
        restored=run('openssl','pkcs12','-in',work/'cert.p12','-passin','file:'+str(work/'import-password'),'-nocerts','-nodes')
        assert run('openssl','pkey','-pubout',data=restored)==pub
        bad=subprocess.run([sys.executable,root/'Scripts/signing.py',work],
            env={**signin,'RAUMSCAN_KEY_PASSWORD':'incorrect'},capture_output=True)
        assert bad.returncode!=0 and password.encode() not in bad.stderr
        print("OK · runner PKCS#12 import and incorrect password rejection")
        assert not outward
        print('OK · local CSR + encrypted PKCS#8, copy, wrong profile rejection, profile match, reload, no external requests')
        context.close()
    finally:
        server.shutdown()
        thread.join()
        server.server_close()

if __name__=="__main__":
    with sync_playwright() as a, tempfile.TemporaryDirectory() as path:
        browser=a.chromium.launch(executable_path=os.environ.get('CHROMIUM','/usr/bin/chromium'),args=['--no-sandbox'])
        setup(Path(path),browser)
        browser.close()
