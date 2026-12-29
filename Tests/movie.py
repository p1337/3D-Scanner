"""Decode the native simulator movie and check range of motion and colour."""
import subprocess,json,sys
import numpy as np

def verify(path):
    meta=json.loads(subprocess.check_output(['ffprobe','-v','error','-select_streams','v','-of','json','-show_streams',path]))
    stream,=meta['streams']
    n=int(stream['nb_frames'])
    h,w=stream['height'],stream['width']
    assert (n,w,h) in [(48,512,512),(240,1080,1080)] and stream['codec_name']=='h264'
    assert stream['avg_frame_rate']=='30/1' and abs(float(stream['duration'])-n/30)<.001
    out=subprocess.check_output(['ffmpeg','-loglevel','error','-i',path,'-vf','scale=128:128','-pix_fmt','rgb24','-f','rawvideo','-'])
    frames=np.frombuffer(out,dtype='u1').reshape(n,128,128,3).astype('f4')
    visible=(np.max(frames,axis=3)>95).sum(axis=(1,2))
    changes=np.abs(frames-np.roll(frames,n//4,axis=0)).mean(axis=(1,2,3))
    print(path,n,'frames',h,'px range of bright pixels',visible.min(),visible.max(),'motion',changes.mean())
    assert visible.min()>250 and changes.mean()>1.1
    assert (np.ptp(frames,axis=3)>50).sum()>n*70
    # Catch implicit animation, a stale first frame, a jump across the loop
    # seam, a disappearing model or scene camera roll in an off-screen export.
    delta=np.abs(frames-np.roll(frames,1,axis=0)).mean(axis=(1,2,3))
    print("Sequential changes:",delta.min(),np.median(delta),delta.max())
    assert delta.min()>0.05 and delta.max() < 3.2*np.median(delta)
    mask=np.max(frames,axis=3)>100
    assert not mask[:,:2].any() and not mask[:,-2:].any()
    assert not mask[:,:,:2].any() and not mask[:,:,-2:].any()

if __name__=="__main__":
    verify(sys.argv[1])
