import Foundation

func testCameraPath() throws {
    func frame(_ i:Int,angle:Float=0,x:Float=0,time:Double?=nil) -> FrameHeader {
        let c=cos(angle),s=sin(angle)
        return FrameHeader(width:256,height:192,imageWidth:1440,imageHeight:1920,intrinsics:SIMD4(1,4.0/3,0.5,0.5),
             cameraToScan:[0,-1,0,0,c,0,-s,0,s,0,c,0,x,0,0,1],seconds:time ?? Double(i)/2,
             viaAR:true,hasImage:true,gray:false,masked:false,overlap:nil,target:nil)
    }
    func v(_ a:SIMD4<Float>) -> V {V(a.x,a.y,a.z)}
    func close(_ a:V,_ b:V,_ tolerance:Float=1e-5) -> Bool {let d=a-b;return (d*d).sum()<tolerance*tolerance}
    let line=try CameraPath((0...20).map{frame($0,x:Float($0)*0.1)},scale:1.04)
    precondition(line.count==21 && line.cuts==0 && abs(line.distance-2.08)<1e-5)
    for shape in FilmShape.allCases {
        for n in 0...300 {
            let frame=line.camera(fraction:Double(n)/300,aspect:shape.aspect,textured:true)
            precondition(close(v(frame.eye),V(Float(n)/300*2.08,0,0)))
            precondition(close(v(frame.right),V(1,0,0)) && close(v(frame.up),V(0,1,0)))
            precondition(close(v(frame.forward),V(0,0,-1)) && frame.up.w==1)
            precondition(frame.eye.w==shape.aspect && abs(frame.right.w*frame.eye.w-min(2,shape.aspect*8/3))<0.00001)
        }
    }
    let angles=(0...24).map{frame($0,angle:Float($0)*Float.pi/12)}
    let turn=try CameraPath(angles)
    precondition(turn.count==25 && turn.cuts==0 && turn.distance==0)
    for n in 0...720 {
        let sample=turn.camera(fraction:Double(n)/720,aspect:0.75)
        let a=Float(n)*Float.pi/360
        precondition(close(v(sample.forward),V(-sin(a),0,-cos(a)),0.00003))
        precondition(close(v(sample.eye),.zero) && close(v(sample.up),V(0,1,0)))
        precondition(close(v(sample.right),V(cos(a),0,-sin(a)),0.00003))
    }
    let interrupted=try CameraPath([frame(0),frame(1,x:0.3),frame(2,x:3),frame(3,x:3.3),frame(30,x:3.4)])
    precondition(interrupted.cuts==2)
    for n in 0...100 {
        let sample=interrupted.camera(fraction:Double(n)/100,aspect:1)
        precondition(sample.eye.x<0.31 || sample.eye.x>=3)
    }
    let range=FilmRange(start:0.25,end:0.9,reverse:true)
    precondition(abs(range.position(1)-0.25)<1e-8 && abs(range.position(0)-0.9)<1e-8)
    precondition((try? CameraPath([frame(0)]))==nil)
    precondition((try? CameraPath([frame(0),frame(1)]))==nil)
    print("Camera path 903 metric poses and 721 panoramic samples OK. Abrupt cuts, reverse trim and stationary rejection OK")
}
