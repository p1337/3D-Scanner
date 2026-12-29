import Foundation

func testPhotoDepth() throws {
    let pose: [Float] = [0,0,-1,0,0,1,0,0,1,0,0,0,1,0.2,0.9,1]
    var h = FrameHeader(width:48,height:32,imageWidth:320,imageHeight:480,
        intrinsics:SIMD4<Float>(0.91,1.04,0.46,0.52),cameraToScan:pose,seconds:0,viaAR:true,
        hasImage:true,gray:false,masked:true,overlap:nil,target:nil,relativeScale:0.94)
    var samples = Data(count:h.payloadSize)
    func write(_ n:Int,_ z:Float,_ flags:UInt8) {
        samples.withUnsafeMutableBytes { raw in
            let target:UnsafeMutableRawBufferPointer = raw
            target.storeBytes(of:z.bitPattern.littleEndian,toByteOffset:n*8,as:UInt32.self)
            target[n*8+7] = flags
        }
    }
    for i in 0..<48*32 { write(i,1.24,2) }
    let shot = try PhotoDepth(header:h,raw:samples,projectScale:1.04)
    for i in 0..<48*32 {
        let uv = SIMD2<Float>(1-(Float(i/48)+0.5)/32,(Float(i%48)+0.5)/48)
        let hit = shot.hit(uv)!
        let actual = h.point(at:i,z:1.24)!*(Float(0.94)*1.04)
        precondition(hit.point==actual && hit.image==uv && hit.confidence==2)
        let back = shot.projection(hit.point)!
        precondition(abs(back.x-uv.x)<1e-5 && abs(back.y-uv.y)<1e-5)
        precondition(shot.projection(h.point(at:i,z:1.44)!*shot.scale)==nil)
    }
    let uv = SIMD2<Float>(0.5,0.5)
    let i = 16*48+24
    for z:Float in [0,0.19,7.4,1.8,.nan,.infinity] {
        write(i,z,2)
        let shot = try PhotoDepth(header:h,raw:samples,projectScale:1)
        precondition(shot.hit(uv)==nil)
    }
    write(i,1.24,129)
    let masked = try PhotoDepth(header:h,raw:samples,projectScale:1)
    precondition(masked.hit(uv)==nil && masked.hit(uv,masked:false) != nil)
    precondition(masked.hit(uv,masked:false,highConfidence:true)==nil)
    precondition(masked.hit(SIMD2<Float>(.nan,0))==nil && masked.hit(SIMD2<Float>(0,1.4))==nil)
    h.relativeScale = 0
    precondition((try? PhotoDepth(header:h,raw:samples,projectScale:1))==nil)
    print("Upright images, 1536 visible depth hits and backprojections, 1536 occlusions, invalid data and confidence filters OK")
}
