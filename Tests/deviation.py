"""Independent, full precision inspection check with libE57Format and NumPy."""
import csv
from pathlib import Path
import numpy as np
import pye57
import sys

def validate(root, name, scale=0.05):
    with open(root/(name+'.csv'),encoding='utf-8') as f:
        cells = list(csv.DictReader(f,delimiter=';'))
    a = {key:np.array([float(c[key]) for c in cells]) for key in cells[0]}
    d = a['deviation_mm']*0.001
    assert a['samples'].sum()==46565
    assert np.allclose(a['grid_m'],0.05)
    assert np.all(a['samples']>=1)
    assert len(set(zip(a['column'],a['row'])))==len(d)
    f = pye57.E57(str(root/(name+'.e57')))
    assert f.scan_count==1
    cloud = f.read_scan_raw(0)
    p = np.column_stack([cloud['cartesian'+axis] for axis in 'XYZ'])
    rgb = np.column_stack([cloud['color'+c] for c in ['Red','Green','Blue']])
    n = np.column_stack([a['normal_'+axis] for axis in 'XYZ'])
    assert len(p)==len(cells) and np.allclose(n,n[0])
    assert np.allclose(p,np.column_stack([a[axis+'_m'] for axis in 'XYZ']),rtol=0,atol=0.0000006)
    assert np.isclose(np.linalg.norm(n[0]),1,atol=1.e-7)
    assert np.ptp(p@n[0]-d)<2.e-6
    middle=np.array([66,222,171])
    edges=np.where(d[:,None]<0,[58,111,250],[255,86,62])
    expected=middle+(edges-middle)*np.minimum(1,np.abs(d[:,None])/scale)
    assert np.max(np.abs(expected-rgb))<0.51
    x,y,z=p.T
    gap=(x>=-1.7001)&(x<=-1.1999)&(y>=-0.9001)&(y<=-0.3999)
    assert not gap.any()
    high=(x-.8)**2+(y-.38)**2<.325**2
    assert high.sum()>110
    if name=='Ausgleich':
        assert np.isclose(-n[0,0]/n[0,2],0.02,atol=0.00004)
        assert np.isclose(np.median(d[high]),0.042,atol=0.001)
        assert np.percentile(abs(d[~high]),95)<.002
    else:
        assert np.array_equal(n[0],np.array([0,0,1]))
        assert np.isclose(np.polyfit(x[~high],d[~high],1)[0],0.02,atol=.00005)
    print(name,len(cells),'tile centers in E57 and CSV. Max / min in mm',d.max()*1000,d.min()*1000,'normal',n[0])
    return len(cells)

if __name__=='__main__':
    root=Path(sys.argv[1])
    validate(root,'Gefaelle')
    validate(root,'Ausgleich')
