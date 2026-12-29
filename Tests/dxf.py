"""Use an independent CAD reader to check origins, scale and 2D/3D axes."""
from pathlib import Path
import ezdxf,numpy as np,sys
def verify(folder):
    for axis,level in [('Z',-.3),('Y',.9),('X',.2)]:
        for mode in ('world','2D'):
            doc=ezdxf.readfile(folder/(axis+'-'+mode+'.dxf'))
            assert doc.header['$INSUNITS']==6 and doc.units==6
            audit=doc.audit()
            assert not audit.errors and not audit.fixes,[(e.code,e.message) for e in audit.errors+audit.fixes]
            model=doc.modelspace()
            samples=np.array([list(x.dxf.location) for x in model.query('POINT[layer=="RS_POINTS"]')])
            origins=model.query('POINT[layer=="RS_ORIGIN"]')
            assert len(origins)==1 and list(origins[0].dxf.location)==[0,0,0]
            segments=model.query('LINE[layer=="RS_EDGES"]')
            marks=model.query('LINE[layer=="RS_MEASURE"]')
            assert len(samples)>150
            if mode=='world':
                assert len(segments)>2 and np.allclose(samples[:,list('XYZ').index(axis)],level,atol=.0002)
            else:
                assert len(segments)==0 and np.allclose(samples[:,2],0)
            if axis=='Z':
                assert len(marks)==4 and np.allclose(np.ptp(samples,axis=0),[5.2,3.6,0],atol=.005)
            print(axis,mode,len(samples),'points',len(segments),'segments','audit',len(audit.errors),'errors',len(audit.fixes),'fixes')
if __name__=='__main__':verify(Path(sys.argv[1]))
