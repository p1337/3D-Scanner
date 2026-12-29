"""C++ RGB-D packing with distinct confidence, luminance, chroma and depth strides."""
import ctypes as c, numpy as np, tempfile
import odometry as od

with tempfile.TemporaryDirectory() as d:
    lib=od.library(d)
    f=lib.rsFramePixels
    f.argtypes=[od.Depth,c.c_void_p,c.c_int32,c.c_void_p,c.c_int32,c.c_int32,c.c_int32,c.c_void_p,c.c_int32]
    f.restype=c.c_int32
    w,h=od.width,od.height
    q=np.ones((h,w+6),np.uint8)
    q[:,::3]=2
    q[2:10,:12]=0
    z=np.full((h,w),1.37,dtype=np.float32)
    z[-1,:]=5.6
    frame=od.scan(lib,z,q)
    output=np.zeros((h,w,8),np.uint8)
    y=np.full((h*2,w*2+32),90,np.uint8)
    uv=np.zeros((h,w*2+16),np.uint8)
    uv[:,0::2]=143
    uv[:,1::2]=166
    args=(frame,y.ctypes.data,y.strides[0],uv.ctypes.data,uv.strides[0],2*w,2*h,output.ctypes.data)
    assert not f(*args,output.nbytes-1)
    assert f(*args,output.nbytes)
    assert (output[0,0,4:]==[143,58,117,2]).all(),output[0,0]
    assert (output[0,1,4:]==[143,58,117,1]).all()
    assert (output[4,4]==0).all() and (output[-1]==0).all()
    assert output[1,7,:4].view('<f4')[0]==z[1,7]
    assert f(frame,None,0,None,0,0,0,output.ctypes.data,output.nbytes)
    assert (output[:,:,4]==output[:,:,6]).all() and output[0,0,4]>0
    shaded=lib.rsShadedDepth
    shaded.argtypes=[od.Depth,c.c_void_p,c.c_int32]
    shaded.restype=c.c_int32
    gray=np.empty((h,w),np.uint8)
    assert not shaded(frame,gray.ctypes.data,gray.nbytes-1)
    assert shaded(frame,gray.ctypes.data,gray.nbytes)
    assert (gray[q[:,:w]==0]==0).all() and (gray[-1,:]==0).all()
    assert gray[50,50] > 64
    lib.rsFreeDepth(frame)
    print("RGB-D capture, padded planes, grayscale and confidence OK")
