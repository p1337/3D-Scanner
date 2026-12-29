"""Cross-check UIKit PDF vectors, PNG dimensions, and both DXF coordinate modes."""
import sys, csv, re, struct
from pathlib import Path
import numpy as np
import ezdxf
import fitz

def read_dxf(path):
    doc = ezdxf.readfile(path)
    assert doc.units==6
    audit = doc.audit()
    assert not audit.errors and not audit.fixes,[(e.code,e.message) for e in audit.errors+audit.fixes]
    model = doc.modelspace()
    origin = model.query('POINT[layer=="RS_ORIGIN"]')
    assert len(origin)==1 and list(origin[0].dxf.location)==[0,0,0]
    return model

def verify(folder):
    for suffix in ["","-3D"]:
        base = folder/("RaumScan-Grundriss"+suffix+".dxf")
        model = read_dxf(base)
        points = np.array([list(x.dxf.location) for x in model.query('POINT[layer=="RS_POINTS"]')])
        lines = model.query('LINE[layer=="RS_EDGES"]')
        marks = model.query('LINE[layer=="RS_MEASURE"]')
        assert len(points)>400 and len(lines)==6 and len(marks)==4
        assert np.allclose(points[:,2],-.3 if suffix else 0,atol=.0002)
        assert np.allclose(np.ptp(points,axis=0),[5.2,3.6,0],atol=.005)
        sizes = sorted((m.dxf.end-m.dxf.start).magnitude for m in marks)
        assert np.allclose(sizes,[3.6,3.6,5.2,5.2],atol=.01),sizes
        print(base.name,len(points),'points',len(lines),'lines',sizes,'m, units, origin and audit OK')
    png = (folder/"RaumScan-Grundriss.png").read_bytes()
    assert png[:8]==b'\x89PNG\r\n\x1a\n'
    w,h = struct.unpack_from(">II",png,16)
    with fitz.open(folder/"RaumScan-Grundriss.pdf") as doc:
        page = doc[0]
        assert len(doc)==1 and np.allclose([page.rect.width,page.rect.height],np.array([297,210])*72/25.4,atol=1)
        assert np.allclose([w,h],np.array([page.rect.width,page.rect.height])*3,atol=3)
        text = page.get_text()
        match = re.search(r'1\s*:\s*([0-9]+)',text)
        assert match and 'Atelier' in text and '18,72' in text,text
        divisor = float(match[1])
        values = np.array([[d["rect"].width,d["rect"].height] for d in page.get_drawings()])
        scale = 25.4*divisor/(72*1000)
        error = np.linalg.norm(values*scale-[5.2,3.6],axis=1)
        at = np.argmin(error)
        assert error[at]<.015,(error[at],values[at],divisor)
        print("PDF A4 at 1:%d, computed model extent" % divisor,values[at]*scale,'m, PNG',w,h)
        print(text[:560])

def survey(folder):
    model=read_dxf(folder/"Atelier.dxf")
    points = np.array([list(x.dxf.location) for x in model.query('POINT[layer=="RS_MESSUNG_01"]')])
    assert len(points)==4 and np.allclose(points[:,2],-1.45)
    assert len(model.query("LINE"))==4
    with (folder/"Atelier.csv").open(newline="",encoding="utf-8") as file:
        rows=list(csv.DictReader(file))
    assert len(rows)==4 and float(rows[0]['Flaeche_m2'])==18.72
    assert np.allclose([[float(p[k]) for k in ['X_m','Y_m','Z_m']] for p in rows],points,atol=.00001)
    print("3D measurement layer, endpoints and CSV match, Z-up and original survey coordinates")

if __name__=="__main__":
    path=Path(sys.argv[1])
    if (path/"Atelier.csv").exists(): survey(path)
    if (path/"RaumScan-Grundriss.pdf").exists(): verify(path)
    assert (path/"Atelier.csv").exists() or (path/"RaumScan-Grundriss.pdf").exists()
