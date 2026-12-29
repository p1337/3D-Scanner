"""Write checked, anonymous print samples from the same vase as the E57 and USDZ demo."""
from pathlib import Path
import tempfile, shutil, zipfile
import print_mesh, surface

if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as d:
        lib=print_mesh.library(d)
        pts,_=surface.vase()
        opt=print_mesh.Plan(110,5,62,1,1,1)
        print_mesh.verify(lib,d,pts,.006,opt,True)
        folder=Path("docs/demo")
        shutil.copyfile(Path(d)/'print-1.3mf',folder/'Vase-115mm.3mf')
        with zipfile.ZipFile(folder/'Vase-STL.zip','w',zipfile.ZIP_DEFLATED,compresslevel=7) as z:
            z.write(Path(d)/'print-1.stl','Vase-115mm.stl')
        with zipfile.ZipFile(folder/'Vase-STL.zip') as z: assert z.testzip() is None
