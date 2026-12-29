"""Verify the actual demo archive against the independent E57 and CSV readers."""
from pathlib import Path
import numpy as np
import pye57
import csv, json, struct, sys, zlib
folder = Path(sys.argv[1])
with (folder/'Atelier.raumscan').open('rb') as f:
    assert f.readline()==b'RAUMSCAN-2\n'
    def read():
        length,crc = struct.unpack('<II',f.read(8))
        data = f.read(length)
        assert len(data)==length and zlib.crc32(data)==crc
        return data
    info=json.loads(read())
    assert info.get("location") is None and len(info['measurements'])==2 and len(info['sections'])==1
    cloud=np.frombuffer(read(),dtype=[('xyz','<f4',(3,)),('rgb','u1',(3,))])
    assert len(cloud)==info['count']==159760 and not f.read(1)
with pye57.E57(str(folder/'Atelier.e57')) as f:
    scan=f.read_scan_raw(0)
    xyz = np.stack([scan['cartesian'+axis] for axis in 'XYZ'],axis=1)
    rgb = np.stack([scan['color'+c] for c in ('Red','Green','Blue')],axis=1)
    np.testing.assert_array_equal(xyz,cloud['xyz'][:,[0,2,1]]*[1,-1,1])
    np.testing.assert_array_equal(rgb,cloud['rgb'])
    np.testing.assert_allclose(np.ptp(xyz,axis=0),[5.2,3.6,2.7],atol=1.e-5)
    assert np.isclose(xyz[:,2].min(),-1.45)
with (folder/'Atelier-Masse.csv').open(newline='',encoding='utf-8') as f:
    rows=list(csv.DictReader(f))
    assert len(rows)==6 and float(rows[0]['Flaeche_m2'])==18.72 and float(rows[0]['Summe_m'])==17.6
    assert float(rows[4]['Strecke_m'])==0.9
    for row in rows:
        wanted=np.array([float(row[k]) for k in ('X_m','Y_m','Z_m')])
        assert np.min(np.linalg.norm(xyz-wanted,axis=1))<.00001
print('Atelier E57, archive, RGB, XYZ, origin, perimeter, area and 90 cm door OK')
