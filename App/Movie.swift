import AVFoundation
import VideoToolbox
import Metal
import UIKit

enum FilmWriteIssue:LocalizedError {
    case texture(Int32), pixel(Int,Int32), stalled(Int), rejected(Int)
    var errorDescription:String? {
        switch self {
        case .texture: return "Grafikpuffer nicht verfügbar. Versuche HD oder schließe andere Apps."
        case .pixel: return "Zu wenig Speicher für das nächste Videobild. Versuche eine kleinere Auflösung."
        case .stalled: return "Die Videokodierung reagiert nicht mehr. Lass das iPhone abkühlen und versuche HD."
        case .rejected: return "Das iPhone konnte das nächste Bild nicht in den Film übernehmen. Versuche HD."
        }
    }
}

/// Preview and export can share the immutable geometry and atlas. Each scene
/// has its own queue, scratch render targets and texture cache.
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

    func encodingSettings(planar:Bool)->[String:Any] {
        var settings=bufferSettings
        if planar {
            settings[kCVPixelBufferPixelFormatTypeKey as String]=Int(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        }
        return settings
    }

    /// Keep all CV wrappers alive until the last GPU command has finished.
    /// Full-size frames use the encoder's native two-plane format, 12.4 MB
    /// instead of 33.2 MB per UHD frame. Preview buffers stay BGRA.
    func draw(_ pixel:CVPixelBuffer,fraction:Float,pose:Orbit.Camera?,look:FilmLook=FilmLook()) throws {
        let planar=CVPixelBufferIsPlanar(pixel)
        var references=[CVMetalTexture]()
        func plane(_ index:Int,_ format:MTLPixelFormat,_ divisor:Int) throws -> MTLTexture {
            var surface:CVMetalTexture?
            let usage:MTLTextureUsage=planar ? .shaderWrite:.renderTarget
            let attrs=[kCVMetalTextureUsage as String:usage.rawValue] as CFDictionary
            let rc=CVMetalTextureCacheCreateTextureFromImage(nil,textureCache,pixel,attrs,format,
                        renderer.width/divisor,renderer.height/divisor,index,&surface)
            guard rc==kCVReturnSuccess,let surface,let target=CVMetalTextureGetTexture(surface) else {
                throw FilmWriteIssue.texture(rc)
            }
            references.append(surface)
            return target
        }
        let target=try plane(0,planar ? .r8Unorm:.bgra8Unorm,1)
        let chroma=planar ? try plane(1,.rg8Unorm,2):nil
        defer {
            withExtendedLifetime(references) {}
            if renderer.width*renderer.height>3_000_000 {CVMetalTextureCacheFlush(textureCache,0)}
        }
        for tile in 0..<renderer.tileCount {
            try Task.checkCancellation()
            guard let command=queue.makeCommandBuffer() else {throw ModelError.movie}
            try renderer.render(into:target,chroma:chroma,command:command,fraction:fraction,view:pose,look:look,tile:tile)
            command.commit()
            command.waitUntilCompleted()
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
        if scene.renderer.planar {
            do {
                return try await encode(scene:scene,frames:frames,view:view,film:film,planar:true,progress:progress)
            } catch FilmWriteIssue.texture {
                // Older Metal devices may not expose writable video planes.
                // Reuse the same geometry and resolution with a BGRA pool.
                try Task.checkCancellation()
            }
        }
        return try await encode(scene:scene,frames:frames,view:view,film:film,planar:false,progress:progress)
    }

    private static func encode(scene:FilmScene,frames:Int,view:((Double)->Orbit.Camera)?,film:FilmPlan?,planar:Bool,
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
        var settings: [String:Any] = [
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:width, AVVideoHeightKey:height,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:FilmSettings.bitRate(width:width,height:height),
                                             AVVideoExpectedSourceFrameRateKey:30,
                                             AVVideoAllowFrameReorderingKey:false,
                                             AVVideoProfileLevelKey:AVVideoProfileLevelH264HighAutoLevel,
                                             AVVideoMaxKeyFrameIntervalKey:60]
        ]
        if planar {
            settings[AVVideoColorPropertiesKey]=[
                AVVideoColorPrimariesKey:AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoYCbCrMatrixKey:AVVideoYCbCrMatrix_ITU_R_709_2,
                AVVideoTransferFunctionKey:AVVideoTransferFunction_ITU_R_709_2]
        }
        guard writer.canApply(outputSettings:settings,forMediaType:.video) else {throw ModelError.movie}
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:scene.encodingSettings(planar:planar))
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
            let deadline = ProcessInfo.processInfo.systemUptime + (width*height>3_000_000 ? 60:30)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ProcessInfo.processInfo.systemUptime < deadline else {
                    throw writer.error ?? FilmWriteIssue.stalled(i)
                }
                try await Task.sleep(nanoseconds:5_000_000)
            }
            try autoreleasepool {
                var pixel: CVPixelBuffer?
                let rc=CVPixelBufferPoolCreatePixelBuffer(nil,pool,&pixel)
                guard rc==kCVReturnSuccess,let pixel else {throw FilmWriteIssue.pixel(i,rc)}
                let fraction=Double(i)/Double(film?.edit.isSeamless==true ? frames:frames-1)
                let sample=film?.sample(fraction)
                let pose=sample?.camera ?? view?(fraction)
                try scene.draw(pixel,fraction:Float(i)/Float(frames),pose:pose,look:sample?.look ?? FilmLook())
                let time = CMTime(value:CMTimeValue(i),timescale:30)
                guard adaptor.append(pixel,withPresentationTime:time) else {throw writer.error ?? FilmWriteIssue.rejected(i)}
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
