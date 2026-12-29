import AVFoundation
import VideoToolbox
import Metal
import UIKit

/// Preview and export share the immutable geometry, texture atlas and command
/// queue. Reuse the same render targets in submission order on that queue.
final class FilmScene {
    let queue:MTLCommandQueue
    let gpu:MTLDevice
    let renderer:OrbitRenderer
    private let textureCache:CVMetalTextureCache
    init(model:ScanModel,width:Int,height:Int,sharing:FilmScene?=nil) throws {
        guard let device=sharing?.gpu ?? MTLCreateSystemDefaultDevice(),let commands=device.makeCommandQueue() else {throw ModelError.movie}
        var cache:CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil,nil,device,nil,&cache)==kCVReturnSuccess,let cache else {throw ModelError.movie}
        textureCache=cache
        gpu=device
        queue=commands
        renderer=try OrbitRenderer(model:model,gpu:device,width:width,height:height,reusing:sharing?.renderer)
    }

    var bufferSettings:[String:Any] {
        [kCVPixelBufferPixelFormatTypeKey as String:Int(kCVPixelFormatType_32BGRA),
         kCVPixelBufferWidthKey as String:renderer.width,kCVPixelBufferHeightKey as String:renderer.height,
         kCVPixelBufferMetalCompatibilityKey as String:true,
         kCVPixelBufferIOSurfacePropertiesKey as String:[String:Any]()]
    }

    /// The editor and the writer render to the same Metal-compatible buffer
    /// format. The command queue orders reuse of the depth and MSAA targets.
    func draw(_ pixel:CVPixelBuffer,fraction:Float,pose:Orbit.Camera?,look:FilmLook=FilmLook()) throws {
        var surface:CVMetalTexture?
        let rc=CVMetalTextureCacheCreateTextureFromImage(nil,textureCache,pixel,nil,.bgra8Unorm,
                                                         renderer.width,renderer.height,0,&surface)
        guard rc==kCVReturnSuccess,let surface,let target=CVMetalTextureGetTexture(surface) else {throw ModelError.movie}
        for tile in 0..<renderer.tileCount {
            try Task.checkCancellation()
            guard let command=queue.makeCommandBuffer() else {throw ModelError.movie}
            try renderer.render(into:target,command:command,fraction:fraction,view:pose,look:look,tile:tile)
            command.commit()
            withExtendedLifetime(surface) {command.waitUntilCompleted()}
            guard command.status == .completed else {
                #if targetEnvironment(simulator) && DEBUG
                if let error=command.error {throw error}
                #endif
                throw ModelError.interrupted
            }
        }
    }
}

/// A still must remain visible when pausing, scrubbing or returning from a
/// sheet. Keep an actual completed frame rather than a transient CAMetalLayer
/// drawable. Rendering and conversion never wait for the GPU on the UI actor.
actor FilmFrames {
    let scene:FilmScene
    private var pool:CVPixelBufferPool?
    init(_ scene:FilmScene) {self.scene=scene}

    func render(_ camera:Orbit.Camera,look:FilmLook=FilmLook()) throws -> CGImage {
        try Task.checkCancellation()
        if pool==nil {
            var buffers:CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil,nil,scene.bufferSettings as CFDictionary,&buffers)==kCVReturnSuccess,
                  let buffers else {throw ModelError.movie}
            pool=buffers
        }
        return try autoreleasepool {
            var pixel:CVPixelBuffer?
            guard let pool,CVPixelBufferPoolCreatePixelBuffer(nil,pool,&pixel)==kCVReturnSuccess,
                  let pixel else {throw ModelError.movie}
            try scene.draw(pixel,fraction:0,pose:camera,look:look)
            var image:CGImage?
            guard VTCreateCGImageFromCVPixelBuffer(pixel,options:nil,imageOut:&image)==0,
                  let image else {throw ModelError.movie}
            return image
        }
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

    static func write(scene:FilmScene,frames:Int,view:((Double)->Orbit.Camera)?,film:FilmPlan?=nil,
                      progress:@escaping (Double)->Void) async throws -> URL {
        let renderer=scene.renderer
        let width=renderer.width,height=renderer.height
        guard frames>1 && frames<=1800 else {throw ModelError.movie}
        let expected=FilmSettings.bitRate(width:width,height:height)/8*frames/30
        let free=try? FileManager.default.attributesOfFileSystem(forPath:NSTemporaryDirectory())[.systemFreeSize] as? NSNumber
        if let free,free.int64Value<Int64(expected*2+32_000_000) {throw CocoaError(.fileWriteOutOfSpace)}
        let url = try exportURL("mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse=true
        let settings: [String:Any] = [
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:width, AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:FilmSettings.bitRate(width:width,height:height),
                                             AVVideoExpectedSourceFrameRateKey:30,
                                             AVVideoProfileLevelKey:AVVideoProfileLevelH264HighAutoLevel,
                                             AVVideoMaxKeyFrameIntervalKey:60]
        ]
        guard writer.canApply(outputSettings:settings,forMediaType:.video) else {throw ModelError.movie}
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:scene.bufferSettings)
        guard writer.canAdd(input) else { throw ModelError.movie }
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
                let fraction=Double(i)/Double(film?.edit.isSeamless==true ? frames:frames-1)
                let sample=film?.sample(fraction)
                let pose=sample?.camera ?? view?(fraction)
                try scene.draw(pixel,fraction:Float(i)/Float(frames),pose:pose,look:sample?.look ?? FilmLook())
                let time = CMTime(value:CMTimeValue(i),timescale:30)
                guard adaptor.append(pixel,withPresentationTime:time) else { throw writer.error ?? ModelError.movie }
            }
            if i % 6 == 0 { progress(Double(i+1)/Double(frames)) }
        }
        try Task.checkCancellation()
        input.markAsFinished()
        writer.endSession(atSourceTime:CMTime(value:CMTimeValue(frames),timescale:30))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ModelError.movie }
        try Task.checkCancellation()
        finished = true
        progress(1)
        return url
    }
}
