import Foundation
import Metal
import CoreText
import CoreGraphics

final class OrbitRenderer {
    private let pipeline: MTLRenderPipelineState
    private let labelPipeline:MTLRenderPipelineState
    private let label:MTLTexture
    private let modelID:ObjectIdentifier
    private let depthState: MTLDepthStencilState
    private let overlayState: MTLDepthStencilState
    private let patch:MTLTexture?
    private let video:MTLComputePipelineState?
    var planar:Bool {video != nil}
    let divisions:Int
    var tileCount:Int {divisions*divisions}
    private let depth: MTLTexture
    private let samples: MTLTexture?
    private let vertices: MTLBuffer
    private let indices: MTLBuffer?
    private let atlas: MTLTexture
    let width: Int
    let height: Int
    private let count: Int
    private let orbit: Orbit

    init(model: ScanModel, gpu: MTLDevice, width:Int,height:Int,reusing:OrbitRenderer?=nil) throws {
        guard width>0,height>0,width<=4096,height<=4096 else {throw ModelError.movie}
        modelID=ObjectIdentifier(model)
        self.width=width
        self.height=height
        orbit = Orbit(bounds:model.extent,pitch:model.pitch)
        let mesh = model.mesh
        count = Int(mesh.indexCount)
        guard let library = gpu.makeDefaultLibrary(),let vertex = library.makeFunction(name:"orbitVertex"),
              let fragment = library.makeFunction(name:"orbitFragment") else { throw ModelError.movie }
        // The large output still has one full-resolution writer buffer. Bound
        // depth/MSAA storage and the time of each submitted GPU command. Clip
        // in homogeneous space so neither aspect nor pixel centres change.
        #if targetEnvironment(simulator)
        let split=width*height>1_100_000 && width%2==0 && height%2==0 ? 2:1
        let maxSamples=width*height>3_000_000 ? 1:2
        #else
        let split=width*height>3_000_000 && width%2==0 && height%2==0 ? 2:1
        let maxSamples=width*height>3_000_000 ? 2:4
        #endif
        divisions=split
        let tileWidth=width/split,tileHeight=height/split
        if split>1 && width*height>3_000_000 && tileWidth%2==0 && tileHeight%2==0,
           let function=library.makeFunction(name:"studioVideoRange") {
            video=try? gpu.makeComputePipelineState(function:function)
        } else {video=nil}
        if split>1 {
            let buffer=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:tileWidth,
                                                                height:tileHeight,mipmapped:false)
            buffer.usage = [.renderTarget,.shaderRead]
            buffer.storageMode = .private
            guard let texture=gpu.makeTexture(descriptor:buffer) else {throw ModelError.movie}
            patch=texture
        } else {patch=nil}
        let sampleCount = gpu.supportsTextureSampleCount(maxSamples) ? maxSamples:1
        let spec = MTLRenderPipelineDescriptor()
        spec.vertexFunction = vertex
        spec.fragmentFunction = fragment
        spec.rasterSampleCount = sampleCount
        spec.colorAttachments[0].pixelFormat = .bgra8Unorm
        spec.depthAttachmentPixelFormat = .depth32Float
        pipeline = try gpu.makeRenderPipelineState(descriptor:spec)
        let overlay=MTLRenderPipelineDescriptor()
        guard let labelVertex=library.makeFunction(name:"studioLabelVertex"),
              let labelFragment=library.makeFunction(name:"studioLabelFragment") else {throw ModelError.movie}
        overlay.vertexFunction=labelVertex
        overlay.fragmentFunction=labelFragment
        overlay.rasterSampleCount=sampleCount
        overlay.depthAttachmentPixelFormat = .depth32Float
        let layer=overlay.colorAttachments[0]!
        layer.pixelFormat = .bgra8Unorm
        layer.isBlendingEnabled=true
        layer.sourceRGBBlendFactor = .sourceAlpha
        layer.destinationRGBBlendFactor = .oneMinusSourceAlpha
        layer.sourceAlphaBlendFactor = .one
        layer.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        labelPipeline=try gpu.makeRenderPipelineState(descriptor:overlay)
        func target(_ format: MTLPixelFormat) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:tileWidth,height:tileHeight,mipmapped:false)
            if sampleCount>1 { desc.textureType = .type2DMultisample }
            desc.sampleCount = sampleCount
            // The depth and multisample buffers are transient on tile GPUs.
            #if targetEnvironment(simulator)
            desc.storageMode = .private
            #else
            desc.storageMode = gpu.supportsFamily(.apple4) ? .memoryless:.private
            #endif
            desc.usage = .renderTarget
            guard let texture = gpu.makeTexture(descriptor:desc) else { throw ModelError.movie }
            return texture
        }
        depth = try target(.depth32Float)
        samples = sampleCount>1 ? try target(.bgra8Unorm) : nil
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .less
        state.isDepthWriteEnabled = true
        guard let test = gpu.makeDepthStencilState(descriptor:state) else { throw ModelError.movie }
        depthState = test
        let markState=MTLDepthStencilDescriptor()
        markState.depthCompareFunction = .always
        markState.isDepthWriteEnabled=false
        guard let mark=gpu.makeDepthStencilState(descriptor:markState) else {throw ModelError.movie}
        overlayState=mark
        if let source=reusing,source.modelID==modelID,source.vertices.device === gpu {
            vertices=source.vertices
            indices=source.indices
            atlas=source.atlas
            label=source.label
            return
        }
        label=try Self.makeLabel(gpu)
        let photo = rsPhotoTexture(mesh)
        let side = max(1,Int(photo.side))
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:side,height:side,mipmapped:false)
        desc.usage = .shaderRead
        desc.storageMode = .shared
        guard let texture = gpu.makeTexture(descriptor:desc) else { throw ModelError.movie }
        if photo.rgb != nil {
            guard let buffer = gpu.makeBuffer(length:count*32,options:.storageModeShared),
                  rsExpandUV(mesh,buffer.contents().assumingMemoryBound(to:Float.self),Int32(count*8))==1 else {
                throw ModelError.movie
            }
            vertices = buffer
            indices = nil
            // Upload 32 rows at a time rather than keep a second 64 MB atlas.
            var rows = [UInt8](repeating:255,count:side*32*4)
            for y in stride(from:0,to:side,by:32) {
                try Task.checkCancellation()
                let n = min(32,side-y)
                try rows.withUnsafeMutableBufferPointer { block in
                    guard rsPhotoRows(mesh,Int32(y),Int32(n),block.baseAddress,Int32(block.count))==1,
                          let bytes = block.baseAddress else { throw ModelError.movie }
                    texture.replace(region:MTLRegionMake2D(0,y,side,n),mipmapLevel:0,withBytes:bytes,bytesPerRow:side*4)
                }
            }
        } else {
            guard let v = mesh.vertices, let t = mesh.indices,
                  let buffer = gpu.makeBuffer(bytes:v,length:Int(mesh.vertexCount)*MemoryLayout<RSVertex>.stride,options:.storageModeShared),
                  let order = gpu.makeBuffer(bytes:t,length:count*4,options:.storageModeShared) else {
                throw ModelError.movie
            }
            vertices = buffer
            indices = order
            var white = UInt32.max
            texture.replace(region:MTLRegionMake2D(0,0,1,1),mipmapLevel:0,withBytes:&white,bytesPerRow:4)
        }
        atlas = texture
    }

    private static func makeLabel(_ device:MTLDevice) throws -> MTLTexture {
        let w=512,h=96
        guard let ctx=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,
                                space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue),
              let bytes=ctx.data else {throw ModelError.movie}
        ctx.setFillColor(gray:0,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:w,height:h))
        let attributes:[NSAttributedString.Key:Any]=[
            NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("HelveticaNeue-Medium" as CFString,66,nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:1,alpha:1)]
        let line=CTLineCreateWithAttributedString(NSAttributedString(string:"RaumScan",attributes:attributes))
        let rect=CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
        ctx.textPosition=CGPoint(x:CGFloat(w)/2-rect.midX,y:CGFloat(h)/2-rect.midY)
        CTLineDraw(line,ctx)
        let format=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r8Unorm,width:w,height:h,mipmapped:false)
        format.storageMode = .shared
        format.usage = .shaderRead
        guard let texture=device.makeTexture(descriptor:format) else {throw ModelError.movie}
        texture.replace(region:MTLRegionMake2D(0,0,w,h),mipmapLevel:0,withBytes:bytes,bytesPerRow:w)
        return texture
    }

    func render(into texture: MTLTexture, chroma:MTLTexture?=nil, command: MTLCommandBuffer, fraction: Float,
                view:Orbit.Camera?=nil,look:FilmLook=FilmLook(),tile:Int=0) throws {
        guard texture.width==width && texture.height==height,tile>=0 && tile<tileCount else {throw ModelError.movie}
        let x=tile%divisions,y=tile/divisions
        var transform=SIMD4<Float>(Float(divisions),Float(divisions),Float(divisions-1-2*x),Float(1-divisions+2*y))
        let target=patch ?? texture
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = samples ?? target
        if samples != nil { pass.colorAttachments[0].resolveTexture = target }
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = samples == nil ? .store : .multisampleResolve
        let bg=look.background
        pass.colorAttachments[0].clearColor = MTLClearColorMake(Double(bg.x),Double(bg.y),Double(bg.z),1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor:pass) else { throw ModelError.movie }
        var camera = view ?? orbit.camera(fraction:fraction,textured:indices==nil)
        // The shader chooses the vertex layout from this flag. It always
        // belongs to the mesh and cannot be changed by a camera path.
        camera.up.w = indices==nil ? 1:0
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setCullMode(.none)
        encoder.setViewport(MTLViewport(originX:0,originY:0,width:Double(target.width),height:Double(target.height),znear:0,zfar:1))
        encoder.setVertexBuffer(vertices,offset:0,index:0)
        encoder.setVertexBytes(&camera,length:MemoryLayout<Orbit.Camera>.stride,index:1)
        encoder.setVertexBytes(&transform,length:MemoryLayout<SIMD4<Float>>.stride,index:2)
        encoder.setFragmentTexture(atlas,index:0)
        var fade=look.normalAmount
        encoder.setFragmentBytes(&fade,length:MemoryLayout<Float>.stride,index:0)
        if let indices {
            encoder.drawIndexedPrimitives(type:.triangle,indexCount:count,indexType:.uint32,indexBuffer:indices,indexBufferOffset:0)
        } else {
            encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:count)
        }
        if look.stamp {
            var size=SIMD2<Float>(Float(width),Float(height))
            encoder.setRenderPipelineState(labelPipeline)
            encoder.setDepthStencilState(overlayState)
            encoder.setVertexBytes(&size,length:MemoryLayout<SIMD2<Float>>.stride,index:0)
            encoder.setFragmentTexture(label,index:0)
            encoder.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4)
        }
        encoder.endEncoding()
        if let patch,let chroma {
            guard let video,chroma.width*2==width,chroma.height*2==height,
                  let converter=command.makeComputeCommandEncoder() else {throw FilmWriteIssue.texture(-1)}
            var start=SIMD2<UInt32>(UInt32(x*patch.width),UInt32(y*patch.height))
            converter.setComputePipelineState(video)
            converter.setTexture(patch,index:0)
            converter.setTexture(texture,index:1)
            converter.setTexture(chroma,index:2)
            converter.setBytes(&start,length:MemoryLayout<SIMD2<UInt32>>.stride,index:0)
            let cell=MTLSize(width:16,height:8,depth:1)
            let groups=MTLSize(width:(patch.width/2+15)/16,height:(patch.height/2+7)/8,depth:1)
            converter.dispatchThreadgroups(groups,threadsPerThreadgroup:cell)
            converter.endEncoding()
        } else if let patch {
            guard let transfer=command.makeBlitCommandEncoder() else {throw ModelError.movie}
            transfer.copy(from:patch,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(x:0,y:0,z:0),
                          sourceSize:MTLSize(width:patch.width,height:patch.height,depth:1),
                          to:texture,destinationSlice:0,destinationLevel:0,
                          destinationOrigin:MTLOrigin(x:x*patch.width,y:y*patch.height,z:0))
            transfer.endEncoding()
        }
    }
}
