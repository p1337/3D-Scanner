#if targetEnvironment(simulator) && DEBUG
import ARKit

/// Known room centered on the phone. Synthetic gravity and rotation are only
/// available under an explicit test launch in the simulator.
extension Fixture {
    static func pivot(_ i:Int,shift:Float=0) throws -> (DepthSnapshot,MotionReading) {
        let w=256,h=192
        let now=3.0+Double(i)*0.6
        let yaw = -Float(i)*Float.pi/12
        let upright = simd_float4x4(columns:(SIMD4(0,-1,0,0),SIMD4(1,0,0,0),SIMD4(0,0,1,0),SIMD4(0,0,0,1)))
        let turn=simd_float4x4(simd_quatf(angle:yaw,axis:V(0,1,0)))
        let pose=simd_mul(turn,upright)
        var raw: CVPixelBuffer?
        guard CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_DepthFloat32,nil,&raw)==kCVReturnSuccess,let d=raw,
              CVPixelBufferLockBaseAddress(d,[])==kCVReturnSuccess else {throw ScanError.empty}
        let step=CVPixelBufferGetBytesPerRow(d)
        let base=CVPixelBufferGetBaseAddress(d)!
        for y in 0..<h {
            for x in 0..<w {
                let ray=SIMD4<Float>((Float(x)-127.5)/206,(95.5-Float(y))/206,-1,0)
                let v:SIMD4<Float> = simd_mul(pose,ray)
                let side=Float(2.6)/max(0.01,abs(v.x))
                let horizontal=(v.y>0 ? Float(1.25):1.45)/max(0.01,abs(v.y))
                let front=(Float(1.8)-shift)/max(0.01,abs(v.z))
                let z=min(side,horizontal,front)
                base.storeBytes(of:z,toByteOffset:y*step+4*x,as:Float.self)
            }
        }
        CVPixelBufferUnlockBaseAddress(d,[])
        guard let depth=DepthSnapshot(depth:d,quality:nil,intrinsics:SIMD4<Float>(206/256,206/192,0.5,0.5)),
              depth.value.count>48000 else {throw ScanError.empty}
        return (depth,MotionReading(time:now,orientation:pose,acceleration:.zero))
    }

    static func testMotion() throws {
        let tracker=PivotTracker()
        let (initial,first)=try pivot(0)
        let (wrong,later)=try pivot(0,shift:0.22)
        guard tracker.next(depth:initial,time:first.time,motion:nil,collect:true)==nil,
              tracker.next(depth:initial,time:first.time,motion:first,collect:true) != nil,
              tracker.next(depth:wrong,time:later.time,motion:later,collect:true)==nil,
              tracker.next(depth:initial,time:first.time+1,motion:first,collect:true)==nil else {
            throw RecordIssue.corrupt
        }
        let (other,reading)=try pivot(1)
        let rush=MotionReading(time:reading.time,orientation:reading.orientation,acceleration:V(0,4,0))
        guard tracker.next(depth:other,time:rush.time,motion:rush,collect:true)==nil,
              tracker.next(depth:other,time:reading.time,motion:reading,collect:false) != nil,
              tracker.coverage.nonzeroBitCount==1 else {throw RecordIssue.corrupt}
    }
}
#endif
