"""Validate the public install chain and downloaded bytes from outside the build runner."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import tempfile
import urllib.parse
import urllib.request
from verify_ipa import check

BASE='https://p1337.github.io/3D-Scanner/'

def get(url):
    with urllib.request.urlopen(url,timeout=45) as response:
        if response.status != 200 or urllib.parse.urlsplit(response.geturl()).scheme != "https":
            raise ValueError('Public file not available via HTTPS')
        print(url.split('?')[0], response.status, response.headers['Content-Type'])
        return response.read()

def verify(expected):
    page=get(BASE).decode()
    assert 'itms-services://?action=download-manifest' in page
    assert 'id="install"' in page and 'Installieren / Aktualisieren' in page
    r=json.loads(get(BASE+'release.json'))
    assert str(r.get('build')) == str(expected), 'Store version is not live yet'
    assert re.fullmatch(r'\d+\.\d+\.\d+',r['version'])
    manifest=plistlib.loads(get(BASE+'manifest-'+str(expected)+'.plist'))
    item,=manifest['items']
    assert item['metadata']=={'bundle-identifier':'de.p1337.raumscan','bundle-version':str(expected),'kind':'software','title':'RaumScan'}
    apps=[a for a in item['assets'] if a['kind']=='software-package']
    assert len(apps)==1
    url=apps[0]['url']
    assert url.startswith(BASE) or url.startswith('https://github.com/p1337/3D-Scanner/releases/download/')
    assert url.endswith('RaumScan-'+str(expected)+'.ipa')
    blob=get(url)
    assert len(blob)==r['bytes'] and hashlib.sha256(blob).hexdigest()==r['sha256']
    with tempfile.TemporaryDirectory() as d:
        path=Path(d)/'RaumScan.ipa'
        path.write_bytes(blob)
        info=check(path,expected_build=expected)
        assert info['CFBundleShortVersionString']==r['version']
    print('Store, manifest and downloaded IPA agree.')

if __name__ == '__main__':
    p=argparse.ArgumentParser()
    p.add_argument('build',type=int)
    verify(p.parse_args().build)
