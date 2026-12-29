import ctypes as c, numpy as np, pye57, tempfile, uuid, subprocess, pathlib
with tempfile.TemporaryDirectory() as tmp:
    lib = tmp + "/writer.so"
    subprocess.run(["c++","-std=c++17","-shared","-fPIC","App/E57.cpp","-o",lib],check=True)
    write = c.CDLL(lib).writeE57
    write.argtypes = [c.c_char_p,c.c_void_p,c.c_void_p,c.c_int,c.c_char_p,c.c_char_p]
    for n in [1,3,4096,4097,750000]:
        p = tmp + "/test.e57"
        xyz = np.linspace(-5,5,n*3,dtype="f4").reshape(n,3)
        rgb = np.arange(n*3,dtype="u1").reshape(n,3)
        assert write(p.encode(),xyz.ctypes.data,rgb.ctypes.data,n,str(uuid.uuid4()).encode(),str(uuid.uuid4()).encode())
        with pye57.E57(p) as f:
            points = f.read_scan_raw(0)
            for i,channel in enumerate(["Red","Green","Blue"]):
                np.testing.assert_array_equal(points["cartesian"+"XYZ"[i]],xyz[:,i])
                np.testing.assert_array_equal(points["color"+channel],rgb[:,i])
        print(n,"OK")
