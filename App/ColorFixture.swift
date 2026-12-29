#if targetEnvironment(simulator) && DEBUG
import ARKit

/// Repack the bundled synthetic RGB-D poses as YCbCr video and depth buffers.
/// This uses the real projection, voxel merge, recorder and live overview.
/// No camera on a physical phone can enter this branch.
extension Fixture {
    struct ColorFrame {
        let input:FrameInput
        let image:DepthSnapshot
        let transform:simd_float4x4
        let time:Double

        init(_ file:FrameItem) throws {
            let frame=try file.header()
            let data=try Data(contentsOf:file.raw)
            guard data.count==frame.payloadSize else {throw RecordIssue.corrupt}
            let w=frame.width,h=frame.height
            func buffer(_ code:OSType,_ size:Int) throws -> CVPixelBuffer {
                var value:CVPixelBuffer?
                let fields:[String:Any]=[kCVPixelBufferMetalCompatibilityKey as String:true,
                                         kCVPixelBufferIOSurfacePropertiesKey as String:[String:Any]()]
                guard CVPixelBufferCreate(nil,size*w,size*h,code,fields as CFDictionary,&value)==kCVReturnSuccess,
                      let value else {throw RecordIssue.corrupt}
                return value
            }
            let d=try buffer(kCVPixelFormatType_DepthFloat32,1)
            let q=try buffer(kCVPixelFormatType_OneComponent8,1)
            let c=try buffer(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,2)
            let pixels=[UInt8](data)
            do {
                for b in [d,q,c] {guard CVPixelBufferLockBaseAddress(b,[])==kCVReturnSuccess else {throw RecordIssue.corrupt}}
                defer {for b in [d,q,c] {CVPixelBufferUnlockBaseAddress(b,[])}}
                guard let depth=CVPixelBufferGetBaseAddress(d),
                      let quality=CVPixelBufferGetBaseAddress(q),
                      let luma=CVPixelBufferGetBaseAddressOfPlane(c,0),
                      let chroma=CVPixelBufferGetBaseAddressOfPlane(c,1) else {throw RecordIssue.corrupt}
                let ds=CVPixelBufferGetBytesPerRow(d), qs=CVPixelBufferGetBytesPerRow(q)
                let ys=CVPixelBufferGetBytesPerRowOfPlane(c,0), cs=CVPixelBufferGetBytesPerRowOfPlane(c,1)
                func byte(_ f:Float) -> UInt8 {UInt8(clamping:Int(f.rounded()))}
                for y in 0..<h {
                    for x in 0..<w {
                        let j=(y*w+x)*8
                        let z=UInt32(pixels[j]) | (UInt32(pixels[j+1])<<8) | (UInt32(pixels[j+2])<<16) | (UInt32(pixels[j+3])<<24)
                        let valid:UInt8 = pixels[j+7]==0 ? 0:2
                        depth.storeBytes(of:z,toByteOffset:y*ds+x*4,as:UInt32.self)
                        quality.storeBytes(of:valid,toByteOffset:y*qs+x,as:UInt8.self)
                        let r=Float(pixels[j+4]),g=Float(pixels[j+5]),b=Float(pixels[j+6])
                        let value=0.299*r+0.587*g+0.114*b
                        for row in 0...1 {
                            let gray=UInt16(byte(value))*257
                            luma.storeBytes(of:gray,toByteOffset:(y*2+row)*ys+2*x,as:UInt16.self)
                        }
                        chroma.storeBytes(of:byte((b-value)/1.772+128),toByteOffset:y*cs+2*x,as:UInt8.self)
                        chroma.storeBytes(of:byte((r-value)/1.402+128),toByteOffset:y*cs+2*x+1,as:UInt8.self)
                    }
                }
            }
            let k=frame.intrinsics
            let fw=Float(w*2),fh=Float(h*2)
            let lens=simd_float3x3(columns:(V(k.x*fw,0,0),V(0,k.y*fh,0),V(k.z*fw-0.5,k.w*fh-0.5,1)))
            guard let input=FrameInput(depth:d,confidence:q,color:c,intrinsics:lens),
                  let image=DepthSnapshot(depth:d,quality:q,intrinsics:k) else {throw RecordIssue.corrupt}
            self.input=input
            self.image=image
            transform=frame.cameraToScan.withUnsafeBytes { $0.loadUnaligned(as:simd_float4x4.self) }
            time=3+frame.seconds
        }
        func compare() throws -> String {
            let a=Cloud(voxel:0.0035),b=Cloud(voxel:0.0035)
            guard input.mergeCPU(toScan:transform,step:1,mask:nil,into:a),a.points.count>500 else {throw RecordIssue.corrupt}
            guard let gpu=DepthProjector(),gpu.merge(input,toScan:transform,stride:1,mask:nil,into:b) else {
                return "CPU \(a.points.count) · no Metal texture path on runner"
            }
            guard abs(a.points.count-b.points.count)<8 else {throw RecordIssue.corrupt}
            var byCell=[SIMD3<Int32>:SIMD3<UInt8>]()
            func cell(_ p:V) -> SIMD3<Int32> {SIMD3<Int32>((p*Float(1/0.0035)).rounded(.down))}
            for p in a.points {byCell[cell(p.p)]=p.rgb}
            var equal=0
            for point in b.points {
                if let rgb=byCell[cell(point.p)], (0...2).allSatisfy({abs(Int(point.rgb[$0])-Int(rgb[$0]))<=2}) {equal+=1}
            }
            guard equal*100>b.points.count*99 else {throw RecordIssue.corrupt}
            return "Metal and CPU \(equal) of \(b.points.count) matching colors"
        }
    }
}
#endif
