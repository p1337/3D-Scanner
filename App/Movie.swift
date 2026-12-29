import AVFoundation
import Metal
import UIKit

/// Preview and export share the immutable geometry, texture atlas and command
/// queue. Reuse the same render targets in submission order on that queue.
final class FilmScene {
    let queue:MTLCommandQueue
    let gpu:MTLDevice
    let renderer:OrbitRenderer
    init(model:ScanModel,width:Int,height:Int) throws {
        guard let device=MTLCreateSystemDefaultDevice(),let commands=device.makeCommandQueue() else {throw ModelError.movie}
        gpu=device
        queue=commands
        renderer=try OrbitRenderer(model:model,gpu:device,width:width,height:height)
    }
}

/// Render directly into the H.264 writer's Metal-compatible pool.
/// The session uses one reusable depth texture and no array of frames.
enum Turntable {
    static func write(model: ScanModel, progress: @escaping (Double) -> Void) async throws -> URL {
        #if targetEnvironment(simulator) && DEBUG
        let sample = Fixture.mode=="movie" || Fixture.mode=="photoModel"
        let size = sample ? 512 : 1080
        let frames = sample ? 48 : 240
        #else
        let size = 1080
        let frames = 240
        #endif
        let scene=try FilmScene(model:model,width:size,height:size)
        return try await write(scene:scene,frames:frames,view:nil,progress:progress)
    }

    static func write(scene:FilmScene,frames:Int,view:((Double)->Orbit.Camera)?,
                      progress:@escaping (Double)->Void) async throws -> URL {
        let renderer=scene.renderer,gpu=scene.gpu,queue=scene.queue
        let width=renderer.width,height=renderer.height
        guard frames>1 && frames<=1800 else {throw ModelError.movie}
        let url = try exportURL("mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String:Any] = [
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:width, AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:width*height>1350000 ? 12_000_000:8_000_000,AVVideoMaxKeyFrameIntervalKey:60]
        ]
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        let attrs: [String:Any] = [
            kCVPixelBufferPixelFormatTypeKey as String:Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String:width,kCVPixelBufferHeightKey as String:height,
            kCVPixelBufferMetalCompatibilityKey as String:true,
            kCVPixelBufferIOSurfacePropertiesKey as String:[String:Any]()
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:attrs)
        guard writer.canAdd(input) else { throw ModelError.movie }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil,nil,gpu,nil,&cache) == kCVReturnSuccess, let cache else { throw ModelError.movie }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ModelError.movie }
        var finished = false
        defer {
            if !finished {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: url)
            }
        }
        writer.startSession(atSourceTime:.zero)
        guard let pool = adaptor.pixelBufferPool else { throw ModelError.movie }
        for i in 0..<frames {
            try Task.checkCancellation()
            let deadline = ProcessInfo.processInfo.systemUptime + 10
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw writer.error ?? ModelError.movie
                }
                try await Task.sleep(nanoseconds:5_000_000)
            }
            try autoreleasepool {
                var pixel: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil,pool,&pixel) == kCVReturnSuccess,
                      let pixel else { throw ModelError.movie }
                var surface: CVMetalTexture?
                let rc = CVMetalTextureCacheCreateTextureFromImage(nil,cache,pixel,nil,.bgra8Unorm,width,height,0,&surface)
                guard rc == kCVReturnSuccess, let surface, let target = CVMetalTextureGetTexture(surface),
                      let command = queue.makeCommandBuffer() else { throw ModelError.movie }
                let pose=view?(Double(i)/Double(frames-1))
                try renderer.render(into:target,command:command,fraction:Float(i)/Float(frames),view:pose)
                command.commit()
                withExtendedLifetime(surface) { command.waitUntilCompleted() }
                guard command.status == .completed else { throw ModelError.interrupted }
                let time = CMTime(value:CMTimeValue(i),timescale:30)
                guard adaptor.append(pixel,withPresentationTime:time) else { throw writer.error ?? ModelError.movie }
            }
            if i % 6 == 0 { progress(Double(i+1)/Double(frames)) }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime:CMTime(value:CMTimeValue(frames),timescale:30))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ModelError.movie }
        finished = true
        progress(1)
        return url
    }
}
