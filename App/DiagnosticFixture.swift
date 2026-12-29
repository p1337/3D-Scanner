#if targetEnvironment(simulator) && DEBUG
import CoreVideo
import SwiftUI

enum DiagnosticFixture {
    static func sample() throws -> FeedHealth {
        var raw:CVPixelBuffer?
        let w=256,h=192
        guard CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_DepthFloat32,nil,&raw)==kCVReturnSuccess,
              let depth=raw,CVPixelBufferLockBaseAddress(depth,[])==kCVReturnSuccess else { throw ScanError.empty }
        let bytes=CVPixelBufferGetBaseAddress(depth)!
        let pitch=CVPixelBufferGetBytesPerRow(depth)
        for y in 0..<h {
            for x in 0..<w {
                let z:Float = x<33 ? 0.1 : x<81 ? .nan : (x==165 && y<32 ? 3.8:5.5)
                bytes.storeBytes(of:z,toByteOffset:y*pitch+x*4,as:Float.self)
            }
        }
        CVPixelBufferUnlockBaseAddress(depth,[])
        guard let image=DepthSnapshot(depth:depth,quality:nil,intrinsics:SIMD4<Float>(0.82,1.14,0.5,0.5)),
              image.value.count==32,let probe=image.range,probe.problem == .far,probe.near>0,probe.empty>0 else {throw RecordIssue.corrupt}
        var feed=FeedHealth(started:0)
        feed.receive(at:0.1,width:w,height:h,valid:Int(image.value.count),dim:false,grayscale:true,
                     tracking:"Tiefenabgleich",inertial:true,calibration:"LiDAR",probe:probe,keepHistory:true)
        feed.receive(at:6,width:w,height:h,valid:Int(image.value.count),dim:false,grayscale:true,
                     tracking:"Tiefenabgleich",inertial:true,calibration:"LiDAR",probe:probe,keepHistory:true)
        guard feed.missing(at:6),feed.advice(now:6,permissionDenied:false,previewOnly:false,weak:false) == .far,
              !feed.tryDirect(at:6,direct:false,recording:false) else {throw RecordIssue.corrupt}
        return feed
    }
}
struct DiagnosticExample: View {
    @State private var test:FeedHealth?
    var body:some View {
        NavigationStack {
            if let feed=test {
                SensorHelp(feed:feed,advice:feed.advice(now:6,permissionDenied:false,previewOnly:false,weak:false),
                           version:"Simulator",status:"Außerhalb von 5 m",direct:true)
                    .onAppear { Fixture.report(feed.summary(version:"Simulator",direct:true,status:"Außerhalb von 5 m")) }
            } else { ProgressView() }
        }.task {
            do {test=try DiagnosticFixture.sample()}
            catch { Fixture.report(String(describing:error),error:true) }
        }
    }
}
#endif
