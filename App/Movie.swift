import AVFoundation
import Metal
import SceneKit
import UIKit

/// Render a full orbit directly into the H.264 writer's Metal-compatible pool.
/// The session uses one reusable depth texture and no array of frames.
enum Turntable {
    static func write(model: ScanModel, progress: @escaping (Double) -> Void) async throws -> URL {
        #if targetEnvironment(simulator) && DEBUG
        let sample = Fixture.mode=="movie"
        let size = sample ? 512 : 1080
        let frames = sample ? 48 : 240
        #else
        let size = 1080
        let frames = 240
        #endif
        let url = try exportURL("mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String:Any] = [
            AVVideoCodecKey:AVVideoCodecType.h264, AVVideoWidthKey:size, AVVideoHeightKey:size,
            AVVideoCompressionPropertiesKey:[AVVideoAverageBitRateKey:8_000_000,AVVideoMaxKeyFrameIntervalKey:60]
        ]
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:settings)
        let attrs: [String:Any] = [
            kCVPixelBufferPixelFormatTypeKey as String:Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String:size,kCVPixelBufferHeightKey as String:size,
            kCVPixelBufferMetalCompatibilityKey as String:true,
            kCVPixelBufferIOSurfacePropertiesKey as String:[String:Any]()
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:attrs)
        guard writer.canAdd(input), let gpu = MTLCreateSystemDefaultDevice(),
              let queue = gpu.makeCommandQueue() else { throw ModelError.movie }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil,nil,gpu,nil,&cache) == kCVReturnSuccess, let cache else { throw ModelError.movie }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:size,height:size,mipmapped:false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        guard let depth = gpu.makeTexture(descriptor:desc) else { throw ModelError.movie }
        let renderer = SCNRenderer(device:gpu,options:nil)
        let scene = SCNScene()
        renderer.scene = scene
        scene.background.contents = UIColor(red:0.039,green:0.063,blue:0.079,alpha:1)
        scene.rootNode.addChildNode(SCNNode(geometry:model.sceneGeometry()))
        illuminate(scene)
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 42
        camera.camera?.zNear = 0.003
        camera.camera?.zFar = 1_000
        scene.rootNode.addChildNode(camera)
        renderer.pointOfView = camera
        let center = model.extent.center
        let radius = max(0.10,simd_length(model.extent.high-model.extent.low)*1.62+model.pitch*5)
        let viewport = CGRect(x:0,y:0,width:size,height:size)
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
                let rc = CVMetalTextureCacheCreateTextureFromImage(nil,cache,pixel,nil,.bgra8Unorm,size,size,0,&surface)
                guard rc == kCVReturnSuccess, let surface, let target = CVMetalTextureGetTexture(surface),
                      let command = queue.makeCommandBuffer() else { throw ModelError.movie }
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = target
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColorMake(0.04,0.06,0.08,1)
                pass.depthAttachment.texture = depth
                pass.depthAttachment.loadAction = .clear
                pass.depthAttachment.storeAction = .dontCare
                pass.depthAttachment.clearDepth = 1
                let angle = Float(i)*Float.pi*2/Float(frames)
                camera.simdPosition = center + V(sin(angle),0.22+0.12*sin(angle*2),cos(angle))*radius
                camera.simdLook(at:center)
                renderer.render(atTime:Double(i)/30,viewport:viewport,commandBuffer:command,passDescriptor:pass)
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
